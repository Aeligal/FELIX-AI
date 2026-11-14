## The REBUILT field's static geometry (rules.gd has the numbers): what is solid for robots and FUEL,
## where the BUMPS slow robots down, what is only solid for tall robots (TRENCH arms), and the areas
## (zones, DEPOTS, OUTPOST openings) the game logic needs. All rectangles are axis-aligned, in metres.
extends RefCounted

const Rules = preload("res://scripts/rules.gd")

var solids: Array[Rect2] = []        # HUBS, TOWERS, TRENCH legs: solid for robots and FUEL
var trench_arms: Array[Rect2] = []   # solid only for robots taller than TRENCH_CLEAR_HEIGHT
var bumps: Array[Rect2] = []         # robots drive over them slowly; FUEL rolls over
var depots := {}                     # alliance -> Rect2
var towers := {}                     # alliance -> Rect2
var hubs := {}                       # alliance -> Rect2
var outposts := {}                   # alliance -> Rect2 (the floor-level opening, a thin strip on the wall)


func _init() -> void:
	for a in ["blue", "red"]:
		var hc: Vector2 = Rules.hub_center(a)
		var hub := Rect2(hc - Vector2.ONE * Rules.HUB_SIZE / 2.0, Vector2.ONE * Rules.HUB_SIZE)
		hubs[a] = hub
		solids.append(hub)
		# Blue-frame pieces, then mirrored for red.
		var cy := Rules.FIELD_WIDTH / 2.0
		var hx := Rules.HUB_CENTER_X
		for s in [-1.0, 1.0]:
			var near: float = cy + s * Rules.HUB_SIZE / 2.0
			var far: float = near + s * Rules.BUMP_WIDTH
			var bump := Rect2(hx - Rules.BUMP_DEPTH / 2.0, minf(near, far), Rules.BUMP_DEPTH, Rules.BUMP_WIDTH)
			bumps.append(_mirror(bump, a))
			# TRENCH: from the BUMP to the guardrail, an arm on two legs; the gap between the legs is the
			# clearance (TRENCH_CLEAR_WIDTH), centred in the span.
			var edge: float = 0.0 if s < 0.0 else Rules.FIELD_WIDTH
			var span_lo := minf(far, edge)
			var span := absf(edge - far)
			var leg := maxf(0.0, (span - Rules.TRENCH_CLEAR_WIDTH) / 2.0)
			var tx := hx - Rules.TRENCH_DEPTH / 2.0
			solids.append(_mirror(Rect2(tx, span_lo, Rules.TRENCH_DEPTH, leg), a))
			solids.append(_mirror(Rect2(tx, span_lo + span - leg, Rules.TRENCH_DEPTH, leg), a))
			trench_arms.append(_mirror(Rect2(tx, span_lo + leg, Rules.TRENCH_DEPTH, span - 2.0 * leg), a))
		var tower := Rect2(0.0, Rules.TOWER_CENTER_Y - Rules.TOWER_WIDTH / 2.0, Rules.TOWER_DEPTH, Rules.TOWER_WIDTH)
		towers[a] = _mirror(tower, a)
		solids.append(towers[a])
		depots[a] = _mirror(Rect2(0.0, Rules.DEPOT_CENTER_Y - Rules.DEPOT_WIDTH / 2.0, Rules.DEPOT_DEPTH, Rules.DEPOT_WIDTH), a)
		outposts[a] = _mirror(Rect2(0.0, Rules.OUTPOST_CENTER_Y - Rules.OUTPOST_OPENING / 2.0, 0.05, Rules.OUTPOST_OPENING), a)


static func _mirror(r: Rect2, alliance: String) -> Rect2:
	if alliance == "blue":
		return r
	return Rect2(Rules.FIELD_LENGTH - r.end.x, Rules.FIELD_WIDTH - r.end.y, r.size.x, r.size.y)


## Pushes a circle (centre p, radius r) out of the walls and the given rectangles. Returns
## [new centre, collision normal (ZERO = no contact)].
static func push_out(p: Vector2, r: float, rects: Array[Rect2]) -> Array:
	var n := Vector2.ZERO
	# Field boundary (alliance walls and guardrails).
	if p.x < r:
		p.x = r
		n += Vector2.RIGHT
	elif p.x > Rules.FIELD_LENGTH - r:
		p.x = Rules.FIELD_LENGTH - r
		n += Vector2.LEFT
	if p.y < r:
		p.y = r
		n += Vector2.DOWN
	elif p.y > Rules.FIELD_WIDTH - r:
		p.y = Rules.FIELD_WIDTH - r
		n += Vector2.UP
	for rc in rects:
		if p.x < rc.position.x - r or p.x > rc.end.x + r or p.y < rc.position.y - r or p.y > rc.end.y + r:
			continue
		var q := Vector2(clampf(p.x, rc.position.x, rc.end.x), clampf(p.y, rc.position.y, rc.end.y))
		var d := p - q
		var dist := d.length()
		if dist >= r:
			continue
		var dir: Vector2
		if dist > 1e-6:
			dir = d / dist
		else:   # centre inside the rectangle: out through the nearest side
			var to_sides := [p.x - rc.position.x, rc.end.x - p.x, p.y - rc.position.y, rc.end.y - p.y]
			var k: int = to_sides.find(to_sides.min())
			dir = [Vector2.LEFT, Vector2.RIGHT, Vector2.UP, Vector2.DOWN][k]
			q = p + dir * float(to_sides[k])
		p = q + dir * r
		n += dir
	return [p, n.normalized() if n != Vector2.ZERO else Vector2.ZERO]


## Robots: walls + solids, plus the TRENCH arms for robots too tall to fit under them.
func robot_obstacles(height: float) -> Array[Rect2]:
	var out: Array[Rect2] = solids.duplicate()
	if height > Rules.TRENCH_CLEAR_HEIGHT:
		out.append_array(trench_arms)
	return out


## True if a robot (centre p, radius r) touches a BUMP.
func on_bump(p: Vector2, r := 0.0) -> bool:
	for b in bumps:
		if b.grow(r).has_point(p):
			return true
	return false
