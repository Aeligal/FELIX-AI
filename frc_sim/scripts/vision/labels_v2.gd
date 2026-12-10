## Camera model v2 ground truth: common items as SHAPE + COLOUR + SIZE (vision/COMMON_ITEMS_PLAN.md), so a new game
## needs a config line ("game piece = sphere, yellow, 0.15 m"), not a new class. v1 (labels.gd) is unchanged; this file
## reuses its projection and occlusion maths.
##
## An item (spawned by the scene, step 2): {shape (index in SHAPES), pos: Vector2 (field), z: float (bottom height),
## size: float (m), color: Color, yaw: float}. What `size` means per shape and its bounding box (length, width, height):
##   sphere  diameter                 (s, s, s)
##   cone    base diameter, upright   (s, s, 1.2 s)
##   box     edge (cube)              (s, s, s)
##   ring    outer diameter, flat     (s, s, 0.2 s)
##   pipe    length, lying along yaw  (s, 0.36 s, 0.36 s)
## The game's own balls (core.fuel) are labelled as yellow spheres, robots as robot_blue / robot_red.
extends RefCounted

const Rules = preload("res://scripts/rules.gd")
const Piece = preload("res://scripts/piece.gd")
const Fuel = preload("res://scripts/fuel.gd")
const Spec = preload("res://scripts/vision/camera_spec.gd")
const Labels = preload("res://scripts/vision/labels.gd")

const SHAPES := ["sphere", "cone", "box", "ring", "pipe"]
const CLASSES := ["sphere", "cone", "box", "ring", "pipe", "robot_blue", "robot_red"]
const ROBOT_BLUE := 5
const ROBOT_RED := 6
const FUEL_COLOR := Color(1.0, 0.85, 0.05)        # field_3d.gd's FUEL material
const DIMS := [Vector3(1, 1, 1), Vector3(1, 1, 1.2), Vector3(1, 1, 1), Vector3(1, 1, 0.2), Vector3(1, 0.36, 0.36)]


## Bounding-box dimensions (length along yaw, width, height) of an item, in metres.
static func dims(shape: int, size: float) -> Vector3:
	return DIMS[shape] * size


## The 8 corners of an item's bounding box as field points (x, y, h).
static func item_corners(it: Dictionary) -> Array[Vector3]:
	var d := dims(it.shape, it.size)
	var f := Vector2(cos(it.yaw), sin(it.yaw))
	var rt := Vector2(-f.y, f.x)
	var out: Array[Vector3] = []
	for a in [-0.5, 0.5]:
		for b in [-0.5, 0.5]:
			for h in [0.0, d.z]:
				var p: Vector2 = it.pos + f * d.x * a + rt * d.y * b
				out.append(Vector3(p.x, p.y, it.z + h))
	return out


static func _hsv(c: Color) -> Array:
	return [c.h, c.s, c.v]


## Everything the camera of robot i can see, v2 classes: {"objects": [...], "tags": [...]}.
##   object: cls (index in CLASSES), box (clipped px), full (px^2), range (m), tx, ty (deg), rel_heading (robots),
##           color [h, s, v] 0..1 (items), size (m; robots: bumper width), vel, rel_pos, id (robot index, else -1)
static func frame_truth(core, i: int, items: Array = [], min_px := 2.0) -> Dictionary:
	var v1: Dictionary = Labels.frame_truth(core, i, min_px)
	var cam := Spec.pose(core.robots[i])
	var objects: Array = []
	for o in v1.objects:
		var n: Dictionary = o.duplicate()
		if o.cls == 0:
			n.cls = Piece.SHAPE
			n.color = _hsv(Piece.COLOR)
			n.size = Piece.DIAMETER
		else:
			n.cls = ROBOT_BLUE if o.cls == 1 else ROBOT_RED
			n.color = [0.0, 0.0, 0.0]
			n.size = 2.0 * core.robots[o.id].half_size
		objects.append(n)
	for it in items:
		var o := item_truth(core, i, cam, it, min_px)
		if not o.is_empty():
			objects.append(o)
	return {"objects": objects, "tags": v1.tags}


## One item's label for camera `cam` of robot i, or {} when it is out of view, too small, cut off or hidden.
static func item_truth(core, i: int, cam: Dictionary, it: Dictionary, min_px := 2.0) -> Dictionary:
	var d := dims(it.shape, it.size)
	var mid := Vector3(it.pos.x, it.pos.y, it.z + d.z * 0.5)
	var rng: float = cam.pos.distance_to(it.pos)
	if rng > Spec.MAX_RANGE or rng < 0.15:
		return {}
	var full := Labels._bbox(cam, item_corners(it))
	if full.is_empty():
		return {}
	var box := Labels._clip(full)
	if box.is_empty():
		return {}
	var fa: float = (full[2] - full[0]) * (full[3] - full[1])
	if (box[2] - box[0]) * (box[3] - box[1]) < 0.4 * fa or (box[2] - box[0]) < min_px or (box[3] - box[1]) < min_px:
		return {}
	if not Labels.line_free(core, cam, it.pos, mid.z, -1, i):
		return {}
	var tt := Spec.tx_ty(cam, mid)
	return {"cls": it.shape, "box": box, "full": fa, "range": rng, "tx": tt.x, "ty": tt.y, "rel_heading": 0.0,
		"color": _hsv(it.color), "size": it.size, "vel": [0.0, 0.0], "id": -1, "rel_pos": Labels._rel(cam, it.pos)}
