## The field F.E.L.I.X. knows perfectly (coded, never learned): for each place it may want to go, the
## shortest drivable route length from every spot of the field, around the HUBS, TOWERS and TRENCH legs
## (8-connected grid, GRID metres, cells closer than the robot radius to anything solid are not drivable).
## Everything is computed in the BLUE frame; a red robot asks with its position rotated 180 degrees.
extends RefCounted

const Rules = preload("res://scripts/rules.gd")
const Field = preload("res://scripts/field.gd")

const GRID := 0.2
const TARGETS := ["shoot", "tower", "outpost", "depot", "neutral"]
const SHOOT_RANGE := Vector2(2.2, 3.4)   # m from the HUB centre where the default shooter scores

var cols := 0
var rows := 0
var free := PackedByteArray()
var dist := {}                            # target -> PackedFloat32Array (m, INF = unreachable)
var _hk := PackedFloat32Array()
var _hv := PackedInt32Array()


func _init(field: Field, robot_radius: float, robot_height: float) -> void:
	cols = int(ceil(Rules.FIELD_LENGTH / GRID))
	rows = int(ceil(Rules.FIELD_WIDTH / GRID))
	free.resize(cols * rows)
	var obstacles: Array[Rect2] = field.robot_obstacles(robot_height)
	for cy in rows:
		for cx in cols:
			var p := center(cy * cols + cx)
			var ok := p.x >= robot_radius and p.y >= robot_radius and p.x <= Rules.FIELD_LENGTH - robot_radius \
				and p.y <= Rules.FIELD_WIDTH - robot_radius
			for rc in obstacles:
				if ok and rc.grow(robot_radius).has_point(p):
					ok = false
			free[cy * cols + cx] = 1 if ok else 0
	var hub := Rules.hub_center("blue")
	var tower: Rect2 = field.towers.blue
	var r := robot_radius + 0.05
	var tower_spots := [Vector2(tower.get_center().x, tower.position.y - r), Vector2(tower.end.x + r, tower.get_center().y),
		Vector2(tower.get_center().x, tower.end.y + r)]
	var box := Rect2(Rules.CENTER - Rules.NEUTRAL_BOX / 2.0, Rules.NEUTRAL_BOX)
	var depot: Rect2 = field.depots.blue
	for t in TARGETS:
		var seeds: Array[int] = []
		for c in cols * rows:
			if free[c] == 0:
				continue
			var p := center(c)
			var hit := false
			match t:
				"shoot":
					var d := p.distance_to(hub)
					hit = p.x <= Rules.ALLIANCE_ZONE_DEPTH and d >= SHOOT_RANGE.x and d <= SHOOT_RANGE.y \
						and not _crosses(p, hub, tower)
				"tower":
					for s in tower_spots:
						hit = hit or p.distance_to(s) < GRID * 0.75
				"outpost":
					hit = p.distance_to(Vector2(robot_radius + 0.1, Rules.OUTPOST_CENTER_Y)) < GRID * 1.5
				"depot":
					hit = absf(p.y - depot.get_center().y) < depot.size.y / 2.0 and p.x < robot_radius + 0.3
				"neutral":
					hit = box.has_point(p)
			if hit:
				seeds.append(c)
		dist[t] = _dijkstra(seeds)


func center(c: int) -> Vector2:
	return Vector2((c % cols + 0.5) * GRID, (c / cols + 0.5) * GRID)


func cell(p: Vector2) -> int:
	return clampi(int(p.y / GRID), 0, rows - 1) * cols + clampi(int(p.x / GRID), 0, cols - 1)


static func _crosses(a: Vector2, b: Vector2, rc: Rect2) -> bool:
	for k in 20:
		if rc.has_point(a.lerp(b, k / 19.0)):
			return true
	return false


func _dijkstra(seeds: Array[int]) -> PackedFloat32Array:
	var d := PackedFloat32Array()
	d.resize(cols * rows)
	d.fill(INF)
	_hk = PackedFloat32Array()
	_hv = PackedInt32Array()
	for s in seeds:
		d[s] = 0.0
		_push(0.0, s)
	var steps := [[1, 0, 1.0], [-1, 0, 1.0], [0, 1, 1.0], [0, -1, 1.0], [1, 1, 1.4142], [1, -1, 1.4142], [-1, 1, 1.4142], [-1, -1, 1.4142]]
	while not _hk.is_empty():
		var cost := _hk[0]
		var c := _hv[0]
		_pop()
		if cost > d[c]:
			continue
		var cx := c % cols
		var cy := c / cols
		for st in steps:
			var nx: int = cx + st[0]
			var ny: int = cy + st[1]
			if nx < 0 or ny < 0 or nx >= cols or ny >= rows:
				continue
			var n := ny * cols + nx
			if free[n] == 0:
				continue
			var nd: float = d[c] + st[2] * GRID
			if nd < d[n]:
				d[n] = nd
				_push(nd, n)
	return d


## Binary min-heap of (cost, cell) for the Dijkstra (members: packed arrays are passed by value).
func _push(k: float, v: int) -> void:
	_hk.append(k)
	_hv.append(v)
	var i := _hk.size() - 1
	while i > 0:
		var p := (i - 1) / 2
		if _hk[p] <= _hk[i]:
			break
		var tk := _hk[p]; _hk[p] = _hk[i]; _hk[i] = tk
		var tv := _hv[p]; _hv[p] = _hv[i]; _hv[i] = tv
		i = p


func _pop() -> void:
	var last := _hk.size() - 1
	_hk[0] = _hk[last]
	_hv[0] = _hv[last]
	_hk.resize(last)
	_hv.resize(last)
	var i := 0
	while true:
		var l := 2 * i + 1
		var m := i
		if l < last and _hk[l] < _hk[m]:
			m = l
		if l + 1 < last and _hk[l + 1] < _hk[m]:
			m = l + 1
		if m == i:
			break
		var tk := _hk[m]; _hk[m] = _hk[i]; _hk[i] = tk
		var tv := _hv[m]; _hv[m] = _hv[i]; _hv[i] = tv
		i = m


## Route to `target` from p (blue frame): [unit direction of the next step, route length in m]. From a
## spot that is not drivable (touching something), the nearest drivable neighbour is used.
func route(target: String, p: Vector2) -> Array:
	var d: PackedFloat32Array = dist[target]
	var c := cell(p)
	if free[c] == 0 or d[c] >= INF:
		var best := -1
		var bd := INF
		for dy in range(-2, 3):
			for dx in range(-2, 3):
				var nx := c % cols + dx
				var ny := c / cols + dy
				if nx >= 0 and ny >= 0 and nx < cols and ny < rows and free[ny * cols + nx] == 1 and d[ny * cols + nx] < bd:
					bd = d[ny * cols + nx]
					best = ny * cols + nx
		if best < 0:
			return [Vector2.ZERO, 20.0]
		return [(center(best) - p).normalized(), bd + p.distance_to(center(best))]
	if d[c] == 0.0:
		return [Vector2.ZERO, 0.0]
	# Steepest descent over the 8 neighbours.
	var best_n := c
	var best_v := d[c]
	for dy in [-1, 0, 1]:
		for dx in [-1, 0, 1]:
			var nx: int = c % cols + dx
			var ny: int = c / cols + dy
			if nx >= 0 and ny >= 0 and nx < cols and ny < rows and d[ny * cols + nx] < best_v:
				best_v = d[ny * cols + nx]
				best_n = ny * cols + nx
	return [(center(best_n) - p).normalized(), d[c]]
