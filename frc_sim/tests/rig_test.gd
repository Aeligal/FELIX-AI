## A robot with its own camera rig and an intake at the back (robot profile "layout"):
##   godot --headless --path frc_sim --script res://tests/rig_test.gd
extends SceneTree

const GameCore = preload("res://scripts/game_core.gd")
const FelixObs = preload("res://scripts/felix_obs.gd")
const FelixPilot = preload("res://scripts/felix_pilot.gd")
const Spec = preload("res://scripts/vision/camera_spec.gd")
const Fuel = preload("res://scripts/fuel.gd")

# A test rig (not a real robot's numbers): a camera tilted up at the front for tags, one low at the back for balls.
const LAYOUT := {"intake_back": true, "cameras": [
	{"name": "front", "sees": ["tags", "robots"], "mount_forward": 0.3, "mount_yaw_deg": 0.0, "mount_height": 0.45, "pitch_deg": -25.0},
	{"name": "back", "sees": ["balls", "robots"], "focal_px": 350.0, "mount_forward": -0.4, "mount_side": 0.1, "mount_yaw_deg": 180.0,
		"mount_height": 0.5, "pitch_deg": 1.5}]}

var fails := 0


func _check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


## Only ball i stays on the floor, at robot 0's position + `rel` (field frame); the rest go into the pool.
func _one_ball(core, rel: Vector2) -> void:
	var r = core.robots[0]
	for i in core.fuel.n:
		if core.fuel.state[i] == Fuel.FLOOR:
			core.fuel.pos[i] = Vector2(-50, -50)
	var k := 0
	while core.fuel.state[k] != Fuel.FLOOR:
		k += 1
	core.fuel.pos[k] = r.pos + rel


func _initialize() -> void:
	var base_focal: float = Spec.FOCAL
	var core := GameCore.new()
	core.reset(7000011)
	var r = core.robots[0]
	r.apply_profile({"layout": LAYOUT})
	_check(r.intake_back and r.cameras.size() == 2, "profile layout gives the robot its intake side and cameras")

	# Intake at the back: a ball just behind the rear bumper is in the mouth, one in front is not.
	var back: Vector2 = r.pos - r.forward_dir() * (r.half_size + 0.05)
	var front: Vector2 = r.pos + r.forward_dir() * (r.half_size + 0.05)
	_check(r.intake_rect_contains(back) and not r.intake_rect_contains(front), "intake mouth is behind the rear bumper")

	# Cameras: a ball 3 m behind the robot is seen (back camera), one 4 m in front is not (the front camera
	# is tilted up but still sees the floor there; it does not report balls).
	var fo := FelixObs.new()
	fo.reset(core, 0)
	_one_ball(core, -r.forward_dir() * 3.0)
	fo.observe(core)
	_check(fo.nearest_ball != Vector2.INF and fo.nearest_ball.distance_to(r.pos - r.forward_dir() * 3.0) < 0.6,
		"ball behind the robot is seen by the back camera")
	_one_ball(core, r.forward_dir() * 4.0)
	fo.vision.model.reset()
	fo.observe(core)
	_check(fo.nearest_ball == Vector2.INF, "ball in front is not reported (the front camera only reports tags and robots)")

	# A robot without a rig still uses the default camera after a rig robot looked.
	var fo1 := FelixObs.new()
	fo1.reset(core, 1)
	fo1.observe(core)
	_check(is_equal_approx(Spec.FOCAL, base_focal) or core.robots[1].cameras.is_empty() and fo1.vision.last.cam.yaw == core.robots[1].heading,
		"a robot without a rig looks through the default camera")

	# Collecting with the intake at the back: the pilot turns its back to the ball.
	var p := FelixPilot.new()
	p.setup(core, 0)
	fo.pilot = p
	_one_ball(core, r.forward_dir() * 3.0)
	fo.nearest_ball = r.pos + r.forward_dir() * 3.0
	p.behaviour = FelixPilot.COLLECT
	p.since = 0.0
	for k in 40:
		var cmd: Dictionary = p.command(core, fo)
		core.step([cmd, {}, {}, {}, {}, {}])
	var to_ball: Vector2 = (r.pos + r.forward_dir() * 3.0) - r.pos
	_check(r.forward_dir().dot(Vector2.from_angle(r.heading)) > 0.99 and Vector2.from_angle(r.heading + PI).dot((fo.nearest_ball - r.pos).normalized()) > 0.7,
		"collecting robot points its intake (back) at the ball")

	print("rig_test: %d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
