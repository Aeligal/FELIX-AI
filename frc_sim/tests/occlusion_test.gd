## Checks labels.gd line_free against the robot as it is drawn (field_3d.gd: bumpers, a 0.37 m chassis, a narrow
## shooter tower at the rear), not a solid cylinder as tall as the robot: an AprilTag check (vision/check_tags.py)
## found tags in plain view over a nearby robot left out of the labels.
##   godot --headless --path frc_sim --script res://tests/occlusion_test.gd
extends SceneTree

const GameCore = preload("res://scripts/game_core.gd")
const Labels = preload("res://scripts/vision/labels.gd")

var fails := 0


func _check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	var core = GameCore.new()
	core.reset(3)
	for k in core.robots.size():
		core.robots[k].pos = Vector2(15.5, 0.6 + k * 1.3)   # out of the way
	var cam := {"pos": Vector2(5.0, 2.0), "h": 0.42, "yaw": 0.0}
	var o = core.robots[1]
	o.heading = PI                     # faces the camera: its shooter tower is on the far side, in the middle
	# a robot 1 m ahead, 0.32 m off the line of sight: inside the old cylinder, beside the tower, below the ray
	o.pos = cam.pos + Vector2(1.0, 0.32)
	_check(Labels.line_free(core, cam, cam.pos + Vector2(4.0, 0.0), 0.8, -1, 0), "ray over the chassis, beside the tower: free")
	_check(not Labels.line_free(core, cam, cam.pos + Vector2(4.0, 0.0), 0.05, -1, 0), "ray down to the carpet through the chassis: blocked")
	o.pos = cam.pos + Vector2(1.0, 0.0)
	_check(not Labels.line_free(core, cam, cam.pos + Vector2(4.0, 0.0), 0.8, -1, 0), "ray through the shooter tower: blocked")
	_check(Labels.line_free(core, cam, cam.pos + Vector2(4.0, 0.0), 0.8, 1, 0), "the robot being labelled does not hide itself")
	o.pos = cam.pos + Vector2(1.0, 0.6)
	_check(Labels.line_free(core, cam, cam.pos + Vector2(4.0, 0.0), 0.05, -1, 0), "robot beside the ray: free")
	print("occlusion_test: ", "PASS" if fails == 0 else "%d FAIL" % fails)
	quit(1 if fails else 0)
