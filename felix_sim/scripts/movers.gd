## Moving walls: rectangular blocks that move every tick.
##
## Two kinds, written in a level file as comment lines at the top (cells, may
## be fractional; positions are the block's top-left corner):
##   ;mover patrol size=1x2 from=10,4 to=10,6 speed=1.0 phase=0.25
##       PREDICTABLE: slides back and forth between `from` and `to` at a
##       constant speed (cells/s), forever. phase (0..1) = where on its track
##       it starts (0 = at `from`, 0.5 = at `to`).
##   ;mover random size=1x1 zone=20,3,27,10 speed=1.2 [start=22,5]
##       RANDOM: moves at a constant speed in a random direction and picks a
##       new random direction every 1-3 s, and whenever it would leave its zone
##       (x0,y0,x1,y1, inclusive cells) or touch a wall. Its randomness comes
##       from the episode seed, so the same seed gives the same motion.
## A moving wall that touches the robot counts as a wall hit.
extends RefCounted

const Config = preload("res://scripts/config.gd")

var defs: Array[Dictionary] = []   # parsed definitions, positions in px
# Runtime state, one entry per mover.
var pos: Array[Vector2] = []       # top-left corner, px
var dir: Array[Vector2] = []       # random movers: unit direction
var timer := PackedFloat64Array()  # random movers: seconds until the next random turn
var rngs: Array = []               # random movers: RandomNumberGenerator
var time := 0.0                    # seconds since reset


func count() -> int:
	return defs.size()


## Parses one ';mover ...' comment (without the ';'). Returns {"def": Dictionary} or {"error": String}.
static func parse(comment: String) -> Dictionary:
	var parts := comment.strip_edges().split(" ", false)
	if parts.size() < 2 or parts[0] != "mover":
		return {"error": "not a mover line"}
	var kind := parts[1]
	if kind != "patrol" and kind != "random":
		return {"error": "mover kind must be 'patrol' or 'random', not '%s'" % kind}
	var f := {}
	for i in range(2, parts.size()):
		var kv := parts[i].split("=")
		if kv.size() != 2:
			return {"error": "mover: expected key=value, got '%s'" % parts[i]}
		f[kv[0]] = kv[1]
	var cs := Config.CELL_SIZE
	var d := {"kind": kind}
	var size := _numbers(f.get("size", "1x1"), "x", 2)
	if size.is_empty() or size[0] <= 0 or size[1] <= 0:
		return {"error": "mover: size must look like 1x2 (cells)"}
	d.size = Vector2(size[0], size[1]) * cs
	if not f.has("speed") or not f.speed.is_valid_float():
		return {"error": "mover: speed=<cells per second> is missing"}
	var speed := float(f.speed)
	if speed <= 0.0 or speed > Config.MOVER_MAX_SPEED_CELLS + 1e-9:
		return {"error": "mover: speed must be above 0 and at most %.1f cells/s" % Config.MOVER_MAX_SPEED_CELLS}
	d.speed = speed * cs
	if kind == "patrol":
		var a := _numbers(f.get("from", ""), ",", 2)
		var b := _numbers(f.get("to", ""), ",", 2)
		if a.is_empty() or b.is_empty():
			return {"error": "patrol mover: from=x,y and to=x,y are needed"}
		d.from = Vector2(a[0], a[1]) * cs
		d.to = Vector2(b[0], b[1]) * cs
		if d.from.distance_to(d.to) < 1.0:
			return {"error": "patrol mover: from and to must differ"}
		var ph: String = f.get("phase", "0")
		if not ph.is_valid_float() or float(ph) < 0.0 or float(ph) > 1.0:
			return {"error": "patrol mover: phase must be 0..1"}
		d.phase = float(ph)
	else:
		var z := _numbers(f.get("zone", ""), ",", 4)
		if z.is_empty() or z[2] < z[0] or z[3] < z[1]:
			return {"error": "random mover: zone=x0,y0,x1,y1 (inclusive cells) is needed"}
		d.zone = Rect2(Vector2(z[0], z[1]) * cs, Vector2(z[2] - z[0] + 1, z[3] - z[1] + 1) * cs)
		if d.size.x > d.zone.size.x or d.size.y > d.zone.size.y:
			return {"error": "random mover: it does not fit in its zone"}
		if f.has("start"):
			var s := _numbers(f.start, ",", 2)
			if s.is_empty():
				return {"error": "random mover: start must look like x,y"}
			d.start = Vector2(s[0], s[1]) * cs
		else:
			d.start = d.zone.get_center() - d.size * 0.5
	return {"def": d}


static func _numbers(text: String, sep: String, n: int) -> Array:
	var parts := text.split(sep)
	if parts.size() != n:
		return []
	var out := []
	for p in parts:
		if not p.strip_edges().is_valid_float():
			return []
		out.append(float(p))
	return out


## Checks a definition against the level. Returns "" or an error message.
## A mover must never overlap a static wall, and must never cover S or G.
static func validate(d: Dictionary, level, index: int) -> String:
	var name := "mover %d (%s)" % [index + 1, d.kind]
	var start_rect := Rect2(Vector2(level.start) * Config.CELL_SIZE, Vector2.ONE * Config.CELL_SIZE)
	var goal_rect := Rect2(Vector2(level.goal) * Config.CELL_SIZE, Vector2.ONE * Config.CELL_SIZE)
	var areas: Array[Rect2] = []
	if d.kind == "patrol":
		var n := int(ceil(d.from.distance_to(d.to) / 4.0)) + 1
		for i in n + 1:
			areas.append(Rect2(d.from.lerp(d.to, float(i) / n), d.size))
	else:
		areas.append(d.zone)
		if not d.zone.encloses(Rect2(d.start, d.size)):
			return name + ": its start is outside its zone"
	for r in areas:
		if _rect_hits_static(r.grow(-0.01), level):
			return name + ": its track or zone overlaps a wall"
		if r.intersects(start_rect) or r.intersects(goal_rect):
			return name + ": its track or zone covers S or G"
	return ""


static func _rect_hits_static(r: Rect2, level) -> bool:
	var cs := Config.CELL_SIZE
	for y in range(int(floor(r.position.y / cs)), int(floor(r.end.y / cs)) + 1):
		for x in range(int(floor(r.position.x / cs)), int(floor(r.end.x / cs)) + 1):
			if level.is_wall(x, y) and r.intersects(Rect2(x * cs, y * cs, cs, cs)):
				return true
	return false


## Starts the movers for an episode. `seed` drives the random ones.
func reset(seed: int) -> void:
	time = 0.0
	pos.clear()
	dir.clear()
	timer.resize(defs.size())
	rngs.clear()
	for i in defs.size():
		var d: Dictionary = defs[i]
		var rng := RandomNumberGenerator.new()
		rng.seed = seed * 7919 + i * 104729 + 17
		rngs.append(rng)
		dir.append(Vector2.ZERO)
		if d.kind == "patrol":
			pos.append(_patrol_pos(d, 0.0))
		else:
			pos.append(d.start)
			dir[i] = Vector2.from_angle(rng.randf() * TAU)
			timer[i] = rng.randf_range(Config.MOVER_MIN_TURN_SECONDS, Config.MOVER_MAX_TURN_SECONDS)


func _patrol_pos(d: Dictionary, t: float) -> Vector2:
	var length: float = d.from.distance_to(d.to)
	# Distance along the back-and-forth track (period 2 * length).
	var s := fposmod(d.phase * 2.0 * length + d.speed * t, 2.0 * length)
	var f := s / length if s <= length else 2.0 - s / length
	return d.from.lerp(d.to, f)


## Moves every mover by dt seconds.
func advance(dt: float, level) -> void:
	time += dt
	for i in defs.size():
		var d: Dictionary = defs[i]
		if d.kind == "patrol":
			pos[i] = _patrol_pos(d, time)
			continue
		timer[i] -= dt
		if timer[i] <= 0.0:
			dir[i] = Vector2.from_angle(rngs[i].randf() * TAU)
			timer[i] = rngs[i].randf_range(Config.MOVER_MIN_TURN_SECONDS, Config.MOVER_MAX_TURN_SECONDS)
		var next: Vector2 = pos[i] + dir[i] * d.speed * dt
		if not _random_ok(d, next, level):
			# Blocked: try new random directions until one is free (else wait this tick).
			var moved := false
			for attempt in 12:
				var nd := Vector2.from_angle(rngs[i].randf() * TAU)
				var candidate: Vector2 = pos[i] + nd * d.speed * dt
				if _random_ok(d, candidate, level):
					dir[i] = nd
					next = candidate
					moved = true
					break
			if not moved:
				continue
		pos[i] = next


func _random_ok(d: Dictionary, p: Vector2, level) -> bool:
	var r := Rect2(p, d.size)
	return d.zone.encloses(r) and not _rect_hits_static(r.grow(-0.01), level)


func rect(i: int) -> Rect2:
	return Rect2(pos[i], defs[i].size)


## True if a circle (robot) touches any mover.
func hits_circle(p: Vector2, r: float) -> bool:
	for i in defs.size():
		var rc := rect(i)
		var closest := Vector2(clampf(p.x, rc.position.x, rc.end.x), clampf(p.y, rc.position.y, rc.end.y))
		if p.distance_squared_to(closest) < r * r:
			return true
	return false


## Distance along a ray to the nearest mover, or max_dist (slab method).
func ray_distance(origin: Vector2, d: Vector2, max_dist: float) -> float:
	var best := max_dist
	for i in defs.size():
		var rc := rect(i)
		var t0 := 0.0
		var t1 := best
		var hit := true
		for axis in 2:
			var o: float = origin[axis]
			var v: float = d[axis]
			var lo: float = rc.position[axis]
			var hi: float = rc.end[axis]
			if absf(v) < 1e-12:
				if o < lo or o > hi:
					hit = false
					break
			else:
				var ta := (lo - o) / v
				var tb := (hi - o) / v
				if ta > tb:
					var tmp := ta
					ta = tb
					tb = tmp
				t0 = maxf(t0, ta)
				t1 = minf(t1, tb)
				if t0 > t1:
					hit = false
					break
		if hit:
			best = minf(best, t0)
	return best


## Like ray_distance, but also says WHICH mover the ray hits: [distance, index] (index -1 = none).
func ray_hit(origin: Vector2, d: Vector2, max_dist: float) -> Array:
	var best := max_dist
	var which := -1
	for i in defs.size():
		var t := _ray_rect(origin, d, rect(i), best)
		if t < best:
			best = t
			which = i
	return [best, which]


## Distance along a ray to one rectangle (slab method), or max_dist if it misses.
func _ray_rect(origin: Vector2, d: Vector2, rc: Rect2, max_dist: float) -> float:
	var t0 := 0.0
	var t1 := max_dist
	for axis in 2:
		var o: float = origin[axis]
		var v: float = d[axis]
		var lo: float = rc.position[axis]
		var hi: float = rc.end[axis]
		if absf(v) < 1e-12:
			if o < lo or o > hi:
				return max_dist
		else:
			var ta := (lo - o) / v
			var tb := (hi - o) / v
			if ta > tb:
				var tmp := ta
				ta = tb
				tb = tmp
			t0 = maxf(t0, ta)
			t1 = minf(t1, tb)
			if t0 > t1:
				return max_dist
	return t0


## Snapshot of the runtime state (for look-ahead planning in tests/baselines).
func save_state() -> Dictionary:
	var rng_states := []
	for r in rngs:
		rng_states.append(r.state)
	return {"pos": pos.duplicate(), "dir": dir.duplicate(), "timer": timer.duplicate(), "rng": rng_states, "time": time}


func load_state(s: Dictionary) -> void:
	pos = s.pos.duplicate()
	dir = s.dir.duplicate()
	timer = s.timer.duplicate()
	time = s.time
	for i in rngs.size():
		rngs[i].state = s.rng[i]
