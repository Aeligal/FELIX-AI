## The game piece of this match. Default: 2026's FUEL (a 0.15 m yellow foam ball, 504 on the field).
## FELIX_PIECES=random (ai_match.gd): a different piece every match, so F.E.L.I.X. is not tied to one year's piece
## (owner 2026-12-09: keep F.E.L.I.X. flexible, train it as much as possible before the real robot and the 2027
## game exist). Shapes as camera model v2 knows them (labels_v2.gd SHAPES): 0 sphere, 1 cone, 2 box, 3 ring, 4 pipe.
## Only the size is physical in the sim (contacts, intake, staging); the shape sets how it moves on the carpet (balls
## roll on, cubes and cones slide to a stop), how it bounces and how accurately it is shot. Static, like
## camera_spec.gd: one match per simulator process at a time.
extends RefCounted

const Rules = preload("res://scripts/rules.gd")

const MAX_DIAMETER := 0.35
# per shape: carpet deceleration (m/s^2), speed kept after a wall, horizontal speed kept on landing, shot spread scale
const MOTION := [[1.2, 0.45, 0.5, 1.0], [8.0, 0.15, 0.15, 1.8], [6.0, 0.2, 0.2, 1.5], [4.0, 0.3, 0.3, 1.4], [3.0, 0.3, 0.35, 1.6]]

static var DIAMETER := Rules.FUEL_DIAMETER
static var RADIUS := Rules.FUEL_RADIUS
static var TOTAL := Rules.FUEL_TOTAL
static var SHAPE := 0
static var COLOR := Color(1.0, 0.85, 0.05)
static var ROLL_DECEL := 1.2
static var WALL_BOUNCE := 0.45
static var LAND_KEEP := 0.5
static var SPREAD := 1.0         # multiplies the shot spread
static var CAP_SCALE := 1.0      # multiplies each robot's capacity (a robot holds fewer big pieces)


static func use_default() -> void:
	COLOR = Color(1.0, 0.85, 0.05)
	set_shape(0)
	set_size(Rules.FUEL_DIAMETER)


static func randomize(rng: RandomNumberGenerator) -> void:
	set_shape(rng.randi_range(0, 4))
	set_size(rng.randf_range(0.08, MAX_DIAMETER))
	COLOR = Color.from_hsv(rng.randf(), rng.randf_range(0.5, 1.0), rng.randf_range(0.5, 1.0))


static func set_shape(s: int) -> void:
	SHAPE = s
	var m: Array = MOTION[s]
	ROLL_DECEL = m[0]
	WALL_BOUNCE = m[1]
	LAND_KEEP = m[2]
	SPREAD = m[3]


## Size sets the count on the field (the same floor area of pieces as 504 FUEL, at least 200: the DEPOTS, OUTPOSTS
## and preloads take 144) and how many a robot holds (volume, between 0.2 and 2 times its FUEL capacity).
static func set_size(d: float) -> void:
	DIAMETER = d
	RADIUS = d / 2.0
	var area := pow(Rules.FUEL_DIAMETER / d, 2.0)
	TOTAL = clampi(int(Rules.FUEL_TOTAL * area), 200, Rules.FUEL_TOTAL)
	CAP_SCALE = clampf(pow(Rules.FUEL_DIAMETER / d, 3.0), 0.2, 2.0)
