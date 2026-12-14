## The training connection and F.E.L.I.X.'s observation:
##   godot --headless --path frc_sim --script res://tests/ai_test.gd
extends SceneTree

const AiMatch = preload("res://scripts/ai_match.gd")
const FelixObs = preload("res://scripts/felix_obs.gd")
const GameCore = preload("res://scripts/game_core.gd")
const Rules = preload("res://scripts/rules.gd")

var checks := 0
var fails := 0


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	_protocol_match()
	_mirror()
	_routes()
	print("ai_test: %d checks, %d failed" % [checks, fails])
	quit(1 if fails > 0 else 0)


func _protocol_match() -> void:
	var m := AiMatch.new()
	var h = JSON.parse_string(m.handle('{"cmd":"hello"}'))
	_check(h.obs_size == FelixObs.OBS_SIZE and h.action_size == 20 and h.robots == 6, "hello sizes")
	var r = JSON.parse_string(m.handle('{"cmd":"reset","seed":4,"felix":[0,1,2,3,4,5]}'))
	_check(r.obs.size() == 6 and r.obs[0].size() == FelixObs.OBS_SIZE, "reset: 6 observations")
	var rng := RandomNumberGenerator.new()
	rng.seed = 1
	var steps := 0
	var bad := 0
	var t0 := Time.get_ticks_msec()
	var reply = r
	while true:
		var acts: Array = []
		for k in 6:
			acts.append([rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)])
		reply = JSON.parse_string(m.handle(JSON.stringify({"cmd": "step", "actions": acts})))
		steps += 1
		for o in reply.obs:
			for v in o:
				if not (is_finite(v) and absf(v) <= 1.5):
					bad += 1
		if reply.done:
			break
	var secs := (Time.get_ticks_msec() - t0) / 1000.0
	print("protocol match with random actions: %d steps, %.1f s, score %s" % [steps, secs, str(reply.result.score)])
	_check(steps == 800, "160 s at 5 decisions per second (%d)" % steps)
	_check(bad == 0, "every observation value finite and within -1.5..1.5 (%d bad)" % bad)
	_check(reply.result.robots.size() == 6 and reply.result.robots[0].has("fuel_points"), "per-robot results")
	var r3 = JSON.parse_string(m.handle('{"cmd":"reset","seed":4,"felix":[0,1,2]}'))
	_check(r3.obs.size() == 3, "3 F.E.L.I.X. robots vs scripted")
	_check(JSON.parse_string(m.handle('{"cmd":"step","actions":[[0,0,0,0,0,0,0]]}')).has("error"), "wrong action count is an error")


## Blue 1 and red 1 in mirrored places (everything else mirrored too): they see the same numbers, except the
## FUEL parts (the staging jitter is random) and the score/clock, which are the same anyway.
func _mirror() -> void:
	var c := GameCore.new()
	c.reset(8, 0)
	for i in 3:
		var b = c.robots[i]
		var r = c.robots[i + 3]
		b.pos = Vector2(2.0 + i * 3.0, 1.5 + i * 2.0)
		b.heading = 0.3 * (i + 1)
		r.pos = Vector2(Rules.FIELD_LENGTH, Rules.FIELD_WIDTH) - b.pos
		r.heading = wrapf(b.heading + PI, -PI, PI)
		r.capacity = b.capacity
	var ob := FelixObs.new()
	ob.reset(c, 0)
	var orr := FelixObs.new()
	orr.reset(c, 3)
	var x := ob.observe(c)
	var y := orr.observe(c)
	var worst := 0.0
	var at := -1
	for k in FelixObs.OBS_SIZE:
		if k >= 34 and k < 52:
			continue   # FUEL camera + memory
		if absf(x[k] - y[k]) > worst:
			worst = absf(x[k] - y[k])
			at = k
	_check(worst < 1e-4, "red sees the mirror of blue (worst value %d differs by %.5f)" % [at, worst])


## The known map: routes exist from everywhere drivable, and following them reaches the target.
func _routes() -> void:
	var c := GameCore.new()
	c.reset(9, 0)
	var km = c.known_map(c.robots[0])
	for t in ["shoot", "tower", "outpost", "depot", "neutral"]:
		var p := Vector2(12.0, 1.2)
		var r: Array = km.route(t, p)
		var start_d: float = r[1]
		var steps := 0
		while r[1] > 0.0 and steps < 400:
			p += r[0] * 0.1
			r = km.route(t, p)
			steps += 1
		_check(r[1] == 0.0, "following the %s route from (12, 1.2) reaches it (%.1f m, %d steps)" % [t, start_d, steps])
