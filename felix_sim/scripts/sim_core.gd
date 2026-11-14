## The shared simulation core used by BOTH human mode and AI mode.
##
## No nodes, no rendering, no Godot physics: our own fixed-step kinematics,
## our own circle-vs-cell collision and our own grid ray casting. This makes it
## deterministic (same seed + same actions = same episode) and fast enough to
## step thousands of times per second. Rendering only READS this state.
extends RefCounted

const Config = preload("res://scripts/config.gd")
const Level = preload("res://scripts/level.gd")
const NavField = preload("res://scripts/nav_field.gd")
const Movers = preload("res://scripts/movers.gd")
const SensedMap = preload("res://scripts/sensed_map.gd")
const ObjectTracker = preload("res://scripts/object_tracker.gd")

var level = Level.new()
var nav = NavField.new()
var movers = Movers.new()      # moving walls of the current level (may be none)
var action_size := 2           # 2 = [forward, turn]; 3 = [forward, turn, strafe] (asked for in hello)
var strafe_speed := 0.0        # px/s, positive = to the robot's right
var obs_version := 1           # 1 = 11 values; 2 = 18 values (adds the ray rates)
# Where the route guide (obs 7-9: bearing to the next waypoint, remaining distance) comes from:
#   "oracle": the simulator's shortest path on the full maze (like a GPS arrow; the original setup);
#   "sensed": F.E.L.I.X.'s own map, built only from its rays (sensed_map.gd): no maze knowledge;
#   "auto":   "sensed" in plain mazes (it must explore to find the exit), "oracle" in mazes with
#             moving walls (the GPS-style guide helps there).
var guide := "oracle"
# "auto" guide: which kinds of maze get the GPS-style guide (the rest use the robot's own map).
var gps_plain := false         # plain mazes (no moving walls)
var gps_moving := true         # mazes with moving walls
# When the goal counts as reached: "center" = the robot's centre is inside the goal cell (original);
# "touch" = the robot's body touches the goal cell (what it looks like on screen).
var goal_rule := "center"
# Time limit: "fixed" = MAX_EPISODE_STEPS; "long" = 10x that (5 simulated minutes); "route" = scaled to the maze (longer routes and
# moving walls, where waiting is needed, get more time; see route_time_limit()).
var time_limit := "fixed"
var smap = SensedMap.new()
var _memory: Array = []        # obs version 4: the last readings (newest last), one per step
var _ego: Array = []           # obs version 5, memory layer 1: [x, y, heading, forward, sideways, turn] per step
var turn_cmd := 0.0            # the last turn command (-1..1)
var tracker = ObjectTracker.new()   # obs version 5, memory layer 2: predictive working memory
# Which planner the robot's own map uses: "old" (moving walls as seen, forgotten after 1 s), "tracked"
# (the moving things of the predictive working memory, where they are now), "predictive" (also keeps
# the route away from where each tracked thing will be when the robot gets there) or "auto" ("tracked"
# with observation version 5, else "old"). Measured 2026-10-17 on the strafe model (trained with "old"):
# Moving 1/2/3 goals of 40: old 38/36/32, tracked 38/35/33, predictive 37/29/32.
var planner := "auto"
# Training only: start the next episode this many cells (route distance) or less from the goal,
# at a random free spot and heading (practice of the final approach). 0 = the normal start.
var start_near_goal := 0.0
# Training only (dodge practice, 2026-10-16): start the next episode in the path of a moving wall that
# will reach that spot in 0.7-2 s, at a random heading. How to get out of the way (back up, drive on, or
# slide sideways) is left to the AI; the drive then continues to the goal as usual.
var start_dodge := false
var sensed_dist := 0.0         # "sensed" guide: route length on the robot's own map, in cells
var start_sensed_dist := 1.0

# --- Robot state ------------------------------------------------------------
var pos := Vector2.ZERO        # pixels
var heading := 0.0             # radians; 0 = +x (right), positive = clockwise
var speed := 0.0               # px/s, negative when reversing

# --- Episode state ----------------------------------------------------------
var steps := 0
var episode_active := false    # true between reset() and done/truncated
var last_event := "none"       # none | wall_hit | goal | timeout
var max_steps := Config.MAX_EPISODE_STEPS   # 0 = no time limit (human mode)
var start_path_dist := 1.0     # path distance at reset, in cells
var path_dist := 0.0           # current path distance, in cells
var waypoint := Vector2.ZERO   # current lookahead point (for obs + drawing)
var base_heading := 0.0        # start heading before the random jitter
var last_hit := ""             # "wall" or "moving_wall" after a wall_hit
var episode_count := 0         # increases at every reset (lets helpers tell episodes apart)
var _prev_rays: Array[float] = []   # ray values at the start of the current step (for the rates)
var _prev_mover_pos: Array = []     # moving-wall positions at the start of the step (v3 velocities)


## Loads and validates a level. Returns "" or an error message.
func load_level(path: String = Config.LEVEL_PATH) -> String:
	var err: String = level.load_file(path)
	if err == "":
		err = _after_level_loaded()
	return err


## Same as load_level but from a string (used by tests).
func load_level_text(text: String) -> String:
	var err: String = level.parse(text)
	if err == "":
		err = _after_level_loaded()
	return err


## Installs a level whose navigation field is already built (e.g. a cached
## generated maze). The level and nav objects are only read, never changed,
## so several cores may share them.
func use_built(built_level, built_nav) -> void:
	level = built_level
	nav = built_nav
	_after_level_loaded(false)


func _after_level_loaded(build_nav := true) -> String:
	episode_active = false
	movers = Movers.new()
	movers.defs = level.mover_defs
	movers.reset(0)
	if build_nav:
		nav.build(level)
	tracker.reset()
	smap.tracker = null
	# The robot needs NAV_CLEARANCE px from the walls along the whole route.
	# (The nearest reachable sub-cell must be right at S: query() also looks a
	# little further, which could reach past a wall into another room.)
	var q: Dictionary = nav.query(start_position())
	if q.cell < 0 or q.dist >= NavField.INF or nav.center(q.cell).distance_to(start_position()) > Config.CELL_SIZE:
		return "no path from S to G that the robot fits through (%d px from the walls)" % int(Config.NAV_CLEARANCE)
	# Start heading: point toward the first waypoint, snapped to 90 degrees.
	# (With the "sensed" guide that is the robot's own first plan, not the true route.)
	smap.reset(level)
	pos = start_position()
	_update_path_info()
	base_heading = snappedf((waypoint - pos).angle(), PI / 2.0)
	return ""


func start_position() -> Vector2:
	return (Vector2(level.start) + Vector2(0.5, 0.5)) * Config.CELL_SIZE


## Starts a new episode. The seed only changes the start heading (+/- jitter).
func reset(seed: int) -> Array[float]:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed
	var jitter := deg_to_rad(rng.randf_range(-Config.START_JITTER_DEG, Config.START_JITTER_DEG))
	pos = start_position()
	heading = wrapf(base_heading + jitter, -PI, PI)
	speed = 0.0
	strafe_speed = 0.0
	steps = 0
	last_event = "none"
	last_hit = ""
	episode_active = true
	episode_count += 1
	movers.reset(seed)
	if start_near_goal > 0.0:
		_place_near_goal(rng, start_near_goal)
	if start_dodge and movers.count() > 0:
		_place_in_mover_path(rng)
	_prev_rays = _rays()
	_prev_mover_pos = movers.pos.duplicate()
	smap.reset(level)
	turn_cmd = 0.0
	tracker.reset()
	smap.tracker = tracker if memory_planner() else null
	smap.time_cost = SensedMap.PREDICTIVE_TIME_COST if planner == "predictive" else 0.0
	if tracker_on():
		_update_tracker()
	_update_path_info()
	_memory = []
	_ego = []
	_remember()
	start_path_dist = max(path_dist, 1e-6)
	start_sensed_dist = max(sensed_dist, 1.0)
	if time_limit == "route" and max_steps > 0:
		max_steps = route_time_limit()
	elif time_limit == "long" and max_steps > 0:
		max_steps = LONG_TIME_LIMIT
	return build_observation()


## Training option: a random free spot at most `cells` (route distance) from the goal, not in the
## goal, not touching a moving wall, with a random heading. Keeps the normal start if none fits.
func _place_near_goal(rng: RandomNumberGenerator, cells: float) -> void:
	var picks: Array[int] = []
	for i in nav.dist.size():
		if nav.free[i] == 1 and nav.dist[i] >= 0.6 and nav.dist[i] <= cells and not in_goal(nav.center(i)):
			picks.append(i)
	for attempt in 20:
		if picks.is_empty():
			return
		var p: Vector2 = nav.center(picks[rng.randi_range(0, picks.size() - 1)])
		if circle_hits_wall(p, Config.ROBOT_RADIUS) or movers.hits_circle(p, Config.ROBOT_RADIUS):
			continue
		pos = p
		heading = rng.randf_range(-PI, PI)
		return


## Dodge practice: a free spot that a moving wall will cover in 0.7-2 s (simulated ahead, then restored),
## clear of where the wall is now (robot radius + 8 px). Unchanged start if none is found in 60 tries.
func _place_in_mover_path(rng: RandomNumberGenerator) -> void:
	for attempt in 60:
		var i := rng.randi_range(0, movers.count() - 1)
		var ticks := int(rng.randf_range(0.7, 2.0) / Config.TICK_DT)
		var saved: Dictionary = movers.save_state()
		var now: Rect2 = movers.rect(i)
		for t in ticks:
			movers.advance(Config.TICK_DT, level)
		var later: Rect2 = movers.rect(i)
		movers.load_state(saved)
		var p := later.get_center()
		var q := Vector2(clampf(p.x, now.position.x, now.end.x), clampf(p.y, now.position.y, now.end.y))
		if p.distance_to(q) < Config.ROBOT_RADIUS + 8.0 or in_goal(p):
			continue
		if circle_hits_wall(p, Config.ROBOT_RADIUS) or movers.hits_circle(p, Config.ROBOT_RADIUS):
			continue
		pos = p
		heading = rng.randf_range(-PI, PI)
		return


## "long" time limit: 5 simulated minutes, for training without a practical time limit (a robot
## stuck forever would otherwise hold its simulator forever and its drive would never be counted).
const LONG_TIME_LIMIT := 10 * Config.MAX_EPISODE_STEPS


## "route" time limit: 4x the time to drive the route at full speed, + 10 s if there are moving
## walls (waiting is part of the task), at least MAX_EPISODE_STEPS, at most 4x that.
func route_time_limit() -> int:
	var cells_per_step := Config.MAX_FORWARD_SPEED / Config.CELL_SIZE / Config.CONTROL_HZ
	var n := int(ceil(4.0 * start_path_dist / cells_per_step))
	if movers.count() > 0:
		n += 10 * Config.CONTROL_HZ
	return clampi(n, Config.MAX_EPISODE_STEPS, 4 * Config.MAX_EPISODE_STEPS)


## Advances one control step (1/20 s). forward, turn are clamped to [-1, 1].
## Returns {"obs", "reward", "done", "truncated", "event"}.
## strafe (optional, -1..1): slide sideways without turning; positive = to the robot's right.
func step(forward: float, turn: float, strafe := 0.0) -> Dictionary:
	forward = clampf(forward, -1.0, 1.0)
	turn = clampf(turn, -1.0, 1.0)
	strafe = clampf(strafe, -1.0, 1.0)
	turn_cmd = turn
	var prev_dist := path_dist
	var event := "none"

	if obs_version >= 2:
		_prev_rays = _rays()
	if obs_version >= 3:
		_prev_mover_pos = movers.pos.duplicate()
	speed = forward * Config.MAX_FORWARD_SPEED
	if forward < 0.0:
		speed *= Config.REVERSE_FACTOR
	strafe_speed = strafe * Config.STRAFE_FACTOR * Config.MAX_FORWARD_SPEED
	var total := Vector2(speed, strafe_speed).length()
	if total > Config.MAX_FORWARD_SPEED:     # forward + sideways together: capped at max speed
		speed *= Config.MAX_FORWARD_SPEED / total
		strafe_speed *= Config.MAX_FORWARD_SPEED / total
	for t in Config.TICKS_PER_STEP:
		movers.advance(Config.TICK_DT, level)
		heading = wrapf(heading + turn * Config.MAX_TURN_RATE * Config.TICK_DT, -PI, PI)
		pos += (Vector2(cos(heading), sin(heading)) * speed + Vector2(-sin(heading), cos(heading)) * strafe_speed) * Config.TICK_DT
		if circle_hits_wall(pos, Config.ROBOT_RADIUS):
			event = "wall_hit"
			last_hit = "wall"
			break
		if movers.hits_circle(pos, Config.ROBOT_RADIUS):
			event = "wall_hit"
			last_hit = "moving_wall"
			break
		if reached_goal(pos):
			event = "goal"
			break

	steps += 1
	if tracker_on():
		_update_tracker()
	_update_path_info()
	_remember()
	var reward := Config.REWARD_TIME + Config.REWARD_PROGRESS * (prev_dist - path_dist)
	var done := false
	var truncated := false
	if event == "wall_hit":
		reward += Config.REWARD_WALL
		done = true
	elif event == "goal":
		reward += Config.REWARD_GOAL
		done = true
	elif max_steps > 0 and steps >= max_steps:
		event = "timeout"
		truncated = true
	if done or truncated:
		episode_active = false
	last_event = event
	return {"obs": build_observation(), "reward": reward, "done": done,
			"truncated": truncated, "event": event, "progress": progress(), "hit": last_hit}


## Fraction of the route driven so far: 0 at the start, 1 at the goal.
func progress() -> float:
	if last_event == "goal":
		return 1.0
	return clampf(1.0 - path_dist / start_path_dist, 0.0, 1.0)


## THE one place that decides what the AI sees. Swap this function to change
## the AI's inputs (e.g. Limelight-style detections later). Size = OBS_SIZE.
func build_observation() -> Array[float]:
	var obs: Array[float] = []
	# 0-6: ray distances (walls and moving walls), normalised; 1.0 = nothing within range.
	var rays := _rays()
	obs.append_array(rays)
	# 7-8: sin / cos of the bearing to the next waypoint (positive = to the right).
	var bearing := angle_difference(heading, (waypoint - pos).angle())
	obs.append(sin(bearing))
	obs.append(cos(bearing))
	# 9: remaining path distance relative to the start (on the robot's own map with the "sensed" guide).
	if uses_sensed():
		obs.append(clampf(sensed_dist / start_sensed_dist, 0.0, 1.0))
	else:
		obs.append(clampf(path_dist / start_path_dist, 0.0, 1.0))
	# 10: forward speed relative to max (-0.5 .. 1).
	obs.append(speed / Config.MAX_FORWARD_SPEED)
	# 11-17 (version 2 only): how fast each ray changes; negative = something gets closer.
	if obs_version >= 2:
		for i in rays.size():
			var prev: float = _prev_rays[i] if i < _prev_rays.size() else rays[i]
			obs.append(clampf((rays[i] - prev) * Config.RAY_RATE_SCALE, -1.0, 1.0))
	# 18-22 (version 3 only): the nearest moving wall - seen, where, how it moves.
	if obs_version >= 3:
		obs.append_array(_tracked_mover())
	# 23-25 (version 4): the rear rays; 26-57: memory, the readings from 1 s and 3 s ago
	# (at the start of an episode: the oldest there is).
	if obs_version >= 4:
		obs.append_array(_rear_rays())
		for delay in Config.MEMORY_DELAYS:
			if _memory.is_empty():
				_remember()
			obs.append_array(_memory[maxi(0, _memory.size() - 1 - delay)])
	if obs_version >= 5:
		obs.append_array(_history_values())
		obs.append_array(_working_memory_values())
	return obs


## Left-right mirror of the observation, for a mirror-symmetric policy: in the mirror-image world
## (the maze flipped so left and right swap), observation value i equals sign[i] * obs[perm[i]] of the
## real world. The robot is left-right symmetric, so a policy that is fair to both sides answers the
## mirrored observation with the mirrored action (turn and strafe negated). Checked against an actually
## mirrored world by tests/mirror_test.gd.
func mirror_spec() -> Dictionary:
	var perm: Array[int] = []
	var sign: Array[float] = []
	var add := func(base: int, block_perm: Array, negate: Array) -> void:
		for i in block_perm.size():
			perm.append(base + int(block_perm[i]))
			sign.append(-1.0 if negate.has(i) else 1.0)
	var rays7 := [6, 5, 4, 3, 2, 1, 0]          # ray -90 <-> +90 ... (the angles are symmetric)
	var rear3 := [2, 1, 0]                      # 135 <-> -135
	var mover5 := [0, 1, 2, 3, 4]               # seen, ahead, right, v ahead, v right
	var n := 0
	add.call(n, rays7, []); n += 7
	add.call(n, [0, 1, 2, 3], [0]); n += 4      # sin(bearing) flips; cos, route left, speed stay
	if obs_version >= 2:
		add.call(n, rays7, []); n += 7
	if obs_version >= 3:
		add.call(n, mover5, [2, 4]); n += 5
	if obs_version >= 4:
		add.call(n, rear3, []); n += 3
		for delay in Config.MEMORY_DELAYS:
			add.call(n, rays7, []); n += 7
			add.call(n, rear3, []); n += 3
			add.call(n, [0], []); n += 1
			add.call(n, mover5, [2, 4]); n += 5
	if obs_version >= 5:
		add.call(n, [0, 1], [0, 1]); n += 2      # sideways speed, turn
		for delay in Config.HISTORY_DELAYS:
			add.call(n, [0, 1, 2, 3, 4, 5], [1, 2, 4, 5]); n += 6   # ahead, right, heading change, fwd, side, turn
		add.call(n, rays7, []); n += 7
		add.call(n, rear3, []); n += 3
		for k in Config.TRACKED_OBJECTS:
			add.call(n, range(Config.TRACK_VALUES), [5, 7, 9]); n += Config.TRACK_VALUES   # the "right" values
	assert(n == obs_size())
	var act: Array[float] = []
	act.assign([1.0, -1.0, -1.0].slice(0, action_size))   # forward stays, turn and strafe flip
	return {"perm": perm, "sign": sign, "action_sign": act}


func obs_size() -> int:
	return [Config.OBS_SIZE, Config.OBS_SIZE, Config.OBS_SIZE_V2, Config.OBS_SIZE_V3, Config.OBS_SIZE_V4,
		Config.OBS_SIZE_V5][clampi(obs_version, 1, 5)]


## True when the robot's own map plans with the predictive working memory (see `planner`).
func memory_planner() -> bool:
	return planner in ["tracked", "predictive"] or (planner == "auto" and obs_version >= 5)


## True when the predictive working memory runs (observation version 5, or its planner is used).
func tracker_on() -> bool:
	return obs_version >= 5 or memory_planner()


## What the robot detects this step: the rectangles of the moving things one of its 10 rays hits or
## that are within TRACK_RANGE_CELLS with nothing static in between (no identities), plus its rays.
func _update_tracker() -> void:
	var max_range := Config.RAY_MAX_CELLS * Config.CELL_SIZE
	var seen := {}
	var rays: Array = []
	var angles: Array[float] = Config.RAY_ANGLES_DEG.duplicate()
	angles.append_array(Config.REAR_RAY_ANGLES_DEG)
	for a in angles:
		var ang := heading + deg_to_rad(a)
		var dir := Vector2(cos(ang), sin(ang))
		var d_static := cast_ray_static(pos, ang, max_range)
		var hit: Array = movers.ray_hit(pos, dir, d_static) if movers.count() > 0 else [d_static, -1]
		if hit[1] >= 0:
			seen[hit[1]] = true
		rays.append([pos, dir, hit[0]])
	var track := Config.TRACK_RANGE_CELLS * Config.CELL_SIZE
	for i in movers.count():
		var rc: Rect2 = movers.rect(i)
		var q := Vector2(clampf(pos.x, rc.position.x, rc.end.x), clampf(pos.y, rc.position.y, rc.end.y))
		var dist := pos.distance_to(q)
		if dist < track and (dist < 1.0 or cast_ray_static(pos, (q - pos).angle(), dist) >= dist - 0.5):
			seen[i] = true
	var detections: Array = []
	for i in seen:
		detections.append(movers.rect(i))
	tracker.update(steps, detections, rays, smap)


## Version 5, memory layer 1 (28 values): sideways speed and turn now; at 0.5 / 1 / 2 s ago where the
## robot was (ahead, right of where it is now, / 4 cells), its heading change, forward / sideways /
## turn then; its 10 rays 0.5 s ago.
func _history_values() -> Array[float]:
	var out: Array[float] = []
	out.append(strafe_speed / (Config.STRAFE_FACTOR * Config.MAX_FORWARD_SPEED))
	out.append(turn_cmd)
	if _ego.is_empty():
		_remember()
	var fwd := Vector2(cos(heading), sin(heading))
	var right := Vector2(-sin(heading), cos(heading))
	for delay in Config.HISTORY_DELAYS:
		var e: Array = _ego[maxi(0, _ego.size() - 1 - delay)]
		var rel := Vector2(e[0], e[1]) - pos
		out.append(clampf(rel.dot(fwd) / Config.HISTORY_SCALE_PX, -1.0, 1.0))
		out.append(clampf(rel.dot(right) / Config.HISTORY_SCALE_PX, -1.0, 1.0))
		out.append(angle_difference(heading, e[2]) / PI)
		out.append(e[3])
		out.append(e[4])
		out.append(e[5])
	var then: Array = _memory[maxi(0, _memory.size() - 1 - Config.HISTORY_DELAYS[0])]
	for i in 10:
		out.append(then[i])
	return out


## Version 5, memory layer 2 (2 x 12 values): the 2 tracked things that will come closest in the next
## 3 s. Each: 1 (there is one), confidence, seen now (0/1), time out of sight (/ 6 s), its nearest
## point now (ahead, right; / ray range), its velocity (ahead, right; / max mover speed), its nearest
## point in 1 s as predicted (ahead, right; / ray range), when it will be closest (/ 3 s), how close
## (/ ray range). All zeros when there is nothing.
func _working_memory_values() -> Array[float]:
	var out: Array[float] = []
	var fwd := Vector2(cos(heading), sin(heading))
	var right := Vector2(-sin(heading), cos(heading))
	var rng := Config.RAY_MAX_CELLS * Config.CELL_SIZE
	var vmax := Config.MOVER_MAX_SPEED_CELLS * Config.CELL_SIZE / Config.CONTROL_HZ   # px per step
	var rows: Array = tracker.most_relevant(pos, Config.TRACKED_OBJECTS)
	for k in Config.TRACKED_OBJECTS:
		if k >= rows.size():
			for j in Config.TRACK_VALUES:
				out.append(0.0)
			continue
		var t = rows[k][0]
		var now_rc: Rect2 = t.rect_at(t.center)
		var near := Vector2(clampf(pos.x, now_rc.position.x, now_rc.end.x), clampf(pos.y, now_rc.position.y, now_rc.end.y)) - pos
		var later_rc: Rect2 = tracker.predicted_rect(t, Config.CONTROL_HZ / ObjectTracker.PRED_DT)
		var later := Vector2(clampf(pos.x, later_rc.position.x, later_rc.end.x), clampf(pos.y, later_rc.position.y, later_rc.end.y)) - pos
		out.append(1.0)
		out.append(t.conf)
		out.append(1.0 if t.seen == tracker.step else 0.0)
		out.append(float(tracker.step - t.seen) / ObjectTracker.HORIZON_STEPS)
		out.append(clampf(near.dot(fwd) / rng, -1.0, 1.0))
		out.append(clampf(near.dot(right) / rng, -1.0, 1.0))
		out.append(clampf(t.vel.dot(fwd) / vmax, -1.0, 1.0))
		out.append(clampf(t.vel.dot(right) / vmax, -1.0, 1.0))
		out.append(clampf(later.dot(fwd) / rng, -1.0, 1.0))
		out.append(clampf(later.dot(right) / rng, -1.0, 1.0))
		out.append(float(rows[k][2]) / (ObjectTracker.PRED_DT * ObjectTracker.PRED_SAMPLES))
		out.append(clampf(rows[k][1] / rng, 0.0, 1.0))
	return out


## Version 4 memory: stores this step's readings (10 rays, speed, tracked wall), keeping 3 s.
func _remember() -> void:
	if obs_version < 4:
		return
	var m: Array[float] = []
	m.append_array(_rays())
	m.append_array(_rear_rays())
	m.append(speed / Config.MAX_FORWARD_SPEED)
	m.append_array(_tracked_mover())
	_memory.append(m)
	if _memory.size() > Config.MEMORY_DELAYS.max() + 1:
		_memory.pop_front()
	if obs_version >= 5:
		_ego.append([pos.x, pos.y, heading, speed / Config.MAX_FORWARD_SPEED,
			strafe_speed / (Config.STRAFE_FACTOR * Config.MAX_FORWARD_SPEED), turn_cmd])
		if _ego.size() > Config.HISTORY_DELAYS.max() + 1:
			_ego.pop_front()


## Version 4: the 3 rear ray values (0..1).
func _rear_rays() -> Array[float]:
	var out: Array[float] = []
	var max_range := Config.RAY_MAX_CELLS * Config.CELL_SIZE
	for a in Config.REAR_RAY_ANGLES_DEG:
		out.append(cast_ray(pos, heading + deg_to_rad(a), max_range) / max_range)
	return out


## Version 3 extra values: the nearest moving wall within range, in the robot's frame.
func _tracked_mover() -> Array[float]:
	var range_px := Config.TRACK_RANGE_CELLS * Config.CELL_SIZE
	var best := range_px
	var found := -1
	var near := Vector2.ZERO
	for i in movers.count():
		var rc: Rect2 = movers.rect(i)
		var q := Vector2(clampf(pos.x, rc.position.x, rc.end.x), clampf(pos.y, rc.position.y, rc.end.y))
		if pos.distance_to(q) < best:
			best = pos.distance_to(q)
			found = i
			near = q
	if found < 0:
		return [0.0, 0.0, 0.0, 0.0, 0.0]
	var fwd := Vector2(cos(heading), sin(heading))
	var right := Vector2(-sin(heading), cos(heading))
	var rel := near - pos
	var step_dt := Config.TICK_DT * Config.TICKS_PER_STEP
	var prev: Vector2 = _prev_mover_pos[found] if found < _prev_mover_pos.size() else movers.pos[found]
	var vel: Vector2 = (movers.pos[found] - prev) / step_dt
	var vmax := Config.MOVER_MAX_SPEED_CELLS * Config.CELL_SIZE
	return [1.0, rel.dot(fwd) / range_px, rel.dot(right) / range_px,
		clampf(vel.dot(fwd) / vmax, -1.0, 1.0), clampf(vel.dot(right) / vmax, -1.0, 1.0)]


## The 7 ray values (0..1) from the current pose.
func _rays() -> Array[float]:
	var out: Array[float] = []
	var max_range := Config.RAY_MAX_CELLS * Config.CELL_SIZE
	for a in Config.RAY_ANGLES_DEG:
		out.append(cast_ray(pos, heading + deg_to_rad(a), max_range) / max_range)
	return out


## Distance (px) from `origin` along `angle` to the first wall, capped at
## max_dist. Grid DDA: visit the cells the ray crosses, in order.
func cast_ray(origin: Vector2, angle: float, max_dist: float) -> float:
	var d := cast_ray_static(origin, angle, max_dist)
	if movers.count() > 0:
		d = minf(d, movers.ray_distance(origin, Vector2(cos(angle), sin(angle)), d))
	return d


## Like cast_ray, static walls only.
func cast_ray_static(origin: Vector2, angle: float, max_dist: float) -> float:
	var cs := Config.CELL_SIZE
	var dir := Vector2(cos(angle), sin(angle))
	var cx := int(floor(origin.x / cs))
	var cy := int(floor(origin.y / cs))
	if level.is_wall(cx, cy):
		return 0.0
	var step_x := 1 if dir.x > 0.0 else -1
	var step_y := 1 if dir.y > 0.0 else -1
	# Ray length needed to cross one full cell in x / y.
	var delta_x := INF if dir.x == 0.0 else absf(cs / dir.x)
	var delta_y := INF if dir.y == 0.0 else absf(cs / dir.y)
	# Ray length to the first vertical / horizontal grid line.
	var next_x := INF
	if dir.x != 0.0:
		var edge_x := (cx + (1 if step_x > 0 else 0)) * cs
		next_x = (edge_x - origin.x) / dir.x
	var next_y := INF
	if dir.y != 0.0:
		var edge_y := (cy + (1 if step_y > 0 else 0)) * cs
		next_y = (edge_y - origin.y) / dir.y
	while true:
		var t: float
		if next_x < next_y:
			t = next_x
			next_x += delta_x
			cx += step_x
		else:
			t = next_y
			next_y += delta_y
			cy += step_y
		if t >= max_dist:
			return max_dist
		if level.is_wall(cx, cy):
			return t
	return max_dist


## Circle vs every (static) wall cell it could overlap. Moving walls: movers.hits_circle().
func circle_hits_wall(p: Vector2, r: float) -> bool:
	var cs := Config.CELL_SIZE
	for y in range(int(floor((p.y - r) / cs)), int(floor((p.y + r) / cs)) + 1):
		for x in range(int(floor((p.x - r) / cs)), int(floor((p.x + r) / cs)) + 1):
			if not level.is_wall(x, y):
				continue
			var closest := Vector2(clampf(p.x, x * cs, (x + 1) * cs), clampf(p.y, y * cs, (y + 1) * cs))
			if p.distance_squared_to(closest) < r * r:
				return true
	return false


## The goal is reached when the robot's center is inside the G cell.
## Episode success test (see goal_rule).
func reached_goal(p: Vector2) -> bool:
	if goal_rule != "touch":
		return in_goal(p)
	var cs := Config.CELL_SIZE
	var g := Vector2(level.goal) * cs
	var closest := Vector2(clampf(p.x, g.x, g.x + cs), clampf(p.y, g.y, g.y + cs))
	return p.distance_squared_to(closest) < Config.ROBOT_RADIUS * Config.ROBOT_RADIUS


func in_goal(p: Vector2) -> bool:
	var cs := Config.CELL_SIZE
	return int(floor(p.x / cs)) == level.goal.x and int(floor(p.y / cs)) == level.goal.y


func _update_path_info() -> void:
	var q: Dictionary = nav.query(pos)
	if q.cell < 0:
		# Should not happen in a valid level; keep the old values.
		return
	path_dist = q.dist   # the TRUE route length: used for the reward and the progress figure only
	if uses_sensed():
		_update_sensed_guide()
		return
	if in_goal(pos):
		waypoint = (Vector2(level.goal) + Vector2(0.5, 0.5)) * Config.CELL_SIZE
		return
	# Waypoint = the farthest point, up to the lookahead, that the robot could
	# drive to in a straight line without touching a wall. Without this check
	# the waypoint can be "behind" a corner and pulls the robot into it.
	var points: Array[Vector2] = nav.path_from(q.cell, Config.WAYPOINT_LOOKAHEAD_CELLS)
	waypoint = points[0]
	for k in range(points.size() - 1, 0, -1):
		if segment_is_clear(pos, points[k], Config.ROBOT_RADIUS):
			waypoint = points[k]
			break


## True when the route guide comes from the robot's own map (see `guide`).
func uses_sensed() -> bool:
	if guide == "auto":
		return not (gps_moving if movers.count() > 0 else gps_plain)
	return guide == "sensed"


## "sensed" guide: add what the rays see to the robot's own map, plan on it, and pick the
## waypoint on that plan. Uses nothing but the rays, the robot's position and the goal cell.
func _update_sensed_guide() -> void:
	var max_range := Config.RAY_MAX_CELLS * Config.CELL_SIZE
	var angles: Array[float] = Config.RAY_ANGLES_DEG.duplicate()
	if obs_version >= 4:
		angles.append_array(Config.REAR_RAY_ANGLES_DEG)   # the rear rays map what is behind too
	for a in angles:
		var ang := heading + deg_to_rad(a)
		# Same distance the ray observation reports; a moving wall hit is kept as its exact
		# rectangle instead of blocking a grid cell (sensed_map.gd).
		var d_static := cast_ray_static(pos, ang, max_range)
		var hit: Array = movers.ray_hit(pos, Vector2(cos(ang), sin(ang)), d_static) if movers.count() > 0 else [d_static, -1]
		if hit[1] >= 0:
			smap.add_ray(pos, ang, hit[0], max_range, false)
			if smap.tracker == null:
				smap.see_mover(hit[1], movers.rect(hit[1]), steps)
		else:
			smap.add_ray(pos, ang, d_static, max_range)
	# Moving walls within the tracking range (the same ones observation v3 reports), if nothing
	# static is in between. (With the memory planner, the tracker already took them in.)
	if smap.tracker == null:
		var track := Config.TRACK_RANGE_CELLS * Config.CELL_SIZE
		for i in movers.count():
			var rc: Rect2 = movers.rect(i)
			var q := Vector2(clampf(pos.x, rc.position.x, rc.end.x), clampf(pos.y, rc.position.y, rc.end.y))
			var dist := pos.distance_to(q)
			if dist < track and (dist < 1.0 or cast_ray_static(pos, (q - pos).angle(), dist) >= dist - 0.5):
				smap.see_mover(i, rc, steps)
		smap.forget_movers(steps)
	smap.mark(Vector2i(int(floor(pos.x / Config.CELL_SIZE)), int(floor(pos.y / Config.CELL_SIZE))), SensedMap.FREE)
	smap.note_position(pos)
	smap.plan(pos)
	var goal_px := (Vector2(level.goal) + Vector2(0.5, 0.5)) * Config.CELL_SIZE
	if in_goal(pos):
		waypoint = goal_px
		sensed_dist = 0.0
		return
	var d: float = smap.distance_from(pos)
	sensed_dist = d if d < SensedMap.INF else start_sensed_dist
	var points: Array[Vector2] = smap.route_from(pos, Config.WAYPOINT_LOOKAHEAD_CELLS)
	if points.is_empty():
		waypoint = goal_px   # no known route at all: point at the goal
		return
	# The plan ends at the first half cell of the goal it reaches (a corner of the goal cell). Aim at
	# the goal's centre instead: once the route reaches the goal, and whenever the goal is in plain
	# sight, so the arrow and the goal agree on the final approach (a corner waypoint 9 degrees off,
	# very close, froze the robot about a cell short of the goal).
	if in_goal(points[points.size() - 1]):
		points[points.size() - 1] = goal_px
	if pos.distance_to(goal_px) < Config.WAYPOINT_LOOKAHEAD_CELLS * Config.CELL_SIZE \
			and smap.segment_is_clear(pos, goal_px, Config.ROBOT_RADIUS):
		waypoint = goal_px
		return
	waypoint = points[0]
	for k in range(points.size() - 1, 0, -1):
		if smap.segment_is_clear(pos, points[k], Config.NAV_CLEARANCE):
			waypoint = points[k]
			break


## True if a circle of radius r can slide from a to b without touching a wall.
func segment_is_clear(a: Vector2, b: Vector2, r: float) -> bool:
	var samples := int(ceil(a.distance_to(b) / 4.0))
	for s in range(1, samples + 1):
		if circle_hits_wall(a.lerp(b, float(s) / samples), r):
			return false
	return true


## Snapshot of everything that changes during an episode (for look-ahead).
func save_state() -> Dictionary:
	return {"pos": pos, "heading": heading, "speed": speed, "strafe_speed": strafe_speed, "steps": steps, "active": episode_active,
		"event": last_event, "hit": last_hit, "path_dist": path_dist, "waypoint": waypoint,
		"prev_rays": _prev_rays.duplicate(), "prev_movers": _prev_mover_pos.duplicate(), "movers": movers.save_state(),
		"memory": _memory.duplicate(), "ego": _ego.duplicate(), "turn_cmd": turn_cmd, "tracker": tracker.save_state()}


func load_state(s: Dictionary) -> void:
	pos = s.pos
	heading = s.heading
	speed = s.speed
	strafe_speed = s.get("strafe_speed", 0.0)
	steps = s.steps
	episode_active = s.active
	last_event = s.event
	last_hit = s.hit
	path_dist = s.path_dist
	waypoint = s.waypoint
	_prev_rays = s.prev_rays.duplicate()
	_prev_mover_pos = s.prev_movers.duplicate()
	movers.load_state(s.movers)
	_memory = s.get("memory", []).duplicate()
	_ego = s.get("ego", []).duplicate()
	turn_cmd = s.get("turn_cmd", 0.0)
	if s.has("tracker"):
		tracker.load_state(s.tracker)
