use std::time::Duration;

use spacetimedb::{
    Identity, ReducerContext, ScheduleAt, SpacetimeType, Table, Timestamp, rand::Rng,
};

const CONFIG_ID: i32 = 0;
const TICK_MS: u64 = 50;
const PLAYER_HALF_SIZE: f32 = 10.0;
const MINE_HALF_SIZE: f32 = 12.0;
const EXPLOSION_RADIUS: f32 = MINE_HALF_SIZE * 7.2;
const EXPLOSION_SHARD_COUNT: usize = 16;
const EXPLOSION_ANGLE_JITTER: f32 = 0.22;
const EXPLOSION_RANGE_JITTER: f32 = 0.18;
const MINE_START_X: f32 = 390.0;
const MINE_REMOVE_X: f32 = -430.0;
const MINE_SCORE_X: f32 = -300.0;
const DEFAULT_FIELD_HEIGHT: f32 = 720.0;
const RACE_STATE_WAITING: i32 = 0;
const RACE_STATE_ACTIVE: i32 = 1;
const RACE_STATE_FINISHED: i32 = 2;
const RACE_MIN_PLAYERS: usize = 2;
const RACE_MAX_PLAYERS: i32 = 4;

#[derive(SpacetimeType, Clone, Copy, Debug)]
pub struct DbVector2 {
    pub x: f32,
    pub y: f32,
}

#[spacetimedb::table(accessor = config, public)]
#[derive(Clone, Debug)]
pub struct Config {
    #[primary_key]
    pub id: i32,
    pub field_width: f32,
    pub field_height: f32,
    pub player_x: f32,
    pub base_amplitude: f32,
    pub base_frequency_hz: f32,
    pub mine_start_speed: f32,
    pub mine_max_speed: f32,
    pub spawn_interval_start_ms: u64,
    pub spawn_interval_min_ms: u64,
}

#[spacetimedb::table(accessor = player, public)]
#[derive(Clone, Debug)]
pub struct Player {
    #[primary_key]
    pub identity: Identity,
    #[unique]
    #[auto_inc]
    pub player_id: i32,
    pub name: String,
    pub color_index: i32,
}

#[spacetimedb::table(accessor = run, public)]
#[derive(Clone, Debug)]
pub struct Run {
    #[primary_key]
    pub identity: Identity,
    pub active: bool,
    pub score: u32,
    pub axis_y: f32,
    pub sine_y: f32,
    pub amplitude: f32,
    pub phase: f32,
    pub mine_speed: f32,
    pub spawn_interval_ms: u64,
    pub ticks_until_spawn: u32,
    pub started_at: Timestamp,
    pub ended_at: Option<Timestamp>,
}

#[spacetimedb::table(accessor = race, public)]
#[derive(Clone, Debug)]
pub struct Race {
    #[primary_key]
    #[auto_inc]
    pub race_id: i32,
    pub state: i32,
    pub max_players: i32,
    pub mine_speed: f32,
    pub spawn_interval_ms: u64,
    pub ticks_until_spawn: u32,
    pub started_at: Option<Timestamp>,
    pub ended_at: Option<Timestamp>,
}

#[spacetimedb::table(accessor = race_participant, public)]
#[derive(Clone, Debug)]
pub struct RaceParticipant {
    #[primary_key]
    pub identity: Identity,
    #[index(btree)]
    pub race_id: i32,
    pub slot: i32,
    pub name: String,
    pub color_index: i32,
    pub active: bool,
    pub axis_y: f32,
    pub sine_y: f32,
    pub amplitude: f32,
    pub phase: f32,
    pub score: u32,
    pub eliminated_at: Option<Timestamp>,
    pub finish_rank: i32,
}

#[spacetimedb::table(accessor = mine, public)]
#[derive(Clone, Debug)]
pub struct Mine {
    #[primary_key]
    #[auto_inc]
    pub mine_id: i32,
    #[index(btree)]
    pub owner: Identity,
    pub position: DbVector2,
    pub half_size: f32,
    pub exploded: bool,
    pub scored: bool,
}

#[spacetimedb::table(accessor = explosion, public)]
#[derive(Clone, Debug)]
pub struct Explosion {
    #[primary_key]
    #[auto_inc]
    pub explosion_id: i32,
    #[index(btree)]
    pub owner: Identity,
    pub position: DbVector2,
    pub radius: f32,
    pub created_at: Timestamp,
}

#[spacetimedb::table(accessor = high_score, public)]
#[derive(Clone, Debug)]
pub struct HighScore {
    #[primary_key]
    pub identity: Identity,
    pub name: String,
    pub score: u32,
    pub achieved_at: Timestamp,
}

#[spacetimedb::table(accessor = game_tick_timer, scheduled(game_tick))]
pub struct GameTickTimer {
    #[primary_key]
    #[auto_inc]
    scheduled_id: u64,
    scheduled_at: ScheduleAt,
}

#[spacetimedb::reducer(init)]
pub fn init(ctx: &ReducerContext) -> Result<(), String> {
    ctx.db.config().try_insert(Config {
        id: CONFIG_ID,
        field_width: 720.0,
        field_height: DEFAULT_FIELD_HEIGHT,
        player_x: -230.0,
        base_amplitude: 88.0,
        base_frequency_hz: 0.55,
        mine_start_speed: 92.0,
        mine_max_speed: 210.0,
        spawn_interval_start_ms: 1250,
        spawn_interval_min_ms: 460,
    })?;

    ctx.db.game_tick_timer().try_insert(GameTickTimer {
        scheduled_id: 0,
        scheduled_at: ScheduleAt::Interval(Duration::from_millis(TICK_MS).into()),
    })?;

    Ok(())
}

#[spacetimedb::reducer(client_connected)]
pub fn connect(ctx: &ReducerContext) -> Result<(), String> {
    if ctx.db.player().identity().find(&ctx.sender()).is_some() {
        return Ok(());
    }

    ctx.db.player().try_insert(Player {
        identity: ctx.sender(),
        player_id: 0,
        name: String::new(),
        color_index: 0,
    })?;

    Ok(())
}

#[spacetimedb::reducer(client_disconnected)]
pub fn disconnect(_ctx: &ReducerContext) -> Result<(), String> {
    Ok(())
}

#[spacetimedb::reducer]
pub fn start_solo_run(ctx: &ReducerContext, name: String) -> Result<(), String> {
    let config = get_config(ctx)?;
    update_player_profile(ctx, name)?;

    clear_run_state(ctx, ctx.sender());
    leave_current_race(ctx, ctx.sender());
    ctx.db.run().try_insert(Run {
        identity: ctx.sender(),
        active: true,
        score: 0,
        axis_y: 0.0,
        sine_y: 0.0,
        amplitude: config.base_amplitude,
        phase: 0.0,
        mine_speed: config.mine_start_speed,
        spawn_interval_ms: config.spawn_interval_start_ms,
        ticks_until_spawn: 1,
        started_at: ctx.timestamp,
        ended_at: None,
    })?;

    Ok(())
}

#[spacetimedb::reducer]
pub fn join_race(ctx: &ReducerContext, name: String) -> Result<(), String> {
    let config = get_config(ctx)?;
    let player = update_player_profile(ctx, name)?;

    clear_run_state(ctx, ctx.sender());

    if let Some(mut existing) = ctx.db.race_participant().identity().find(&ctx.sender()) {
        existing.name = player.name;
        existing.color_index = player.color_index;
        ctx.db.race_participant().identity().update(existing);
        return Ok(());
    }

    let race_id = find_or_create_waiting_race(ctx, &config)?;
    let race = ctx
        .db
        .race()
        .race_id()
        .find(&race_id)
        .ok_or("Race not found")?;
    let occupied_slots: Vec<i32> = ctx
        .db
        .race_participant()
        .race_id()
        .filter(&race_id)
        .map(|participant| participant.slot)
        .collect();
    let slot = first_available_slot(&occupied_slots, race.max_players)
        .ok_or("Race is full")?;

    ctx.db.race_participant().try_insert(RaceParticipant {
        identity: ctx.sender(),
        race_id,
        slot,
        name: player.name,
        color_index: player.color_index,
        active: false,
        axis_y: 0.0,
        sine_y: 0.0,
        amplitude: config.base_amplitude,
        phase: race_phase_for_slot(slot),
        score: 0,
        eliminated_at: None,
        finish_rank: 0,
    })?;

    maybe_start_race(ctx, race_id)?;

    Ok(())
}

#[spacetimedb::reducer]
pub fn leave_race(ctx: &ReducerContext) -> Result<(), String> {
    leave_current_race(ctx, ctx.sender());
    Ok(())
}

#[spacetimedb::reducer]
pub fn submit_axis_input(
    ctx: &ReducerContext,
    axis_y: f32,
    input_delta_y: f32,
) -> Result<(), String> {
    let config = get_config(ctx)?;
    let mut run = ctx
        .db
        .run()
        .identity()
        .find(&ctx.sender())
        .ok_or("Run not found")?;
    if !run.active {
        return Ok(());
    }

    run.axis_y = clamp_axis_y(axis_y, &config);
    run.amplitude = update_amplitude(run.amplitude, input_delta_y, &config);
    ctx.db.run().identity().update(run);

    Ok(())
}

#[spacetimedb::reducer]
pub fn submit_race_axis_input(
    ctx: &ReducerContext,
    axis_y: f32,
    input_delta_y: f32,
) -> Result<(), String> {
    let config = get_config(ctx)?;
    let mut participant = ctx
        .db
        .race_participant()
        .identity()
        .find(&ctx.sender())
        .ok_or("Race participant not found")?;
    let race = ctx
        .db
        .race()
        .race_id()
        .find(&participant.race_id)
        .ok_or("Race not found")?;
    if race.state != RACE_STATE_ACTIVE || !participant.active {
        return Ok(());
    }

    participant.axis_y = clamp_axis_y(axis_y, &config);
    participant.amplitude = update_amplitude(participant.amplitude, input_delta_y, &config);
    ctx.db
        .race_participant()
        .identity()
        .update(participant);

    Ok(())
}

#[spacetimedb::reducer]
pub fn game_tick(ctx: &ReducerContext, _timer: GameTickTimer) -> Result<(), String> {
    let config = get_config(ctx)?;
    let dt = TICK_MS as f32 / 1000.0;

    for mut run in ctx.db.run().iter() {
        if !run.active {
            continue;
        }

        run.phase += config.base_frequency_hz * std::f32::consts::TAU * dt;
        run.sine_y = run.axis_y + run.phase.sin() * run.amplitude;

        let player_pos = DbVector2 {
            x: config.player_x,
            y: run.sine_y,
        };

        update_mines_for_run(ctx, &config, &mut run, player_pos, dt)?;
        maybe_spawn_mine(ctx, &config, &mut run)?;

        ctx.db.run().identity().update(run);
    }

    update_races(ctx, &config, dt);

    Ok(())
}

fn update_mines_for_run(
    ctx: &ReducerContext,
    config: &Config,
    run: &mut Run,
    player_pos: DbVector2,
    dt: f32,
) -> Result<(), String> {
    let mut collision_mine: Option<Mine> = None;
    let owner = run.identity;

    for mut mine in ctx.db.mine().owner().filter(&owner) {
        if mine.exploded {
            continue;
        }

        mine.position.x -= run.mine_speed * dt;

        if !mine.scored && mine.position.x < MINE_SCORE_X {
            mine.scored = true;
            run.score += 1;
            tune_difficulty(config, run);
        }

        if mine.position.x < MINE_REMOVE_X {
            ctx.db.mine().mine_id().delete(&mine.mine_id);
            continue;
        }

        if square_collision(player_pos, PLAYER_HALF_SIZE, mine.position, mine.half_size) {
            collision_mine = Some(mine.clone());
        }

        ctx.db.mine().mine_id().update(mine);
    }

    if let Some(mine) = collision_mine {
        explode_at(ctx, run.identity, mine.mine_id, mine.position, player_pos)?;
        end_run(ctx, run);
    }

    Ok(())
}

fn update_player_profile(ctx: &ReducerContext, name: String) -> Result<Player, String> {
    let mut player = ctx
        .db
        .player()
        .identity()
        .find(&ctx.sender())
        .ok_or("Player not found")?;
    player.name = name;
    player.color_index = (player.player_id - 1).rem_euclid(8);
    ctx.db.player().identity().update(player.clone());

    Ok(player)
}

fn find_or_create_waiting_race(ctx: &ReducerContext, config: &Config) -> Result<i32, String> {
    for race in ctx.db.race().iter() {
        if race.state == RACE_STATE_WAITING
            && count_race_participants(ctx, race.race_id) < race.max_players as usize
        {
            return Ok(race.race_id);
        }
    }

    let race = ctx.db.race().try_insert(Race {
        race_id: 0,
        state: RACE_STATE_WAITING,
        max_players: RACE_MAX_PLAYERS,
        mine_speed: config.mine_start_speed,
        spawn_interval_ms: config.spawn_interval_start_ms,
        ticks_until_spawn: 1,
        started_at: None,
        ended_at: None,
    })?;

    Ok(race.race_id)
}

fn maybe_start_race(ctx: &ReducerContext, race_id: i32) -> Result<(), String> {
    let mut race = ctx
        .db
        .race()
        .race_id()
        .find(&race_id)
        .ok_or("Race not found")?;
    let participant_count = count_race_participants(ctx, race_id);
    if !race_should_start(race.state, participant_count) {
        return Ok(());
    }

    race.state = RACE_STATE_ACTIVE;
    race.started_at = Some(ctx.timestamp);
    ctx.db.race().race_id().update(race);

    for mut participant in ctx.db.race_participant().race_id().filter(&race_id) {
        participant.active = true;
        participant.axis_y = 0.0;
        participant.sine_y = 0.0;
        participant.amplitude = get_config(ctx)?.base_amplitude;
        participant.phase = race_phase_for_slot(participant.slot);
        participant.score = 0;
        participant.eliminated_at = None;
        participant.finish_rank = 0;
        ctx.db
            .race_participant()
            .identity()
            .update(participant);
    }

    Ok(())
}

fn update_races(ctx: &ReducerContext, config: &Config, dt: f32) {
    for race in ctx.db.race().iter() {
        if race.state != RACE_STATE_ACTIVE {
            continue;
        }

        for mut participant in ctx.db.race_participant().race_id().filter(&race.race_id) {
            if !participant.active {
                continue;
            }

            participant.phase += config.base_frequency_hz * std::f32::consts::TAU * dt;
            participant.sine_y =
                participant.axis_y + participant.phase.sin() * participant.amplitude;
            ctx.db
                .race_participant()
                .identity()
                .update(participant);
        }
    }
}

fn leave_current_race(ctx: &ReducerContext, identity: Identity) {
    let Some(participant) = ctx.db.race_participant().identity().find(&identity) else {
        return;
    };
    let race_id = participant.race_id;
    ctx.db.race_participant().identity().delete(&identity);

    let participant_count = count_race_participants(ctx, race_id);
    if participant_count == 0 {
        if ctx.db.race().race_id().find(&race_id).is_some() {
            ctx.db.race().race_id().delete(&race_id);
        }
        return;
    }

    if let Some(mut race) = ctx.db.race().race_id().find(&race_id) {
        if race.state == RACE_STATE_ACTIVE && count_active_race_participants(ctx, race_id) < 2 {
            race.state = RACE_STATE_FINISHED;
            race.ended_at = Some(ctx.timestamp);
            ctx.db.race().race_id().update(race);
        }
    }
}

fn count_race_participants(ctx: &ReducerContext, race_id: i32) -> usize {
    ctx.db
        .race_participant()
        .race_id()
        .filter(&race_id)
        .count()
}

fn count_active_race_participants(ctx: &ReducerContext, race_id: i32) -> usize {
    ctx.db
        .race_participant()
        .race_id()
        .filter(&race_id)
        .filter(|participant| participant.active)
        .count()
}

fn maybe_spawn_mine(ctx: &ReducerContext, config: &Config, run: &mut Run) -> Result<(), String> {
    if run.ticks_until_spawn > 0 {
        run.ticks_until_spawn -= 1;
        return Ok(());
    }

    let mut rng = ctx.rng();
    let half_height = config.field_height * 0.5 - MINE_HALF_SIZE;
    let y = rng.gen_range(-half_height..half_height);
    ctx.db.mine().try_insert(Mine {
        mine_id: 0,
        owner: run.identity,
        position: DbVector2 { x: MINE_START_X, y },
        half_size: MINE_HALF_SIZE,
        exploded: false,
        scored: false,
    })?;

    run.ticks_until_spawn = spawn_ticks_for_interval(run.spawn_interval_ms);
    Ok(())
}

fn explode_at(
    ctx: &ReducerContext,
    owner: Identity,
    first_mine_id: i32,
    position: DbVector2,
    player_pos: DbVector2,
) -> Result<bool, String> {
    emit_explosion(ctx, owner, position)?;

    if let Some(mut first_mine) = ctx.db.mine().mine_id().find(&first_mine_id) {
        first_mine.exploded = true;
        ctx.db.mine().mine_id().update(first_mine);
    }

    let mut hit_player = false;
    let mut pending = vec![position];
    let mut rng = ctx.rng();
    while let Some(origin) = pending.pop() {
        let mut hit_mines = Vec::new();
        let rays = shard_rays(&mut rng);

        for mine in ctx.db.mine().owner().filter(&owner) {
            if mine.exploded {
                continue;
            }

            if explosion_reaches_square(origin, mine.position, mine.half_size)
                || rays
                    .iter()
                    .any(|ray| ray_hits_square(origin, *ray, mine.position, mine.half_size))
            {
                hit_mines.push((mine.mine_id, mine.position));
            }
        }

        if explosion_reaches_square(origin, player_pos, PLAYER_HALF_SIZE)
            || rays
                .iter()
                .any(|ray| ray_hits_square(origin, *ray, player_pos, PLAYER_HALF_SIZE))
        {
            hit_player = true;
        }

        for (mine_id, mine_pos) in hit_mines {
            if let Some(mut mine) = ctx.db.mine().mine_id().find(&mine_id) {
                if mine.exploded {
                    continue;
                }

                mine.exploded = true;
                ctx.db.mine().mine_id().update(mine);
                emit_explosion(ctx, owner, mine_pos)?;
                pending.push(mine_pos);
            }
        }
    }

    Ok(hit_player)
}

fn emit_explosion(
    ctx: &ReducerContext,
    owner: Identity,
    position: DbVector2,
) -> Result<(), String> {
    ctx.db.explosion().try_insert(Explosion {
        explosion_id: 0,
        owner,
        position,
        radius: EXPLOSION_RADIUS,
        created_at: ctx.timestamp,
    })?;

    Ok(())
}

fn shard_rays(rng: &mut impl Rng) -> [DbVector2; EXPLOSION_SHARD_COUNT] {
    let mut rays = [DbVector2 { x: 0.0, y: 0.0 }; EXPLOSION_SHARD_COUNT];
    for (index, ray) in rays.iter_mut().enumerate() {
        let base_angle = std::f32::consts::TAU * index as f32 / EXPLOSION_SHARD_COUNT as f32;
        let angle = base_angle + rng.gen_range(-EXPLOSION_ANGLE_JITTER..EXPLOSION_ANGLE_JITTER);
        let distance = EXPLOSION_RADIUS
            * rng.gen_range(1.0 - EXPLOSION_RANGE_JITTER..1.0 + EXPLOSION_RANGE_JITTER);
        *ray = DbVector2 {
            x: angle.cos() * distance,
            y: angle.sin() * distance,
        };
    }

    rays
}

fn ray_hits_square(origin: DbVector2, ray: DbVector2, center: DbVector2, half_size: f32) -> bool {
    let min_x = center.x - half_size;
    let max_x = center.x + half_size;
    let min_y = center.y - half_size;
    let max_y = center.y + half_size;

    let mut t_min: f32 = 0.0;
    let mut t_max: f32 = 1.0;

    if !clip_ray_axis(origin.x, ray.x, min_x, max_x, &mut t_min, &mut t_max) {
        return false;
    }
    if !clip_ray_axis(origin.y, ray.y, min_y, max_y, &mut t_min, &mut t_max) {
        return false;
    }

    t_max >= t_min
}

fn explosion_reaches_square(origin: DbVector2, center: DbVector2, half_size: f32) -> bool {
    let closest_x = origin.x.clamp(center.x - half_size, center.x + half_size);
    let closest_y = origin.y.clamp(center.y - half_size, center.y + half_size);
    let dx = origin.x - closest_x;
    let dy = origin.y - closest_y;
    dx * dx + dy * dy <= EXPLOSION_RADIUS * EXPLOSION_RADIUS
}

fn clip_ray_axis(
    origin: f32,
    delta: f32,
    min: f32,
    max: f32,
    t_min: &mut f32,
    t_max: &mut f32,
) -> bool {
    if delta.abs() < f32::EPSILON {
        return origin >= min && origin <= max;
    }

    let inverse_delta = 1.0 / delta;
    let mut near = (min - origin) * inverse_delta;
    let mut far = (max - origin) * inverse_delta;
    if near > far {
        std::mem::swap(&mut near, &mut far);
    }

    *t_min = t_min.max(near);
    *t_max = t_max.min(far);

    *t_min <= *t_max
}

fn end_run(ctx: &ReducerContext, run: &mut Run) {
    run.active = false;
    run.ended_at = Some(ctx.timestamp);

    let player_name = ctx
        .db
        .player()
        .identity()
        .find(&run.identity)
        .map(|player| player.name)
        .unwrap_or_default();

    match ctx.db.high_score().identity().find(&run.identity) {
        Some(mut existing) if run.score > existing.score => {
            existing.name = player_name;
            existing.score = run.score;
            existing.achieved_at = ctx.timestamp;
            ctx.db.high_score().identity().update(existing);
        }
        None => {
            let _ = ctx.db.high_score().try_insert(HighScore {
                identity: run.identity,
                name: player_name,
                score: run.score,
                achieved_at: ctx.timestamp,
            });
        }
        _ => {}
    }
}

fn tune_difficulty(config: &Config, run: &mut Run) {
    let (mine_speed, spawn_interval_ms) =
        tuned_difficulty(run.mine_speed, run.spawn_interval_ms, config);
    run.mine_speed = mine_speed;
    run.spawn_interval_ms = spawn_interval_ms;
}

fn clear_run_state(ctx: &ReducerContext, owner: Identity) {
    if ctx.db.run().identity().find(&owner).is_some() {
        ctx.db.run().identity().delete(&owner);
    }
    for mine in ctx.db.mine().owner().filter(&owner) {
        ctx.db.mine().mine_id().delete(&mine.mine_id);
    }
    for explosion in ctx.db.explosion().owner().filter(&owner) {
        ctx.db
            .explosion()
            .explosion_id()
            .delete(&explosion.explosion_id);
    }
}

fn square_collision(a: DbVector2, a_half: f32, b: DbVector2, b_half: f32) -> bool {
    (a.x - b.x).abs() <= a_half + b_half && (a.y - b.y).abs() <= a_half + b_half
}

fn clamp_axis_y(axis_y: f32, config: &Config) -> f32 {
    axis_y.clamp(-config.field_height * 0.45, config.field_height * 0.45)
}

fn update_amplitude(current_amplitude: f32, input_delta_y: f32, config: &Config) -> f32 {
    (current_amplitude + input_delta_y.abs() * 0.05 - 0.55)
        .clamp(config.base_amplitude, config.field_height * 0.30)
}

fn spawn_ticks_for_interval(spawn_interval_ms: u64) -> u32 {
    ((spawn_interval_ms / TICK_MS).max(1)) as u32
}

fn first_available_slot(occupied_slots: &[i32], max_players: i32) -> Option<i32> {
    (0..max_players).find(|slot| !occupied_slots.contains(slot))
}

fn race_should_start(state: i32, participant_count: usize) -> bool {
    state == RACE_STATE_WAITING && participant_count >= RACE_MIN_PLAYERS
}

fn race_phase_for_slot(slot: i32) -> f32 {
    slot as f32 * std::f32::consts::TAU / RACE_MAX_PLAYERS as f32
}

fn tuned_difficulty(mine_speed: f32, spawn_interval_ms: u64, config: &Config) -> (f32, u64) {
    if spawn_interval_ms > config.spawn_interval_min_ms {
        (
            mine_speed,
            spawn_interval_ms
                .saturating_sub(18)
                .max(config.spawn_interval_min_ms),
        )
    } else {
        (
            (mine_speed + 1.6).min(config.mine_max_speed),
            spawn_interval_ms,
        )
    }
}

fn get_config(ctx: &ReducerContext) -> Result<Config, String> {
    ctx.db
        .config()
        .id()
        .find(CONFIG_ID)
        .ok_or_else(|| "Config not found".to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn assert_approx_eq(actual: f32, expected: f32) {
        assert!(
            (actual - expected).abs() < 0.001,
            "expected {actual} to be approximately {expected}"
        );
    }

    fn test_config() -> Config {
        Config {
            id: CONFIG_ID,
            field_width: 720.0,
            field_height: DEFAULT_FIELD_HEIGHT,
            player_x: -230.0,
            base_amplitude: 88.0,
            base_frequency_hz: 0.55,
            mine_start_speed: 92.0,
            mine_max_speed: 210.0,
            spawn_interval_start_ms: 1250,
            spawn_interval_min_ms: 460,
        }
    }

    #[test]
    fn golden_input_tuning_matches_current_feel() {
        let config = test_config();

        assert_eq!(clamp_axis_y(500.0, &config), 324.0);
        assert_eq!(clamp_axis_y(-500.0, &config), -324.0);
        assert_eq!(clamp_axis_y(123.0, &config), 123.0);

        assert_eq!(update_amplitude(88.0, 0.0, &config), 88.0);
        assert_approx_eq(update_amplitude(100.0, 0.0, &config), 99.45);
        assert_approx_eq(update_amplitude(100.0, 40.0, &config), 101.45);
        assert_approx_eq(update_amplitude(400.0, 1000.0, &config), 216.0);
    }

    #[test]
    fn golden_difficulty_ramps_spawn_before_speed() {
        let config = test_config();

        assert_eq!(spawn_ticks_for_interval(1250), 25);
        assert_eq!(spawn_ticks_for_interval(49), 1);
        assert_eq!(spawn_ticks_for_interval(50), 1);
        assert_eq!(spawn_ticks_for_interval(51), 1);
        assert_eq!(spawn_ticks_for_interval(100), 2);

        assert_eq!(tuned_difficulty(92.0, 1250, &config), (92.0, 1232));
        assert_eq!(tuned_difficulty(120.0, 465, &config), (120.0, 460));
        assert_eq!(tuned_difficulty(120.0, 460, &config), (121.6, 460));
        assert_eq!(tuned_difficulty(209.0, 460, &config), (210.0, 460));
    }

    #[test]
    fn golden_race_lobby_starts_at_two_players_with_four_slots() {
        assert_eq!(RACE_MIN_PLAYERS, 2);
        assert_eq!(RACE_MAX_PLAYERS, 4);
        assert_eq!(RACE_STATE_WAITING, 0);
        assert_eq!(RACE_STATE_ACTIVE, 1);
        assert_eq!(RACE_STATE_FINISHED, 2);

        assert!(!race_should_start(RACE_STATE_WAITING, 0));
        assert!(!race_should_start(RACE_STATE_WAITING, 1));
        assert!(race_should_start(RACE_STATE_WAITING, 2));
        assert!(race_should_start(RACE_STATE_WAITING, 4));
        assert!(!race_should_start(RACE_STATE_ACTIVE, 4));
        assert!(!race_should_start(RACE_STATE_FINISHED, 4));
    }

    #[test]
    fn golden_race_slots_fill_lowest_available_slot() {
        assert_eq!(first_available_slot(&[], RACE_MAX_PLAYERS), Some(0));
        assert_eq!(first_available_slot(&[0], RACE_MAX_PLAYERS), Some(1));
        assert_eq!(first_available_slot(&[0, 1, 3], RACE_MAX_PLAYERS), Some(2));
        assert_eq!(first_available_slot(&[0, 1, 2, 3], RACE_MAX_PLAYERS), None);
    }

    #[test]
    fn golden_race_phase_offsets_spread_sineballs() {
        assert_approx_eq(race_phase_for_slot(0), 0.0);
        assert_approx_eq(race_phase_for_slot(1), std::f32::consts::FRAC_PI_2);
        assert_approx_eq(race_phase_for_slot(2), std::f32::consts::PI);
        assert_approx_eq(race_phase_for_slot(3), std::f32::consts::PI * 1.5);
    }

    #[test]
    fn golden_collision_and_shard_rays_hit_expected_squares() {
        let origin = DbVector2 { x: 0.0, y: 0.0 };
        let right = DbVector2 { x: 40.0, y: 0.0 };
        let diagonal = DbVector2 { x: 40.0, y: 40.0 };

        assert_approx_eq(EXPLOSION_RADIUS, 86.4);
        assert_eq!(EXPLOSION_SHARD_COUNT, 16);

        assert!(square_collision(
            origin,
            10.0,
            DbVector2 { x: 20.0, y: 0.0 },
            10.0
        ));
        assert!(!square_collision(
            origin,
            10.0,
            DbVector2 { x: 20.1, y: 0.0 },
            10.0
        ));

        assert!(ray_hits_square(
            origin,
            right,
            DbVector2 { x: 24.0, y: 0.0 },
            4.0
        ));
        assert!(!ray_hits_square(
            origin,
            right,
            DbVector2 { x: 44.1, y: 0.0 },
            4.0
        ));
        assert!(ray_hits_square(
            origin,
            diagonal,
            DbVector2 { x: 24.0, y: 24.0 },
            4.0
        ));
        assert!(explosion_reaches_square(
            origin,
            DbVector2 {
                x: EXPLOSION_RADIUS + 4.0,
                y: 0.0
            },
            4.0
        ));
        assert!(!explosion_reaches_square(
            origin,
            DbVector2 {
                x: EXPLOSION_RADIUS + 4.2,
                y: 0.0
            },
            4.0
        ));
    }

    #[test]
    fn property_axis_and_amplitude_stay_inside_configured_bounds() {
        let config = test_config();
        let min_axis = -config.field_height * 0.45;
        let max_axis = config.field_height * 0.45;
        let min_amplitude = config.base_amplitude;
        let max_amplitude = config.field_height * 0.30;

        for axis_step in -1000..=1000 {
            let axis = axis_step as f32 * 1.37;
            let clamped = clamp_axis_y(axis, &config);
            assert!((min_axis..=max_axis).contains(&clamped));

            for delta_step in [0, 1, 7, 31, 127, 503, 1000] {
                let delta = delta_step as f32 * if axis_step % 2 == 0 { 1.0 } else { -1.0 };
                let amplitude = update_amplitude(axis.abs() * 0.25, delta, &config);
                assert!((min_amplitude..=max_amplitude).contains(&amplitude));
            }
        }
    }

    #[test]
    fn property_difficulty_never_crosses_configured_limits() {
        let config = test_config();

        for speed_step in 0..=280 {
            for interval in (0..=2000).step_by(7) {
                let speed = speed_step as f32 * 0.75;
                let (next_speed, next_interval) = tuned_difficulty(speed, interval, &config);

                assert!(next_speed <= config.mine_max_speed);
                assert!(
                    next_interval >= config.spawn_interval_min_ms
                        || interval <= config.spawn_interval_min_ms
                );

                if interval > config.spawn_interval_min_ms {
                    assert_eq!(next_speed, speed);
                    assert!(next_interval < interval || interval == config.spawn_interval_min_ms);
                } else {
                    assert_eq!(next_interval, interval);
                    assert!(next_speed >= speed.min(config.mine_max_speed));
                }
            }
        }
    }

    #[test]
    fn property_ray_hits_are_translation_invariant() {
        let origins = [
            DbVector2 { x: 0.0, y: 0.0 },
            DbVector2 { x: -13.5, y: 42.0 },
            DbVector2 { x: 250.0, y: -80.0 },
        ];
        let rays = [
            DbVector2 { x: 64.0, y: 0.0 },
            DbVector2 { x: 0.0, y: -64.0 },
            DbVector2 { x: 48.0, y: 36.0 },
            DbVector2 { x: -48.0, y: 36.0 },
        ];
        let centers = [
            DbVector2 { x: 24.0, y: 0.0 },
            DbVector2 { x: 65.0, y: 0.0 },
            DbVector2 { x: 36.0, y: 27.0 },
            DbVector2 { x: -36.0, y: 27.0 },
        ];

        for origin in origins {
            for ray in rays {
                for center in centers {
                    let baseline = ray_hits_square(DbVector2 { x: 0.0, y: 0.0 }, ray, center, 6.0);
                    let translated_center = DbVector2 {
                        x: center.x + origin.x,
                        y: center.y + origin.y,
                    };
                    assert_eq!(
                        baseline,
                        ray_hits_square(origin, ray, translated_center, 6.0)
                    );
                }
            }
        }
    }
}
