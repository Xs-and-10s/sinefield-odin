use bevy::{
    color::palettes::css::BLACK,
    prelude::*,
    sprite::Anchor,
    window::{ScreenEdge, WindowMode},
    winit::WinitSettings,
};

const TICK_SECONDS: f32 = 0.05;
const PLAYER_HALF_SIZE: f32 = 10.0;
const MINE_HALF_SIZE: f32 = 12.0;
const EXPLOSION_RADIUS: f32 = MINE_HALF_SIZE * 7.2;
const MINE_START_X: f32 = 390.0;
const MINE_REMOVE_X: f32 = -430.0;
const MINE_SCORE_X: f32 = -300.0;
const FIELD_HEIGHT: f32 = 720.0;
const PLAYER_X: f32 = -230.0;
const BASE_AMPLITUDE: f32 = 88.0;
const BASE_FREQUENCY_HZ: f32 = 0.55;
const MINE_START_SPEED: f32 = 92.0;
const MINE_MAX_SPEED: f32 = 210.0;
const SPAWN_INTERVAL_START_MS: u64 = 1250;
const SPAWN_INTERVAL_MIN_MS: u64 = 460;
const KEYBOARD_AXIS_SPEED: f32 = 520.0;
const GRID_SPACING: f32 = 48.0;

#[derive(Clone, Copy, Eq, PartialEq)]
enum AppMode {
    Menu,
    Solo,
    GameOver,
}

#[derive(Resource)]
struct LocalRun {
    mode: AppMode,
    score: u32,
    axis_y: f32,
    sine_y: f32,
    amplitude: f32,
    phase: f32,
    mine_speed: f32,
    spawn_interval_ms: u64,
    ticks_until_spawn: u32,
    tick_accumulator: f32,
    last_pointer_y: Option<f32>,
    next_mine_id: u32,
    rng: TinyRng,
    shake_remaining: f32,
    shake_strength: f32,
    shake_seed: f32,
}

impl Default for LocalRun {
    fn default() -> Self {
        Self {
            mode: AppMode::Menu,
            score: 0,
            axis_y: 0.0,
            sine_y: 0.0,
            amplitude: BASE_AMPLITUDE,
            phase: 0.0,
            mine_speed: MINE_START_SPEED,
            spawn_interval_ms: SPAWN_INTERVAL_START_MS,
            ticks_until_spawn: 1,
            tick_accumulator: 0.0,
            last_pointer_y: None,
            next_mine_id: 1,
            rng: TinyRng::new(0x51A3_EF17_8302_1701),
            shake_remaining: 0.0,
            shake_strength: 0.0,
            shake_seed: 0.0,
        }
    }
}

#[derive(Resource)]
struct GameAssets {
    player_mesh: Handle<Mesh>,
    player_glow_mesh: Handle<Mesh>,
    mine_mesh: Handle<Mesh>,
    mine_glow_mesh: Handle<Mesh>,
    cross_horizontal_mesh: Handle<Mesh>,
    cross_vertical_mesh: Handle<Mesh>,
    explosion_mesh: Handle<Mesh>,
    grid_vertical_mesh: Handle<Mesh>,
    grid_horizontal_mesh: Handle<Mesh>,
    player_material: Handle<ColorMaterial>,
    player_glow_material: Handle<ColorMaterial>,
    mine_material: Handle<ColorMaterial>,
    mine_glow_material: Handle<ColorMaterial>,
    cross_material: Handle<ColorMaterial>,
    explosion_material: Handle<ColorMaterial>,
    grid_material: Handle<ColorMaterial>,
    axis_material: Handle<ColorMaterial>,
}

#[derive(Component)]
struct Sineball;

#[derive(Component)]
struct SineballGlow;

#[derive(Component)]
struct Mine {
    id: u32,
    logical_position: Vec2,
    scored: bool,
}

#[derive(Component)]
struct MineVisual {
    mine_id: u32,
}

#[derive(Component)]
struct MineGlow {
    mine_id: u32,
}

#[derive(Component)]
struct AxisLine;

#[derive(Component)]
struct ScoreText;

#[derive(Component)]
struct StatusText;

#[derive(Component)]
struct MenuText;

#[derive(Component)]
struct Star {
    speed_multiplier: f32,
    wrap_width: f32,
}

#[derive(Component)]
struct Explosion {
    age: f32,
    duration: f32,
    radius: f32,
}

#[derive(Component)]
struct ExplosionFragment {
    direction: Vec2,
    distance: f32,
    spin: f32,
}

#[derive(Clone, Copy)]
struct TinyRng {
    state: u64,
}

impl TinyRng {
    fn new(seed: u64) -> Self {
        Self { state: seed }
    }

    fn next_f32(&mut self) -> f32 {
        self.state ^= self.state << 13;
        self.state ^= self.state >> 7;
        self.state ^= self.state << 17;
        (self.state as u32) as f32 / u32::MAX as f32
    }

    fn range(&mut self, min: f32, max: f32) -> f32 {
        min + (max - min) * self.next_f32()
    }
}

#[bevy_main]
pub fn main() {
    App::new()
        .insert_resource(ClearColor(Color::srgb(0.015, 0.02, 0.035)))
        .init_resource::<LocalRun>()
        .add_plugins(DefaultPlugins.set(WindowPlugin {
            primary_window: Some(Window {
                title: "Sinefield".to_string(),
                resizable: false,
                mode: WindowMode::BorderlessFullscreen(MonitorSelection::Primary),
                prefers_home_indicator_hidden: true,
                prefers_status_bar_hidden: true,
                preferred_screen_edges_deferring_system_gestures: ScreenEdge::Bottom,
                ..default()
            }),
            ..default()
        }))
        .insert_resource(WinitSettings::mobile())
        .add_systems(Startup, setup)
        .add_systems(
            Update,
            (handle_start_restart_input, handle_solo_input, tick_solo_run).chain(),
        )
        .add_systems(
            Update,
            (
                animate_menu_sineball,
                sync_sineball_view,
                sync_mine_views,
                sync_axis_line,
                animate_starfield,
                animate_mine_pulse,
                animate_explosions,
                animate_camera_shake,
                update_hud,
                layout_world_text,
            ),
        )
        .run();
}

fn setup(
    mut commands: Commands,
    mut meshes: ResMut<Assets<Mesh>>,
    mut materials: ResMut<Assets<ColorMaterial>>,
) {
    commands.spawn(Camera2d);

    let assets = GameAssets {
        player_mesh: meshes.add(Rectangle::new(
            PLAYER_HALF_SIZE * 2.0,
            PLAYER_HALF_SIZE * 2.0,
        )),
        player_glow_mesh: meshes.add(Rectangle::new(52.0, 52.0)),
        mine_mesh: meshes.add(Rectangle::new(MINE_HALF_SIZE * 2.0, MINE_HALF_SIZE * 2.0)),
        mine_glow_mesh: meshes.add(Rectangle::new(54.0, 54.0)),
        cross_horizontal_mesh: meshes.add(Rectangle::new(MINE_HALF_SIZE * 2.0, 2.0)),
        cross_vertical_mesh: meshes.add(Rectangle::new(2.0, MINE_HALF_SIZE * 2.0)),
        explosion_mesh: meshes.add(Rectangle::new(44.0, 44.0)),
        grid_vertical_mesh: meshes.add(Rectangle::new(1.0, 1800.0)),
        grid_horizontal_mesh: meshes.add(Rectangle::new(2400.0, 1.0)),
        player_material: materials.add(Color::srgb(0.25, 1.0, 0.78)),
        player_glow_material: materials.add(Color::srgba(0.25, 1.0, 0.78, 0.18)),
        mine_material: materials.add(Color::srgb(1.0, 0.22, 0.34)),
        mine_glow_material: materials.add(Color::srgba(1.0, 0.22, 0.34, 0.18)),
        cross_material: materials.add(Color::from(BLACK)),
        explosion_material: materials.add(Color::srgba(1.0, 0.22, 0.34, 0.9)),
        grid_material: materials.add(Color::srgba(0.12, 0.32, 0.38, 0.11)),
        axis_material: materials.add(Color::srgba(0.4, 0.9, 1.0, 0.34)),
    };

    spawn_background(&mut commands, &assets);
    spawn_sineball(&mut commands, &assets);
    spawn_hud(&mut commands);
    commands.insert_resource(assets);
}

fn spawn_background(commands: &mut Commands, assets: &GameAssets) {
    for x in (-24..=24).map(|step| step as f32 * GRID_SPACING) {
        commands.spawn((
            Mesh2d(assets.grid_vertical_mesh.clone()),
            MeshMaterial2d(assets.grid_material.clone()),
            Transform::from_xyz(x, 0.0, -10.0),
        ));
    }

    for y in (-18..=18).map(|step| step as f32 * GRID_SPACING) {
        commands.spawn((
            Mesh2d(assets.grid_horizontal_mesh.clone()),
            MeshMaterial2d(assets.grid_material.clone()),
            Transform::from_xyz(0.0, y, -10.0),
        ));
    }

    commands.spawn((
        Mesh2d(assets.grid_horizontal_mesh.clone()),
        MeshMaterial2d(assets.axis_material.clone()),
        Transform::from_xyz(0.0, 0.0, -9.0),
        AxisLine,
    ));

    let mut rng = TinyRng::new(0x8302_1701);
    for index in 0..184 {
        let size = rng.range(1.2, 4.8);
        let x = rng.range(-640.0, 640.0);
        let y = rng.range(-420.0, 420.0);
        let material = if index % 5 == 0 {
            assets.player_glow_material.clone()
        } else {
            assets.grid_material.clone()
        };
        commands.spawn((
            Mesh2d(assets.cross_vertical_mesh.clone()),
            MeshMaterial2d(material),
            Transform {
                translation: Vec3::new(x, y, -8.0),
                scale: Vec3::new(size, size, 1.0),
                ..default()
            },
            Star {
                speed_multiplier: rng.range(1.1, 5.4),
                wrap_width: 1280.0,
            },
        ));
    }
}

fn spawn_sineball(commands: &mut Commands, assets: &GameAssets) {
    commands.spawn((
        Mesh2d(assets.player_glow_mesh.clone()),
        MeshMaterial2d(assets.player_glow_material.clone()),
        Transform::from_xyz(PLAYER_X, 0.0, 0.0),
        SineballGlow,
    ));
    commands.spawn((
        Mesh2d(assets.player_mesh.clone()),
        MeshMaterial2d(assets.player_material.clone()),
        Transform::from_xyz(PLAYER_X, 0.0, 2.0),
        Sineball,
    ));
}

fn spawn_hud(commands: &mut Commands) {
    commands.spawn((
        Text2d::new("SCORE 0"),
        TextFont {
            font_size: FontSize::Px(26.0),
            ..default()
        },
        TextColor(Color::srgba(0.86, 0.98, 1.0, 0.95)),
        Anchor::TOP_LEFT,
        Transform::from_xyz(0.0, 0.0, 20.0),
        ScoreText,
    ));

    commands.spawn((
        Text2d::new("SELECT MODE"),
        TextFont {
            font_size: FontSize::Px(18.0),
            ..default()
        },
        TextColor(Color::srgba(0.86, 0.98, 1.0, 0.76)),
        Anchor::TOP_LEFT,
        Transform::from_xyz(0.0, 0.0, 20.0),
        StatusText,
    ));

    commands.spawn((
        Text2d::new("SINEFIELD\nSOLO"),
        TextFont {
            font_size: FontSize::Px(40.0),
            ..default()
        },
        TextColor(Color::srgb(0.25, 1.0, 0.78)),
        TextLayout::justify(Justify::Center),
        Anchor::CENTER,
        Transform::from_xyz(0.0, 0.0, 20.0),
        MenuText,
    ));
}

fn handle_start_restart_input(
    mut commands: Commands,
    mut run: ResMut<LocalRun>,
    keys: Res<ButtonInput<KeyCode>>,
    mouse: Res<ButtonInput<MouseButton>>,
    touches: Res<Touches>,
    mines: Query<Entity, With<Mine>>,
    mine_visuals: Query<Entity, Or<(With<MineVisual>, With<MineGlow>)>>,
    explosions: Query<Entity, Or<(With<Explosion>, With<ExplosionFragment>)>>,
) {
    if run.mode == AppMode::Solo {
        return;
    }

    let pressed = keys.just_pressed(KeyCode::Space)
        || keys.just_pressed(KeyCode::Enter)
        || mouse.just_pressed(MouseButton::Left)
        || touches.iter_just_pressed().next().is_some();

    if !pressed {
        return;
    }

    for entity in &mines {
        commands.entity(entity).despawn();
    }
    for entity in &mine_visuals {
        commands.entity(entity).despawn();
    }
    for entity in &explosions {
        commands.entity(entity).despawn();
    }

    *run = LocalRun {
        mode: AppMode::Solo,
        rng: TinyRng::new(0x51A3_EF17_8302_1701),
        ..default()
    };
}

fn handle_solo_input(
    time: Res<Time>,
    keys: Res<ButtonInput<KeyCode>>,
    mouse: Res<ButtonInput<MouseButton>>,
    touches: Res<Touches>,
    windows: Query<&Window>,
    mut run: ResMut<LocalRun>,
) {
    if run.mode != AppMode::Solo {
        run.last_pointer_y = None;
        return;
    }

    let pointer_y = active_pointer_y(&windows, &mouse, &touches);
    if let Some(axis_y) = pointer_y {
        let input_delta = run
            .last_pointer_y
            .map(|last_y| axis_y - last_y)
            .unwrap_or(0.0);
        run.axis_y = clamp_axis_y(axis_y);
        run.amplitude = update_amplitude(run.amplitude, input_delta);
        run.last_pointer_y = Some(axis_y);
        return;
    }

    run.last_pointer_y = None;
    let mut direction = 0.0;
    if keys.pressed(KeyCode::ArrowUp) || keys.pressed(KeyCode::KeyW) {
        direction -= 1.0;
    }
    if keys.pressed(KeyCode::ArrowDown) || keys.pressed(KeyCode::KeyS) {
        direction += 1.0;
    }

    if direction != 0.0 {
        let input_delta = direction * KEYBOARD_AXIS_SPEED * time.delta_secs();
        run.axis_y = clamp_axis_y(run.axis_y + input_delta);
        run.amplitude = update_amplitude(run.amplitude, input_delta);
    }
}

fn active_pointer_y(
    windows: &Query<&Window>,
    mouse: &ButtonInput<MouseButton>,
    touches: &Touches,
) -> Option<f32> {
    if let Some(touch) = touches.iter().next() {
        return Some(touch.position().y - window_height(windows) * 0.5);
    }

    if !mouse.pressed(MouseButton::Left) {
        return None;
    }

    let Ok(window) = windows.single() else {
        return None;
    };
    window
        .cursor_position()
        .map(|position| position.y - window.height() * 0.5)
}

fn window_height(windows: &Query<&Window>) -> f32 {
    windows.single().map(Window::height).unwrap_or(FIELD_HEIGHT)
}

fn tick_solo_run(
    mut commands: Commands,
    time: Res<Time>,
    assets: Res<GameAssets>,
    mut run: ResMut<LocalRun>,
    mut mines: Query<(Entity, &mut Mine)>,
    mine_visuals: Query<(Entity, Option<&MineVisual>, Option<&MineGlow>)>,
) {
    if run.mode != AppMode::Solo {
        return;
    }

    run.tick_accumulator += time.delta_secs();
    while run.tick_accumulator >= TICK_SECONDS && run.mode == AppMode::Solo {
        run.tick_accumulator -= TICK_SECONDS;
        run.phase += BASE_FREQUENCY_HZ * std::f32::consts::TAU * TICK_SECONDS;
        run.sine_y = run.axis_y + run.phase.sin() * run.amplitude;
        run.amplitude = update_amplitude(run.amplitude, 0.0);

        let mut collision: Option<(Entity, Vec2)> = None;
        for (entity, mut mine) in &mut mines {
            mine.logical_position.x -= run.mine_speed * TICK_SECONDS;

            if !mine.scored && mine.logical_position.x < MINE_SCORE_X {
                mine.scored = true;
                run.score += 1;
                tune_difficulty(&mut run);
            }

            if mine.logical_position.x < MINE_REMOVE_X {
                despawn_mine_visuals(&mut commands, &mine_visuals, mine.id);
                commands.entity(entity).despawn();
                continue;
            }

            if square_collision(
                Vec2::new(PLAYER_X, run.sine_y),
                PLAYER_HALF_SIZE,
                mine.logical_position,
                MINE_HALF_SIZE,
            ) {
                collision = Some((entity, mine.logical_position));
            }
        }

        if let Some((entity, mine_position)) = collision {
            if let Ok((_, mine)) = mines.get(entity) {
                despawn_mine_visuals(&mut commands, &mine_visuals, mine.id);
            }
            commands.entity(entity).despawn();
            spawn_explosion(
                &mut commands,
                &assets,
                logical_to_world(mine_position),
                &mut run.rng,
            );
            run.mode = AppMode::GameOver;
            run.shake_remaining = 0.52;
            run.shake_strength = 7.0;
            run.shake_seed += 19.31;
            break;
        }

        maybe_spawn_mine(&mut commands, &assets, &mut run);
    }
}

fn despawn_mine_visuals(
    commands: &mut Commands,
    mine_visuals: &Query<(Entity, Option<&MineVisual>, Option<&MineGlow>)>,
    mine_id: u32,
) {
    for (entity, visual, glow) in mine_visuals {
        let visual_id = visual
            .map(|item| item.mine_id)
            .or_else(|| glow.map(|item| item.mine_id));
        if visual_id == Some(mine_id) {
            commands.entity(entity).despawn();
        }
    }
}

fn maybe_spawn_mine(commands: &mut Commands, assets: &GameAssets, run: &mut LocalRun) {
    if run.ticks_until_spawn > 0 {
        run.ticks_until_spawn -= 1;
        return;
    }

    let half_height = FIELD_HEIGHT * 0.5 - MINE_HALF_SIZE;
    let y = run.rng.range(-half_height, half_height);
    let mine_id = run.next_mine_id;
    run.next_mine_id += 1;
    spawn_mine(commands, assets, mine_id, Vec2::new(MINE_START_X, y));
    run.ticks_until_spawn = spawn_ticks_for_interval(run.spawn_interval_ms);
}

fn spawn_mine(commands: &mut Commands, assets: &GameAssets, mine_id: u32, logical_position: Vec2) {
    let world = logical_to_world(logical_position);
    commands.spawn((
        Transform::from_translation(world.extend(1.0)),
        Mine {
            id: mine_id,
            logical_position,
            scored: false,
        },
    ));
    commands.spawn((
        Mesh2d(assets.mine_glow_mesh.clone()),
        MeshMaterial2d(assets.mine_glow_material.clone()),
        Transform::from_translation(world.extend(0.4)),
        MineGlow { mine_id },
    ));
    commands.spawn((
        Mesh2d(assets.mine_mesh.clone()),
        MeshMaterial2d(assets.mine_material.clone()),
        Transform::from_translation(world.extend(1.0)),
        MineVisual { mine_id },
    ));
    commands.spawn((
        Mesh2d(assets.cross_horizontal_mesh.clone()),
        MeshMaterial2d(assets.cross_material.clone()),
        Transform::from_translation(world.extend(1.2)),
        MineVisual { mine_id },
    ));
    commands.spawn((
        Mesh2d(assets.cross_vertical_mesh.clone()),
        MeshMaterial2d(assets.cross_material.clone()),
        Transform::from_translation(world.extend(1.3)),
        MineVisual { mine_id },
    ));
}

fn sync_sineball_view(
    run: Res<LocalRun>,
    mut player: Query<&mut Transform, (With<Sineball>, Without<SineballGlow>)>,
    mut glow: Query<&mut Transform, (With<SineballGlow>, Without<Sineball>)>,
    mut visibility: Query<&mut Visibility, Or<(With<Sineball>, With<SineballGlow>)>>,
) {
    let visible = run.mode != AppMode::GameOver;
    let logical_y = if run.mode == AppMode::Menu {
        run.phase.sin() * BASE_AMPLITUDE
    } else {
        run.sine_y
    };
    let world = logical_to_world(Vec2::new(PLAYER_X, logical_y));

    for mut transform in &mut player {
        transform.translation.x = world.x;
        transform.translation.y = world.y;
    }
    for mut transform in &mut glow {
        transform.translation.x = world.x;
        transform.translation.y = world.y;
    }
    for mut item_visibility in &mut visibility {
        *item_visibility = if visible {
            Visibility::Visible
        } else {
            Visibility::Hidden
        };
    }
}

fn sync_mine_views(
    mines: Query<&Mine>,
    mut visuals: Query<(&mut Transform, Option<&MineVisual>, Option<&MineGlow>)>,
) {
    for (mut transform, visual, glow) in &mut visuals {
        let mine_id = visual
            .map(|item| item.mine_id)
            .or_else(|| glow.map(|item| item.mine_id));
        let Some(mine_id) = mine_id else {
            continue;
        };
        let Some(mine) = mines.iter().find(|mine| mine.id == mine_id) else {
            continue;
        };
        let world = logical_to_world(mine.logical_position);
        transform.translation.x = world.x;
        transform.translation.y = world.y;
    }
}

fn sync_axis_line(run: Res<LocalRun>, mut axis: Query<&mut Transform, With<AxisLine>>) {
    for mut transform in &mut axis {
        transform.translation.y = -run.axis_y;
    }
}

fn animate_menu_sineball(time: Res<Time>, mut run: ResMut<LocalRun>) {
    if run.mode != AppMode::Menu {
        return;
    }
    run.phase += BASE_FREQUENCY_HZ * std::f32::consts::TAU * time.delta_secs();
}

fn animate_starfield(
    time: Res<Time>,
    run: Res<LocalRun>,
    mut stars: Query<(&mut Transform, &Star)>,
) {
    let speed = run.mine_speed.max(MINE_START_SPEED);
    for (mut transform, star) in &mut stars {
        transform.translation.x -= speed * star.speed_multiplier * time.delta_secs();
        if transform.translation.x < -star.wrap_width * 0.5 {
            transform.translation.x += star.wrap_width;
        }
    }
}

fn animate_mine_pulse(time: Res<Time>, mut glows: Query<&mut Transform, With<MineGlow>>) {
    let pulse = ((time.elapsed_secs() * std::f32::consts::TAU * 1.8).sin() + 1.0) * 0.5;
    for mut transform in &mut glows {
        let scale = 0.82 + pulse * 0.36;
        transform.scale = Vec3::splat(scale);
    }
}

fn animate_explosions(
    mut commands: Commands,
    time: Res<Time>,
    mut materials: ResMut<Assets<ColorMaterial>>,
    mut explosions: Query<
        (
            Entity,
            &mut Explosion,
            &mut Transform,
            &MeshMaterial2d<ColorMaterial>,
        ),
        Without<ExplosionFragment>,
    >,
    mut fragments: Query<(Entity, &ExplosionFragment, &mut Transform), Without<Explosion>>,
) {
    for (entity, mut explosion, mut transform, material) in &mut explosions {
        explosion.age += time.delta_secs();
        let progress = (explosion.age / explosion.duration).clamp(0.0, 1.0);
        let eased = 1.0 - (1.0 - progress).powi(3);
        transform.scale = Vec3::splat(0.25 + eased * explosion.radius / 22.0);
        if let Some(mut material) = materials.get_mut(&material.0) {
            material.color = Color::srgba(1.0, 0.22, 0.34, (1.0 - progress) * 0.22);
        }
        if progress >= 1.0 {
            commands.entity(entity).despawn();
        }
    }

    for (entity, fragment, mut transform) in &mut fragments {
        transform.translation +=
            (fragment.direction * fragment.distance * time.delta_secs() * 2.6).extend(0.0);
        transform.rotate_z(fragment.spin * time.delta_secs());
        transform.scale *= 1.0 - time.delta_secs() * 1.4;
        if transform.scale.x < 0.08 {
            commands.entity(entity).despawn();
        }
    }
}

fn animate_camera_shake(
    time: Res<Time>,
    mut run: ResMut<LocalRun>,
    mut cameras: Query<&mut Transform, With<Camera2d>>,
) {
    let Ok(mut camera) = cameras.single_mut() else {
        return;
    };
    if run.shake_remaining <= 0.0 {
        camera.translation.x = 0.0;
        camera.translation.y = 0.0;
        return;
    }

    run.shake_remaining = (run.shake_remaining - time.delta_secs()).max(0.0);
    let envelope = run.shake_remaining / 0.52;
    let sample = (time.elapsed_secs() + run.shake_seed) * 54.0;
    camera.translation.x = (sample * 1.17).sin() * run.shake_strength * envelope;
    camera.translation.y = (sample * 1.43).cos() * run.shake_strength * envelope;
}

fn update_hud(
    run: Res<LocalRun>,
    mut score: Query<&mut Text2d, With<ScoreText>>,
    mut status: Query<&mut Text2d, (With<StatusText>, Without<ScoreText>)>,
    mut menu: Query<
        (&mut Text2d, &mut Visibility),
        (With<MenuText>, Without<ScoreText>, Without<StatusText>),
    >,
) {
    for mut text in &mut score {
        text.0 = format!("SCORE {}", run.score);
    }
    for mut text in &mut status {
        text.0 = match run.mode {
            AppMode::Menu => "SELECT MODE".to_string(),
            AppMode::Solo => String::new(),
            AppMode::GameOver => "GAME OVER".to_string(),
        };
    }
    for (mut text, mut visibility) in &mut menu {
        match run.mode {
            AppMode::Menu => {
                text.0 = "SINEFIELD\nSOLO".to_string();
                *visibility = Visibility::Visible;
            }
            AppMode::GameOver => {
                text.0 = "TAP TO RETRY".to_string();
                *visibility = Visibility::Visible;
            }
            AppMode::Solo => {
                *visibility = Visibility::Hidden;
            }
        }
    }
}

fn layout_world_text(
    windows: Query<&Window>,
    mut score: Query<&mut Transform, (With<ScoreText>, Without<StatusText>, Without<MenuText>)>,
    mut status: Query<&mut Transform, (With<StatusText>, Without<ScoreText>, Without<MenuText>)>,
    mut menu: Query<&mut Transform, (With<MenuText>, Without<ScoreText>, Without<StatusText>)>,
) {
    let Ok(window) = windows.single() else {
        return;
    };
    let half_width = window.width() * 0.5;
    let half_height = window.height() * 0.5;

    for mut transform in &mut score {
        transform.translation = Vec3::new(-half_width + 24.0, half_height - 18.0, 20.0);
    }
    for mut transform in &mut status {
        transform.translation = Vec3::new(-half_width + 24.0, half_height - 50.0, 20.0);
    }
    for mut transform in &mut menu {
        transform.translation = Vec3::new(0.0, half_height * 0.18, 20.0);
    }
}

fn spawn_explosion(commands: &mut Commands, assets: &GameAssets, world: Vec2, rng: &mut TinyRng) {
    commands.spawn((
        Mesh2d(assets.explosion_mesh.clone()),
        MeshMaterial2d(assets.explosion_material.clone()),
        Transform::from_translation(world.extend(3.0)),
        Explosion {
            age: 0.0,
            duration: 0.55,
            radius: EXPLOSION_RADIUS,
        },
    ));

    for index in 0..18 {
        let angle = std::f32::consts::TAU * index as f32 / 18.0 + rng.range(-0.16, 0.16);
        let direction = Vec2::new(angle.cos(), angle.sin());
        commands.spawn((
            Mesh2d(assets.explosion_mesh.clone()),
            MeshMaterial2d(assets.explosion_material.clone()),
            Transform {
                translation: world.extend(3.5),
                rotation: Quat::from_rotation_z(
                    rng.range(-std::f32::consts::PI, std::f32::consts::PI),
                ),
                scale: Vec3::splat(rng.range(0.24, 0.44)),
            },
            ExplosionFragment {
                direction,
                distance: EXPLOSION_RADIUS * rng.range(0.78, 1.24),
                spin: rng.range(-8.0, 8.0),
            },
        ));
    }
}

fn tune_difficulty(run: &mut LocalRun) {
    if run.spawn_interval_ms > SPAWN_INTERVAL_MIN_MS {
        run.spawn_interval_ms = run
            .spawn_interval_ms
            .saturating_sub(18)
            .max(SPAWN_INTERVAL_MIN_MS);
    } else {
        run.mine_speed = (run.mine_speed + 1.6).min(MINE_MAX_SPEED);
    }
}

fn clamp_axis_y(axis_y: f32) -> f32 {
    axis_y.clamp(-FIELD_HEIGHT * 0.45, FIELD_HEIGHT * 0.45)
}

fn update_amplitude(current_amplitude: f32, input_delta_y: f32) -> f32 {
    (current_amplitude + input_delta_y.abs() * 0.05 - 0.55)
        .clamp(BASE_AMPLITUDE, FIELD_HEIGHT * 0.30)
}

fn spawn_ticks_for_interval(spawn_interval_ms: u64) -> u32 {
    ((spawn_interval_ms / 50).max(1)) as u32
}

fn square_collision(a: Vec2, a_half: f32, b: Vec2, b_half: f32) -> bool {
    (a.x - b.x).abs() <= a_half + b_half && (a.y - b.y).abs() <= a_half + b_half
}

fn logical_to_world(logical: Vec2) -> Vec2 {
    Vec2::new(logical.x, -logical.y)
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

    #[test]
    fn golden_input_tuning_matches_spacetimedb_server() {
        assert_eq!(clamp_axis_y(500.0), 324.0);
        assert_eq!(clamp_axis_y(-500.0), -324.0);
        assert_eq!(clamp_axis_y(123.0), 123.0);

        assert_eq!(update_amplitude(88.0, 0.0), 88.0);
        assert_approx_eq(update_amplitude(100.0, 0.0), 99.45);
        assert_approx_eq(update_amplitude(100.0, 40.0), 101.45);
        assert_approx_eq(update_amplitude(400.0, 1000.0), 216.0);
    }

    #[test]
    fn golden_difficulty_ramps_spawn_before_speed() {
        assert_eq!(spawn_ticks_for_interval(1250), 25);
        assert_eq!(spawn_ticks_for_interval(49), 1);
        assert_eq!(spawn_ticks_for_interval(50), 1);
        assert_eq!(spawn_ticks_for_interval(51), 1);
        assert_eq!(spawn_ticks_for_interval(100), 2);

        let mut run = LocalRun {
            mine_speed: 92.0,
            spawn_interval_ms: 1250,
            ..default()
        };
        tune_difficulty(&mut run);
        assert_eq!((run.mine_speed, run.spawn_interval_ms), (92.0, 1232));

        run.mine_speed = 120.0;
        run.spawn_interval_ms = 465;
        tune_difficulty(&mut run);
        assert_eq!((run.mine_speed, run.spawn_interval_ms), (120.0, 460));

        tune_difficulty(&mut run);
        assert_eq!((run.mine_speed, run.spawn_interval_ms), (121.6, 460));

        run.mine_speed = 209.0;
        tune_difficulty(&mut run);
        assert_eq!((run.mine_speed, run.spawn_interval_ms), (210.0, 460));
    }

    #[test]
    fn golden_collision_matches_spacetimedb_server() {
        assert_approx_eq(EXPLOSION_RADIUS, 86.4);
        assert!(square_collision(
            Vec2::ZERO,
            10.0,
            Vec2::new(20.0, 0.0),
            10.0
        ));
        assert!(!square_collision(
            Vec2::ZERO,
            10.0,
            Vec2::new(20.1, 0.0),
            10.0
        ));
    }
}
