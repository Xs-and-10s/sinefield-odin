//! The bridge between the Odin game and SpacetimeDB.
//!
//! Odin links this as a static library and calls the `sf_*` functions below,
//! all from its main thread. The SpacetimeDB SDK runs the connection on its
//! own background thread; everything it hears is turned into an `SfEvent` and
//! queued, and the game drains the queue once a frame with `sf_poll`. Nothing
//! ever calls back into Odin, so the game never runs on another thread.
//!
//! Strings cross the boundary as fixed-size, NUL-terminated byte arrays, so
//! neither side owns the other's memory. Functions return 1 for success and 0
//! for failure unless noted.

mod module_bindings;

use std::collections::VecDeque;
use std::ffi::{CStr, c_char};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Instant;

use module_bindings::*;
use spacetimedb_sdk::{DbContext, Identity, SubscriptionHandle as _, Table, TableWithPrimaryKey, Timestamp};

pub const SF_NONE: i32 = 0;
/// Connected. `text` is unused; read the token with `sf_token` to save it.
pub const SF_CONNECTED: i32 = 1;
/// The connection closed. `text` says why, if known.
pub const SF_DISCONNECTED: i32 = 2;
/// Couldn't connect at all. `text` says why.
pub const SF_CONNECT_ERROR: i32 = 3;
/// Today's race is ready: `day` and `seed` are set, ghosts and board are loaded.
pub const SF_DAILY_READY: i32 = 4;
/// `sf_start_daily` failed. `text` says why.
pub const SF_DAILY_ERROR: i32 = 5;
/// The run was saved (or a better one already was). Refresh the board.
pub const SF_RUN_SAVED: i32 = 6;
/// The server turned the run down. `text` says why.
pub const SF_RUN_REJECTED: i32 = 7;
/// A lobby call failed (bad code, race full, ...). `text` says why.
pub const SF_LOBBY_ERROR: i32 = 8;

pub const SF_TEXT: usize = 128;
pub const SF_NAME: usize = 24;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct SfEvent {
    pub kind: i32,
    pub day: u32,
    pub seed: u64,
    pub text: [u8; SF_TEXT],
}

impl SfEvent {
    fn new(kind: i32) -> Self {
        SfEvent { kind, day: 0, seed: 0, text: [0; SF_TEXT] }
    }
    fn with_text(kind: i32, text: &str) -> Self {
        let mut e = SfEvent::new(kind);
        put_str(&mut e.text, text);
        e
    }
}

/// One run on today's board, or one ghost.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct SfRun {
    pub name: [u8; SF_NAME],
    pub distance: f32,
    pub score: u32,
    pub color: u8,
    /// 1 if this is the local player's run.
    pub me: u8,
    /// Number of path bytes (for ghosts).
    pub path_len: u32,
}

fn put_str<const N: usize>(dst: &mut [u8; N], s: &str) {
    // Truncate on a char boundary and always leave room for the NUL.
    let mut n = s.len().min(N - 1);
    while !s.is_char_boundary(n) {
        n -= 1;
    }
    dst[..n].copy_from_slice(&s.as_bytes()[..n]);
    dst[n..].fill(0);
}

const MAX_GHOSTS: usize = 5;

#[derive(Default)]
struct Shared {
    events: VecDeque<SfEvent>,
    identity: Option<Identity>,
    token: String,
    /// The day whose runs we're subscribed to.
    day: Option<u32>,
    /// The lobby we're in, and the subscription to its rows.
    lobby_id: Option<u64>,
    lobby_sub: Option<SubscriptionHandle>,
    /// The lobby row's `updated` as last seen, and when we saw it: countdowns
    /// are timed from here so our clock needn't match the server's.
    lobby_seen: Option<(Timestamp, Instant)>,
}

struct Bridge {
    conn: DbConnection,
    shared: Arc<Mutex<Shared>>,
    ghosts: Vec<DailyRun>,
}

static BRIDGE: Mutex<Option<Bridge>> = Mutex::new(None);

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

fn push(shared: &Arc<Mutex<Shared>>, e: SfEvent) {
    lock(shared).events.push_back(e);
}

unsafe fn str_arg<'a>(p: *const c_char) -> Option<&'a str> {
    if p.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(p) }.to_str().ok()
}

/// Opens the connection in the background. `uri` is like
/// "https://maincloud.spacetimedb.com", `database` the name it was published
/// under, `token` the one saved from last time (or empty for a new player).
/// Watch for SF_CONNECTED or SF_CONNECT_ERROR.
///
/// # Safety
/// All three must be NUL-terminated strings or null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sf_connect(uri: *const c_char, database: *const c_char, token: *const c_char) -> i32 {
    let (Some(uri), Some(database)) = (unsafe { str_arg(uri) }, unsafe { str_arg(database) }) else {
        return 0;
    };
    let token = unsafe { str_arg(token) }.filter(|t| !t.is_empty()).map(str::to_owned);

    sf_disconnect();
    let shared = Arc::new(Mutex::new(Shared::default()));

    let on_connect = {
        let shared = shared.clone();
        move |conn: &DbConnection, identity: Identity, token: &str| {
            {
                let mut s = lock(&shared);
                s.identity = Some(identity);
                s.token = token.to_owned();
            }
            // Small, always-needed tables. A day's runs come later, once we
            // know which day it is (see sf_start_daily).
            // Our own lobby seat, wherever it is; the lobby itself follows
            // (see follow_lobby).
            conn.subscription_builder().subscribe([
                "SELECT * FROM daily_race",
                "SELECT * FROM player",
                "SELECT * FROM lobby_member WHERE identity = :sender",
            ]);
            push(&shared, SfEvent::new(SF_CONNECTED));
        }
    };
    let on_error = {
        let shared = shared.clone();
        move |_: &ErrorContext, err: spacetimedb_sdk::Error| {
            push(&shared, SfEvent::with_text(SF_CONNECT_ERROR, &err.to_string()));
        }
    };
    let on_disconnect = {
        let shared = shared.clone();
        move |_: &ErrorContext, err: Option<spacetimedb_sdk::Error>| {
            let why = err.map(|e| e.to_string()).unwrap_or_default();
            push(&shared, SfEvent::with_text(SF_DISCONNECTED, &why));
        }
    };

    let conn = DbConnection::builder()
        .with_uri(uri)
        .with_database_name(database)
        .with_token(token)
        .on_connect(on_connect)
        .on_connect_error(on_error)
        .on_disconnect(on_disconnect)
        .build();
    let conn = match conn {
        Ok(c) => c,
        Err(e) => {
            // No connection to hang the queue on: report it through sf_poll anyway.
            lock(&ORPHAN_EVENTS).push_back(SfEvent::with_text(SF_CONNECT_ERROR, &e.to_string()));
            return 0;
        }
    };
    watch_lobby(&conn, &shared);
    conn.run_threaded();
    *lock(&BRIDGE) = Some(Bridge { conn, shared, ghosts: vec![] });
    1
}

/// Events from a connection that never got built, so sf_poll can still report them.
static ORPHAN_EVENTS: Mutex<VecDeque<SfEvent>> = Mutex::new(VecDeque::new());

/// Closes the connection, if any.
#[unsafe(no_mangle)]
pub extern "C" fn sf_disconnect() {
    if let Some(b) = lock(&BRIDGE).take() {
        let _ = b.conn.disconnect();
    }
}

/// Takes the oldest event into `out`. Returns 1 if there was one.
///
/// # Safety
/// `out` must point to a writable SfEvent.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sf_poll(out: *mut SfEvent) -> i32 {
    if out.is_null() {
        return 0;
    }
    let e = {
        let orphan = lock(&ORPHAN_EVENTS).pop_front();
        orphan.or_else(|| lock(&BRIDGE).as_ref().and_then(|b| lock(&b.shared).events.pop_front()))
    };
    match e {
        Some(e) => {
            unsafe { *out = e };
            1
        }
        None => 0,
    }
}

/// Copies the identity token into `buf` (NUL-terminated). Returns its length,
/// or 0 if not connected yet. Save it and pass it to sf_connect next launch to
/// stay the same player.
///
/// # Safety
/// `buf` must have room for `cap` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sf_token(buf: *mut u8, cap: usize) -> usize {
    let guard = lock(&BRIDGE);
    let Some(b) = guard.as_ref() else { return 0 };
    let token = lock(&b.shared).token.clone();
    if buf.is_null() || token.len() + 1 > cap {
        return 0;
    }
    unsafe {
        std::ptr::copy_nonoverlapping(token.as_ptr(), buf, token.len());
        *buf.add(token.len()) = 0;
    }
    token.len()
}

/// Asks the server for today's race and marks the start of a run. Answers
/// with SF_DAILY_READY (once that day's runs are loaded) or SF_DAILY_ERROR.
#[unsafe(no_mangle)]
pub extern "C" fn sf_start_daily() -> i32 {
    let guard = lock(&BRIDGE);
    let Some(b) = guard.as_ref() else { return 0 };
    let shared = b.shared.clone();
    let sent = b.conn.reducers.start_daily_then(move |ctx, result| match result {
        Ok(Ok(())) => {
            // The server makes today's row if needed; it's the newest one.
            let Some(race) = ctx.db.daily_race().iter().max_by_key(|r| r.day) else {
                push(&shared, SfEvent::with_text(SF_DAILY_ERROR, "no race for today"));
                return;
            };
            let ready = SfEvent { day: race.day, seed: race.seed, ..SfEvent::new(SF_DAILY_READY) };
            let subscribed = lock(&shared).day == Some(race.day);
            if subscribed {
                push(&shared, ready);
                return;
            }
            lock(&shared).day = Some(race.day);
            let on_applied = {
                let shared = shared.clone();
                move |_: &SubscriptionEventContext| push(&shared, ready)
            };
            let on_error = {
                let shared = shared.clone();
                move |_: &ErrorContext, e: spacetimedb_sdk::Error| {
                    push(&shared, SfEvent::with_text(SF_DAILY_ERROR, &e.to_string()))
                }
            };
            ctx.subscription_builder()
                .on_applied(on_applied)
                .on_error(on_error)
                .subscribe(format!("SELECT * FROM daily_run WHERE day = {}", race.day));
        }
        Ok(Err(e)) => push(&shared, SfEvent::with_text(SF_DAILY_ERROR, &e)),
        Err(e) => push(&shared, SfEvent::with_text(SF_DAILY_ERROR, &e.to_string())),
    });
    sent.is_ok() as i32
}

/// Sends a finished run. Answers with SF_RUN_SAVED or SF_RUN_REJECTED.
///
/// # Safety
/// `path` must point to `path_len` readable bytes (or be null with 0).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sf_submit_run(day: u32, distance: f32, score: u32, path: *const u8, path_len: usize) -> i32 {
    let guard = lock(&BRIDGE);
    let Some(b) = guard.as_ref() else { return 0 };
    let path = if path.is_null() || path_len == 0 {
        Vec::new()
    } else {
        unsafe { std::slice::from_raw_parts(path, path_len) }.to_vec()
    };
    let shared = b.shared.clone();
    let sent = b.conn.reducers.submit_run_then(day, distance, score, path, move |_, result| match result {
        Ok(Ok(())) => push(&shared, SfEvent::new(SF_RUN_SAVED)),
        Ok(Err(e)) => push(&shared, SfEvent::with_text(SF_RUN_REJECTED, &e)),
        Err(e) => push(&shared, SfEvent::with_text(SF_RUN_REJECTED, &e.to_string())),
    });
    sent.is_ok() as i32
}

/// The day's runs, best first.
fn day_runs(b: &Bridge, day: u32) -> Vec<DailyRun> {
    let mut runs: Vec<DailyRun> = b.conn.db.daily_run().iter().filter(|r| r.day == day).collect();
    runs.sort_by(|a, b| b.distance.total_cmp(&a.distance));
    runs
}

fn to_sf(b: &Bridge, r: &DailyRun, me: Option<Identity>) -> SfRun {
    let mut out = SfRun {
        name: [0; SF_NAME],
        distance: r.distance,
        score: r.score,
        color: 0,
        me: (Some(r.player) == me) as u8,
        path_len: r.path.len() as u32,
    };
    if let Some(p) = b.conn.db.player().identity().find(&r.player) {
        put_str(&mut out.name, &p.name);
        out.color = p.color;
    }
    out
}

/// Fills `out` with up to `max` of the day's best runs, best first. Writes
/// your place (1 = first, 0 = no run yet) and the number of runs today.
/// Returns how many it wrote.
///
/// # Safety
/// `out` must have room for `max` SfRuns; `rank` and `total` must be writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sf_board(day: u32, out: *mut SfRun, max: usize, rank: *mut u32, total: *mut u32) -> usize {
    let guard = lock(&BRIDGE);
    let Some(b) = guard.as_ref() else { return 0 };
    let me = lock(&b.shared).identity;
    let runs = day_runs(b, day);
    let my_rank = runs.iter().position(|r| Some(r.player) == me).map_or(0, |i| i + 1);
    unsafe {
        if !rank.is_null() {
            *rank = my_rank as u32;
        }
        if !total.is_null() {
            *total = runs.len() as u32;
        }
    }
    let n = runs.len().min(max);
    for (i, r) in runs.iter().take(n).enumerate() {
        unsafe { *out.add(i) = to_sf(b, r, me) };
    }
    n
}

/// Picks up to 5 ghosts to race today: the runs just ahead of your best, or
/// the top runs if you haven't played yet, never your own. Returns how many;
/// read each with sf_ghost.
#[unsafe(no_mangle)]
pub extern "C" fn sf_pick_ghosts(day: u32) -> usize {
    let mut guard = lock(&BRIDGE);
    let Some(b) = guard.as_mut() else { return 0 };
    let me = lock(&b.shared).identity;
    let runs = day_runs(b, day);
    let mine = runs.iter().position(|r| Some(r.player) == me);
    let others: Vec<DailyRun> = runs.into_iter().filter(|r| Some(r.player) != me).collect();
    // Index of the first other run that is behind your best.
    let split = mine.unwrap_or(others.len().min(MAX_GHOSTS));
    let start = split.saturating_sub(MAX_GHOSTS);
    let mut picked: Vec<DailyRun> = others[start..split.min(others.len())].to_vec();
    // Not enough ahead of you: fill with the ones just behind.
    for r in others.iter().skip(split) {
        if picked.len() >= MAX_GHOSTS {
            break;
        }
        picked.push(r.clone());
    }
    b.ghosts = picked;
    b.ghosts.len()
}

/// Copies ghost `i` (from sf_pick_ghosts) into `info` and up to `cap` bytes
/// of its path into `path`. Returns 1 if `i` exists.
///
/// # Safety
/// `info` must be writable; `path` must have room for `cap` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sf_ghost(i: usize, info: *mut SfRun, path: *mut u8, cap: usize) -> i32 {
    let guard = lock(&BRIDGE);
    let Some(b) = guard.as_ref() else { return 0 };
    let Some(g) = b.ghosts.get(i) else { return 0 };
    let me = lock(&b.shared).identity;
    let mut sf = to_sf(b, g, me);
    let n = g.path.len().min(cap);
    sf.path_len = n as u32;
    unsafe {
        if !info.is_null() {
            *info = sf;
        }
        if !path.is_null() {
            std::ptr::copy_nonoverlapping(g.path.as_ptr(), path, n);
        }
    }
    1
}

// ---------------------------------------------------------------------------
// Live races
// ---------------------------------------------------------------------------

/// Lobby states, as in server/spacetimedb/src/lobby.rs.
pub const SF_WAITING: i32 = 0;
pub const SF_COUNTDOWN: i32 = 1;
pub const SF_RACING: i32 = 2;
pub const SF_FINISHED: i32 = 3;

/// The lobby you're in.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct SfLobby {
    pub id: u64,
    /// Minefield seed of the current (or last) race.
    pub seed: u64,
    /// Goes up by one each race, so a rematch is easy to spot.
    pub race: u32,
    /// SF_WAITING, SF_COUNTDOWN, SF_RACING or SF_FINISHED.
    pub state: i32,
    /// Seconds until the countdown ends, or -1.
    pub countdown: f32,
    /// Seconds until the race starts anyway, or -1.
    pub auto_start: f32,
    pub members: u32,
    pub public: u8,
    /// Four letters and a NUL.
    pub code: [u8; 8],
}

/// One player in your lobby.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct SfMember {
    pub name: [u8; SF_NAME],
    pub distance: f32,
    pub score: u32,
    pub color: u8,
    pub me: u8,
    pub ready: u8,
    pub alive: u8,
    /// Ball height, 0 = top, 255 = bottom.
    pub y: u8,
    pub _pad: [u8; 3],
}

/// Keeps a subscription to whichever lobby our own seat says we're in.
fn watch_lobby(conn: &DbConnection, shared: &Arc<Mutex<Shared>>) {
    let on_seat = {
        let shared = shared.clone();
        move |ctx: &EventContext, row: &LobbyMember| {
            if Some(row.identity) == lock(&shared).identity {
                follow_lobby(ctx, &shared, Some(row.lobby_id));
            }
        }
    };
    let on_insert = on_seat.clone();
    conn.db.lobby_member().on_insert(move |ctx, row| on_insert(ctx, row));
    let on_update = on_seat;
    conn.db.lobby_member().on_update(move |ctx, _, row| on_update(ctx, row));
    let shared = shared.clone();
    conn.db.lobby_member().on_delete(move |ctx, row| {
        let mine = Some(row.identity) == lock(&shared).identity;
        // A move between lobbies can show up as delete + insert; only let go
        // if the seat really is gone.
        if mine && ctx.db.lobby_member().identity().find(&row.identity).is_none() {
            follow_lobby(ctx, &shared, None);
        }
    });
}

fn follow_lobby(ctx: &impl RemoteDbContext, shared: &Arc<Mutex<Shared>>, lobby_id: Option<u64>) {
    let old = {
        let mut s = lock(shared);
        if s.lobby_id == lobby_id {
            return;
        }
        s.lobby_id = lobby_id;
        s.lobby_seen = None;
        s.lobby_sub.take()
    };
    if let Some(sub) = old {
        let _ = sub.unsubscribe();
    }
    if let Some(id) = lobby_id {
        let shared2 = shared.clone();
        let sub = ctx
            .subscription_builder()
            .on_error(move |_, e| push(&shared2, SfEvent::with_text(SF_LOBBY_ERROR, &e.to_string())))
            .subscribe([
                format!("SELECT * FROM lobby WHERE id = {id}"),
                format!("SELECT * FROM lobby_member WHERE lobby_id = {id}"),
            ]);
        lock(shared).lobby_sub = Some(sub);
    }
}

/// Runs a lobby reducer call and turns a failure into SF_LOBBY_ERROR.
fn lobby_call(
    send: impl FnOnce(&DbConnection, Box<dyn FnOnce(Result<Result<(), String>, spacetimedb_sdk::Error>) + Send>) -> spacetimedb_sdk::Result<()>,
) -> i32 {
    let guard = lock(&BRIDGE);
    let Some(b) = guard.as_ref() else { return 0 };
    let shared = b.shared.clone();
    let done = Box::new(move |result: Result<Result<(), String>, spacetimedb_sdk::Error>| match result {
        Ok(Ok(())) => {}
        Ok(Err(e)) => push(&shared, SfEvent::with_text(SF_LOBBY_ERROR, &e)),
        Err(e) => push(&shared, SfEvent::with_text(SF_LOBBY_ERROR, &e.to_string())),
    });
    send(&b.conn, done).is_ok() as i32
}

/// Joins the fullest open lobby, or opens one.
#[unsafe(no_mangle)]
pub extern "C" fn sf_quick_race() -> i32 {
    lobby_call(|c, done| c.reducers.quick_race_then(move |_, r| done(r.map_err(Into::into))))
}

/// Opens a lobby only reachable by its code.
#[unsafe(no_mangle)]
pub extern "C" fn sf_create_private() -> i32 {
    lobby_call(|c, done| c.reducers.create_private_then(move |_, r| done(r.map_err(Into::into))))
}

/// Joins a friend's lobby by its four letters.
///
/// # Safety
/// `code` must be a NUL-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sf_join_code(code: *const c_char) -> i32 {
    let Some(code) = (unsafe { str_arg(code) }) else { return 0 };
    let code = code.to_owned();
    lobby_call(|c, done| c.reducers.join_code_then(code, move |_, r| done(r.map_err(Into::into))))
}

#[unsafe(no_mangle)]
pub extern "C" fn sf_leave_lobby() -> i32 {
    lobby_call(|c, done| c.reducers.leave_lobby_then(move |_, r| done(r.map_err(Into::into))))
}

/// Votes (1) or unvotes (0) to start.
#[unsafe(no_mangle)]
pub extern "C" fn sf_set_ready(ready: i32) -> i32 {
    lobby_call(|c, done| c.reducers.set_ready_then(ready != 0, move |_, r| done(r.map_err(Into::into))))
}

/// After a race: back to the lobby for another, voting to start.
#[unsafe(no_mangle)]
pub extern "C" fn sf_rematch() -> i32 {
    lobby_call(|c, done| c.reducers.rematch_then(move |_, r| done(r.map_err(Into::into))))
}

/// Live progress. Call a few times a second while racing, and once with
/// `alive` 0 on exploding.
#[unsafe(no_mangle)]
pub extern "C" fn sf_report(race: u32, distance: f32, y: u8, alive: i32, score: u32) -> i32 {
    lobby_call(|c, done| {
        c.reducers.report_then(race, distance, y, alive != 0, score, move |_, r| done(r.map_err(Into::into)))
    })
}

fn secs_between(from: Timestamp, to: Timestamp) -> f32 {
    (to.to_micros_since_unix_epoch() - from.to_micros_since_unix_epoch()) as f32 / 1e6
}

/// Copies the lobby you're in to `out`. Returns 0 if you're in none, or it
/// hasn't arrived yet.
///
/// # Safety
/// `out` must point to a writable SfLobby.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sf_lobby(out: *mut SfLobby) -> i32 {
    let guard = lock(&BRIDGE);
    let Some(b) = guard.as_ref() else { return 0 };
    let mut s = lock(&b.shared);
    let Some(id) = s.lobby_id else { return 0 };
    let Some(l) = b.conn.db.lobby().id().find(&id) else { return 0 };
    let since = match s.lobby_seen {
        Some((updated, at)) if updated == l.updated => at.elapsed().as_secs_f32(),
        _ => {
            s.lobby_seen = Some((l.updated, Instant::now()));
            0.0
        }
    };
    let left = |end: Option<Timestamp>| end.map_or(-1.0, |e| (secs_between(l.updated, e) - since).max(0.0));
    let mut code = [0u8; 8];
    put_str(&mut code, &l.code);
    let lobby = SfLobby {
        id,
        seed: l.seed,
        race: l.race,
        state: l.state as i32,
        countdown: left(l.countdown_end),
        auto_start: left(l.auto_start),
        members: b.conn.db.lobby_member().iter().filter(|m| m.lobby_id == id).count() as u32,
        public: l.public as u8,
        code,
    };
    if out.is_null() {
        return 0;
    }
    unsafe { *out = lobby };
    1
}

/// Fills `out` with up to `max` players in your lobby, in the order they
/// joined. Returns how many it wrote.
///
/// # Safety
/// `out` must have room for `max` SfMembers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sf_members(out: *mut SfMember, max: usize) -> usize {
    let guard = lock(&BRIDGE);
    let Some(b) = guard.as_ref() else { return 0 };
    let (me, id) = {
        let s = lock(&b.shared);
        (s.identity, s.lobby_id)
    };
    let Some(id) = id else { return 0 };
    let mut all: Vec<LobbyMember> = b.conn.db.lobby_member().iter().filter(|m| m.lobby_id == id).collect();
    all.sort_by_key(|m| m.joined);
    let n = all.len().min(max);
    for (i, m) in all.iter().take(n).enumerate() {
        let mut sf = SfMember {
            name: [0; SF_NAME],
            distance: m.distance,
            score: m.score,
            color: 0,
            me: (Some(m.identity) == me) as u8,
            ready: m.ready as u8,
            alive: m.alive as u8,
            y: m.y,
            _pad: [0; 3],
        };
        if let Some(p) = b.conn.db.player().identity().find(&m.identity) {
            put_str(&mut sf.name, &p.name);
            sf.color = p.color;
        }
        unsafe { *out.add(i) = sf };
    }
    n
}
