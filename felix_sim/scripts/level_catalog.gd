## Finds the level files (levels/levelNN.txt), sorted by number, and reads
## their name, size and difficulty numbers for the level selector.
extends RefCounted

const Config = preload("res://scripts/config.gd")
const Level = preload("res://scripts/level.gd")
const LevelStats = preload("res://scripts/level_stats.gd")

## One Dictionary per level, sorted by number:
## {number, path, name, width, height, route_length, turns, dead_ends, score, error}
## ("error" is "" for a valid level; invalid levels are listed too so the
## selector can show what is wrong with them.)
var entries: Array[Dictionary] = []


## Scans `dir` for <prefix>NN.txt (levelNN.txt, movingNN.txt). Returns the number found.
func discover(dir: String = Config.LEVELS_DIR, prefix: String = "level") -> int:
	entries.clear()
	var numbered: Array = []
	for file in DirAccess.get_files_at(dir):
		# <prefix>NN.txt (NN = one or more digits)
		if not (file.begins_with(prefix) and file.ends_with(".txt")):
			continue
		var digits := file.substr(prefix.length(), file.length() - prefix.length() - 4)
		if digits.is_empty() or not digits.is_valid_int():
			continue
		numbered.append([int(digits), dir.path_join(file)])
	numbered.sort_custom(func(a, b): return a[0] < b[0])
	for item in numbered:
		entries.append(describe(item[1], entries.size() + 1))
	return entries.size()


## Reads one level file. `index` (1-based position in the list) gives the
## default name "Level N".
static func describe(path: String, index: int) -> Dictionary:
	var level := Level.new()
	var err := level.load_file(path)
	var e := {"number": index, "path": path, "name": level.name if level.name != "" else "Level %d" % index,
		"width": level.width, "height": level.height, "route_length": 0, "turns": 0,
		"dead_ends": 0, "score": 0, "error": err}
	if err == "":
		e.merge(LevelStats.compute(level), true)
	return e


func count() -> int:
	return entries.size()


## Entry for level n (1-based).
func entry(n: int) -> Dictionary:
	return entries[n - 1]
