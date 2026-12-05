/*
Daily Race: your run's ghost path, and other players' ghosts.

A path is the ball's height sampled every PATH_STEP screen widths of run
distance, one byte each (0 = top of the screen, 255 = bottom). Distance, not
time, so a ghost replays at the right spot whatever the frame rate.

Everyone's world scrolls at the same speed for the same run time, so a ghost
sits at your ball's x and only its height differs. When you pass the distance
where it exploded, it pops.

This package never talks to the network. The app hands ghosts in with
set_ghosts and reads the finished run with recorded_path.
*/
package game

import "core:math"

PATH_STEP  :: 0.0125 // must match PATH_STEP in server/spacetimedb/src/lib.rs
MAX_PATH   :: 1 << 16 // samples: about 13 minutes at top speed
MAX_GHOSTS :: 5
GHOST_NAME :: 24
GHOST_POP_TIME :: 0.5 // seconds a popped ghost's ring takes to fade

// Ghost colours, indexed by the server's Player.color.
GHOST_COLORS := [6][3]f32{
	{1.00, 0.55, 0.35},
	{0.55, 1.00, 0.55},
	{0.95, 0.85, 0.35},
	{0.80, 0.55, 1.00},
	{1.00, 0.50, 0.80},
	{0.45, 0.95, 0.95},
}

Ghost :: struct {
	name:     [GHOST_NAME]u8,
	name_len: int,
	color:    u8,
	distance: f32,   // where it exploded
	path:     []u8,  // owned by the game; freed by clear_ghosts
	popped:   f32,   // seconds since it popped, or 0 while it's still racing
}

Daily :: struct {
	path:        [MAX_PATH]u8, // this run's samples
	path_len:    int,
	path_prev:   [2]f32, // run distance and ball height at the end of the last frame
	ghosts:      [MAX_GHOSTS]Ghost,
	ghost_count: int,
}

ghost_name :: proc(g: ^Ghost) -> string {
	return string(g.name[:g.name_len])
}

// Replaces the ghosts. Copies everything it's given.
set_ghost :: proc(s: ^State, i: int, name: string, color: u8, distance: f32, path: []u8) {
	if i < 0 || i >= MAX_GHOSTS do return
	g := &s.ghosts[i]
	delete(g.path)
	g^ = {color = color % len(GHOST_COLORS), distance = distance}
	g.name_len = copy(g.name[:], name)
	g.path = make([]u8, len(path))
	copy(g.path, path)
	s.ghost_count = max(s.ghost_count, i + 1)
}

clear_ghosts :: proc(s: ^State) {
	for &g in s.ghosts {
		delete(g.path)
		g = {}
	}
	s.ghost_count = 0
}

// The finished run's path, valid until the next run starts.
recorded_path :: proc(s: ^State) -> []u8 {
	return s.path[:s.path_len]
}

quantize_y :: proc(y: f32) -> u8 {
	return u8(clamp(math.round(y * 255), 0, 255))
}

// Records one sample for every PATH_STEP the run has covered. Frames don't
// land on sample points, so each sample is interpolated between the last
// frame's ball and this one's.
record_path :: proc(s: ^State) {
	d, y := s.run_distance, ball_y(s)
	if s.path_len == 0 do s.path_prev = {0, y}
	d0, y0 := s.path_prev[0], s.path_prev[1]
	for s.path_len < MAX_PATH && f32(s.path_len) * PATH_STEP <= d {
		at := f32(s.path_len) * PATH_STEP
		t: f32 = d > d0 ? clamp((at - d0) / (d - d0), 0, 1) : 1
		s.path[s.path_len] = quantize_y(math.lerp(y0, y, t))
		s.path_len += 1
	}
	s.path_prev = {d, y}
}

// A ghost's height at run distance d, interpolated between samples.
ghost_y :: proc(g: ^Ghost, d: f32) -> f32 {
	if len(g.path) == 0 do return 0.5
	f := d / PATH_STEP
	i := int(f)
	if i >= len(g.path) - 1 do return f32(g.path[len(g.path) - 1]) / 255
	t := f - f32(i)
	return math.lerp(f32(g.path[i]), f32(g.path[i + 1]), t) / 255
}

ghosts_update :: proc(s: ^State, dt: f32) {
	for &g in s.ghosts[:s.ghost_count] {
		if g.popped > 0 {
			g.popped += dt
		} else if s.phase != .Ready && s.run_distance >= g.distance {
			g.popped = dt // just passed where it blew up
		}
	}
}
