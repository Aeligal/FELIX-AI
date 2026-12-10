## Checks random_robot.gd (FELIX_ROBOT=random: F.E.L.I.X. gets a different robot every match, so it stays flexible
## until the team's real robot exists) and that F.E.L.I.X. observes the robot it got.
##   godot --headless --path frc_sim --script res://tests/random_robot_test.gd
extends SceneTree

const GameCore = preload("res://scripts/game_core.gd")
const RandomRobot = preload("res://scripts/random_robot.gd")
const FelixObs = preload("res://scripts/felix_obs.gd")

var fails := 0


func _check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	var speeds := {}
	var backs := 0
	var no_cams := 0
	var turrets := 0
	for s in 200:
		var rng := RandomNumberGenerator.new()
		rng.seed = s
		var p: Dictionary = RandomRobot.profile(rng)
		var r = load("res://scripts/robot.gd").new()
		r.apply_profile(p)
		speeds[snappedf(r.max_speed, 0.5)] = true
		_check(r.max_speed >= 3.5 and r.max_speed <= 5.2, "speed in range (%.2f)" % r.max_speed)
		_check(r.half_size >= 15.4 * 0.0254 and r.half_size <= 18.6 * 0.0254, "size in range")
		_check(r.capacity >= 15 and r.capacity <= 45 and r.climb_levels >= 0 and r.climb_levels <= 3, "capacity, climb")
		backs += 1 if r.intake_back else 0
		turrets += 1 if r.turret else 0
		if r.cameras.is_empty():
			no_cams += 1
		else:
			_check(r.cameras[-1].sees.has("balls"), "the ball camera is listed last (camera_spec stays on it)")
			var tags := false
			for c in r.cameras:
				tags = tags or c.sees.has("tags")
			_check(tags, "some camera reads tags")
	_check(speeds.size() >= 3, "speeds vary")
	_check(backs > 40 and backs < 110, "intake at the back about 35%% of robots (%d / 200)" % backs)
	_check(turrets > 30 and turrets < 90, "turret about 30%% (%d / 200)" % turrets)
	_check(no_cams > 30 and no_cams < 90, "default camera about 30%% (%d / 200)" % no_cams)
	var a: Dictionary = RandomRobot.profile(_rng(7))
	_check(a == RandomRobot.profile(_rng(7)), "same seed, same robot")
	# F.E.L.I.X. sees the robot it got
	var core = GameCore.new()
	core.reset(3)
	var r = core.robots[0]
	var fo = FelixObs.new()
	fo.reset(core, 0)
	var o1: Array = Array(fo.observe(core))
	r.max_speed = 3.5
	r.shot_rate = 2.0
	r.intake_back = true
	var o2: Array = Array(fo.observe(core))
	_check(o1.size() == FelixObs.OBS_SIZE and o2.size() == FelixObs.OBS_SIZE, "observation size")
	var at := FelixObs.BASE_SIZE + FelixObs.VISION_EXTRA   # the robot block comes after the vision extras
	var tail1 := o1.slice(at, at + FelixObs.ROBOT_EXTRA)
	var tail2 := o2.slice(at, at + FelixObs.ROBOT_EXTRA)
	_check(tail1 != tail2, "its specs are in its observation")
	print("random_robot_test: ", "PASS" if fails == 0 else "%d FAIL" % fails)
	quit(1 if fails else 0)


func _rng(s: int) -> RandomNumberGenerator:
	var g := RandomNumberGenerator.new()
	g.seed = s
	return g
