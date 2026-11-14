## All 504 FUEL balls: on the floor (rolling, pushed, bouncing off walls and each other), in the air
## (launched: 3D ballistic flight, scored through a HUB's top opening), inside a HUB (released through one
## of its 4 exits into the NEUTRAL ZONE), held by a robot, or waiting in an OUTPOST chute.
## Balls at rest sleep (no work) until something touches them.
extends RefCounted

const Rules = preload("res://scripts/rules.gd")
const Field = preload("res://scripts/field.gd")

enum { FLOOR, AIR, IN_HUB, HELD, CHUTE }

const GRAVITY := 9.81
const ROLL_DECEL := 1.2          # m/s^2 rolling friction on carpet
const WALL_BOUNCE := 0.45        # speed kept after hitting a wall or field element
const LAND_KEEP := 0.5           # horizontal speed kept when landing
const HUB_HOLD := 0.8            # s inside the HUB before it comes out of an exit
const EXIT_SPEED := Vector2(2.5, 5.0)   # m/s: released FUEL spreads into the NEUTRAL ZONE (manual 5.4)
const EXIT_ANGLE := 1.0                 # rad either side of straight out
const CELL := 0.2                # spatial grid for ball-ball contacts
const FRESH_FROM_HUB := 2.0      # s a ball counts as just released by a HUB (G408: robots may not catch it)

var n := 0
var pos := PackedVector2Array()
var vel := PackedVector2Array()
var z := PackedFloat32Array()     # height of the ball centre (air only)
var vz := PackedFloat32Array()
var state := PackedInt32Array()
var owner := PackedStringArray()  # HUB alliance (IN_HUB), OUTPOST alliance (CHUTE), launching robot's alliance (AIR)
var shooter := PackedInt32Array() # robot index that launched it (AIR), -1 otherwise
var fresh := PackedFloat32Array() # seconds left during which it counts as "just released by a HUB" (G408)
var timer := PackedFloat32Array()
var awake := PackedByteArray()
var rng := RandomNumberGenerator.new()
var scored: Array = []            # events since the last step: [hub alliance, launching robot index]
var _no_rects: Array[Rect2] = []


func _alloc(count: int) -> void:
	n = count
	for arr in [pos, vel]:
		arr.resize(n)
		arr.fill(Vector2.ZERO)
	for arr in [z, vz, timer]:
		arr.resize(n)
		arr.fill(0.0)
	state.resize(n)
	state.fill(FLOOR)
	owner.resize(n)
	owner.fill("")
	shooter.resize(n)
	shooter.fill(-1)
	fresh.resize(n)
	fresh.fill(0.0)
	awake.resize(n)
	awake.fill(0)


## Match-start staging (manual 6.3): 24 per DEPOT, 24 per OUTPOST chute, `preload` per robot (held), the
## rest in the NEUTRAL ZONE box. Returns the indices of the preloaded balls, per robot index.
func stage(field: Field, robots_preload: Array[int], seed: int) -> Array:
	rng.seed = seed
	_alloc(Rules.FUEL_TOTAL)
	var k := 0
	for a in ["blue", "red"]:
		var d: Rect2 = field.depots[a]
		k = _grid_fill(k, d.grow(-Rules.FUEL_RADIUS), Rules.FUEL_PER_DEPOT)
		for i in Rules.FUEL_PER_OUTPOST:
			state[k] = CHUTE
			owner[k] = a
			k += 1
	var held: Array = []
	for count in robots_preload:
		var mine: Array[int] = []
		for i in count:
			state[k] = HELD
			mine.append(k)
			k += 1
		held.append(mine)
	var box := Rect2(Rules.CENTER - Rules.NEUTRAL_BOX / 2.0, Rules.NEUTRAL_BOX)
	k = _grid_fill(k, box.grow(-Rules.FUEL_RADIUS), n - k)
	return held


## Places `count` balls on a jittered grid filling `area`.
func _grid_fill(k: int, area: Rect2, count: int) -> int:
	var cols := maxi(1, int(round(sqrt(count * area.size.x / area.size.y))))
	var rows := int(ceil(float(count) / cols))
	for i in count:
		var c := i % cols
		var r := i / cols
		var jitter := Vector2(rng.randf_range(-0.01, 0.01), rng.randf_range(-0.01, 0.01))
		pos[k] = area.position + Vector2((c + 0.5) * area.size.x / cols, (r + 0.5) * area.size.y / rows) + jitter
		state[k] = FLOOR
		k += 1
	return k


## Launch ball i from (p, height h) with horizontal velocity v and vertical speed up.
func launch(i: int, p: Vector2, h: float, v: Vector2, up: float, alliance: String, by := -1) -> void:
	shooter[i] = by
	state[i] = AIR
	pos[i] = p
	z[i] = h
	vel[i] = v
	vz[i] = up
	owner[i] = alliance


## Put ball i on the floor at p with velocity v (released by a robot or the OUTPOST).
func drop(i: int, p: Vector2, v: Vector2) -> void:
	state[i] = FLOOR
	pos[i] = p
	vel[i] = v
	awake[i] = 1


func step(dt: float, field: Field) -> void:
	scored.clear()
	var grid := {}
	for i in n:
		match state[i]:
			AIR:
				_fly(i, dt, field)
			IN_HUB:
				timer[i] -= dt
				if timer[i] <= 0.0:
					_exit_hub(i, field)
			FLOOR:
				if fresh[i] > 0.0:
					fresh[i] -= dt
				if awake[i] == 1:
					_roll(i, dt, field)
				grid[_key(pos[i])] = grid.get(_key(pos[i]), []) + [i]
	_ball_contacts(grid)


func _key(p: Vector2) -> int:
	return int(floor(p.x / CELL)) * 1000 + int(floor(p.y / CELL))


func _fly(i: int, dt: float, field: Field) -> void:
	var z0 := z[i]
	pos[i] += vel[i] * dt
	vz[i] -= GRAVITY * dt
	z[i] += vz[i] * dt
	for a in ["blue", "red"]:
		var hub: Rect2 = field.hubs[a]
		var c := hub.get_center()
		# Into the top opening: coming down through the opening height, inside the opening.
		if z0 >= Rules.HUB_OPENING_HEIGHT and z[i] < Rules.HUB_OPENING_HEIGHT \
				and pos[i].distance_to(c) < Rules.HUB_OPENING_RADIUS - Rules.FUEL_RADIUS:
			state[i] = IN_HUB
			timer[i] = HUB_HOLD
			scored.append([a, shooter[i]])
			owner[i] = a
			pos[i] = c
			return
		# Against the HUB's sides (below the opening): bounce back.
		if z[i] < Rules.HUB_OPENING_HEIGHT and hub.grow(Rules.FUEL_RADIUS).has_point(pos[i]):
			var r: Array = Field.push_out(pos[i], Rules.FUEL_RADIUS, [hub])
			pos[i] = r[0]
			if r[1] != Vector2.ZERO:
				vel[i] = vel[i].bounce(r[1]) * WALL_BOUNCE
	var r2: Array = Field.push_out(pos[i], Rules.FUEL_RADIUS, _no_rects)   # walls (guardrails are 20 in tall)
	if r2[1] != Vector2.ZERO and z[i] < 0.5:
		pos[i] = r2[0]
		vel[i] = vel[i].bounce(r2[1]) * WALL_BOUNCE
	if z[i] <= Rules.FUEL_RADIUS:
		z[i] = 0.0
		state[i] = FLOOR
		vel[i] *= LAND_KEEP
		awake[i] = 1


## Out of one of the HUB's 4 exits on its NEUTRAL ZONE side, in a random direction (manual 5.4).
func _exit_hub(i: int, field: Field) -> void:
	var hub: Rect2 = field.hubs[owner[i]]
	var s := Rules.side(owner[i])
	var k := rng.randi_range(0, Rules.HUB_EXITS - 1)
	var y := hub.position.y + (k + 0.5) * hub.size.y / Rules.HUB_EXITS
	var x := (hub.end.x if s > 0.0 else hub.position.x) + s * (Rules.FUEL_RADIUS + 0.02)
	var ang := rng.randf_range(-EXIT_ANGLE, EXIT_ANGLE)
	var speed := rng.randf_range(EXIT_SPEED.x, EXIT_SPEED.y)
	drop(i, Vector2(x, y), Vector2(s * cos(ang), sin(ang)) * speed)
	owner[i] = ""
	fresh[i] = FRESH_FROM_HUB


func _roll(i: int, dt: float, field: Field) -> void:
	var v := vel[i]
	var sp := v.length()
	if sp < 0.02:
		vel[i] = Vector2.ZERO
		awake[i] = 0
		return
	vel[i] = v * maxf(0.0, sp - ROLL_DECEL * dt) / sp
	pos[i] += vel[i] * dt
	var r: Array = Field.push_out(pos[i], Rules.FUEL_RADIUS, field.solids)
	if r[1] != Vector2.ZERO:
		pos[i] = r[0]
		vel[i] = vel[i].bounce(r[1]) * WALL_BOUNCE


## Overlapping floor balls push apart; a moving ball shares its speed with the one it hits.
func _ball_contacts(grid: Dictionary) -> void:
	var d2 := Rules.FUEL_DIAMETER * Rules.FUEL_DIAMETER
	for key in grid:
		var cx: int = key / 1000
		var cy: int = key % 1000
		var here: Array = grid[key]
		for i in here:
			if awake[i] == 0:
				continue
			for dx in [-1, 0, 1]:
				for dy in [-1, 0, 1]:
					var other: Array = grid.get((cx + dx) * 1000 + cy + dy, [])
					for j in other:
						if j == i:
							continue
						var d := pos[j] - pos[i]
						var l2 := d.length_squared()
						if l2 >= d2 or l2 < 1e-12:
							continue
						var l := sqrt(l2)
						var nrm := d / l
						var push := (Rules.FUEL_DIAMETER - l) / 2.0
						pos[i] -= nrm * push
						pos[j] += nrm * push
						# Exchange the speed along the contact normal (equal masses).
						var rel := (vel[i] - vel[j]).dot(nrm)
						if rel > 0.0:
							vel[i] -= nrm * rel * 0.9
							vel[j] += nrm * rel * 0.9
						awake[j] = 1


func count(s: int) -> int:
	var c := 0
	for i in n:
		if state[i] == s:
			c += 1
	return c
