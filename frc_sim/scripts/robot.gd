## One robot: a holonomic (swerve-style) drive base with bumpers, a front intake, a shooter and a climber.
## Commands are robot-relative like F.E.L.I.X.'s: forward, turn, strafe in -1..1 (+ intake, shoot, climb).
## The defaults are a typical competitive 2026 robot; change them per robot (real specs come later).
extends RefCounted

const Rules = preload("res://scripts/rules.gd")
const Piece = preload("res://scripts/piece.gd")
const Field = preload("res://scripts/field.gd")

var alliance := "blue"
var number := 1                       # 1..3 within the alliance
var pos := Vector2.ZERO
var heading := 0.0                    # radians, 0 = +x
var vel := Vector2.ZERO               # field frame, m/s
var omega := 0.0                      # rad/s

# --- Specs ---------------------------------------------------------------------------------------
var half_size := 17.0 * Rules.IN      # 27 x 27 in frame + 3.5 in bumpers each side = 34 in square
var height := 22.0 * Rules.IN         # fits under the TRENCH (22.25 in)
var max_speed := 4.5                  # m/s
var max_accel := 9.0                  # m/s^2
var max_turn := 2.0 * PI              # rad/s
var bump_speed := 1.5                 # m/s while on a BUMP
var capacity := 40                    # FUEL it can hold (each match: random 15-40, see game_core.reset)
var intake_width := 24.0 * Rules.IN
var shot_rate := 8.0                  # FUEL per second
var shot_height := 0.55               # m, where FUEL leaves the shooter
var hood_angle := deg_to_rad(65.0)    # launch elevation
var shot_speed_range := Vector2(4.0, 11.0)   # m/s exit speed
var turret := false                   # true = the shooter turns by itself to its HUB (leading for the robot's
                                      # motion); false (default since 2026-10-19) = fixed shooter: it shoots
                                      # where the robot faces, so the robot must aim
var max_shot_range := 3.2             # m from its HUB centre: no shot from further away (short-range shooter)
var aim_tolerance := deg_to_rad(4.0)  # fixed shooter: the robot must face its HUB this precisely to fire
var shoot_max_speed := 0.25           # m/s: it only fires while (almost) standing still (turning is fine)
var intake_interval := 0.25           # s per ball: the intake takes at most 4 balls per second
var intake_cooldown := 0.0
var climb_levels := 3                 # highest TOWER LEVEL it can reach (0 = cannot climb)
var climb_time := [2.0, 4.0, 6.0]     # s to reach LEVEL 1 / 2 / 3
var spread_scale := 1.0               # multiplies the shot spread (realism: weaker shooters scatter more)
var downtime: Array = []              # realism: [[from_s, to_s], ...] the robot is dead (brownout, broken mechanism)
var intake_back := false              # true = the intake mouth is behind the rear bumper (the shooter stays at the front)
var cameras: Array = []               # its own cameras (camera_spec.gd keys + "sees"); empty = the default camera

# --- State ---------------------------------------------------------------------------------------
var held: Array[int] = []             # FUEL indices
var intake_on := true
var shoot_cooldown := 0.0
var climbing := 0                     # level being climbed (0 = none)
var climb_timer := 0.0
var climbed := 0                      # level reached (stays until the end)
var climbed_in_auto := false
var shots := 0
var cmd := [0.0, 0.0, 0.0]            # last forward, turn, strafe


## Realism: turn this robot into a team of skill s (0 = weak, 1 = the default competitive robot above), with a
## chance of breaking down during the match. Calibrated against the 2026 qualification scores (realism/).
func apply_skill(s: float, rng: RandomNumberGenerator, fail_scale := 1.0) -> void:
	max_speed = lerpf(2.8, 4.5, s)
	max_accel = lerpf(4.5, 9.0, s)
	shot_rate = lerpf(2.5, 8.0, s)
	capacity = mini(capacity, int(lerpf(10.0, 40.0, s)))
	intake_interval = lerpf(0.45, 0.25, s)
	spread_scale = lerpf(3.0, 1.0, s)
	aim_tolerance = deg_to_rad(lerpf(7.0, 4.0, s))
	climb_levels = 0 if s < 0.25 else (1 if s < 0.55 else (2 if s < 0.8 else 3))
	downtime = []
	if rng.randf() < lerpf(0.30, 0.04, s) * fail_scale:
		var start := rng.randf_range(5.0, 130.0)
		downtime.append([start, start + rng.randf_range(8.0, 60.0)])


## Realism: take the specs of a real robot (assets/robots/NAME.json, keys of "from_code", "assumed_until_measured"
## and "layout": intake_back, cameras).
func apply_profile(spec: Dictionary) -> void:
	for group in ["from_code", "assumed_until_measured", "layout"]:
		for k in spec.get(group, {}):
			if k in self:
				set(k, spec[group][k])
	capacity = mini(capacity, int(spec.get("assumed_until_measured", {}).get("capacity", capacity)))


func is_dead(t: float) -> bool:
	for w in downtime:
		if t >= w[0] and t < w[1]:
			return true
	return false


func radius() -> float:
	return half_size   # collision circle (inscribed in the bumper square)


func forward_dir() -> Vector2:
	return Vector2(cos(heading), sin(heading))


func right_dir() -> Vector2:
	return Vector2(-sin(heading), cos(heading))


## Drive one physics tick. forward/strafe/turn in -1..1, robot-relative (+strafe = to the robot's right).
func drive(dt: float, forward: float, turn: float, strafe: float, field: Field) -> void:
	cmd = [forward, turn, strafe]
	if climbing > 0 or climbed > 0:
		vel = Vector2.ZERO
		omega = 0.0
		return
	var top := bump_speed if field.on_bump(pos, radius()) else max_speed
	var want := (forward_dir() * clampf(forward, -1, 1) + right_dir() * clampf(strafe, -1, 1)) * max_speed
	if want.length() > top:
		want = want.normalized() * top
	vel = vel.move_toward(want, max_accel * dt)
	if vel.length() > top:
		vel = vel.normalized() * top   # a BUMP slows the robot at once
	omega = clampf(turn, -1, 1) * max_turn
	heading = wrapf(heading + omega * dt, -PI, PI)
	pos += vel * dt
	var r: Array = Field.push_out(pos, radius(), field.robot_obstacles(height))
	if r[1] != Vector2.ZERO:
		pos = r[0]
		vel -= r[1] * minf(0.0, vel.dot(r[1]))   # keep only the motion along the wall


## The way the intake mouth faces.
func intake_dir() -> Vector2:
	return -forward_dir() if intake_back else forward_dir()


## The intake mouth: a strip just outside the bumper on its intake side.
func intake_rect_contains(p: Vector2) -> bool:
	var rel := p - pos
	var ahead := rel.dot(intake_dir())
	var side := rel.dot(right_dir())
	return ahead > half_size - 0.05 and ahead < half_size + Piece.DIAMETER and absf(side) < intake_width / 2.0


## Exit speed that drops FUEL into the HUB opening from distance d (no drag), or -1 if out of range.
func ballistic_speed(d: float) -> float:
	var dh := Rules.HUB_OPENING_HEIGHT + 0.05 - shot_height
	var den := 2.0 * cos(hood_angle) ** 2 * (d * tan(hood_angle) - dh)
	if den <= 0.0:
		return -1.0
	if d > max_shot_range:
		return -1.0
	var v := sqrt(9.81 * d * d / den)
	return v if v >= shot_speed_range.x and v <= shot_speed_range.y else -1.0


## Can it fire right now? Stopped, facing its HUB (fixed shooter) and in range. (Zone and HUB state are rules,
## checked by game_core / the drivers.)
func shot_ready(hub: Vector2) -> bool:
	var muzzle := pos + forward_dir() * (half_size * 0.5)
	if ballistic_speed(muzzle.distance_to(hub)) < 0.0 or vel.length() > shoot_max_speed:
		return false
	return turret or absf(angle_difference(heading, (hub - pos).angle())) <= aim_tolerance
