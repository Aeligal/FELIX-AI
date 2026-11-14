## Observation version 5 (two-layer memory) and the predictive working memory (object_tracker.gd):
##   godot --headless --path felix_sim --script res://tests/memory_v5_test.gd
extends SceneTree

const MazeGenerator = preload("res://scripts/maze_generator.gd")
const Config = preload("res://scripts/config.gd")
const ObjectTracker = preload("res://scripts/object_tracker.gd")

var checks := 0
var fails := 0


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	_tracker_alone()
	_observation()
	_planner()
	print("memory_v5_test: %d checks, %d failed" % [checks, fails])
	quit(1 if fails > 0 else 0)


## A thing patrolling between x = 100 and x = 260 at 2 px per step, seen every step.
func _tracker_alone() -> void:
	var tr = ObjectTracker.new()
	var size := Vector2(32, 16)
	var x := 100.0
	var v := 2.0
	var conf_at := {}
	for s in 400:
		x += v
		if x >= 260.0 or x <= 100.0:
			v = -v
		tr.update(s, [Rect2(Vector2(x, 200) - size * 0.5, size)], [], null)
		conf_at[s] = tr.tracks[0].conf if tr.tracks.size() == 1 else -1.0
	_check(tr.tracks.size() == 1, "one track for one thing (got %d)" % tr.tracks.size())
	var t = tr.tracks[0]
	_check(absf(absf(t.vel.x) - 2.0) < 0.05 and absf(t.vel.y) < 0.05, "velocity 2 px/step (got %s)" % t.vel)
	_check(absf(t.hi.x - 260.0) < 3.0 and absf(t.lo.x - 100.0) < 3.0, "learned the patrol ends 100..260 (got %.1f..%.1f)" % [t.lo.x, t.hi.x])
	_check(conf_at[399] > 0.6, "confident in a patrol it has watched (%.2f)" % conf_at[399])
	_check(conf_at[399] > conf_at[30], "confidence grows with its record (%.2f -> %.2f)" % [conf_at[30], conf_at[399]])
	# Every prediction stays inside the learned ends (it predicts the reversal).
	var inside := true
	for c in t.future:
		inside = inside and c.x <= 260.5 and c.x >= 99.5
	_check(inside, "predictions bounce at the learned ends")
	# Out of sight: the track keeps moving on its prediction, confidence fades, forgotten after 6 s.
	var c0: Vector2 = t.center
	var conf0: float = t.conf
	tr.update(400, [], [], null)
	tr.update(401, [], [], null)
	_check(tr.tracks.size() == 1 and tr.tracks[0].center.distance_to(c0) > 3.0, "unseen: dead reckoning moves it")
	_check(tr.tracks[0].conf < conf0, "unseen: confidence fades")
	for s in range(402, 402 + ObjectTracker.HORIZON_STEPS):
		tr.update(s, [], [], null)
	_check(tr.tracks.is_empty(), "forgotten after 6 s out of sight")
	# A ray through the predicted spot that sees nothing: forgotten after MISS_LIMIT such steps.
	var tr2 = ObjectTracker.new()
	for s in 20:
		tr2.update(s, [Rect2(Vector2(300, 300), size)], [], null)
	var ray := [Vector2(316, 250), Vector2(0, 1), 200.0]   # straight down through the box
	for s in range(20, 20 + ObjectTracker.MISS_LIMIT):
		tr2.update(s, [], [ray], null)
	_check(tr2.tracks.is_empty(), "seen empty %d times: forgotten" % ObjectTracker.MISS_LIMIT)
	# Random direction changes: lower confidence than the patrol.
	var tr3 = ObjectTracker.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var p := Vector2(300, 300)
	var d := Vector2.from_angle(rng.randf() * TAU) * 2.0
	for s in 400:
		if s % 25 == 0:
			d = Vector2.from_angle(rng.randf() * TAU) * 2.0
		p += d
		p = p.clamp(Vector2(150, 150), Vector2(450, 450))
		tr3.update(s, [Rect2(p - size * 0.5, size)], [], null)
	_check(tr3.tracks.size() == 1 and tr3.tracks[0].conf < conf_at[399], "random turns: less confident than a patrol (%.2f < %.2f)" % [tr3.tracks[0].conf, conf_at[399]])
	# save / load
	var st: Dictionary = tr3.save_state()
	var cc: Vector2 = tr3.tracks[0].center
	tr3.update(400, [], [], null)
	tr3.load_state(st)
	_check(tr3.tracks[0].center == cc and tr3.step == 399, "save/load restores the tracks")


func _observation() -> void:
	var c = MazeGenerator.generate(7, 2, "moving").core
	c.obs_version = 5
	c.action_size = 3
	c.guide = "sensed"
	var obs: Array = c.reset(7)
	_check(obs.size() == 112 and c.obs_size() == 112, "112 values (got %d)" % obs.size())
	_check(c.smap.tracker != null, "version 5 plans with the working memory (auto planner)")
	# The first 58 values are version 4's.
	var c4 = MazeGenerator.generate(7, 2, "moving").core
	c4.obs_version = 4
	c4.action_size = 3
	c4.guide = "sensed"
	c4.planner = "tracked"   # same route as version 5 so the guide values agree
	var o4: Array = c4.reset(7)
	_check(o4 == obs.slice(0, 58), "values 0-57 = version 4")
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var poses: Array = [[c.pos, c.heading]]
	var in_range := true
	var tracked := false
	var n := 0
	for k in 120:
		var a := [rng.randf_range(-0.2, 0.7), rng.randf_range(-1, 1), rng.randf_range(-1, 1)]
		var r: Dictionary = c.step(a[0], a[1], a[2])
		var r4: Dictionary = c4.step(a[0], a[1], a[2])
		if r.done or r.truncated:
			break
		obs = r.obs
		n += 1
		poses.append([c.pos, c.heading])
		_check(r4.obs == obs.slice(0, 58), "values 0-57 = version 4 (step %d)" % n)
		for v in obs:
			in_range = in_range and v >= -1.0001 and v <= 1.0001
		_check(absf(obs[59] - a[1]) < 1e-6, "turn command now (step %d)" % n)
		# History at 0.5 s: where the robot was, in today's frame.
		var then: Array = poses[maxi(0, n - 10)]
		var rel: Vector2 = then[0] - c.pos
		var fwd := Vector2(cos(c.heading), sin(c.heading))
		var exp_f := clampf(rel.dot(fwd) / Config.HISTORY_SCALE_PX, -1.0, 1.0)
		_check(absf(obs[60] - exp_f) < 1e-5, "0.5 s ago: position ahead (step %d: %.4f vs %.4f)" % [n, obs[60], exp_f])
		_check(absf(obs[62] - angle_difference(c.heading, then[1]) / PI) < 1e-5, "0.5 s ago: heading change (step %d)" % n)
		if obs[88] == 1.0:
			tracked = true
			_check(obs[89] >= 0.0 and obs[89] <= 1.0, "confidence 0..1")
	_check(in_range, "all values within -1..1")
	_check(tracked, "a moving wall was tracked during the drive")
	# Determinism and save/load.
	var st: Dictionary = c.save_state()
	var before: Array = c.build_observation()
	c.step(0.5, 0.3, 0.2)
	c.load_state(st)
	_check(c.build_observation().slice(10) == before.slice(10), "save/load restores the version 5 memory values")


## The memory planner finds routes and never plans through a thing seen right now.
func _planner() -> void:
	var ok := 0
	var tried := 0
	for seed in range(1, 9):
		var c = MazeGenerator.generate(seed, 3, "moving").core
		c.obs_version = 5
		c.action_size = 3
		c.guide = "sensed"
		c.reset(seed)
		for k in 60:
			var r: Dictionary = c.step(0.4, 0.0, 0.0)
			if r.done or r.truncated:
				break
		tried += 1
		if not c.smap.path.is_empty():
			ok += 1
	_check(ok == tried, "memory planner has a route in every maze (%d of %d)" % [ok, tried])
