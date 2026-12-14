## What ONE F.E.L.I.X. robot knows and senses, turned into its network's input (OBS_SIZE numbers).
##   Known exactly (coded): the field, its own pose / speed / FUEL held, the match clock, both HUBS' state,
##     the score, and the drivable route to every place it may want to go (known_map.gd).
##   Sensed: other robots (360 degrees, ROBOT_RANGE m, blocked by HUBS and TOWERS) and FUEL (a front camera,
##     CAMERA_FOV wide, CAMERA_RANGE m, blocked the same way). Both are remembered: robots for ROBOT_MEMORY s
##     (moved along their last seen velocity), FUEL as counts per 1 m cell (starting from the public match-start
##     staging, updated wherever the camera looks).
## Everything is in the robot's ALLIANCE frame (red sees the field rotated 180 degrees), so one network plays
## either colour. No messages between robots: allies are only seen, like opponents. To split the work instead
## of all chasing the same thing, each robot also knows which robot it is (1-3: roles agreed before a match are
## allowed) and, from what it sees, whether an ally is closer than itself to each place and to the ball it is
## about to take, and whether it is bumping into an ally (values 87-96); values 97-102 are its current behaviour
## and 103 its own FUEL capacity (random 15-40 every match). After the vision extras: the robot it drives (ROBOT_EXTRA), then the game piece (GAME_EXTRA),
## then its profile of the opponents in this match (SCOUT_EXTRA, scout.gd), their habits on the field (HABIT_EXTRA,
## habits.gd) and its own memory (MEMORY_EXTRA: what its network wrote at the last decision, felix_pilot.gd).
extends RefCounted

const Rules = preload("res://scripts/rules.gd")
const Fuel = preload("res://scripts/fuel.gd")
const KnownMap = preload("res://scripts/known_map.gd")
const VisionUnit = preload("res://scripts/vision/vision_unit.gd")
const Spec = preload("res://scripts/vision/camera_spec.gd")
const Piece = preload("res://scripts/piece.gd")
const Scoring = preload("res://scripts/scoring.gd")
const Scout = preload("res://scripts/scout.gd")
const Habits = preload("res://scripts/habits.gd")

const BASE_SIZE := 104        # the first 104 numbers: unchanged layout (older models read only these)
const VISION_EXTRA := 38      # appended: heading, predicted path and uncertainty of the 5 nearest robots, camera status
const ROBOT_EXTRA := 8        # appended: the robot it drives this match (FELIX_ROBOT=random: a different one each match)
const GAME_EXTRA := 10        # appended: the game piece (4) and the scoring rules (6) of this match (FELIX_PIECES / FELIX_RULES=random)
const SCOUT_EXTRA := 12       # appended: what it has learned about the opponents so far in this match (scout.gd)
const SCOUT_AT := BASE_SIZE + VISION_EXTRA + ROBOT_EXTRA + GAME_EXTRA   # index of the first profile value
const HABIT_EXTRA := 8        # appended: where the opponents usually are and move in this match (habits.gd)
const MEMORY_EXTRA := 8       # appended: its network's own memory cells (felix_pilot.gd)
const OBS_SIZE := BASE_SIZE + VISION_EXTRA + ROBOT_EXTRA + GAME_EXTRA + SCOUT_EXTRA + HABIT_EXTRA + MEMORY_EXTRA
const VIS_CLEAR_RANGE := 4.0   # m: the ball memory is only cleared where the camera finds balls reliably
const ACTION_SIZE := 20       # felix_pilot.gd: six behaviour scores + a lane + the FREE gate and its 4 settings + 8 memory cells
const CAMERA_FOV := deg_to_rad(120.0)
const CAMERA_RANGE := 6.0
const SECTORS := 6
const ROBOT_RANGE := 8.0
const ROBOT_MEMORY := 2.0
const OTHERS := 5
const MEM_CELL := 1.0

var index := 0
static var use_vision := true             # the camera + world model feed FELIX (false: the old exact sensors)
var mem_cols := int(ceil(Rules.FIELD_LENGTH / MEM_CELL))
var mem_rows := int(ceil(Rules.FIELD_WIDTH / MEM_CELL))
var ball_mem := PackedFloat32Array()   # remembered FUEL count per cell (field frame)
var seen_robots := {}                   # robot index -> [pos, vel, time seen]
var nearest_ball := Vector2.INF         # nearest ball its camera saw at the last observation (field frame)
var vision: VisionUnit = null           # its camera brain (null = the old exact sensors, 360 degree robot sense)
var pilot = null                        # its felix_pilot.gd (the current behaviour is part of the input)
var scout := Scout.new()                # its profile of the opponents in this match
var habits := Habits.new()              # where the opponents usually are and move in this match


func reset(core, robot_index: int) -> void:
	index = robot_index
	seen_robots = {}
	scout = Scout.new()
	habits = Habits.new()
	if use_vision:
		vision = VisionUnit.new()
		vision.setup(core, robot_index, core.rng.seed)
	ball_mem.resize(mem_cols * mem_rows)
	ball_mem.fill(0.0)
	# The match-start staging is public: DEPOTS and the NEUTRAL ZONE box.
	for i in core.fuel.n:
		if core.fuel.state[i] == Fuel.FLOOR:
			ball_mem[_mcell(core.fuel.pos[i])] += 1.0


func _mcell(p: Vector2) -> int:
	return clampi(int(p.y / MEM_CELL), 0, mem_rows - 1) * mem_cols + clampi(int(p.x / MEM_CELL), 0, mem_cols - 1)


static func _blocked(core, a: Vector2, b: Vector2) -> bool:
	for rc in [core.field.hubs.blue, core.field.hubs.red, core.field.towers.blue, core.field.towers.red]:
		if Geometry2D.segment_intersects_segment(a, b, rc.position, rc.end) != null \
				or Geometry2D.segment_intersects_segment(a, b, Vector2(rc.position.x, rc.end.y), Vector2(rc.end.x, rc.position.y)) != null:
			return true
	return false


## Field frame -> this robot's alliance frame (180 degree rotation for red).
static func to_frame(p: Vector2, alliance: String) -> Vector2:
	return Rules.for_alliance(p, alliance)


func observe(core) -> PackedFloat32Array:
	var r = core.robots[index]
	var a: String = r.alliance
	var red := a == "red"
	var o := PackedFloat32Array()
	var fwd: Vector2 = r.forward_dir()
	var rt: Vector2 = r.right_dir()
	var pf := to_frame(r.pos, a)
	var hf := wrapf(r.heading + (PI if red else 0.0), -PI, PI)
	var vf: Vector2 = -r.vel if red else r.vel
	# Own state (8).
	o.append_array([pf.x / Rules.FIELD_LENGTH * 2.0 - 1.0, pf.y / Rules.FIELD_WIDTH * 2.0 - 1.0, cos(hf), sin(hf),
		vf.x / r.max_speed, vf.y / r.max_speed, float(r.held.size()) / r.capacity, 1.0 if (r.climbing > 0 or r.climbed > 0) else 0.0])
	# Match (7).
	var other := "blue" if red else "red"
	var change := _next_change(core, a)
	var diff: float = float(core.score[a].total - core.score[other].total)
	o.append_array([core.time_left() / Rules.MATCH_END, 1.0 if core.t < Rules.AUTO_END else 0.0,
		1.0 if core.t >= Rules.ENDGAME_START else 0.0, 1.0 if core.hub_active(a) else 0.0,
		1.0 if core.hub_active(a, core.t + 2.0) else 0.0, clampf(change / Scoring.SHIFT_LENGTH, 0.0, 1.0), clampf(diff / 100.0, -1.0, 1.0)])
	# Known-map routes (5 x 3): next-step direction in the robot frame, route length / 20 m.
	var km = core.known_map(r)
	for t in KnownMap.TARGETS:
		var rt_: Array = km.route(t, pf)
		var dir: Vector2 = -rt_[0] if red else rt_[0]
		o.append_array([dir.dot(fwd), dir.dot(rt), clampf(rt_[1] / 20.0, 0.0, 1.0)])
	# Aim (5): own HUB bearing, distance, bumper in its zone, shot in range.
	var hub := Rules.hub_center(a)
	var to_hub: Vector2 = hub - r.pos
	var near_edge: float = r.pos.x - r.half_size if a == "blue" else r.pos.x + r.half_size
	var muzzle_d: float = (r.pos + fwd * r.half_size * 0.5).distance_to(hub)
	o.append_array([to_hub.normalized().dot(fwd), to_hub.normalized().dot(rt), clampf(to_hub.length() / 8.0, 0.0, 1.0),
		1.0 if Rules.in_alliance_zone(near_edge, a) else 0.0, 1.0 if r.ballistic_speed(muzzle_d) > 0.0 else 0.0])
	# FUEL from the camera (6 sectors x [count / 10, nearest / range], + nearest visible ball) = 14, and the memory.
	var counts := PackedFloat32Array()
	counts.resize(SECTORS)
	var nearest := PackedFloat32Array()
	nearest.resize(SECTORS)
	nearest.fill(1.0)
	var best := Vector2.ZERO
	var best_d := INF
	var looked := {}
	if vision != null:
		vision.sense(core)
		for bl in vision.model.balls:
			var d: Vector2 = bl.pos - r.pos
			var l := d.length()
			var ang: float = bl.bearing
			var s := clampi(int((ang + Spec.HFOV / 2.0) / Spec.HFOV * SECTORS), 0, SECTORS - 1)
			counts[s] += 1.0
			nearest[s] = minf(nearest[s], l / CAMERA_RANGE)
			if l < best_d and not bl.fresh:
				best_d = l
				best = d
			var mc := _mcell(bl.pos)
			looked[mc] = looked.get(mc, 0.0) + 1.0
	else:
		for i in core.fuel.n:
			if core.fuel.state[i] != Fuel.FLOOR:
				continue
			var d: Vector2 = core.fuel.pos[i] - r.pos
			var l := d.length()
			if l > CAMERA_RANGE:
				continue
			var ang := atan2(d.dot(rt), d.dot(fwd))
			if absf(ang) > CAMERA_FOV / 2.0 or (l > 1.0 and _blocked(core, r.pos, core.fuel.pos[i])):
				continue
			var fresh: bool = core.fuel.fresh[i] > 0.0   # just released by a HUB: off limits for now (G408)
			var s := clampi(int((ang + CAMERA_FOV / 2.0) / CAMERA_FOV * SECTORS), 0, SECTORS - 1)
			counts[s] += 1.0
			nearest[s] = minf(nearest[s], l / CAMERA_RANGE)
			if l < best_d and not fresh:
				best_d = l
				best = d
			var mc := _mcell(core.fuel.pos[i])
			looked[mc] = looked.get(mc, 0.0) + 1.0
	for s in SECTORS:
		o.append_array([minf(counts[s] / 10.0, 1.0), nearest[s]])
	o.append_array([best.dot(fwd) / CAMERA_RANGE, best.dot(rt) / CAMERA_RANGE] if best_d < INF else [0.0, 0.0])
	nearest_ball = r.pos + best if best_d < INF else Vector2.INF
	_update_ball_memory(core, r, looked)
	# Remembered FUEL (3): the best cell (count / (1 + distance / 3)): direction (robot frame) / 16, count / 20.
	var cell_best := -1
	var score_best := 0.0
	for c in ball_mem.size():
		if ball_mem[c] < 1.0:
			continue
		var cp := Vector2((c % mem_cols + 0.5) * MEM_CELL, (c / mem_cols + 0.5) * MEM_CELL)
		var sc: float = ball_mem[c] / (1.0 + r.pos.distance_to(cp) / 3.0)
		if sc > score_best:
			score_best = sc
			cell_best = c
	if cell_best >= 0:
		var cp: Vector2 = Vector2((cell_best % mem_cols + 0.5) * MEM_CELL, (cell_best / mem_cols + 0.5) * MEM_CELL) - r.pos
		o.append_array([cp.dot(fwd) / 16.0, cp.dot(rt) / 16.0, minf(ball_mem[cell_best] / 20.0, 1.0)])
	else:
		o.append_array([0.0, 0.0, 0.0])
	# Robots (5 x 7), nearest first: present, ally, seen now, position and velocity in the robot frame.
	var rows: Array = []
	if vision != null:
		seen_robots = {}
		for e in vision.model.estimates(core.t, false):   # predicted paths: only for the rows used, below
			seen_robots[e.id] = [e.pos, e.vel, core.t, e.team]
			rows.append([r.pos.distance_to(e.pos), e.team == a, e.seen, e.pos - r.pos, e.vel, e, e.id])
	else:
		for j in core.robots.size():
			if j == index:
				continue
			var q = core.robots[j]
			var dist: float = r.pos.distance_to(q.pos)
			if dist <= ROBOT_RANGE and not _blocked(core, r.pos, q.pos):
				seen_robots[j] = [q.pos, q.vel, core.t, q.alliance]
			if seen_robots.has(j):
				var m: Array = seen_robots[j]
				var age: float = core.t - m[2]
				if age > ROBOT_MEMORY:
					seen_robots.erase(j)
					continue
				var p: Vector2 = m[0] + m[1] * age
				rows.append([r.pos.distance_to(p), q.alliance == a, age == 0.0, p - r.pos, m[1], null, j])
	rows.sort_custom(func(x, y): return x[0] < y[0])
	for k in OTHERS:
		if k < rows.size():
			var w: Array = rows[k]
			var rel: Vector2 = w[3]
			var v: Vector2 = w[4]
			o.append_array([1.0, 1.0 if w[1] else 0.0, 1.0 if w[2] else 0.0, clampf(rel.dot(fwd) / ROBOT_RANGE, -1.2, 1.2),
				clampf(rel.dot(rt) / ROBOT_RANGE, -1.2, 1.2), clampf(v.dot(fwd) / r.max_speed, -1.2, 1.2), clampf(v.dot(rt) / r.max_speed, -1.2, 1.2)])
		else:
			o.append_array([0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0])
	# Teamwork (10): which robot it is (one-hot 1-3); per known-map target, how much closer the nearest seen ally
	# is than itself (route metres / 10, 0 = no ally closer); is an ally nearer to its nearest visible ball;
	# is it touching an ally now.
	o.append_array([1.0 if r.number == 1 else 0.0, 1.0 if r.number == 2 else 0.0, 1.0 if r.number == 3 else 0.0])
	var allies: Array[Vector2] = []
	for j in seen_robots:
		if seen_robots[j][3] == a:
			var m: Array = seen_robots[j]
			allies.append(m[0] + m[1] * (core.t - m[2]))
	for t in KnownMap.TARGETS:
		var mine: float = km.route(t, pf)[1]
		var lead := 0.0
		for q in allies:
			lead = maxf(lead, mine - km.route(t, to_frame(q, a))[1])
		o.append(clampf(lead / 10.0, 0.0, 1.0))
	var taken := 0.0
	if best_d < INF:
		for q in allies:
			if q.distance_to(r.pos + best) < best_d:
				taken = 1.0
	o.append(taken)
	var touching := 0.0
	for q in core.robots:
		if q != r and q.alliance == a and q.pos.distance_to(r.pos) < q.radius() + r.radius() + 0.05:
			touching = 1.0
	o.append(touching)
	# Its current behaviour (6, one-hot; felix_pilot.gd).
	for k in 6:
		o.append(1.0 if pilot != null and pilot.behaviour == k else 0.0)
	# Its own capacity (15-40 FUEL, different every match) / 40: it has to adapt to the robot it got.
	o.append(float(r.capacity) / 40.0)
	# Vision extras (38): per robot row (5 x 7): its heading and where it will be in 1 s and 2 s (robot frame, / range),
	# how unsure the camera is of it (m / 3), whether it is a track kept without seeing it; then the camera's status (3).
	for k in OTHERS:
		var e = rows[k][5] if k < rows.size() else null
		if e != null:
			var hdir: Vector2 = Vector2(cos(e.heading), sin(e.heading))
			var p1: Vector2 = vision.model.pred_at(e.tr, core.t, 1.0) - r.pos
			var p3: Vector2 = vision.model.pred_at(e.tr, core.t, 2.0) - r.pos
			o.append_array([hdir.dot(fwd), hdir.dot(rt), clampf(p1.dot(fwd) / ROBOT_RANGE, -1.2, 1.2), clampf(p1.dot(rt) / ROBOT_RANGE, -1.2, 1.2),
				clampf(p3.dot(fwd) / ROBOT_RANGE, -1.2, 1.2), clampf(p3.dot(rt) / ROBOT_RANGE, -1.2, 1.2), clampf(e.sigma / 3.0, 0.0, 1.0)])
		else:
			o.append_array([0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0])
	var tags_seen := 0.0
	var balls_seen := 0.0
	if vision != null and not vision.last.is_empty():
		tags_seen = minf(float(vision.last.tags.size()) / 4.0, 1.0)
		balls_seen = minf(float(vision.model.balls.size()) / 20.0, 1.0)
	o.append_array([tags_seen, balls_seen, 1.0 if vision != null else 0.0])
	# The robot it drives (8): top speed, acceleration, turn rate, shots per second, shooting range, climb level,
	# turret, intake at the back. Capacity is value 103. Older models read none of these (their weights start at 0).
	o.append_array([r.max_speed / 5.0, r.max_accel / 10.0, r.max_turn / 7.0, r.shot_rate / 10.0, r.max_shot_range / 6.0,
		r.climb_levels / 3.0, 1.0 if r.turret else 0.0, 1.0 if r.intake_back else 0.0])
	# The game piece (4): its size, how soon it stops on the carpet (balls roll on, cubes slide to a stop), how many
	# are on the field, how many fit in a robot compared with 2026's FUEL.
	o.append_array([Piece.DIAMETER / Piece.MAX_DIAMETER, Piece.ROLL_DECEL / 8.0, float(Piece.TOTAL) / Rules.FUEL_TOTAL, Piece.CAP_SCALE / 2.0])
	# The scoring rules (6): points per piece, the AUTO bonus, the shift length, whether the HUBS alternate, the
	# inactive-HUB penalty, the TOWER points (0 when climbing does not count).
	o.append_array([Scoring.PIECE_POINTS / 5.0, Scoring.AUTO_MULT / 3.0, Scoring.SHIFT_LENGTH / 40.0, 1.0 if Scoring.ALTERNATE else 0.0,
		float(Scoring.INACTIVE_POINTS), Scoring.TOWER_SCALE / 2.0 if Scoring.CLIMB_ON else 0.0])
	# The opponents so far in this match (12, scout.gd): updated from what it sees while it plays.
	var sightings: Array = []
	for w in rows:
		if not w[1] and w[2]:
			sightings.append([r.pos + w[3], w[4], w[6]])
	var pressed := false
	for q in core.robots:
		if q.alliance != a and q.pos.distance_to(r.pos) < q.radius() + r.radius() + 0.05:
			pressed = true
	scout.update(core.t, a, sightings, float(core.score[other].total), pressed)
	o.append_array(scout.features())
	# The opponents' habits (8, habits.gd) and its own memory (8): the cells its network wrote at the last decision.
	var near_opp := Vector2.INF
	var near_vel := Vector2.ZERO
	for sg in sightings:
		habits.add(core.t, int(sg[2]), sg[0], sg[1])
		if near_opp == Vector2.INF or r.pos.distance_to(sg[0]) < r.pos.distance_to(near_opp):
			near_opp = sg[0]
			near_vel = sg[1]
	var want := nearest_ball
	if want == Vector2.INF and cell_best >= 0:
		want = Vector2((cell_best % mem_cols + 0.5) * MEM_CELL, (cell_best / mem_cols + 0.5) * MEM_CELL)
	o.append_array(habits.features(a, r.pos, fwd, rt, want, near_opp, near_vel))
	if pilot != null:
		o.append_array(pilot.memory)
	else:
		o.append_array([0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0])
	assert(o.size() == OBS_SIZE)
	return o


## Cells inside the camera's view get the counts it saw (0 where it saw none).
func _update_ball_memory(core, r, looked: Dictionary) -> void:
	var fwd: Vector2 = Vector2.from_angle(r.heading + (Spec.MOUNT_YAW if vision != null else 0.0))   # where its ball camera looks
	var rt: Vector2 = Vector2(-fwd.y, fwd.x)
	for c in ball_mem.size():
		var cp := Vector2((c % mem_cols + 0.5) * MEM_CELL, (c / mem_cols + 0.5) * MEM_CELL)
		var d: Vector2 = cp - r.pos
		var l := d.length()
		var view_r := VIS_CLEAR_RANGE if vision != null else CAMERA_RANGE - 0.5
		var view_fov: float = Spec.HFOV if vision != null else CAMERA_FOV
		if l > view_r or l < 0.3:
			continue
		if absf(atan2(d.dot(rt), d.dot(fwd))) > view_fov / 2.0 - 0.15:
			continue
		ball_mem[c] = looked.get(c, 0.0)


## Seconds until its HUB changes state (0 if it never changes again).
static func _next_change(core, a: String) -> float:
	var now: bool = core.hub_active(a)
	var t: float = core.t
	while t < Rules.MATCH_END:
		t += 0.5
		if core.hub_active(a, t) != now:
			return t - core.t
	return 0.0


## Network output -> game_core command. Driving has a gain of DRIVE_GAIN (an output of 0.5 is full speed, so a
## young network is not stuck crawling); the intake is on unless the network clearly turns it off.
const DRIVE_GAIN := 2.0
static func command(out: PackedFloat32Array) -> Dictionary:
	return {"forward": clampf(out[0] * DRIVE_GAIN, -1.0, 1.0), "turn": clampf(out[1] * DRIVE_GAIN, -1.0, 1.0),
		"strafe": clampf(out[2] * DRIVE_GAIN, -1.0, 1.0), "intake": out[3] > -0.5, "shoot": out[4] > 0.0,
		"shot_speed": -1.0, "climb": 3 if out[5] > 0.0 else 0}
