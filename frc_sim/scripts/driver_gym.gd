## F.E.L.I.X. DRIVER practice world: robot 0 driven to random goals (by the coded teacher or a net) while five other
## robots wander, random robot specs every episode, drive only (no FUEL). One object per thread: trainers run many.
## Used by tests/driver_demos.gd (record / eval) and tests/driver_es.gd (stage 5 training).
extends RefCounted

const GameCore = preload("res://scripts/game_core.gd")
const BotBrain = preload("res://scripts/bot_brain.gd")
const DriverObs = preload("res://scripts/driver_obs.gd")
const Rules = preload("res://scripts/rules.gd")
const Field = preload("res://scripts/field.gd")

const MAX_GOAL_S := 25.0
const REACH := 0.2
const RECORD_EVERY := 2          # ticks (50 Hz) between recorded samples
const AIM := deg_to_rad(4.0)     # robot.gd aim_tolerance: the fixed shooter fires only this well aimed
const STOP_SPEED := 0.25         # robot.gd shoot_max_speed
const DWELL_TICKS := 25          # after reaching: keep holding (and recording) 0.5 s, so it learns to stay put
const FIELD := Vector2(Rules.FIELD_LENGTH, Rules.FIELD_WIDTH)

var rng := RandomNumberGenerator.new()      # robot 0: specs, goals, who drives
var rng_o := RandomNumberGenerator.new()    # the other robots
var core
var rects: Array[Rect2] = []
var navs: Array = []
var other_goal: Array = []
var other_t: Array = []
# results
var n_goals := 0
var n_reached := 0
var sum_time := 0.0
var contact_ticks := 0
var samples := 0


## Training score per goal (higher = better): minus seconds to the goal (a missed goal counts MAX_GOAL_S) minus 5x the
## seconds in contact with walls, field elements or robots.
func score() -> float:
	var contact_s: float = contact_ticks * GameCore.DT
	return -(sum_time + (n_goals - n_reached) * MAX_GOAL_S + 5.0 * contact_s) / maxi(n_goals, 1)


func _free_point(r: RandomNumberGenerator, rad: float, placed: Array, lo := 0.0, hi := INF, from := Vector2.INF) -> Vector2:
	for _k in 80:
		var p := Vector2(r.randf_range(rad + 0.1, FIELD.x - rad - 0.1), r.randf_range(rad + 0.1, FIELD.y - rad - 0.1))
		if Field.push_out(p, rad + 0.1, rects)[1] != Vector2.ZERO:
			continue
		if from != Vector2.INF and (p.distance_to(from) < lo or p.distance_to(from) > hi):
			continue
		var ok := true
		for q in placed:
			if q.pos.distance_to(p) < rad + q.radius() + 0.3:
				ok = false
		if ok:
			return p
	return from if from != Vector2.INF else Vector2(FIELD.x / 2.0, FIELD.y / 2.0)


func _setup(seed: int) -> void:
	rng.seed = seed
	rng_o.seed = seed * 31 + 7
	core = GameCore.new()
	core.reset(seed, 0)
	for r in core.robots:
		r.max_speed = rng.randf_range(2.5, 5.0)
		r.max_accel = rng.randf_range(4.0, 12.0)
		r.max_turn = rng.randf_range(3.0, 8.0)
		r.half_size = rng.randf_range(0.33, 0.48)
	rects = core.field.robot_obstacles(core.robots[0].height)
	var placed: Array = []
	for r in core.robots:
		r.pos = _free_point(rng_o, r.radius(), placed)
		r.heading = rng_o.randf_range(-PI, PI)
		r.vel = Vector2.ZERO
		placed.append(r)
	navs = []
	other_goal = []
	other_t = []
	for i in core.robots.size():
		var nb := BotBrain.new()
		nb.setup(core, i)
		nb.avoid_robots = true
		navs.append(nb)
		other_goal.append(Vector2.INF)
		other_t.append(0.0)


func episode(seed: int, goals_n: int, net, beta: float, out: FileAccess) -> void:
	_setup(seed)
	var r0 = core.robots[0]
	for _g in goals_n:
		var goal := _free_point(rng, r0.radius(), [], 1.0, 9.0, r0.pos)
		var face := Vector2.INF if rng.randf() < 0.3 else Vector2(rng.randf_range(0.0, FIELD.x), rng.randf_range(0.0, FIELD.y))
		var net_drives: bool = net != null and rng.randf() < beta
		n_goals += 1
		var tick := 0
		var reached := false
		var dwell := 0
		while tick * core.DT < MAX_GOAL_S:
			var cmds: Array = []
			cmds.resize(core.robots.size())
			for i in range(1, core.robots.size()):
				cmds[i] = _other(i)
			var nav = navs[0]
			nav._set_goal(goal, "drive")
			var t_out: Dictionary = nav._steer(core, r0, face, {"forward": 0.0, "turn": 0.0, "strafe": 0.0})
			var teacher := PackedFloat32Array([t_out.forward, t_out.strafe, t_out.turn])
			var wp := goal
			for p in nav._path:
				if p.distance_to(r0.pos) > 0.8:
					wp = p
					break
			var obs := DriverObs.build(r0, goal, wp, face, rects, core.robots, FIELD)
			var act: PackedFloat32Array = net.forward(obs) if net_drives else teacher
			if out != null and tick % RECORD_EVERY == 0:
				var line := PackedStringArray()
				for v in obs:
					line.append("%.4f" % v)
				for v in teacher:
					line.append("%.4f" % clampf(v, -1.0, 1.0))
				out.store_line(" ".join(line))
				samples += 1
			cmds[0] = {"forward": act[0], "strafe": act[1], "turn": act[2]}
			_step(cmds)
			tick += 1
			if _touching(r0):
				contact_ticks += 1
			# Reached = what a fixed shooter needs to fire: aimed within 4 deg and nearly stopped.
			var aligned: bool = face == Vector2.INF or absf(angle_difference(r0.heading, (face - r0.pos).angle())) < AIM
			if not reached and r0.pos.distance_to(goal) < REACH and r0.vel.length() < STOP_SPEED and aligned:
				reached = true
				n_reached += 1
				sum_time += tick * core.DT
				dwell = DWELL_TICKS
			if reached:
				dwell -= 1
				if dwell <= 0:
					break


func _other(i: int) -> Dictionary:
	var r = core.robots[i]
	other_t[i] += core.DT
	if other_goal[i] == Vector2.INF or r.pos.distance_to(other_goal[i]) < 0.3 or other_t[i] > 10.0:
		other_goal[i] = _free_point(rng_o, r.radius(), [], 2.0, 10.0, r.pos)
		other_t[i] = 0.0
	navs[i]._set_goal(other_goal[i], "drive")
	var o: Dictionary = navs[i]._steer(core, r, Vector2.INF, {"forward": 0.0, "turn": 0.0, "strafe": 0.0})
	return {"forward": o.forward, "strafe": o.strafe, "turn": o.turn}


func _step(cmds: Array) -> void:
	for i in core.robots.size():
		var c: Dictionary = cmds[i]
		core.robots[i].drive(core.DT, c.forward, c.turn, c.strafe, core.field)
	var rs: Array = core.robots
	for i in rs.size():
		for j in range(i + 1, rs.size()):
			var d: Vector2 = rs[i].pos - rs[j].pos
			var l := d.length()
			var m: float = rs[i].radius() + rs[j].radius()
			if l < m and l > 1e-6:
				var n := d / l
				rs[i].pos += n * (m - l) / 2.0
				rs[j].pos -= n * (m - l) / 2.0
				var vr: float = (rs[i].vel - rs[j].vel).dot(n)
				if vr < 0.0:
					rs[i].vel -= n * vr * 0.5
					rs[j].vel += n * vr * 0.5
	core.t += core.DT


## Robot 0 touches a wall, a field element or another robot.
func _touching(r) -> bool:
	if Field.push_out(r.pos, r.radius() + 0.01, rects)[1] != Vector2.ZERO:
		return true
	for q in core.robots:
		if q != r and q.pos.distance_to(r.pos) < r.radius() + q.radius() + 0.01:
			return true
	return false


# --- Step by step, for reinforcement learning (tests/driver_server.gd <-> felix_driver_ppo) ----------------------
# Reward per decision: + metres gained towards the goal, + 0.3 x radians gained towards the face point, - 1 per second,
# - 5 per second in contact; + 2 when reached (aimed < 4 deg, < 0.25 m/s), - 5 at a 25 s timeout. A goal or a timeout
# ends the "episode"; the world keeps going with its next goal (RL_GOALS per world, then a new world).
const RL_TICKS := 2              # physics ticks per decision: 25 decisions per second
const RL_GOALS := 4
var rl_goal := Vector2.INF
var rl_face := Vector2.INF
var rl_goals_left := 0
var rl_t := 0.0
var rl_seed := 0
var _rl_d := 0.0
var _rl_err := 0.0


## New world from seed, with its first goal. Returns the first observation.
func rl_reset(seed: int) -> PackedFloat32Array:
	rl_seed = seed
	_setup(seed)
	rl_goals_left = RL_GOALS
	_rl_new_goal()
	return _rl_obs()


## One decision held for RL_TICKS ticks. Returns [next obs, reward, event (0 none, 1 goal, 2 timeout), contact ticks,
## seconds on this goal, 1 if this event finished the world's last goal].
func rl_step(act: PackedFloat32Array) -> Array:
	var r0 = core.robots[0]
	var contact := 0
	for _k in RL_TICKS:
		var cmds: Array = []
		cmds.resize(core.robots.size())
		for i in range(1, core.robots.size()):
			cmds[i] = _other(i)
		navs[0]._set_goal(rl_goal, "drive")
		navs[0]._steer(core, r0, rl_face, {"forward": 0.0, "turn": 0.0, "strafe": 0.0})   # keeps the route planned
		cmds[0] = {"forward": act[0], "strafe": act[1], "turn": act[2]}
		_step(cmds)
		rl_t += core.DT
		if _touching(r0):
			contact += 1
	var d: float = r0.pos.distance_to(rl_goal)
	var err := _face_err(r0)
	var reward: float = (_rl_d - d) + 0.3 * (_rl_err - err) - RL_TICKS * core.DT - 5.0 * contact * core.DT
	_rl_d = d
	_rl_err = err
	var event := 0
	if d < REACH and r0.vel.length() < STOP_SPEED and (rl_face == Vector2.INF or err < AIM):
		event = 1
		reward += 2.0
	elif rl_t >= MAX_GOAL_S:
		event = 2
		reward -= 5.0
	var t_goal := rl_t
	var world_done := 0
	if event != 0:
		if rl_goals_left > 0:
			_rl_new_goal()
		else:
			world_done = 1
			rl_reset(rl_seed + 7919)
	return [_rl_obs(), reward, event, contact, t_goal, world_done]


func _rl_new_goal() -> void:
	var r0 = core.robots[0]
	rl_goal = _free_point(rng, r0.radius(), [], 1.0, 9.0, r0.pos)
	rl_face = Vector2.INF if rng.randf() < 0.3 else Vector2(rng.randf_range(0.0, FIELD.x), rng.randf_range(0.0, FIELD.y))
	rl_goals_left -= 1
	rl_t = 0.0
	navs[0]._set_goal(rl_goal, "drive")
	navs[0]._steer(core, r0, rl_face, {"forward": 0.0, "turn": 0.0, "strafe": 0.0})   # plans the first route
	_rl_d = r0.pos.distance_to(rl_goal)
	_rl_err = _face_err(r0)


func _face_err(r) -> float:
	return 0.0 if rl_face == Vector2.INF else absf(angle_difference(r.heading, (rl_face - r.pos).angle()))


func _rl_obs() -> PackedFloat32Array:
	var r0 = core.robots[0]
	var wp := rl_goal
	for p in navs[0]._path:
		if p.distance_to(r0.pos) > 0.8:
			wp = p
			break
	return DriverObs.build(r0, rl_goal, wp, rl_face, rects, core.robots, FIELD)
