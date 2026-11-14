## Difficulty numbers for a level (shown in the level selector and in
## levels/LEVELS.md). Pure functions of the level grid, on whole cells:
##
##   route length  = fewest cell-to-cell moves from S to G (BFS, 4 neighbours)
##   turns         = fewest changes of direction needed to drive from S to G
##                   (so a straight 3-wide corridor counts 0, not the zig-zag
##                   a cell path could take inside it)
##   dead ends     = side regions off the route that you must drive into and
##                   back out of (see dead_end_branches())
##   score         = route length + 3 x turns + 5 x dead ends
extends RefCounted

const Config = preload("res://scripts/config.gd")

const DIRS: Array[Vector2i] = [Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0), Vector2i(0, -1)]


## Returns {"route_length", "turns", "dead_ends", "score"} for a parsed level.
static func compute(level) -> Dictionary:
	var length: int = level.cell_path_length(level.start, level.goal)
	var turns := min_turns(level)
	var dead_ends := dead_end_branches(level).size()
	return {"route_length": length, "turns": turns, "dead_ends": dead_ends,
		"score": length + Config.SCORE_PER_TURN * turns + Config.SCORE_PER_DEAD_END * dead_ends}


## BFS distance (in moves) from `from` to every cell; -1 for walls / unreachable.
static func distances(level, from: Vector2i) -> PackedInt32Array:
	var dist := PackedInt32Array()
	dist.resize(level.width * level.height)
	dist.fill(-1)
	dist[from.y * level.width + from.x] = 0
	var queue: Array[Vector2i] = [from]
	var head := 0
	while head < queue.size():
		var c: Vector2i = queue[head]
		head += 1
		for d in DIRS:
			var n: Vector2i = c + d
			if not level.is_wall(n.x, n.y) and dist[n.y * level.width + n.x] < 0:
				dist[n.y * level.width + n.x] = dist[c.y * level.width + c.x] + 1
				queue.append(n)
	return dist


## Fewest direction changes on any S -> G route. 0-1 BFS over (cell, direction):
## moving straight on costs 0, turning on the spot costs 1. The first
## direction is free (the robot may start facing any way).
static func min_turns(level) -> int:
	var n: int = level.width * level.height
	var cost := PackedInt32Array()
	cost.resize(n * 4)
	cost.fill(1 << 30)
	# Two buckets: states reached with the current number of turns, and with one more.
	var current: Array[int] = []
	var next: Array[int] = []
	var s: int = level.start.y * level.width + level.start.x
	for d in 4:
		cost[s * 4 + d] = 0
		current.append(s * 4 + d)
	var turns := 0
	while not current.is_empty():
		while not current.is_empty():
			var state: int = current.pop_back()
			if cost[state] < turns:
				continue                       # already reached with fewer turns
			var cell := state / 4
			var d := state % 4
			var x: int = cell % level.width
			var y: int = cell / level.width
			if x == level.goal.x and y == level.goal.y:
				return turns
			var nx: int = x + DIRS[d].x
			var ny: int = y + DIRS[d].y
			if not level.is_wall(nx, ny):        # straight on: same number of turns
				var ns: int = (ny * level.width + nx) * 4 + d
				if turns < cost[ns]:
					cost[ns] = turns
					current.append(ns)
			for d2 in 4:                          # turn on the spot: one more
				var ts: int = cell * 4 + d2
				if turns + 1 < cost[ts]:
					cost[ts] = turns + 1
					next.append(ts)
		current = next
		next = []
		turns += 1
	return -1


## Dead-end branches: for each floor cell, "detour" = how many extra moves a
## trip S -> cell -> G costs compared to the shortest route. Cells on or next
## to the route have a small detour (a 3-wide corridor's far side or a bend's
## outer corner is at most 8). Connected regions of cells with a detour above
## DEAD_END_REGION_DETOUR whose deepest cell reaches DEAD_END_MIN_DETOUR (about
## 6 cells deep) are dead-end branches. Returns one Array[Vector2i] per branch.
static func dead_end_branches(level) -> Array:
	var from_s := distances(level, level.start)
	var from_g := distances(level, level.goal)
	var route: int = from_s[level.goal.y * level.width + level.goal.x]
	var detour := PackedInt32Array()
	detour.resize(level.width * level.height)
	for i in detour.size():
		detour[i] = -1 if from_s[i] < 0 or from_g[i] < 0 else from_s[i] + from_g[i] - route
	var seen := PackedByteArray()
	seen.resize(detour.size())
	var branches: Array = []
	for i in detour.size():
		if seen[i] == 1 or detour[i] <= Config.DEAD_END_REGION_DETOUR:
			continue
		# Flood-fill this region.
		var region: Array[Vector2i] = []
		var deepest := 0
		var stack: Array[int] = [i]
		seen[i] = 1
		while not stack.is_empty():
			var k: int = stack.pop_back()
			var c := Vector2i(k % level.width, k / level.width)
			region.append(c)
			deepest = maxi(deepest, detour[k])
			for d in DIRS:
				var nb: Vector2i = c + d
				if level.is_wall(nb.x, nb.y):
					continue
				var j: int = nb.y * level.width + nb.x
				if seen[j] == 0 and detour[j] > Config.DEAD_END_REGION_DETOUR:
					seen[j] = 1
					stack.append(j)
		if deepest >= Config.DEAD_END_MIN_DETOUR:
			branches.append(region)
	return branches
