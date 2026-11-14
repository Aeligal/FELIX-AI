## Observation version 4 (rear rays + memory):
##   godot --headless --path felix_sim --script res://tests/obs_v4_test.gd
extends SceneTree

const MazeGenerator = preload("res://scripts/maze_generator.gd")
const Config = preload("res://scripts/config.gd")

var checks := 0
var fails := 0


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	var c = MazeGenerator.generate(7, 2, "moving").core
	c.obs_version = 4
	c.guide = "sensed"
	var obs: Array = c.reset(7)
	_check(obs.size() == 58 and c.obs_size() == 58, "58 values (got %d)" % obs.size())
	# At the start every memory slot holds the current readings.
	var now: Array = obs.slice(0, 7) + obs.slice(23, 26) + [obs[10]] + obs.slice(18, 23)
	_check(obs.slice(26, 42) == now and obs.slice(42, 58) == now, "memory starts as the current readings")
	var history: Array = [now]
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	var all_in_range := true
	for k in 80:
		var res: Dictionary = c.step(rng.randf_range(-0.3, 0.6), rng.randf_range(-1, 1))
		if res.done or res.truncated:
			break
		obs = res.obs
		history.append(obs.slice(0, 7) + obs.slice(23, 26) + [obs[10]] + obs.slice(18, 23))
		var n := history.size() - 1
		_check(obs.slice(26, 42) == history[maxi(0, n - 20)], "slot 1 = readings 1 s ago (step %d)" % n)
		_check(obs.slice(42, 58) == history[maxi(0, n - 60)], "slot 2 = readings 3 s ago (step %d)" % n)
		for v in obs.slice(23, 26):
			all_in_range = all_in_range and v >= 0.0 and v <= 1.0
	_check(all_in_range, "rear rays within 0..1")
	# The 180 degree rear ray equals a ray cast straight behind.
	var behind: float = c.cast_ray(c.pos, c.heading + PI, Config.RAY_MAX_CELLS * Config.CELL_SIZE) / (Config.RAY_MAX_CELLS * Config.CELL_SIZE)
	_check(absf(c.build_observation()[24] - behind) < 1e-6, "rear ray 2 looks straight back")
	# Look-ahead: save / load restores the memory.
	var st: Dictionary = c.save_state()
	var before: Array = c.build_observation()
	c.step(0.5, 0.3)
	c.load_state(st)
	_check(c.build_observation().slice(10) == before.slice(10), "save/load keeps the memory and rear rays")
	# Version 3 is unchanged: 23 values, the same as the first 23 of version 4 in the same state.
	var c3 = MazeGenerator.generate(7, 2, "moving").core
	c3.obs_version = 3
	c3.guide = "sensed"
	var o3: Array = c3.reset(7)
	var c4 = MazeGenerator.generate(7, 2, "moving").core
	c4.obs_version = 4
	c4.guide = "sensed"
	var o4: Array = c4.reset(7)
	_check(o3.size() == 23 and o4.slice(0, 23) == o3, "version 3 = first 23 values of version 4")
	print("== %d checks, %d failures ==" % [checks, fails])
	quit(1 if fails > 0 else 0)
