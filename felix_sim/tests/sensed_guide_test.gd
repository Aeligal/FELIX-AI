## Tests of the "sensed" route guide (sensed_map.gd) and the "route" time limit.
##   godot --headless --path felix_sim --script res://tests/sensed_guide_test.gd
##
## The key check: F.E.L.I.X. has NO map. A wall is removed far away from the
## robot (opening a shortcut it has not seen). With the "oracle" guide its inputs
## change at once (the simulator's route uses the whole maze). With the "sensed"
## guide they stay exactly the same until its own rays reach that place.
extends SceneTree

const MazeGenerator = preload("res://scripts/maze_generator.gd")
const SimCore = preload("res://scripts/sim_core.gd")
const SensedMap = preload("res://scripts/sensed_map.gd")
const Config = preload("res://scripts/config.gd")

var checks := 0
var failures := 0


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		print("FAIL: ", what)


func _initialize() -> void:
	_test_no_map_knowledge()
	_test_map_updates()
	_test_time_limit()
	_test_start_near_goal()
	_test_auto_guide()
	_test_gps_switches_and_goal_rule()
	_test_moving_wall_geometry()
	_test_program_defaults_no_gps()
	_test_prediction()
	_test_doubt_memory()
	print("== %d checks, %d failures ==" % [checks, failures])
	quit(0 if failures == 0 else 1)


## Spins in place for 40 steps (the rays sweep all around, 6 cells far) and returns every observation.
func _spin(text: String, guide: String) -> Array:
	var core = SimCore.new()
	core.obs_version = 3
	core.guide = guide
	var err: String = core.load_level_text(text)
	if err != "":
		print("  (load error: ", err, ")")
		return []
	var out := [core.reset(5)]
	for t in 40:
		out.append(core.step(0.0, 1.0).obs)
	return out


func _test_no_map_knowledge() -> void:
	var tested := 0
	var oracle_changed := 0
	for seed in range(300, 340):
		var r: Dictionary = MazeGenerator.generate(seed, 5, "")
		var lines: PackedStringArray = r.text.split("\n")
		var core = r.core
		var s: Vector2i = core.level.start
		# A 2-cell-tall piece of inner wall between two corridors, at least 10 cells from the
		# start (the rays reach 6): open it (a 2-cell-wide shortcut the robot has not seen).
		var lv = core.level
		var picked := Vector2i(-1, -1)
		for y in range(1, lv.height - 2):
			for x in range(1, lv.width - 1):
				if lv.is_wall(x, y) and lv.is_wall(x, y + 1) and absi(x - s.x) + absi(y - s.y) >= 10 \
						and not lv.is_wall(x - 1, y) and not lv.is_wall(x + 1, y) \
						and not lv.is_wall(x - 1, y + 1) and not lv.is_wall(x + 1, y + 1):
					picked = Vector2i(x, y)
		if picked.x < 0:
			continue
		var row_index := -1
		var map_row := 0
		for i in lines.size():
			if lines[i].begins_with(";") or lines[i] == "":
				continue
			if map_row == picked.y:
				row_index = i
				break
			map_row += 1
		var changed := lines.duplicate()
		for k in 2:
			var row := changed[row_index + k]
			changed[row_index + k] = row.substr(0, picked.x) + "." + row.substr(picked.x + 1)
		var a_text: String = r.text
		var b_text: String = "\n".join(changed)
		var sa := _spin(a_text, "sensed")
		var sb := _spin(b_text, "sensed")
		if sa.is_empty() or sb.is_empty():
			continue
		tested += 1
		check(sa == sb, "seed %d: sensed inputs changed when an unseen wall was removed" % seed)
		var oa := _spin(a_text, "oracle")
		var ob := _spin(b_text, "oracle")
		if oa != ob:
			oracle_changed += 1
	check(tested >= 20, "enough mazes tested (%d)" % tested)
	# Sensitivity: the oracle guide does use the far-away change in some mazes (so the test can see a leak).
	check(oracle_changed >= 1, "the oracle guide reacts to unseen walls in some mazes (%d)" % oracle_changed)
	print("no map knowledge: %d mazes, sensed inputs never changed; oracle inputs changed in %d" % [tested, oracle_changed])


func _test_map_updates() -> void:
	var r: Dictionary = MazeGenerator.generate(3, 1, "")
	var m = SensedMap.new()
	m.reset(r.core.level)
	var cs := Config.CELL_SIZE
	var origin := Vector2(2.5, 2.5) * cs
	# A ray that stops 3 cells to the right: the cell there is blocked, the ones before are free.
	m.add_ray(origin, 0.0, 3.0 * cs - 0.5 * cs, 6.0 * cs)
	check(m.cell_state(5, 2) == SensedMap.BLOCKED, "hit cell blocked")
	check(m.cell_state(3, 2) == SensedMap.FREE and m.cell_state(4, 2) == SensedMap.FREE, "cells before the hit are free")
	check(m.cell_state(8, 8) == SensedMap.UNKNOWN, "unseen cell unknown")
	# The obstacle moves away: a longer ray through that cell frees it again (a moving wall).
	m.add_ray(origin, 0.0, 5.5 * cs, 6.0 * cs)
	check(m.cell_state(5, 2) == SensedMap.FREE, "cell freed when seen empty")
	check(m.seen_free[2 * m.w + 5] == 1, "freed cell remembered as possibly dynamic")


func _test_time_limit() -> void:
	var r: Dictionary = MazeGenerator.generate(9, 3, "moving")
	var core = r.core
	core.max_steps = Config.MAX_EPISODE_STEPS
	core.reset(1)
	check(core.max_steps == Config.MAX_EPISODE_STEPS, "fixed time limit by default")
	core.time_limit = "route"
	core.reset(1)
	var drive := int(ceil(4.0 * core.start_path_dist / (Config.MAX_FORWARD_SPEED / Config.CELL_SIZE / Config.CONTROL_HZ)))
	check(core.max_steps == clampi(drive + 10 * Config.CONTROL_HZ, Config.MAX_EPISODE_STEPS, 4 * Config.MAX_EPISODE_STEPS),
		"moving maze: 4x the driving time + 10 s of waiting (%d)" % core.max_steps)
	var e: Dictionary = MazeGenerator.generate(9, 5, "")
	e.core.time_limit = "route"
	e.core.max_steps = Config.MAX_EPISODE_STEPS
	e.core.reset(1)
	check(e.core.max_steps > Config.MAX_EPISODE_STEPS, "a long Expert maze gets more than 600 steps (%d)" % e.core.max_steps)
	check(e.core.max_steps <= 4 * Config.MAX_EPISODE_STEPS, "route time limit capped")


func _test_start_near_goal() -> void:
	var r: Dictionary = MazeGenerator.generate(21, 4, "")
	var core = r.core
	var normal: Vector2 = core.start_position()
	core.start_near_goal = 3.0
	var ok := true
	for seed in 20:
		core.reset(seed)
		ok = ok and core.path_dist <= 3.0 + 0.5 and core.path_dist >= 0.5 and not core.in_goal(core.pos) \
			and not core.circle_hits_wall(core.pos, Config.ROBOT_RADIUS)
	check(ok, "near-goal starts are 0.5-3.5 cells from the goal, free, not in it")
	core.start_near_goal = 0.0
	core.reset(1)
	check(core.pos == normal, "normal start again when the option is off")


## "auto": plain mazes use the robot's own map, mazes with moving walls the GPS-style guide.
func _test_auto_guide() -> void:
	var plain: Dictionary = MazeGenerator.generate(31, 3, "")
	plain.core.guide = "auto"
	plain.core.reset(1)
	check(plain.core.uses_sensed(), "auto: plain maze uses the robot's own map")
	var moving: Dictionary = MazeGenerator.generate(31, 2, "moving")
	moving.core.guide = "auto"
	moving.core.reset(1)
	check(not moving.core.uses_sensed(), "auto: maze with moving walls uses the GPS-style guide")
	# The no-map proof also holds for "auto" on plain mazes.
	var r: Dictionary = MazeGenerator.generate(305, 5, "")
	var a := _spin(r.text, "auto")
	var b := _spin(r.text, "sensed")
	check(a == b and not a.is_empty(), "auto on a plain maze gives exactly the sensed inputs")


func _test_gps_switches_and_goal_rule() -> void:
	var plain: Dictionary = MazeGenerator.generate(31, 3, "")
	var moving: Dictionary = MazeGenerator.generate(31, 2, "moving")
	plain.core.guide = "auto"
	moving.core.guide = "auto"
	plain.core.gps_plain = true
	moving.core.gps_moving = false
	plain.core.reset(1)
	moving.core.reset(1)
	check(not plain.core.uses_sensed(), "GPS switched ON for plain mazes")
	check(moving.core.uses_sensed(), "GPS switched OFF for moving mazes")
	# Goal rule: just outside the goal cell, touching it with the body.
	var core = plain.core
	var cs := Config.CELL_SIZE
	var g := Vector2(core.level.goal) * cs
	var near := Vector2(g.x - Config.ROBOT_RADIUS + 2.0, g.y + cs / 2.0)   # centre 8 px left of the cell
	core.goal_rule = "center"
	check(not core.reached_goal(near), "centre rule: touching is not enough")
	core.goal_rule = "touch"
	check(core.reached_goal(near), "touch rule: the body touching the goal counts")
	check(not core.reached_goal(near - Vector2(4.0, 0.0)), "touch rule: 2 px away does not count")


## Moving walls are exact rectangles in F.E.L.I.X.'s map (not grid cells): partial overlap,
## moving between cells, cell boundaries, narrow passages, collisions at sub-grid positions.
func _test_moving_wall_geometry() -> void:
	var cs := Config.CELL_SIZE
	# An open 12 x 6 room (walls all around), start left, goal right.
	var rows := ["############", "#..........#", "#S........G#", "#..........#", "#..........#", "############"]
	var core = SimCore.new()
	core.guide = "sensed"
	check(core.load_level_text("\n".join(rows)) == "", "test room loads")
	core.reset(1)
	var m = core.smap
	# 1. Partial overlap: a 10 x 10 px obstacle in the corner of cell (5, 2) (covers ~10% of it).
	var small := Rect2(Vector2(5 * cs + 22, 2 * cs + 22), Vector2(10, 10))
	m.see_mover(0, small, 1)
	check(m.near_mover(Vector2(5 * cs + 16, 2 * cs + 16)), "partial overlap: the cell centre is too close to the small obstacle")
	check(not m.near_mover(Vector2(5 * cs + 4, 2 * cs - 20)), "partial overlap: the far side of the neighbouring cell stays free")
	# A ray passing through the FREE part of that cell must not erase the obstacle (the old bug).
	m.add_ray(Vector2(1.5 * cs, 2.0 * cs + 4), 0.0, 8 * cs, 8 * cs, true)
	check(m.dyn.has(0) and m.near_mover(small.get_center()), "a ray through the free part of the cell keeps the obstacle")
	check(m.cell_state(5, 2) != SensedMap.BLOCKED, "the obstacle's cell is not blocked as a whole")
	# The planned route keeps the robot's centre away from it.
	m._dirty = true
	m._since_plan = 100
	m.plan(Vector2(1.5 * cs, 2.5 * cs))
	var close := false
	for i in m.path:
		if m.near_mover(m._sub_center(i)):
			close = true
	check(not m.path.is_empty() and not close, "route avoids the partial obstacle")
	# 2. Moving between cells: the obstacle moves on; the old place is free, the new one is not.
	var moved := Rect2(Vector2(6 * cs + 30, 3 * cs + 5), Vector2(10, 10))
	m.see_mover(0, moved, 2)
	check(not m.near_mover(small.get_center()) and m.near_mover(moved.get_center()), "obstacle follows its movement")
	# 3. Cell boundary: an obstacle straddling the border of cells (7, 2) and (8, 2) affects both sides.
	var border := Rect2(Vector2(8 * cs - 3, 2 * cs + 10), Vector2(6, 12))
	m.see_mover(1, border, 3)
	check(m.near_mover(Vector2(8 * cs - 12, 2 * cs + 16)) and m.near_mover(Vector2(8 * cs + 12, 2 * cs + 16)), "obstacle across a cell boundary blocks both sides")
	# Forgotten after DYN_MEMORY_STEPS without a sighting.
	m.forget_movers(3 + SensedMap.DYN_MEMORY_STEPS + 1)
	check(m.dyn.is_empty(), "moving walls not seen for 1 s are forgotten")
	# 4. Narrow passage: a 2-cell (64 px) corridor with a 16 px obstacle against one wall leaves a
	# 48 px gap; the robot (20 px wide + margins) still has a route through it.
	var corridor := ["##########", "#S.......#", "#........#", "##########"]
	var c2 = SimCore.new()
	c2.guide = "sensed"
	check(c2.load_level_text("\n".join(corridor).replace("S.......#\n#........#", "S.......#\n#.......G#")) == "", "corridor loads")
	c2.reset(1)
	c2.smap.see_mover(0, Rect2(Vector2(4 * cs, 1 * cs), Vector2(16, 16)), 1)
	c2.smap._dirty = true
	c2.smap._since_plan = 100
	c2.smap.plan(Vector2(1.5 * cs, 1.5 * cs))
	check(not c2.smap.path.is_empty() and not c2.smap.blocked_now, "narrow passage next to a small obstacle stays passable")
	# 5. Collisions at arbitrary sub-grid positions (simulator physics): exact circle vs rectangle.
	var mv = core.movers
	mv.defs.assign([{"size": Vector2(10.3, 7.7), "kind": "patrol"}])
	mv.pos.assign([Vector2(101.37, 77.21)])
	var r := Config.ROBOT_RADIUS
	check(mv.hits_circle(Vector2(101.37 - r + 0.2, 80.0), r), "collision 0.2 px into the obstacle at a fractional position")
	check(not mv.hits_circle(Vector2(101.37 - r - 0.2, 80.0), r), "no collision 0.2 px away")
	var hit: Array = mv.ray_hit(Vector2(50.0, 80.0), Vector2(1, 0), 200.0)
	check(hit[1] == 0 and absf(hit[0] - 51.37) < 0.01, "ray measures the exact sub-pixel distance to the obstacle (%.3f)" % hit[0])


## The simulator PROGRAM's defaults (main.gd): no GPS in any maze type. Checked on the core the
## AI server uses, and on the inputs themselves: obs 7-9 must come from the robot's own map.
func _test_program_defaults_no_gps() -> void:
	var main_src := FileAccess.get_file_as_string("res://scripts/main.gd")
	check(main_src.contains("core.gps_plain = false") and main_src.contains("core.gps_moving = false") and main_src.contains('core.guide = "auto"'),
		"main.gd sets guide auto with GPS off for plain AND moving mazes")
	for fam in ["", "moving"]:
		var r: Dictionary = MazeGenerator.generate(41, 2, fam)
		var c = r.core
		c.obs_version = 3
		c.guide = "auto"
		c.gps_plain = false
		c.gps_moving = false
		var o: Array = c.reset(3)
		check(c.uses_sensed(), "%s maze: own map with the program defaults" % ("moving" if fam != "" else "plain"))
		# obs 7-8 point at the robot's OWN waypoint and obs 9 is its own route length, not the true route.
		var b := angle_difference(c.heading, (c.waypoint - c.pos).angle())
		check(absf(o[7] - sin(b)) < 1e-5 and absf(o[8] - cos(b)) < 1e-5, "obs 7-8 = bearing to the own-map waypoint")
		check(absf(o[9] - clampf(c.sensed_dist / c.start_sensed_dist, 0.0, 1.0)) < 1e-6, "obs 9 = own-map route length")


## Prediction: velocity from consecutive sightings, the predicted 1-s sweep, and the switch.
func _test_prediction() -> void:
	var rows := ["############", "#..........#", "#S........G#", "#..........#", "#..........#", "############"]
	var core = SimCore.new()
	core.guide = "sensed"
	core.load_level_text("\n".join(rows))
	core.reset(1)
	var m = core.smap
	var cs := Config.CELL_SIZE
	# A wall 16 x 16 px moving right at 4 px per step, seen on 4 consecutive steps.
	for t in 4:
		m.see_mover(0, Rect2(Vector2(3 * cs + 4 * t, 3 * cs), Vector2(16, 16)), 10 + t)
	check(m.dyn[0].vel.x > 2.5 and absf(m.dyn[0].vel.y) < 0.01, "velocity estimated from sightings (%.2f px/step)" % m.dyn[0].vel.x)
	var ahead := Vector2(3 * cs + 12 + 3.5 * 20, 3 * cs + 8)   # where the wall will be in about 1 s
	m._zone_mode = 0
	check(m.near_mover(ahead), "predicted sweep covers where the wall is going")
	m._zone_mode = 1
	check(not m.near_mover(ahead), "current-position mode ignores where it is going")
	var behind := Vector2(3 * cs - 40, 3 * cs + 8)
	m._zone_mode = 0
	check(not m.near_mover(behind), "nothing predicted behind the wall")
	# Seen once, then not on the next step: no velocity is invented from a gap.
	var m2 = core.smap
	m2.dyn = {}
	m2.see_mover(1, Rect2(Vector2(100, 100), Vector2(10, 10)), 5)
	m2.see_mover(1, Rect2(Vector2(140, 100), Vector2(10, 10)), 9)
	check(m2.dyn[1].vel == Vector2.ZERO, "no velocity from non-consecutive sightings")


## Doubt memory (sensed_map.gd): a way through unknown space that keeps not working gets more expensive.
func _test_doubt_memory() -> void:
	var text := "\n".join(["############", "#S.........#", "#..........#", "#..........#", "#..........#",
		"#..........#", "#G.........#", "############"])
	var c = SimCore.new()
	check(c.load_level_text(text) == "", "doubt test level loads")
	var m = SensedMap.new()
	m.reset(c.level)
	var cs := Config.CELL_SIZE
	var start := Vector2(1.5, 1.5) * cs
	m.plan(start)
	check(not m.path.is_empty(), "a route through unknown space")
	# Stuck in one spot for STALL_STEPS: the unknown cells of the route ahead earn doubt.
	for k in SensedMap.STALL_STEPS + 1:
		m.note_position(start)
	var on_route := 0.0
	for i in m.path:
		on_route = maxf(on_route, m.doubt[(i / (m.w * SensedMap.SUB)) / SensedMap.SUB * m.w + (i % (m.w * SensedMap.SUB)) / SensedMap.SUB])
	check(on_route == 1.0, "stuck: the route's unknown cells have doubt 1 (max %.1f)" % on_route)
	check(m.doubt[6 * m.w + 1] == 1.0, "the goal side of the route is doubted too")
	m.mark(Vector2i(1, 6), SensedMap.FREE)
	check(m.doubt[6 * m.w + 1] == 0.0, "seeing a cell clears its doubt")
	# Moving does not count as stuck.
	var before: PackedFloat32Array = m.doubt.duplicate()
	for k in SensedMap.STALL_STEPS + 1:
		m.note_position(start + Vector2(float(k % 2) * 2.0 * cs, 0.0))
	check(m.doubt == before, "moving around (> STALL_RADIUS) adds no doubt")
	# A wall appears across the direct way: the plan jumps to a much longer detour, so the old way's
	# unknown cells earn doubt.
	var m2 = SensedMap.new()
	m2.reset(c.level)
	m2.plan(start)
	for x in range(0, 10):
		m2.mark(Vector2i(x, 3), SensedMap.BLOCKED)
	for k in 4:
		m2.plan(start)
	var old_way: float = m2.doubt[5 * m2.w + 1]
	check(old_way == 1.0, "blocked way (detour %.0f cells longer): its unknown cells are doubted (%.1f)" % [
		m2.remaining[0] - 5.0, old_way])
	m2.doubt_on = false
	var m3 = SensedMap.new()
	m3.reset(c.level)
	m3.doubt_on = false
	m3.plan(start)
	for k in SensedMap.STALL_STEPS + 1:
		m3.note_position(start)
	check(m3.doubt.count(0.0) == m3.doubt.size(), "doubt_on = false: no doubt")
