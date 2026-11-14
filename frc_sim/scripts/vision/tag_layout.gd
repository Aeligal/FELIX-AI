## Where the AprilTags are (APPROXIMATE, see field_3d.gd): 12 per alliance, ids 1-12 blue and 13-24 red. Pure data, no nodes,
## so the 3D renderer, the label maker, the emulator and the pose solver share one layout.
extends RefCounted

const Rules = preload("res://scripts/rules.gd")
const SIZE := 6.5 * Rules.IN

static var _cache: Array = []


## [{id, pos: Vector3(x, y, h), normal: Vector2, corners: [Vector3 x4] (TL, TR, BR, BL seen from the front)}]
static func tags(field) -> Array:
	if not _cache.is_empty():
		return _cache
	for a in ["blue", "red"]:
		var base := 0 if a == "blue" else 12
		var hub: Rect2 = field.hubs[a]
		var c := hub.get_center()
		var hs := hub.size.x / 2.0
		var k := 1
		for face in [Vector2.RIGHT, Vector2.LEFT, Vector2.DOWN, Vector2.UP]:
			var side_v := Vector2(-face.y, face.x)
			for off in [-0.25, 0.25]:
				_cache.append(_tag(base + k, c + face * (hs + 0.003) + side_v * off, 0.95, face))
				k += 1
		var tw: Rect2 = field.towers[a]
		var inward: Vector2 = Vector2.RIGHT if a == "blue" else Vector2.LEFT
		var tface: float = tw.end.x if a == "blue" else tw.position.x
		for off in [-0.12, 0.12]:
			_cache.append(_tag(base + k, Vector2(tface + inward.x * 0.003, tw.get_center().y + off), 0.55, inward))
			k += 1
		var oy: float = field.outposts[a].get_center().y + 0.25
		for off in [-0.2, 0.2]:
			_cache.append(_tag(base + k, Vector2((0.8 if a == "blue" else Rules.FIELD_LENGTH - 0.8) + (0.003 if a == "blue" else -0.003), oy + off), 0.6, inward))
			k += 1
	return _cache


static func _tag(id: int, p: Vector2, h: float, normal: Vector2) -> Dictionary:
	var half := SIZE / 2.0
	var right_v := Vector2(normal.y, -normal.x)
	var corners: Array[Vector3] = []
	for cc in [Vector2(-1, 1), Vector2(1, 1), Vector2(1, -1), Vector2(-1, -1)]:
		var pp: Vector2 = p + right_v * cc.x * half
		corners.append(Vector3(pp.x, pp.y, h + cc.y * half))
	return {"id": id, "pos": Vector3(p.x, p.y, h), "normal": normal, "corners": corners}
