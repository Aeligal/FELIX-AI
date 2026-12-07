## Checks labels_v2.gd: an item straight ahead is labelled in the middle of the frame with its class, colour and size,
## an item behind the camera or hidden behind a HUB is not, and v1's balls / robots come through as sphere / robot.
##   godot --headless --path frc_sim --script res://tests/labels_v2_test.gd
extends SceneTree

const GameCore = preload("res://scripts/game_core.gd")
const LabelsV2 = preload("res://scripts/vision/labels_v2.gd")
const Spec = preload("res://scripts/vision/camera_spec.gd")
const Rules = preload("res://scripts/rules.gd")

var fails := 0


func _check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	var core = GameCore.new()
	core.reset(3)
	var r = core.robots[0]
	r.pos = Vector2(5.0, 2.0)
	r.heading = 0.0
	for k in core.robots.size():
		if k > 0:
			core.robots[k].pos = Vector2(15.5, 0.6 + k * 1.3)   # far away, out of the way
	var cam := Spec.pose(r)
	var ahead := {"shape": 1, "pos": cam.pos + Vector2(2.5, 0.0), "z": 0.0, "size": 0.3, "color": Color(1, 0.5, 0), "yaw": 0.0}
	var o := LabelsV2.item_truth(core, 0, cam, ahead)
	_check(not o.is_empty(), "item 2.5 m ahead is visible")
	if not o.is_empty():
		var cx: float = (o.box[0] + o.box[2]) / 2.0
		_check(absf(cx - Spec.W / 2.0) < 2.0, "centred horizontally (cx %.1f)" % cx)
		_check(o.cls == 1 and absf(o.size - 0.3) < 1e-6 and absf(o.color[0] - Color(1, 0.5, 0).h) < 1e-6, "class, size, colour")
		_check(absf(o.range - 2.5) < 0.01, "range %.2f" % o.range)
	var behind := ahead.duplicate()
	behind.pos = cam.pos - Vector2(2.5, 0.0)
	_check(LabelsV2.item_truth(core, 0, cam, behind).is_empty(), "item behind the camera is not labelled")
	# An item on the far side of the blue HUB, seen through it: hidden.
	var hub: Vector2 = Rules.hub_center("blue")
	r.pos = hub - Vector2(2.5, 0.0)
	r.heading = 0.0
	cam = Spec.pose(r)
	var hidden := ahead.duplicate()
	hidden.pos = hub + Vector2(1.5, 0.0)
	_check(LabelsV2.item_truth(core, 0, cam, hidden).is_empty(), "item behind the HUB is hidden")
	# v1 objects come through with v2 classes.
	var t: Dictionary = LabelsV2.frame_truth(core, 0, [])
	var ok := true
	for ob in t.objects:
		if not (ob.cls == 0 or ob.cls == LabelsV2.ROBOT_BLUE or ob.cls == LabelsV2.ROBOT_RED) or not ob.has("color") or not ob.has("size"):
			ok = false
	_check(ok, "balls -> sphere, robots -> robot_blue / robot_red, with colour and size")
	_check(t.objects.any(func(x): return x.cls == 0), "some balls in view near the HUB")
	print("labels_v2_test: %d failed" % fails)
	quit(1 if fails > 0 else 0)
