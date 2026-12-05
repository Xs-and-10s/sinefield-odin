//! Live races: lobbies of 2 to 6 players racing the same minefield at once.
//!
//! Each phone still simulates its own run (same seed, so the same field), and
//! reports its progress a few times a second. Everyone sees the others' balls.
//! Farthest distance wins; when everyone has exploded the race is over.
//!
//! Starting a race (no host):
//! - More than half the lobby ready: 5 s countdown. Everyone ready: 3 s.
//! - Losing the majority during a countdown cancels it.
//! - Once 2 players are in, a 45 s clock starts. When it runs out the race
//!   starts on a 3 s countdown whoever is ready, so nobody waits forever on
//!   someone who never taps.
//!
//! Cost rules (Maincloud Free is about 3M function calls a month):
//! - No repeating timers. The only timers are one-shot rows made while a lobby
//!   has 2+ players (the countdown, the 45 s auto start, and a 20 minute race
//!   timeout). Each fires once, checks the lobby still wants it, and is gone.
//! - Cancelled timers are deleted, and an empty lobby is deleted at once, so
//!   nothing at all runs while nobody is playing.
//! - Progress reports are the main cost: REPORT_HZ per racer while racing.

use std::time::Duration;

use spacetimedb::{Identity, ReducerContext, ScheduleAt, Table, Timestamp};

use crate::{DISTANCE_SLACK, SPEED_MAX};

pub const MAX_MEMBERS: usize = 6;
const AUTO_START: Duration = Duration::from_secs(45);
const MAJORITY_COUNTDOWN: Duration = Duration::from_secs(5);
const UNANIMOUS_COUNTDOWN: Duration = Duration::from_secs(3);
const RACE_TIMEOUT: Duration = Duration::from_secs(20 * 60);
/// Codes skip I and O, which look like 1 and 0.
const CODE_LETTERS: &[u8] = b"ABCDEFGHJKLMNPQRSTUVWXYZ";

pub const WAITING: u8 = 0;
pub const COUNTDOWN: u8 = 1;
pub const RACING: u8 = 2;
pub const FINISHED: u8 = 3;

#[spacetimedb::table(accessor = lobby, public)]
pub struct Lobby {
    #[primary_key]
    #[auto_inc]
    pub id: u64,
    /// Four letters, shown in the lobby so friends can join.
    #[unique]
    pub code: String,
    /// Quick Race can put strangers here. Private lobbies are code only.
    pub public: bool,
    /// WAITING, COUNTDOWN, RACING or FINISHED.
    pub state: u8,
    /// Counts races in this lobby, so a client can tell a rematch has begun.
    pub race: u32,
    /// The minefield seed of the current (or last) race.
    pub seed: u64,
    /// When this row last changed. Clients time countdowns from here
    /// (`countdown_end - updated`) so their clocks needn't agree with ours.
    pub updated: Timestamp,
    pub countdown_end: Option<Timestamp>,
    pub auto_start: Option<Timestamp>,
    pub started: Option<Timestamp>,
}

#[spacetimedb::table(accessor = lobby_member, public)]
pub struct LobbyMember {
    /// One lobby at a time per player.
    #[primary_key]
    pub identity: Identity,
    #[index(btree)]
    pub lobby_id: u64,
    pub joined: Timestamp,
    pub ready: bool,
    /// Live progress, reset at each race start.
    pub distance: f32,
    /// Ball height, 0 = top, 255 = bottom.
    pub y: u8,
    pub alive: bool,
    pub score: u32,
}

const TIMER_COUNTDOWN: u8 = 0;
const TIMER_AUTO_START: u8 = 1;
const TIMER_TIMEOUT: u8 = 2;

/// One-shot lobby timers. Never repeating; see the cost rules above.
#[spacetimedb::table(accessor = lobby_timer, scheduled(lobby_timer_fired))]
pub struct LobbyTimer {
    #[primary_key]
    #[auto_inc]
    pub scheduled_id: u64,
    pub scheduled_at: ScheduleAt,
    #[index(btree)]
    pub lobby_id: u64,
    pub kind: u8,
}

fn members(ctx: &ReducerContext, lobby_id: u64) -> Vec<LobbyMember> {
    ctx.db.lobby_member().lobby_id().filter(lobby_id).collect()
}

fn schedule(ctx: &ReducerContext, lobby_id: u64, kind: u8, at: Timestamp) {
    ctx.db.lobby_timer().insert(LobbyTimer {
        scheduled_id: 0,
        scheduled_at: ScheduleAt::Time(at),
        lobby_id,
        kind,
    });
}

/// Deletes a lobby's pending timers of one kind (or all kinds with None).
fn cancel(ctx: &ReducerContext, lobby_id: u64, kind: Option<u8>) {
    let ids: Vec<u64> = ctx
        .db
        .lobby_timer()
        .lobby_id()
        .filter(lobby_id)
        .filter(|t| kind.is_none_or(|k| t.kind == k))
        .map(|t| t.scheduled_id)
        .collect();
    for id in ids {
        ctx.db.lobby_timer().scheduled_id().delete(id);
    }
}

fn new_code(ctx: &ReducerContext) -> String {
    loop {
        let code: String = (0..4)
            .map(|_| CODE_LETTERS[ctx.random::<u32>() as usize % CODE_LETTERS.len()] as char)
            .collect();
        if ctx.db.lobby().code().find(&code).is_none() {
            return code;
        }
    }
}

fn create(ctx: &ReducerContext, public: bool) -> Lobby {
    ctx.db.lobby().insert(Lobby {
        id: 0,
        code: new_code(ctx),
        public,
        state: WAITING,
        race: 0,
        seed: 0,
        updated: ctx.timestamp,
        countdown_end: None,
        auto_start: None,
        started: None,
    })
}

fn join(ctx: &ReducerContext, lobby: Lobby) {
    let row = LobbyMember {
        identity: ctx.sender(),
        lobby_id: lobby.id,
        joined: ctx.timestamp,
        ready: false,
        distance: 0.0,
        y: 128,
        alive: false,
        score: 0,
    };
    // Updating in place (rather than delete + insert) lets the client see a
    // move between lobbies as one change to its own row.
    if ctx.db.lobby_member().identity().find(ctx.sender()).is_some() {
        ctx.db.lobby_member().identity().update(row);
    } else {
        ctx.db.lobby_member().insert(row);
    }
    evaluate(ctx, lobby);
}

/// Takes `who` out of their lobby, if any, and tidies up after them.
pub fn leave(ctx: &ReducerContext, who: Identity) {
    let Some(me) = ctx.db.lobby_member().identity().find(who) else { return };
    ctx.db.lobby_member().identity().delete(who);
    let Some(lobby) = ctx.db.lobby().id().find(me.lobby_id) else { return };
    after_leaving(ctx, lobby);
}

fn after_leaving(ctx: &ReducerContext, lobby: Lobby) {
    let left = members(ctx, lobby.id);
    if left.is_empty() {
        cancel(ctx, lobby.id, None);
        ctx.db.lobby().id().delete(lobby.id);
    } else if lobby.state == RACING {
        finish_if_all_out(ctx, lobby, &left);
    } else {
        evaluate(ctx, lobby);
    }
}

/// Re-checks a waiting lobby after anyone joins, leaves or votes: starts,
/// shortens or cancels the countdown, and starts the 45 s clock.
fn evaluate(ctx: &ReducerContext, mut lobby: Lobby) {
    if lobby.state != WAITING && lobby.state != COUNTDOWN {
        return;
    }
    let now = ctx.timestamp;
    let all = members(ctx, lobby.id);
    let n = all.len();
    let ready = all.iter().filter(|m| m.ready).count();
    lobby.updated = now;

    if n < 2 {
        lobby.state = WAITING;
        lobby.countdown_end = None;
        lobby.auto_start = None;
        cancel(ctx, lobby.id, None);
        ctx.db.lobby().id().update(lobby);
        return;
    }
    if lobby.auto_start.is_none() {
        let at = now + AUTO_START;
        lobby.auto_start = Some(at);
        schedule(ctx, lobby.id, TIMER_AUTO_START, at);
    }
    let wanted = if ready == n {
        Some(UNANIMOUS_COUNTDOWN)
    } else if ready * 2 > n {
        Some(MAJORITY_COUNTDOWN)
    } else {
        None
    };
    let auto_started = lobby.auto_start.is_some_and(|at| at <= now);

    match (lobby.state, wanted) {
        (WAITING, Some(d)) => start_countdown(ctx, &mut lobby, d),
        (COUNTDOWN, None) if !auto_started => {
            lobby.state = WAITING;
            lobby.countdown_end = None;
            cancel(ctx, lobby.id, Some(TIMER_COUNTDOWN));
        }
        (COUNTDOWN, Some(d)) => {
            // Everyone just got ready: never make them wait longer than 3 s.
            let sooner = now + d;
            if lobby.countdown_end.is_some_and(|end| end > sooner) {
                start_countdown(ctx, &mut lobby, d);
            }
        }
        _ => {}
    }
    ctx.db.lobby().id().update(lobby);
}

fn start_countdown(ctx: &ReducerContext, lobby: &mut Lobby, d: Duration) {
    let end = ctx.timestamp + d;
    lobby.state = COUNTDOWN;
    lobby.countdown_end = Some(end);
    cancel(ctx, lobby.id, Some(TIMER_COUNTDOWN));
    schedule(ctx, lobby.id, TIMER_COUNTDOWN, end);
}

fn start_race(ctx: &ReducerContext, mut lobby: Lobby) {
    let all = members(ctx, lobby.id);
    if all.len() < 2 {
        evaluate(ctx, lobby);
        return;
    }
    cancel(ctx, lobby.id, None);
    lobby.state = RACING;
    lobby.race += 1;
    lobby.seed = ctx.random::<u64>();
    lobby.updated = ctx.timestamp;
    lobby.started = Some(ctx.timestamp);
    lobby.countdown_end = None;
    lobby.auto_start = None;
    schedule(ctx, lobby.id, TIMER_TIMEOUT, ctx.timestamp + RACE_TIMEOUT);
    for m in all {
        ctx.db.lobby_member().identity().update(LobbyMember {
            ready: false,
            distance: 0.0,
            y: 128,
            alive: true,
            score: 0,
            ..m
        });
    }
    ctx.db.lobby().id().update(lobby);
}

fn finish(ctx: &ReducerContext, mut lobby: Lobby) {
    cancel(ctx, lobby.id, None);
    lobby.state = FINISHED;
    lobby.updated = ctx.timestamp;
    ctx.db.lobby().id().update(lobby);
}

fn finish_if_all_out(ctx: &ReducerContext, lobby: Lobby, all: &[LobbyMember]) {
    if all.iter().all(|m| !m.alive) {
        finish(ctx, lobby);
    }
}

fn my_lobby(ctx: &ReducerContext) -> Result<(LobbyMember, Lobby), String> {
    let me = ctx.db.lobby_member().identity().find(ctx.sender()).ok_or("not in a lobby")?;
    let lobby = ctx.db.lobby().id().find(me.lobby_id).ok_or("lobby is gone")?;
    Ok((me, lobby))
}

/// Joins the fullest public lobby that is still waiting, or opens a new one.
#[spacetimedb::reducer]
pub fn quick_race(ctx: &ReducerContext) {
    leave(ctx, ctx.sender());
    let best = ctx
        .db
        .lobby()
        .iter()
        .filter(|l| l.public && (l.state == WAITING || l.state == COUNTDOWN))
        .map(|l| {
            let n = ctx.db.lobby_member().lobby_id().filter(l.id).count();
            (l, n)
        })
        .filter(|(_, n)| *n < MAX_MEMBERS)
        .max_by_key(|(l, n)| (*n, std::cmp::Reverse(l.id)));
    let lobby = match best {
        Some((l, _)) => l,
        None => create(ctx, true),
    };
    join(ctx, lobby);
}

/// Opens a lobby only reachable by its code.
#[spacetimedb::reducer]
pub fn create_private(ctx: &ReducerContext) {
    leave(ctx, ctx.sender());
    let lobby = create(ctx, false);
    join(ctx, lobby);
}

#[spacetimedb::reducer]
pub fn join_code(ctx: &ReducerContext, code: String) -> Result<(), String> {
    let code = code.trim().to_ascii_uppercase();
    let lobby = ctx.db.lobby().code().find(&code).ok_or("no race with that code")?;
    if ctx.db.lobby_member().identity().find(ctx.sender()).is_some_and(|m| m.lobby_id == lobby.id) {
        return Ok(());
    }
    if lobby.state == RACING {
        return Err("that race has started".into());
    }
    if members(ctx, lobby.id).len() >= MAX_MEMBERS {
        return Err("that race is full".into());
    }
    leave(ctx, ctx.sender());
    // Leaving can't delete this lobby (we weren't in it), so it's still here.
    let lobby = ctx.db.lobby().id().find(lobby.id).ok_or("lobby is gone")?;
    if lobby.state == FINISHED {
        // Joining after a race is the same as asking for a rematch.
        reset(ctx, lobby.id);
        let lobby = ctx.db.lobby().id().find(lobby.id).ok_or("lobby is gone")?;
        join(ctx, lobby);
    } else {
        join(ctx, lobby);
    }
    Ok(())
}

#[spacetimedb::reducer]
pub fn leave_lobby(ctx: &ReducerContext) {
    leave(ctx, ctx.sender());
}

/// Votes (or unvotes) to start.
#[spacetimedb::reducer]
pub fn set_ready(ctx: &ReducerContext, ready: bool) -> Result<(), String> {
    let (me, lobby) = my_lobby(ctx)?;
    if lobby.state != WAITING && lobby.state != COUNTDOWN {
        return Err("not waiting to start".into());
    }
    if me.ready != ready {
        ctx.db.lobby_member().identity().update(LobbyMember { ready, ..me });
    }
    evaluate(ctx, lobby);
    Ok(())
}

/// After a race: puts the whole lobby back to waiting, with you ready.
#[spacetimedb::reducer]
pub fn rematch(ctx: &ReducerContext) -> Result<(), String> {
    let (_, lobby) = my_lobby(ctx)?;
    if lobby.state == FINISHED {
        reset(ctx, lobby.id);
    }
    if lobby.state == RACING {
        return Err("the race is still on".into());
    }
    set_ready(ctx, true)
}

fn reset(ctx: &ReducerContext, lobby_id: u64) {
    let Some(mut lobby) = ctx.db.lobby().id().find(lobby_id) else { return };
    for m in members(ctx, lobby_id) {
        ctx.db.lobby_member().identity().update(LobbyMember { ready: false, alive: false, ..m });
    }
    lobby.state = WAITING;
    lobby.auto_start = None;
    lobby.countdown_end = None;
    lobby.updated = ctx.timestamp;
    ctx.db.lobby().id().update(lobby);
}

/// Live progress, sent a few times a second while racing, and once more on
/// exploding (`alive` false) with the final distance and score.
#[spacetimedb::reducer]
pub fn report(ctx: &ReducerContext, race: u32, distance: f32, y: u8, alive: bool, score: u32) -> Result<(), String> {
    let (me, lobby) = my_lobby(ctx)?;
    if lobby.state != RACING || lobby.race != race || !me.alive {
        // A late report from a race that's over: nothing to do.
        return Ok(());
    }
    if !distance.is_finite() || distance < me.distance {
        return Err(format!("bad distance {distance}"));
    }
    let elapsed = lobby
        .started
        .and_then(|s| ctx.timestamp.duration_since(s))
        .map_or(0.0, |d| d.as_secs_f32());
    if distance > SPEED_MAX * elapsed + DISTANCE_SLACK {
        return Err(format!("{distance} screen widths in {elapsed:.1} s is too fast"));
    }
    ctx.db.lobby_member().identity().update(LobbyMember { distance, y, alive, score, ..me });
    if !alive {
        let all = members(ctx, lobby.id);
        finish_if_all_out(ctx, lobby, &all);
    }
    Ok(())
}

#[spacetimedb::reducer]
pub fn lobby_timer_fired(ctx: &ReducerContext, timer: LobbyTimer) -> Result<(), String> {
    if ctx.sender() != ctx.database_identity() {
        return Err("timers are the server's".into());
    }
    let Some(mut lobby) = ctx.db.lobby().id().find(timer.lobby_id) else { return Ok(()) };
    let now = ctx.timestamp;
    match timer.kind {
        TIMER_COUNTDOWN if lobby.state == COUNTDOWN && lobby.countdown_end.is_some_and(|e| e <= now) => {
            start_race(ctx, lobby);
        }
        TIMER_AUTO_START if lobby.state == WAITING && lobby.auto_start.is_some_and(|a| a <= now) => {
            if members(ctx, lobby.id).len() >= 2 {
                lobby.updated = now;
                start_countdown(ctx, &mut lobby, UNANIMOUS_COUNTDOWN);
                ctx.db.lobby().id().update(lobby);
            }
        }
        TIMER_TIMEOUT if lobby.state == RACING => finish(ctx, lobby),
        _ => {}
    }
    Ok(())
}
