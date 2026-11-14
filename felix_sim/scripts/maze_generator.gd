## Random mazes from a seed: the same (seed, difficulty) always gives the same maze.
##
## How a maze is made:
##   1. A coarse grid of "blocks" (corridor squares 2 or 3 cells wide, with 1-cell
##      walls between them) is carved into a perfect maze (a tree: exactly one way
##      between any two blocks) by a randomized depth-first search. A "straight"
##      bias decides how often the carving keeps going straight (long corridors)
##      instead of turning (zig-zags).
##   2. S and G are placed on two blocks whose route length is in the
##      difficulty's range (so the route always fits the 600-step limit).
##   3. Side branches off the route (the dead ends) are kept or filled in, with
##      the difficulty's probability.
##   4. The result must pass ALL of: the level validator (S, G, size, 2-wide
##      corridors, a path), the robot-clearance check, and a real drive by the
##      scripted baseline to the goal within the episode step limit.
##      If anything fails, the next "attempt" of the same seed is tried (also
##      deterministic), so an impossible maze is never returned.
extends RefCounted

const Config = preload("res://scripts/config.gd")
const SimCore = preload("res://scripts/sim_core.gd")
const Scripted = preload("res://scripts/scripted_policy.gd")
const Lookahead = preload("res://scripts/lookahead_policy.gd")

const MAX_ATTEMPTS := 50
const STUCK_STEPS := 120   # validation gives up on a variant after 6 s without progress
const DIRS: Array[Vector2i] = [Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0), Vector2i(0, -1)]


static func difficulty_count(family: String = "") -> int:
	return _table(family).size()


static func difficulty_name(d: int, family: String = "") -> String:
	return _table(family)[d - 1].name


## "" = static mazes (MAZE_DIFFICULTIES), "moving" = mazes with moving walls.
static func _table(family: String) -> Array[Dictionary]:
	return Config.MOVING_DIFFICULTIES if family == "moving" else Config.MAZE_DIFFICULTIES


## Returns {"ok": bool, "core": SimCore with the maze loaded, "text": String,
##          "attempts": int, "scripted_steps": int, "error": String}.
static func generate(seed: int, difficulty: int, family: String = "") -> Dictionary:
	if family != "" and family != "moving":
		return {"ok": false, "error": "unknown maze family '%s' (use \"\" or \"moving\")" % family}
	if difficulty < 1 or difficulty > difficulty_count(family):
		return {"ok": false, "error": "difficulty must be 1 to %d" % difficulty_count(family)}
	if seed < 0:
		return {"ok": false, "error": "maze seed must be 0 or more"}
	var p: Dictionary = _table(family)[difficulty - 1]
	var moving := family == "moving"
	var last_error := ""
	for attempt in MAX_ATTEMPTS:
		var rng := RandomNumberGenerator.new()
		# Plain integer arithmetic (not hash()) so the mapping never changes between Godot versions.
		rng.seed = seed * 1000003 + difficulty * 7919 + attempt * 104729 + (500009 if moving else 1)
		var layout := _make_layout(rng, p, ("Random moving maze #%d (%s)" if moving else "Random maze #%d (%s)") % [seed, p.name])
		if layout.is_empty():
			last_error = "no S/G pair with a route in range"
			continue
		var text: String = layout.text
		if moving:
			text = _add_movers(rng, p, layout)
		var core := SimCore.new()
		var err: String = core.load_level_text(text)
		if err != "":
			last_error = err          # should not happen by construction; tests count this
			continue
		var steps := _scripted_steps(core, moving)
		if steps < 0:
			last_error = ("look-ahead reference driver" if moving else "scripted baseline") + " could not drive it in time"
			continue
		return {"ok": true, "core": core, "text": text, "attempts": attempt + 1, "scripted_steps": steps, "error": ""}
	return {"ok": false, "error": "no valid maze after %d attempts (last problem: %s)" % [MAX_ATTEMPTS, last_error]}


## Steps the scripted baseline (or, with moving walls, the look-ahead
## reference driver) needs to reach the goal (start seed 0), or -1.
static func _scripted_steps(core, lookahead := false) -> int:
	var obs: Array = core.reset(0)
	core.max_steps = Config.MAX_EPISODE_STEPS
	var best_dist: float = core.path_dist
	var last_gain := 0
	while true:
		var a: Array = Lookahead.act(core) if lookahead else Scripted.act(obs)
		var r: Dictionary = core.step(a[0], a[1])
		obs = r.obs
		# Stuck (no half-cell of progress for 6 s): give up on this variant early.
		if core.path_dist < best_dist - 0.5:
			best_dist = core.path_dist
			last_gain = core.steps
		elif core.steps - last_gain > STUCK_STEPS:
			return -1
		if r.done or r.truncated:
			return core.steps if r.event == "goal" else -1
	return -1


## Builds the maze: {"text", "route": [block, ...] from S to G, "links", "cols", "rows",
## "width"}, or {} if no S/G pair fits the route range.
static func _make_layout(rng: RandomNumberGenerator, p: Dictionary, name: String) -> Dictionary:
	var cols: int = p.cols
	var rows: int = p.rows
	var n := cols * rows
	# links[i] = bit mask of open directions from block i (bit k = DIRS[k]).
	var links := PackedInt32Array()
	links.resize(n)
	var visited := PackedByteArray()
	visited.resize(n)

	# 1. Randomized depth-first carving with a straight-ahead bias.
	var start_block := rng.randi_range(0, n - 1)
	var stack: Array[int] = [start_block]
	var came_dir: Array[int] = [-1]
	visited[start_block] = 1
	while not stack.is_empty():
		var c: int = stack.back()
		var last_dir: int = came_dir.back()
		var options: Array[int] = []
		for k in 4:
			var nb := _neighbour(c, k, cols, rows)
			if nb >= 0 and visited[nb] == 0:
				options.append(k)
		if options.is_empty():
			stack.pop_back()
			came_dir.pop_back()
			continue
		var k: int = options[rng.randi_range(0, options.size() - 1)]
		if last_dir >= 0 and last_dir in options and rng.randf() < p.straight:
			k = last_dir
		var nb := _neighbour(c, k, cols, rows)
		links[c] |= 1 << k
		links[nb] |= 1 << ((k + 2) % 4)
		visited[nb] = 1
		stack.append(nb)
		came_dir.append(k)

	# 2. S and G: S on a random block, G on a block at a route distance in range.
	var s_block := rng.randi_range(0, n - 1)
	var dist := _tree_distances(links, s_block, cols, rows)
	var candidates: Array[int] = []
	for i in n:
		if dist[i] >= p.route[0] and dist[i] <= p.route[1]:
			candidates.append(i)
	if candidates.is_empty():
		return {}
	var g_block: int = candidates[rng.randi_range(0, candidates.size() - 1)]

	# 3. Keep or fill in each side branch hanging off the S-G route.
	var on_route := PackedByteArray()
	on_route.resize(n)
	var route: Array[int] = []
	var b := g_block
	while true:
		on_route[b] = 1
		route.push_front(b)
		if b == s_block:
			break
		for k in 4:   # step to the neighbour one closer to S
			var nb := _neighbour(b, k, cols, rows)
			if nb >= 0 and (links[b] >> k) & 1 == 1 and dist[nb] == dist[b] - 1:
				b = nb
				break
	var keep := PackedByteArray()
	keep.resize(n)
	for i in n:
		keep[i] = on_route[i]
	for i in n:
		if on_route[i] == 0:
			continue
		for k in 4:
			var nb := _neighbour(i, k, cols, rows)
			if nb >= 0 and (links[i] >> k) & 1 == 1 and on_route[nb] == 0:
				if rng.randf() < p.dead_ends:
					_mark_subtree(links, keep, nb, i, cols, rows)

	# 4. Draw: blocks of `width` cells, pitch width + 1, outer wall all round.
	var w: int = p.width
	var pitch := w + 1
	var W := cols * pitch + 1
	var H := rows * pitch + 1
	var grid: Array = []
	for y in H:
		var row := PackedByteArray()
		row.resize(W)
		row.fill(1)
		grid.append(row)
	for i in n:
		if keep[i] == 0:
			continue
		var bx := 1 + (i % cols) * pitch
		var by := 1 + (i / cols) * pitch
		for y in range(by, by + w):
			for x in range(bx, bx + w):
				grid[y][x] = 0
		for k in [0, 1]:   # open the wall to the right / below if linked and kept
			var nb := _neighbour(i, k, cols, rows)
			if nb >= 0 and (links[i] >> k) & 1 == 1 and keep[nb] == 1:
				for t in w:
					if k == 0:
						grid[by + t][bx + w] = 0
					else:
						grid[by + w][bx + t] = 0
	var lines: Array[String] = [";name=" + name]
	var s := Vector2i(1 + (s_block % cols) * pitch + w / 2, 1 + (s_block / cols) * pitch + w / 2)
	var g := Vector2i(1 + (g_block % cols) * pitch + w / 2, 1 + (g_block / cols) * pitch + w / 2)
	for y in H:
		var line := ""
		for x in W:
			if Vector2i(x, y) == s:
				line += "S"
			elif Vector2i(x, y) == g:
				line += "G"
			else:
				line += "#" if grid[y][x] == 1 else "."
		lines.append(line)
	return {"text": "\n".join(lines) + "\n", "route": route, "links": links, "cols": cols, "rows": rows,
		"width": w}


## Adds ';mover' lines on route blocks (never the first or last block, so S and G
## stay clear): sliding doors and sweepers (predictable) and random blocks.
static func _add_movers(rng: RandomNumberGenerator, p: Dictionary, layout: Dictionary) -> String:
	var route: Array = layout.route
	var w: int = layout.width
	var pitch := w + 1
	var cols: int = layout.cols
	var candidates: Array = route.slice(1, route.size() - 1)
	# Shuffle (deterministically) and use one block per moving wall.
	for i in range(candidates.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var t = candidates[i]
		candidates[i] = candidates[j]
		candidates[j] = t
	var lines: Array[String] = []
	var want: Array[String] = []
	for k in p.patrols:
		want.append("patrol")
	for k in p.randoms:
		want.append("random")
	var speed: float = p.speed
	for kind in want:
		if candidates.is_empty():
			break
		var blk: int = candidates.pop_back()
		var bx := 1 + (blk % cols) * pitch
		var by := 1 + (blk / cols) * pitch
		var i := route.find(blk)
		# Direction of travel through this block: from the previous to the next route block.
		var d_in: int = route[i] - route[i - 1]
		var horizontal := absi(d_in) == 1
		var v := snappedf(speed * rng.randf_range(0.8, 1.0), 0.05)
		var phase := snappedf(rng.randf(), 0.05)
		if kind == "random":
			lines.append(";mover random size=1x1 zone=%d,%d,%d,%d speed=%s" % [bx, by, bx + w - 1, by + w - 1, v])
		elif rng.randf() < 0.5:
			# Sliding door: a 1x2 / 2x1 block slides across the corridor, so the free half alternates.
			if horizontal:
				lines.append(";mover patrol size=1x2 from=%d,%d to=%d,%d speed=%s phase=%s" % [bx + 1, by, bx + 1, by + w - 2, v, phase])
			else:
				lines.append(";mover patrol size=2x1 from=%d,%d to=%d,%d speed=%s phase=%s" % [bx, by + 1, bx + w - 2, by + 1, v, phase])
		else:
			# Sweeper: a 1x1 block runs along one lane (a random side) of the block.
			var lane := rng.randi_range(0, 1) * (w - 1)
			if horizontal:
				lines.append(";mover patrol size=1x1 from=%d,%d to=%d,%d speed=%s phase=%s" % [bx, by + lane, bx + w - 1, by + lane, v, phase])
			else:
				lines.append(";mover patrol size=1x1 from=%d,%d to=%d,%d speed=%s phase=%s" % [bx + lane, by, bx + lane, by + w - 1, v, phase])
	var text: String = layout.text
	var first_newline := text.find("\n")
	return text.substr(0, first_newline + 1) + "\n".join(lines) + ("\n" if not lines.is_empty() else "") + text.substr(first_newline + 1)


static func _neighbour(i: int, k: int, cols: int, rows: int) -> int:
	var x := i % cols + DIRS[k].x
	var y := i / cols + DIRS[k].y
	if x < 0 or y < 0 or x >= cols or y >= rows:
		return -1
	return y * cols + x


static func _tree_distances(links: PackedInt32Array, from: int, cols: int, rows: int) -> PackedInt32Array:
	var dist := PackedInt32Array()
	dist.resize(links.size())
	dist.fill(-1)
	dist[from] = 0
	var queue: Array[int] = [from]
	var head := 0
	while head < queue.size():
		var c: int = queue[head]
		head += 1
		for k in 4:
			var nb := _neighbour(c, k, cols, rows)
			if nb >= 0 and (links[c] >> k) & 1 == 1 and dist[nb] < 0:
				dist[nb] = dist[c] + 1
				queue.append(nb)
	return dist


## Marks the whole subtree starting at `root` (entered from `parent`) as kept.
static func _mark_subtree(links: PackedInt32Array, keep: PackedByteArray, root: int, parent: int, cols: int, rows: int) -> void:
	var stack: Array[int] = [root]
	var from: Array[int] = [parent]
	while not stack.is_empty():
		var c: int = stack.pop_back()
		var p: int = from.pop_back()
		keep[c] = 1
		for k in 4:
			var nb := _neighbour(c, k, cols, rows)
			if nb >= 0 and nb != p and (links[c] >> k) & 1 == 1:
				stack.append(nb)
				from.append(c)
