## Ground truth for one camera frame, computed from the game state with the same pinhole maths the renderer uses.
## Used to (1) label training images for the camera model and (2) score its detections. Occlusion is analytic:
## HUBS / TOWERS / TRENCH legs block, and robots (cylinders of their height) hide what is behind them.
extends RefCounted

const Rules = preload("res://scripts/rules.gd")
const Piece = preload("res://scripts/piece.gd")
const Fuel = preload("res://scripts/fuel.gd")
const Spec = preload("res://scripts/vision/camera_spec.gd")
const TagLayout = preload("res://scripts/vision/tag_layout.gd")

const CLASSES := ["ball", "robot_blue", "robot_red"]


## The 8 corners of a robot's bumper box as field points (x, y, h).
static func _robot_corners(r) -> Array[Vector3]:
	var out: Array[Vector3] = []
	var f: Vector2 = r.forward_dir()
	var rt: Vector2 = r.right_dir()
	var s: float = r.half_size
	for a in [-1.0, 1.0]:
		for b in [-1.0, 1.0]:
			for h in [0.0, r.height]:
				var p: Vector2 = r.pos + f * s * a + rt * s * b
				out.append(Vector3(p.x, p.y, h))
	return out


## Is the straight line from the camera to q (height qh) free? `skip` = robot index not counted as a blocker.
static func line_free(core, cam: Dictionary, q: Vector2, qh: float, skip := -1, own := -1) -> bool:
	var a: Vector2 = cam.pos
	for rc in core.field.solids:
		if _seg_rect(a, q, rc):
			# solids are 1.2 m (legs) .. 1.83 m (HUB) tall; the camera is at 0.42 m, so the ray is under their top
			return false
	var bump_h := 6.5 * Rules.IN
	for bm in core.field.bumps:
		var t := _enter_t(a, q, bm)
		if t >= 0.0 and cam.h + (qh - cam.h) * t < bump_h:
			return false    # the ray runs through the BUMP below its top (a ball ON a bump counts too: t = 0 at q)
	if a.distance_to(q) < 0.01:
		return true
	for j in core.robots.size():
		if j == skip or j == own:
			continue
		if _hits_robot(core.robots[j], Vector3(a.x, a.y, cam.h), Vector3(q.x, q.y, qh)):
			return false
	return true


## Does the segment a -> b (field x, y, height) pass through robot r as field_3d.gd draws it? Bumpers and chassis
## (up to 0.37 m) and the shooter tower at the rear (0.2 m .. r.height): a ray over the chassis beside the tower is
## free, which a solid cylinder as tall as the robot got wrong. Boxes: local [x0, x1] x [y0, y1] x [z0, z1].
static func _hits_robot(r, a: Vector3, b: Vector3) -> bool:
	var s: float = r.half_size * 2.0
	var f: Vector2 = r.forward_dir()
	var rt: Vector2 = Vector2(-f.y, f.x)
	var la := Vector3((Vector2(a.x, a.y) - r.pos).dot(f), (Vector2(a.x, a.y) - r.pos).dot(rt), a.z)
	var lb := Vector3((Vector2(b.x, b.y) - r.pos).dot(f), (Vector2(b.x, b.y) - r.pos).dot(rt), b.z)
	var boxes := [
		[Vector3(-s * 0.5, -s * 0.5, 0.0), Vector3(s * 0.5, s * 0.5, 0.19)],                     # bumpers
		[Vector3(-s * 0.41, -s * 0.41, 0.0), Vector3(s * 0.41, s * 0.41, 0.37)],                 # chassis
		[Vector3(-s * 0.39, -s * 0.3, 0.2), Vector3(-s * 0.17, s * 0.3, r.height)],              # shooter tower
	]
	for bx in boxes:
		if _seg_box(la, lb, bx[0], bx[1]):
			return true
	return false


## Slab test: does the segment p -> q (excluding its last 0.1 %: a point ON a box is not hidden by it) cross the box?
static func _seg_box(p: Vector3, q: Vector3, lo: Vector3, hi: Vector3) -> bool:
	var t0 := 0.0
	var t1 := 0.999
	var d := q - p
	for ax in 3:
		if absf(d[ax]) < 1e-9:
			if p[ax] < lo[ax] or p[ax] > hi[ax]:
				return false
		else:
			var u := (lo[ax] - p[ax]) / d[ax]
			var v := (hi[ax] - p[ax]) / d[ax]
			t0 = maxf(t0, minf(u, v))
			t1 = minf(t1, maxf(u, v))
			if t0 > t1:
				return false
	return true


static func _seg_rect(a: Vector2, b: Vector2, rc: Rect2) -> bool:
	if rc.has_point(a):
		return false   # camera inside (should not happen)
	return Geometry2D.segment_intersects_segment(a, b, rc.position, Vector2(rc.end.x, rc.position.y)) != null \
		or Geometry2D.segment_intersects_segment(a, b, Vector2(rc.end.x, rc.position.y), rc.end) != null \
		or Geometry2D.segment_intersects_segment(a, b, rc.end, Vector2(rc.position.x, rc.end.y)) != null \
		or Geometry2D.segment_intersects_segment(a, b, Vector2(rc.position.x, rc.end.y), rc.position) != null


## Pixel box [x0, y0, x1, y1] of projected points, or [] if nothing is in front of the camera.
static func _bbox(cam: Dictionary, pts: Array) -> Array:
	var x0 := INF
	var y0 := INF
	var x1 := -INF
	var y1 := -INF
	for q in pts:
		var p := Spec.project(cam, q)
		if p.z <= 0.05:
			return []
		x0 = minf(x0, p.x)
		y0 = minf(y0, p.y)
		x1 = maxf(x1, p.x)
		y1 = maxf(y1, p.y)
	return [x0, y0, x1, y1]


static func _clip(b: Array) -> Array:
	var c := [maxf(b[0], 0.0), maxf(b[1], 0.0), minf(b[2], Spec.W), minf(b[3], Spec.H)]
	return c if c[2] - c[0] > 0.5 and c[3] - c[1] > 0.5 else []


## Everything the camera of robot `i` can see: {"objects": [...], "tags": [...]}.
##   object: cls (0 ball, 1 blue robot, 2 red robot), box (clipped px), full (unclipped area px^2), range (m),
##           tx, ty (deg), rel_heading (robot's heading - camera yaw, rad), vel (field m/s: [vx, vy]),
##           rel_pos (camera-frame metres: [forward, right]), id (robot index, -1 for balls)
static func frame_truth(core, i: int, min_px := 2.0) -> Dictionary:
	var r = core.robots[i]
	var cam := Spec.pose(r)
	var objects: Array = []
	var fu = core.fuel
	for k in fu.n:
		var st: int = fu.state[k]
		if st != Fuel.FLOOR and st != Fuel.AIR:
			continue
		var h: float = Piece.RADIUS if st == Fuel.FLOOR else fu.z[k]
		var rng: float = cam.pos.distance_to(fu.pos[k])
		if rng > Spec.BALL_RANGE or rng < 0.15:
			continue
		var rad := Piece.RADIUS
		var c3 := Vector3(fu.pos[k].x, fu.pos[k].y, h)
		var ctr := Spec.project(cam, c3)
		if ctr.z <= 0.05:
			continue
		var half_px := Spec.FOCAL * rad / ctr.z
		if half_px * 2.0 < 1.5:
			continue
		var full := [ctr.x - half_px, ctr.y - half_px, ctr.x + half_px, ctr.y + half_px]
		var box := _clip(full)
		if box.is_empty() or (box[2] - box[0]) * (box[3] - box[1]) < 0.4 * (full[2] - full[0]) * (full[3] - full[1]):
			continue
		if not line_free(core, cam, fu.pos[k], h, i, i):
			continue
		var tt := Spec.tx_ty(cam, c3)
		objects.append({"cls": 0, "box": box, "full": 4.0 * half_px * half_px, "range": rng, "tx": tt.x, "ty": tt.y,
			"rel_heading": 0.0, "vel": [fu.vel[k].x, fu.vel[k].y], "id": -1, "idx": k, "fresh": fu.fresh[k] > 0.0,
			"rel_pos": _rel(cam, fu.pos[k])})
	for j in core.robots.size():
		if j == i:
			continue
		var o = core.robots[j]
		var rng2: float = cam.pos.distance_to(o.pos)
		if rng2 > Spec.MAX_RANGE:
			continue
		var full := _bbox(cam, _robot_corners(o))
		if full.is_empty():
			continue
		var box := _clip(full)
		if box.is_empty():
			continue
		var fa: float = (full[2] - full[0]) * (full[3] - full[1])
		if (box[2] - box[0]) * (box[3] - box[1]) < 0.4 * fa or (box[2] - box[0]) < min_px:
			continue
		var mid := Vector3(o.pos.x, o.pos.y, o.height * 0.5)
		if not line_free(core, cam, o.pos, o.height * 0.5, j, i):
			continue
		var tt2 := Spec.tx_ty(cam, mid)
		objects.append({"cls": 1 if o.alliance == "blue" else 2, "box": box, "full": fa, "range": rng2, "tx": tt2.x, "ty": tt2.y,
			"rel_heading": wrapf(o.heading - cam.yaw, -PI, PI), "vel": [o.vel.x, o.vel.y], "id": j, "rel_pos": _rel(cam, o.pos)})
	return {"objects": objects, "tags": visible_tags(core, i, cam)}


static func _rel(cam: Dictionary, p: Vector2) -> Array:
	var d: Vector2 = p - cam.pos
	var f := Vector2(cos(cam.yaw), sin(cam.yaw))
	return [d.dot(f), d.dot(Vector2(-f.y, f.x))]


## AprilTags whose face looks at the camera, whose four corners are in the frame and whose view is free.
static func visible_tags(core, i: int, cam: Dictionary) -> Array:
	var out: Array = []
	var tags: Array = TagLayout.tags(core.field)
	for t in tags:
		var n: Vector2 = t.normal
		var to_cam: Vector2 = cam.pos - Vector2(t.pos.x, t.pos.y)
		if to_cam.dot(n) <= 0.05 or to_cam.length() > Spec.MAX_RANGE:
			continue
		var px: Array = []
		var ok := true
		for c in t.corners:
			var p := Spec.project(cam, c)
			if p.z <= 0.05 or p.x < 1 or p.x > Spec.W - 1 or p.y < 1 or p.y > Spec.H - 1:
				ok = false
				break
			px.append([p.x, p.y])
		if not ok:
			continue
		var xs: Array = px.map(func(q): return q[0])
		var ys: Array = px.map(func(q): return q[1])
		if xs.max() - xs.min() < 6.0 or ys.max() - ys.min() < 6.0:
			continue
		# from 3 cm in front of the tag: from its exact face, rounding sometimes counts its own wall as in the way
		if not line_free(core, cam, Vector2(t.pos.x, t.pos.y) + n * 0.03, t.pos.z, -1, i):
			continue
		out.append({"id": t.id, "corners": px, "range": to_cam.length()})
	return out


## Where (0..1 along a -> b) the segment enters the rectangle, or -1 if it does not touch it. A segment that ends
## inside it enters at 1 (a ball lying on the BUMP is hidden by it).
static func _enter_t(a: Vector2, b: Vector2, rc: Rect2) -> float:
	var t0 := 0.0
	var t1 := 1.0
	var d := b - a
	for ax in 2:
		var lo: float = rc.position[ax]
		var hi: float = rc.end[ax]
		if absf(d[ax]) < 1e-9:
			if a[ax] < lo or a[ax] > hi:
				return -1.0
		else:
			var u := (lo - a[ax]) / d[ax]
			var v := (hi - a[ax]) / d[ax]
			t0 = maxf(t0, minf(u, v))
			t1 = minf(t1, maxf(u, v))
			if t0 > t1:
				return -1.0
	return t0
