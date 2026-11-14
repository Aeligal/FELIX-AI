## Shortest-path distance to the goal, precomputed once per level.
##
## Each cell is split into NAV_SUBDIV x NAV_SUBDIV sub-cells. Sub-cells too
## close to a wall (NAV_CLEARANCE) are "blocked", so the paths stay away from
## walls and corners. Dijkstra (8 neighbours) from the goal cell gives every
## free sub-cell its distance to the goal (in cells) and the next sub-cell to
## move to. The sim uses this for the progress reward, for obs[9], and for
## the waypoint bearing in obs[7..8].
extends RefCounted

const Config = preload("res://scripts/config.gd")
const INF := 1.0e9

var sub := 1            # sub-cells per cell (per axis)
var w := 0              # sub-grid width
var h := 0              # sub-grid height
var sub_px := 1.0       # sub-cell size in pixels
var free := PackedByteArray()
var dist := PackedFloat64Array()   # cells to goal, INF if unreachable
var next := PackedInt32Array()     # next sub-cell toward goal, -1 at goal


func build(level) -> void:
	sub = Config.NAV_SUBDIV
	w = level.width * sub
	h = level.height * sub
	sub_px = Config.CELL_SIZE / sub
	free.resize(w * h)
	dist.resize(w * h)
	next.resize(w * h)
	dist.fill(INF)
	next.fill(-1)
	for sy in h:
		for sx in w:
			free[sy * w + sx] = 1 if _is_clear(level, center(sy * w + sx)) else 0

	# Goal sub-cells are always free and are the Dijkstra sources.
	var heap := _Heap.new()
	for gy in sub:
		for gx in sub:
			var i: int = (level.goal.y * sub + gy) * w + (level.goal.x * sub + gx)
			free[i] = 1
			dist[i] = 0.0
			heap.push(0.0, i)

	var step_cost := 1.0 / sub
	var diag_cost := sqrt(2.0) / sub
	while not heap.empty():
		var top_key := heap.top_key()
		var i := heap.pop()
		if top_key > dist[i]:
			continue                            # stale heap entry
		var x := i % w
		var y := i / w
		for dy in [-1, 0, 1]:
			for dx in [-1, 0, 1]:
				if dx == 0 and dy == 0:
					continue
				var nx: int = x + dx
				var ny: int = y + dy
				if not _free(nx, ny):
					continue
				# No diagonal corner cutting.
				if dx != 0 and dy != 0 and (not _free(x + dx, y) or not _free(x, y + dy)):
					continue
				var nd := dist[i] + (diag_cost if dx != 0 and dy != 0 else step_cost)
				var n: int = ny * w + nx
				if nd < dist[n]:
					dist[n] = nd
					next[n] = i
					heap.push(nd, n)


## Pixel center of sub-cell i.
func center(i: int) -> Vector2:
	return Vector2((i % w + 0.5) * sub_px, (i / w + 0.5) * sub_px)


## Shortest-path distance (in cells) from pixel position p to the goal.
## Continuous: min over nearby free sub-cells of (their distance + straight
## line to them). Returns {"dist": float, "cell": sub-cell index or -1}.
func query(p: Vector2) -> Dictionary:
	var sx := int(floor(p.x / sub_px))
	var sy := int(floor(p.y / sub_px))
	for radius in [2, 4, 8]:
		var best := INF
		var best_i := -1
		for y in range(sy - radius, sy + radius + 1):
			for x in range(sx - radius, sx + radius + 1):
				if not _free(x, y):
					continue
				var i := y * w + x
				if dist[i] >= INF:
					continue
				var d := dist[i] + p.distance_to(center(i)) / Config.CELL_SIZE
				if d < best:
					best = d
					best_i = i
		if best_i >= 0:
			return {"dist": best, "cell": best_i}
	return {"dist": INF, "cell": -1}


## Points along the shortest path from sub-cell i, up to `lookahead` cells
## ahead, nearest first.
func path_from(i: int, lookahead: float) -> Array[Vector2]:
	var points: Array[Vector2] = [center(i)]
	var travelled := 0.0
	while next[i] >= 0 and travelled < lookahead:
		var n := next[i]
		travelled += center(i).distance_to(center(n)) / Config.CELL_SIZE
		i = n
		points.append(center(i))
	return points


func _free(x: int, y: int) -> bool:
	return x >= 0 and y >= 0 and x < w and y < h and free[y * w + x] == 1


## True if point p is on floor and at least NAV_CLEARANCE px from every wall.
func _is_clear(level, p: Vector2) -> bool:
	var cs := Config.CELL_SIZE
	var cx := int(floor(p.x / cs))
	var cy := int(floor(p.y / cs))
	if level.is_wall(cx, cy):
		return false
	var reach := int(ceil(Config.NAV_CLEARANCE / cs))
	for y in range(cy - reach, cy + reach + 1):
		for x in range(cx - reach, cx + reach + 1):
			if not level.is_wall(x, y):
				continue
			var ddx: float = max(x * cs - p.x, 0.0, p.x - (x + 1) * cs)
			var ddy: float = max(y * cs - p.y, 0.0, p.y - (y + 1) * cs)
			if ddx * ddx + ddy * ddy < Config.NAV_CLEARANCE * Config.NAV_CLEARANCE:
				return false
	return true


## Minimal binary min-heap of (key, index) pairs. Keys are 64-bit floats
## (a Vector2 would round them to 32 bits and break the stale-entry check).
class _Heap:
	var keys := PackedFloat64Array()
	var vals := PackedInt32Array()

	func empty() -> bool:
		return keys.is_empty()

	func top_key() -> float:
		return keys[0]

	func push(key: float, index: int) -> void:
		keys.append(key)
		vals.append(index)
		var c := keys.size() - 1
		while c > 0:
			var p := (c - 1) / 2
			if keys[p] <= keys[c]:
				break
			_swap(p, c)
			c = p

	## Removes the smallest entry and returns its index.
	func pop() -> int:
		var top := vals[0]
		var n := keys.size() - 1
		keys[0] = keys[n]
		vals[0] = vals[n]
		keys.resize(n)
		vals.resize(n)
		var c := 0
		while true:
			var l := 2 * c + 1
			var r := l + 1
			var m := c
			if l < n and keys[l] < keys[m]:
				m = l
			if r < n and keys[r] < keys[m]:
				m = r
			if m == c:
				break
			_swap(m, c)
			c = m
		return top

	func _swap(a: int, b: int) -> void:
		var k := keys[a]
		keys[a] = keys[b]
		keys[b] = k
		var v := vals[a]
		vals[a] = vals[b]
		vals[b] = v
