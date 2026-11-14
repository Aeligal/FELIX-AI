## One Limelight-style camera per robot: where it sits, what it sees, and the pinhole maths that turns a field point
## into a pixel. Used by the 3D renderer (the real camera), the label maker and the geometric emulator, so all three
## agree. Field frame: x, y along / across the field, h up (m). Camera frame: depth along the view axis, right, up.
extends RefCounted

const Rules = preload("res://scripts/rules.gd")

const W := 320                          # rendered frame (a Limelight 3G streams 640x480; 320x240 keeps six cameras cheap)
const H := 240
const HFOV := deg_to_rad(91.2)          # Limelight 3G-like wide lens
const FOCAL := (W / 2.0) / tan(HFOV / 2.0)   # px
const MOUNT_FORWARD := 0.30             # m ahead of the robot centre (its own body is hidden from its own camera)
const MOUNT_HEIGHT := 0.42              # m above the carpet
const PITCH := deg_to_rad(12.0)         # looks down this much (sees balls at the intake)
const MAX_RANGE := 9.0                  # m: farther than this nothing is reported
const BALL_RANGE := 6.0
const LATENCY := 0.04                   # s: capture + pipeline latency a Limelight adds (used by the emulator)


## Camera pose for a robot: {"pos": Vector2, "h": float, "yaw": float}.
static func pose(r) -> Dictionary:
	return {"pos": r.pos + r.forward_dir() * MOUNT_FORWARD, "h": MOUNT_HEIGHT, "yaw": r.heading}


## Field point (x, y, h) -> Vector3(u, v, depth) in pixels (depth <= 0.05: behind the camera).
static func project(cam: Dictionary, q: Vector3) -> Vector3:
	var yaw: float = cam.yaw
	var d := Vector3(q.x - cam.pos.x, q.y - cam.pos.y, q.z - cam.h)
	var fx := cos(yaw) * cos(PITCH)
	var fy := sin(yaw) * cos(PITCH)
	var fh := -sin(PITCH)
	var depth := d.x * fx + d.y * fy + d.z * fh
	if depth <= 0.05:
		return Vector3(0, 0, depth)
	var rx := -sin(yaw)
	var ry := cos(yaw)
	var right := d.x * rx + d.y * ry
	# up = forward x right (the field frame x, y, h with right = +y when facing +x), written out
	var ux := -fh * ry
	var uy := fh * rx
	var uh := fx * ry - fy * rx
	var up := d.x * ux + d.y * uy + d.z * uh
	return Vector3(W / 2.0 + FOCAL * right / depth, H / 2.0 - FOCAL * up / depth, depth)


## Bearing / elevation of a field point from the camera axis, in degrees: Limelight's tx (right +) and ty (up +).
static func tx_ty(cam: Dictionary, q: Vector3) -> Vector2:
	var p := project(cam, q)
	if p.z <= 0.05:
		return Vector2(NAN, NAN)
	return Vector2(rad_to_deg(atan((p.x - W / 2.0) / FOCAL)), rad_to_deg(atan((H / 2.0 - p.y) / FOCAL)))


## Pixel (u, v) + distance along the ray -> field point (x, y, h). The inverse of project() for a known range.
static func unproject(cam: Dictionary, u: float, v: float, range_m: float) -> Vector3:
	var yaw: float = cam.yaw
	var fx := cos(yaw) * cos(PITCH)
	var fy := sin(yaw) * cos(PITCH)
	var fh := -sin(PITCH)
	var rx := -sin(yaw)
	var ry := cos(yaw)
	var ux := -fh * ry
	var uy := fh * rx
	var uh := fx * ry - fy * rx
	var a := (u - W / 2.0) / FOCAL
	var b := (H / 2.0 - v) / FOCAL
	var d := Vector3(fx + a * rx + b * ux, fy + a * ry + b * uy, fh + b * uh)
	d = d.normalized() * range_m
	return Vector3(cam.pos.x + d.x, cam.pos.y + d.y, cam.h + d.z)
