//! Sinefield's SpacetimeDB module: the Daily Race, and live races (lobby.rs).
//!
//! Everyone gets the same minefield each UTC day (one shared seed). Each phone
//! plays its own run and uploads the result plus a "ghost": the ball's height
//! sampled every PATH_STEP screen widths of distance. Other players race those
//! ghosts. Farthest distance wins; score is a style number shown alongside.
//!
//! Cost rules (Maincloud Free is about 3M function calls a month):
//! - No repeating timers. Nothing runs unless a player does something (the only
//!   timers are one-shot lobby timers, see lobby.rs).
//! - A run costs two reducer calls: `start_daily` and `submit_run`.
//! - Old days are pruned when a new day's row is first created, not by a timer.

mod lobby;

use spacetimedb::{Identity, ReducerContext, Table, Timestamp};

/// Must match PATH_STEP in src/game/ghosts.odin.
pub const PATH_STEP: f32 = 0.0125;
/// Must match SPEED_MAX in src/game/minefield.odin (screen widths per second).
pub(crate) const SPEED_MAX: f32 = 0.80;
/// Leeway for clock differences and the time between tapping and the server
/// recording the start, in screen widths.
pub(crate) const DISTANCE_SLACK: f32 = 2.0;
const MAX_DISTANCE: f32 = 100_000.0;
const MAX_PATH: usize = 1 << 20;
const KEEP_DAYS: u32 = 7;
const MICROS_PER_DAY: i64 = 86_400 * 1_000_000;

#[spacetimedb::table(accessor = player, public)]
pub struct Player {
    #[primary_key]
    pub identity: Identity,
    /// Generated, never typed: nothing to moderate.
    pub name: String,
    /// Index into the game's ghost palette.
    pub color: u8,
}

#[spacetimedb::table(accessor = daily_race, public)]
pub struct DailyRace {
    /// Days since 1970-01-01, UTC.
    #[primary_key]
    pub day: u32,
    pub seed: u64,
}

/// Each player's best run of a day. Only the best is kept.
#[spacetimedb::table(accessor = daily_run, public)]
pub struct DailyRun {
    #[primary_key]
    #[auto_inc]
    pub id: u64,
    #[index(btree)]
    pub day: u32,
    pub player: Identity,
    pub distance: f32,
    pub score: u32,
    /// Ball height (0 = top, 255 = bottom) every PATH_STEP of distance.
    pub path: Vec<u8>,
    pub at: Timestamp,
}

/// A run in progress: when it started, for a plausibility check on submit.
/// Private, so nobody sees who is playing right now.
#[spacetimedb::table(accessor = attempt)]
pub struct Attempt {
    #[primary_key]
    pub player: Identity,
    pub day: u32,
    pub started: Timestamp,
}

fn day_of(ts: Timestamp) -> u32 {
    (ts.to_micros_since_unix_epoch().div_euclid(MICROS_PER_DAY)) as u32
}

const ADJECTIVES: [&str; 16] = [
    "Teal", "Swift", "Quiet", "Bright", "Lucky", "Brave", "Amber", "Ivory", "Cobalt", "Crimson",
    "Silver", "Golden", "Jade", "Misty", "Sunny", "Velvet",
];
const NOUNS: [&str; 16] = [
    "Comet", "Sine", "Wave", "Orbit", "Pulse", "Spark", "Drift", "Echo", "Nova", "Ember",
    "Glider", "Ripple", "Quasar", "Zephyr", "Photon", "Arc",
];
const COLORS: u8 = 6;

#[spacetimedb::reducer(client_connected)]
pub fn connect(ctx: &ReducerContext) {
    // A lobby seat left over from a connection that dropped without notice.
    lobby::leave(ctx, ctx.sender());
    if ctx.db.player().identity().find(ctx.sender()).is_some() {
        return;
    }
    let a = ctx.random::<u32>() as usize % ADJECTIVES.len();
    let n = ctx.random::<u32>() as usize % NOUNS.len();
    ctx.db.player().insert(Player {
        identity: ctx.sender(),
        name: format!("{} {}", ADJECTIVES[a], NOUNS[n]),
        color: ctx.random::<u8>() % COLORS,
    });
}

#[spacetimedb::reducer(client_disconnected)]
pub fn disconnect(ctx: &ReducerContext) {
    lobby::leave(ctx, ctx.sender());
}

/// Called when the player taps DAILY. Makes today's race if it's the first
/// run of the day, and notes when this attempt began.
#[spacetimedb::reducer]
pub fn start_daily(ctx: &ReducerContext) {
    let day = day_of(ctx.timestamp);
    if ctx.db.daily_race().day().find(day).is_none() {
        ctx.db.daily_race().insert(DailyRace { day, seed: ctx.random::<u64>() });
        prune(ctx, day);
    }
    let attempt = Attempt { player: ctx.sender(), day, started: ctx.timestamp };
    if ctx.db.attempt().player().find(ctx.sender()).is_some() {
        ctx.db.attempt().player().update(attempt);
    } else {
        ctx.db.attempt().insert(attempt);
    }
}

/// Drops races and runs older than KEEP_DAYS. Runs at most once a day.
fn prune(ctx: &ReducerContext, today: u32) {
    let cutoff = today.saturating_sub(KEEP_DAYS);
    let old_days: Vec<u32> = ctx.db.daily_race().iter().map(|r| r.day).filter(|d| *d < cutoff).collect();
    for day in old_days {
        ctx.db.daily_race().day().delete(day);
        let ids: Vec<u64> = ctx.db.daily_run().day().filter(day).map(|r| r.id).collect();
        for id in ids {
            ctx.db.daily_run().id().delete(id);
        }
    }
}

/// Called when the ball explodes. Keeps the run if it's this player's best
/// of the day.
#[spacetimedb::reducer]
pub fn submit_run(ctx: &ReducerContext, day: u32, distance: f32, score: u32, path: Vec<u8>) -> Result<(), String> {
    let attempt = ctx
        .db
        .attempt()
        .player()
        .find(ctx.sender())
        .ok_or("no run in progress: call start_daily first")?;
    if attempt.day != day {
        return Err(format!("run started on day {} but submitted for day {day}", attempt.day));
    }
    ctx.db.attempt().player().delete(ctx.sender());

    if !distance.is_finite() || distance < 0.0 || distance > MAX_DISTANCE {
        return Err(format!("bad distance {distance}"));
    }
    let elapsed = ctx
        .timestamp
        .duration_since(attempt.started)
        .map(|d| d.as_secs_f32())
        .unwrap_or(0.0);
    if distance > SPEED_MAX * elapsed + DISTANCE_SLACK {
        return Err(format!("{distance} screen widths in {elapsed:.1} s is too fast"));
    }
    let expected = (distance / PATH_STEP) as usize;
    if path.len() > expected + 8 || path.len() > MAX_PATH {
        return Err(format!("path has {} samples, expected about {expected}", path.len()));
    }

    let mine = ctx.db.daily_run().day().filter(day).find(|r| r.player == ctx.sender());
    match mine {
        Some(best) if best.distance >= distance => {}
        Some(best) => {
            ctx.db.daily_run().id().update(DailyRun { distance, score, path, at: ctx.timestamp, ..best });
        }
        None => {
            ctx.db.daily_run().insert(DailyRun {
                id: 0,
                day,
                player: ctx.sender(),
                distance,
                score,
                path,
                at: ctx.timestamp,
            });
        }
    }
    Ok(())
}
