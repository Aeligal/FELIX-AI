## F.E.L.I.X. DRIVER observation. Game-independent on purpose: it knows only WHERE to go, what is around
## (16 distance rays, like a lidar) and the robot's own limits, never HUB / TOWER / FUEL. Any FRC game (or a
## real robot with a lidar / depth camera) can fill it. The strategist (or a mission) picks the target; the
## driver turns it into forward / strafe / turn commands (-1..1, robot-relative).
##
## OBS (30):  0-2  goal: unit vector in the robot frame + tanh(range / 3 m)
##            3-4  waypoint (next point of a planned route, or the goal): robot frame, length = min(range, 2 m) / 2
##            5-7  facing: sin, cos of the angle to the face point, 1 if there is one (else 0 0 0: no turning wanted)
##            8-10 own velocity in the robot frame / max speed, own turn rate / max turn rate
##            11-13 robot limits: max speed / 5, max accel / 12, radius / 0.5   (so one net fits many robots)
##            14-29 16 rays from the bumper edge, evenly around the robot starting at its front: free distance / 3 m
## ACTION (3): forward, strafe, turn.
extends RefCounted

const RAYS := 16
const RAY_MAX := 3.0
const OBS_SIZE := 14 + RAYS
const ACTION_SIZE := 3


## goal / waypoint / face: field positions (Vector2.INF = none). rects: solid obstacles for this robot
## (field.robot_obstacles(height)); others: the other Robots.
static func build(r, goal: Vector2, waypoint: Vector2, face: Vector2, rects: Array[Rect2], others: Array,
		field_size: Vector2) -> PackedFloat32Array:
	var o := PackedFloat32Array()
	o.resize(OBS_SIZE)
	var fwd: Vector2 = r.forward_dir()
	var rgt: Vector2 = r.right_dir()
	var to_goal: Vector2 = goal - r.pos
	var d := to_goal.length()
	if d > 1e-4:
		o[0] = to_goal.dot(fwd) / d
		o[1] = to_goal.dot(rgt) / d
	o[2] = tanh(d / 3.0)
	var to_wp: Vector2 = (waypoint if waypoint != Vector2.INF else goal) - r.pos
	var wl := to_wp.length()
	if wl > 1e-4:
		var k := minf(wl, 2.0) / 2.0 / wl
		o[3] = to_wp.dot(fwd) * k
		o[4] = to_wp.dot(rgt) * k
	if face != Vector2.INF:
		var err := angle_difference(r.heading, (face - r.pos).angle())
		o[5] = sin(err)
		o[6] = cos(err)
		o[7] = 1.0
	o[8] = r.vel.dot(fwd) / maxf(r.max_speed, 0.1)
	o[9] = r.vel.dot(rgt) / maxf(r.max_speed, 0.1)
	o[10] = r.omega / maxf(r.max_turn, 0.1)
	o[11] = r.max_speed / 5.0
	o[12] = r.max_accel / 12.0
	o[13] = r.radius() / 0.5
	var rad: float = r.radius()
	var circles: Array = []
	for q in others:
		if q != r and q.pos.distance_to(r.pos) < RAY_MAX + rad + q.radius():
			circles.append([q.pos, q.radius()])
	for k in RAYS:
		var ang: float = r.heading + TAU * k / RAYS
		var dir := Vector2(cos(ang), sin(ang))
		o[14 + k] = clampf((_cast(r.pos, dir, rects, circles, field_size) - rad) / RAY_MAX, 0.0, 1.0)
	return o


## Distance from p along dir to the field walls, a rectangle or a circle [centre, radius] (at most RAY_MAX + 1).
static func _cast(p: Vector2, dir: Vector2, rects: Array[Rect2], circles: Array, field_size: Vector2) -> float:
	var best := RAY_MAX + 1.0
	if dir.x > 1e-6:
		best = minf(best, (field_size.x - p.x) / dir.x)
	elif dir.x < -1e-6:
		best = minf(best, -p.x / dir.x)
	if dir.y > 1e-6:
		best = minf(best, (field_size.y - p.y) / dir.y)
	elif dir.y < -1e-6:
		best = minf(best, -p.y / dir.y)
	for rc in rects:
		var t := _slab(p, dir, rc)
		if t < best:
			best = t
	for c in circles:
		var m: Vector2 = c[0] - p
		var b := m.dot(dir)
		if b <= 0.0:
			continue
		var h: float = c[1] * c[1] - (m.length_squared() - b * b)
		if h < 0.0:
			continue
		best = minf(best, b - sqrt(h))
	return maxf(best, 0.0)


static func _slab(p: Vector2, dir: Vector2, rc: Rect2) -> float:
	var t0 := 0.0
	var t1 := INF
	for ax in 2:
		var o: float = p.x if ax == 0 else p.y
		var d: float = dir.x if ax == 0 else dir.y
		var lo: float = rc.position.x if ax == 0 else rc.position.y
		var hi: float = rc.end.x if ax == 0 else rc.end.y
		if absf(d) < 1e-9:
			if o < lo or o > hi:
				return INF
		else:
			var a := (lo - o) / d
			var b := (hi - o) / d
			t0 = maxf(t0, minf(a, b))
			t1 = minf(t1, maxf(a, b))
			if t0 > t1:
				return INF
	return t0
