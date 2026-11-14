## A level loaded from a text file:  '#' wall, '.' floor, 'S' start, 'G' goal,
## optional ';' comment lines at the top (';name=Display name').
## Pure data + validation. No nodes, no rendering.
extends RefCounted

const Config = preload("res://scripts/config.gd")
const Movers = preload("res://scripts/movers.gd")

var name := ""                   # from ";name=..." (empty if the file has none)
var mover_defs: Array[Dictionary] = []   # moving walls, from ";mover ..." lines (movers.gd)
var width := 0
var height := 0
var walls := PackedByteArray()   # 1 = wall, 0 = floor; index = y * width + x
var start := Vector2i(-1, -1)
var goal := Vector2i(-1, -1)


## Loads a level file. Returns "" on success or a human-readable error.
func load_file(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return "cannot open level file '%s' (error %d)" % [path, FileAccess.get_open_error()]
	return parse(f.get_as_text())


## Parses level text. Returns "" on success or an error message.
## Optional comment lines starting with ';' may come before the map; the
## first ";name=..." among them sets the display name.
func parse(text: String) -> String:
	var lines: Array[String] = []
	name = ""
	mover_defs = []
	for raw in text.split("\n"):
		var line := raw.strip_edges(false, true)   # drop trailing spaces / \r
		if line.begins_with(";"):
			if not lines.is_empty():
				return "comment line after the map (comments starting with ';' must be at the top)"
			var comment := line.substr(1).strip_edges()
			if name == "" and comment.begins_with("name="):
				name = comment.substr(5).strip_edges()
			elif comment.begins_with("mover "):
				var m: Dictionary = Movers.parse(comment)
				if m.has("error"):
					return m.error
				mover_defs.append(m.def)
			continue
		if line != "":
			lines.append(line)
	if lines.is_empty():
		return "level is empty"
	height = lines.size()
	width = lines[0].length()
	if width > Config.MAX_LEVEL_WIDTH or height > Config.MAX_LEVEL_HEIGHT:
		return "level is %d x %d cells, the maximum is %d x %d" % [width, height,
			Config.MAX_LEVEL_WIDTH, Config.MAX_LEVEL_HEIGHT]
	walls.resize(width * height)
	start = Vector2i(-1, -1)
	goal = Vector2i(-1, -1)
	for y in height:
		if lines[y].length() != width:
			return "level row %d has length %d, expected %d" % [y, lines[y].length(), width]
		for x in width:
			var c := lines[y][x]
			walls[y * width + x] = 1 if c == "#" else 0
			match c:
				"#", ".":
					pass
				"S":
					if start.x >= 0:
						return "level has more than one start 'S'"
					start = Vector2i(x, y)
				"G":
					if goal.x >= 0:
						return "level has more than one goal 'G'"
					goal = Vector2i(x, y)
				_:
					return "unknown character '%s' at row %d, column %d" % [c, y, x]
	if start.x < 0:
		return "level has no start 'S'"
	if goal.x < 0:
		return "level has no goal 'G'"
	var narrow := first_narrow_cell()
	if narrow.x >= 0:
		return "passage only 1 cell wide at row %d, column %d (corridors must be at least 2 cells wide)" % [
			narrow.y, narrow.x]
	if cell_path_length(start, goal) < 0:
		return "no path from S to G (check the walls)"
	for i in mover_defs.size():
		var err: String = Movers.validate(mover_defs[i], self, i)
		if err != "":
			return err
	return ""


## Corridors must be at least 2 cells wide: every floor cell has to be part of
## some 2 x 2 block of floor. Returns the first cell that is not, or (-1, -1).
func first_narrow_cell() -> Vector2i:
	for y in height:
		for x in width:
			if is_wall(x, y):
				continue
			var ok := false
			for oy in [-1, 0]:
				for ox in [-1, 0]:
					if not (is_wall(x + ox, y + oy) or is_wall(x + ox + 1, y + oy)
							or is_wall(x + ox, y + oy + 1) or is_wall(x + ox + 1, y + oy + 1)):
						ok = true
			if not ok:
				return Vector2i(x, y)
	return Vector2i(-1, -1)


## True for walls and for anything outside the map.
func is_wall(x: int, y: int) -> bool:
	if x < 0 or y < 0 or x >= width or y >= height:
		return true
	return walls[y * width + x] == 1


## Breadth-first search over cells (4-neighbours). Returns the number of
## moves from a to b, or -1 if b cannot be reached.
func cell_path_length(a: Vector2i, b: Vector2i) -> int:
	var dist := PackedInt32Array()
	dist.resize(width * height)
	dist.fill(-1)
	var queue: Array[Vector2i] = [a]
	dist[a.y * width + a.x] = 0
	var head := 0
	while head < queue.size():
		var c: Vector2i = queue[head]
		head += 1
		if c == b:
			return dist[c.y * width + c.x]
		for d in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
			var n: Vector2i = c + d
			if not is_wall(n.x, n.y) and dist[n.y * width + n.x] < 0:
				dist[n.y * width + n.x] = dist[c.y * width + c.x] + 1
				queue.append(n)
	return -1
