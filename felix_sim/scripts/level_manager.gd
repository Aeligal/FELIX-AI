## What the robot drives on. Shared by the UI (main.gd) and the AI protocol.
##
## The SELECTION (what the window shows and what plain resets / human attempts use):
##   source "random": a generated maze (family, difficulty + maze number); family
##                    "" = static mazes, "moving" = mazes with moving walls. With
##                    new_each_attempt on, every new AI episode (and every human
##                    attempt after reaching the goal) moves on to the next maze number.
##   source "level":  hand-made level `selected` of set `level_set`: "" =
##                    levels/levelNN.txt, "moving" = levels/moving/movingNN.txt.
## The AI can also ask for a specific generated maze in its reset ("maze"
## field); that does not change the selection (training uses this).
##
## If the selection changes while an AI episode that uses the selection is
## running, `interrupted` is set and the protocol ends that episode with
## "level_changed" at its next step. Episodes on an explicitly requested maze
## are never interrupted by the UI.
extends RefCounted

signal selection_changed()

const Config = preload("res://scripts/config.gd")
const LevelCatalog = preload("res://scripts/level_catalog.gd")
const LevelStats = preload("res://scripts/level_stats.gd")
const MazeGenerator = preload("res://scripts/maze_generator.gd")

const CACHE_SIZE := 64

var catalog := LevelCatalog.new()          # levels/levelNN.txt
var moving_catalog := LevelCatalog.new()   # levels/moving/movingNN.txt
var core                       # the shared SimCore

# Selection.
var source := "random"         # "random" | "level"
var family := ""               # random mazes: "" (static) | "moving"
var level_set := ""            # hand-made levels: "" | "moving"
var difficulty := 1            # 1..MazeGenerator.difficulty_count(family)
var maze_seed := 1             # maze number (>= 0)
var new_each_attempt := true
var selected := 1              # hand-made level, 1-based (used when source == "level")

# What is in the simulation now.
var loaded_key := ""           # "level:3" or "maze:<seed>:<difficulty>"
var loaded := 0                # hand-made level number loaded, 0 for a generated maze
var loaded_set := ""           # set of the loaded hand-made level ("" or "moving")
var loaded_info := {}          # {"name", "route_length", "turns", "dead_ends", "score", "seed", "difficulty", "family", "movers"}
var interrupted := false
var episode_from_selection := false
var maze_used := false         # an AI episode already ran on the current random maze

var _cache := {}               # key -> {"level", "nav", "info"}
var _cache_order: Array[String] = []


func _init(sim_core, levels_dir: String = Config.LEVELS_DIR) -> void:
	core = sim_core
	catalog.discover(levels_dir)
	moving_catalog.discover(Config.MOVING_LEVELS_DIR, "moving")


func _cat(set: String):
	return moving_catalog if set == "moving" else catalog


## Number of hand-made levels in a set ("" or "moving").
func count(set: String = "") -> int:
	return _cat(set).count()


func entry(n: int, set: String = "") -> Dictionary:
	return _cat(set).entry(n)


func difficulty_count(fam: String = "") -> int:
	return MazeGenerator.difficulty_count(fam)


func selected_name() -> String:
	if source == "random":
		return "Random %smaze #%d (%s)" % ["moving " if family == "moving" else "", maze_seed,
			MazeGenerator.difficulty_name(difficulty, family)]
	return entry(selected, level_set).name if count(level_set) > 0 else ""


## Hand-made level n of a set ("" or "moving"). Returns "" or an error message.
func select_level(n: int, set: String = "") -> String:
	if set != "" and set != "moving":
		return "unknown level set '%s' (use \"\" or \"moving\")" % set
	var label := "moving level" if set == "moving" else "level"
	if n < 1 or n > count(set):
		return "%s %d does not exist (there are %d: 1 to %d)" % [label, n, count(set), count(set)]
	if entry(n, set).error != "":
		return "%s %d (%s) is invalid: %s" % [label, n, entry(n, set).path.get_file(), entry(n, set).error]
	if source == "level" and n == selected and set == level_set:
		return ""
	source = "level"
	selected = n
	level_set = set
	_changed()
	return ""


## Old name, kept for the protocol's set_level and older code.
func select(n: int) -> String:
	return select_level(n)


## Random mazes. d / seed = -1 keep the current value; fam = "keep" keeps the family.
func select_random(d: int = -1, seed: int = -1, fam: String = "keep") -> String:
	var new_f := family if fam == "keep" else fam
	if new_f != "" and new_f != "moving":
		return "unknown maze family '%s' (use \"\" or \"moving\")" % new_f
	if d != -1 and (d < 1 or d > difficulty_count(new_f)):
		return "difficulty %d does not exist (1 to %d)" % [d, difficulty_count(new_f)]
	if seed < -1:
		return "maze number must be 0 or more"
	var new_d := clampi(difficulty, 1, difficulty_count(new_f)) if d == -1 else d
	var new_s := maze_seed if seed == -1 else seed
	if source == "random" and new_d == difficulty and new_s == maze_seed and new_f == family:
		return ""
	source = "random"
	family = new_f
	difficulty = new_d
	maze_seed = new_s
	maze_used = false
	_changed()
	return ""


## The next maze number (from a hand-made level: switch to random mazes).
func new_maze() -> void:
	if source == "random":
		select_random(-1, maze_seed + 1)
	else:
		select_random()


func set_new_each_attempt(on: bool) -> void:
	new_each_attempt = on


func _changed() -> void:
	if core.episode_active and episode_from_selection:
		interrupted = true
	selection_changed.emit()


## Key of the selection, comparable with loaded_key.
func selection_key() -> String:
	return "maze:%d:%d:%s" % [maze_seed, difficulty, family] if source == "random" else "level:%s:%d" % [level_set, selected]


## Loads the selection into the simulation if it is not there yet.
## Returns "" or an error message.
func load_selected() -> String:
	interrupted = false
	if source == "random":
		return _load_maze(maze_seed, difficulty, family)
	var key := selection_key()
	if loaded_key == key:
		return ""
	var err: String = core.load_level(entry(selected, level_set).path)
	if err != "":
		return "level %d: %s" % [selected, err]
	loaded_key = key
	loaded = selected
	loaded_set = level_set
	var e: Dictionary = entry(selected, level_set)
	loaded_info = {"name": e.name, "route_length": e.route_length, "turns": e.turns,
		"dead_ends": e.dead_ends, "score": e.score, "seed": -1, "difficulty": 0, "family": "",
		"movers": core.level.mover_defs.size()}
	return ""


## For a plain AI reset: with new_each_attempt, move on to the next maze
## number if an episode already ran on this one. Then load the selection.
func begin_selected_episode() -> String:
	if source == "random" and new_each_attempt and maze_used:
		maze_seed += 1
		selection_changed.emit()
	var err := load_selected()
	maze_used = true
	episode_from_selection = true
	return err


## For a reset that asks for a specific generated maze (the selection stays).
func begin_maze_episode(seed: int, d: int, fam: String = "") -> String:
	interrupted = false
	episode_from_selection = false
	if fam != "" and fam != "moving":
		return "unknown maze family '%s' (use \"\" or \"moving\")" % fam
	if d < 1 or d > difficulty_count(fam):
		return "difficulty %d does not exist (1 to %d)" % [d, difficulty_count(fam)]
	if seed < 0:
		return "maze seed must be 0 or more"
	return _load_maze(seed, d, fam)


func _load_maze(seed: int, d: int, fam: String) -> String:
	var key := "maze:%d:%d:%s" % [seed, d, fam]
	if loaded_key == key:
		return ""
	if not _cache.has(key):
		var r: Dictionary = MazeGenerator.generate(seed, d, fam)
		if not r.ok:
			return "maze #%d (difficulty %d): %s" % [seed, d, r.error]
		var stats: Dictionary = LevelStats.compute(r.core.level)
		stats["name"] = r.core.level.name
		stats["seed"] = seed
		stats["difficulty"] = d
		stats["family"] = fam
		stats["movers"] = r.core.level.mover_defs.size()
		_cache[key] = {"level": r.core.level, "nav": r.core.nav, "info": stats}
		_cache_order.append(key)
		if _cache_order.size() > CACHE_SIZE:
			_cache.erase(_cache_order.pop_front())
	var c: Dictionary = _cache[key]
	core.use_built(c.level, c.nav)
	loaded_key = key
	loaded = 0
	loaded_set = ""
	loaded_info = c.info
	return ""
