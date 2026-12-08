## One Limelight-style camera per robot: where it sits, what it sees, and the pinhole maths that turns a field point
## into a pixel. Used by the 3D renderer (the real camera), the label maker and the geometric emulator, so all three
## agree. Field frame: x, y along / across the field, h up (m). Camera frame: depth along the view axis, right, up.
extends RefCounted

const Rules = preload("res://scripts/rules.gd")

const W := 320                          # rendered frame (a Limelight 3G streams 640x480; 320x240 keeps six cameras cheap)
const H := 240
# Default: Limelight-style front camera. load_profile() switches every camera to another one (static vars, not consts).
static var HFOV := deg_to_rad(91.2)     # Limelight 3G-like wide lens
static var FOCAL := (W / 2.0) / tan(HFOV / 2.0)   # px
static var MOUNT_FORWARD := 0.30        # m ahead of the robot centre (its own body is hidden from its own camera)
static var MOUNT_SIDE := 0.0            # m to the CAMERA's right of the robot's centre line
static var MOUNT_YAW := 0.0             # rad: 0 = looks forward, PI = looks out of the robot's back
static var MOUNT_HEIGHT := 0.42         # m above the carpet
static var PITCH := deg_to_rad(12.0)    # looks down this much (sees balls at the intake)
static var MAX_RANGE := 9.0             # m: farther than this nothing is reported
static var BALL_RANGE := 6.0
const LATENCY := 0.04                   # s: capture + pipeline latency a Limelight adds (used by the emulator)


## Replaces the default camera with one described in a JSON file (keys: focal_px, mount_forward, mount_side,
## mount_yaw_deg, mount_height, pitch_deg; any missing key keeps its value). Used for a team's own robot camera.
static func load_profile(path: String) -> bool:
	var d = JSON.parse_string(FileAccess.get_file_as_string(path))
	if typeof(d) != TYPE_DICTIONARY:
		printerr("camera profile: cannot read ", path)
		return false
	_base = {}
	use(d)
	_base = current()
	return true


static var _base := {}


## The camera now in use, in profile keys.
static func current() -> Dictionary:
	return {"focal_px": FOCAL, "mount_forward": MOUNT_FORWARD, "mount_side": MOUNT_SIDE, "mount_yaw_deg": rad_to_deg(MOUNT_YAW),
		"mount_height": MOUNT_HEIGHT, "pitch_deg": rad_to_deg(PITCH)}


## Looks through camera c (profile keys; a missing key takes the default camera's value; {} = the default camera).
## A robot with several cameras (robot.cameras) switches before each one: every function here uses the camera in use.
static func use(c: Dictionary) -> void:
	if _base.is_empty():
		_base = current()
	var d: Dictionary = _base.merged(c, true)
	FOCAL = float(d.focal_px)
	HFOV = 2.0 * atan((W / 2.0) / FOCAL)
	MOUNT_FORWARD = float(d.mount_forward)
	MOUNT_SIDE = float(d.mount_side)
	MOUNT_YAW = deg_to_rad(float(d.mount_yaw_deg))
	MOUNT_HEIGHT = float(d.mount_height)
	PITCH = deg_to_rad(float(d.pitch_deg))


## Camera pose for a robot: {"pos": Vector2, "h": float, "yaw": float}.
static func pose(r) -> Dictionary:
	var yaw: float = r.heading + MOUNT_YAW
	return {"pos": r.pos + r.forward_dir() * MOUNT_FORWARD + Vector2(-sin(yaw), cos(yaw)) * MOUNT_SIDE, "h": MOUNT_HEIGHT, "yaw": yaw}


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
