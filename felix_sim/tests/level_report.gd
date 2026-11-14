## Prints the level table for levels/LEVELS.md: size, route length, turns,
## dead ends, difficulty score and the scripted baseline's success rate.
##   godot --headless --path felix_sim --script res://tests/level_report.gd
##   godot --headless --path felix_sim --script res://tests/level_report.gd -- --dir /some/folder
extends SceneTree

const SimCore = preload("res://scripts/sim_core.gd")
const Scripted = preload("res://scripts/scripted_policy.gd")
const LevelCatalog = preload("res://scripts/level_catalog.gd")

const EPISODES := 20


func _initialize() -> void:
	var dir := "res://levels"
	var args := OS.get_cmdline_user_args()
	var i := args.find("--dir")
	if i >= 0 and i + 1 < args.size():
		dir = args[i + 1]
	var cat := LevelCatalog.new()
	cat.discover(dir)
	print("| Level | Name | Size | Route length | Turns | Dead ends | Score | Scripted success | Scripted mean steps (max) |")
	print("|---|---|---|---|---|---|---|---|---|")
	for e in cat.entries:
		var core := SimCore.new()
		var err := core.load_level(e.path)
		if err != "":
			print("| %d | %s | ERROR: %s |" % [e.number, e.name, err])
			continue
		var goals := 0
		var steps := 0
		var max_steps := 0
		var fails := []
		for seed in range(1, EPISODES + 1):
			var obs: Array = core.reset(seed)
			while true:
				var a: Array[float] = Scripted.act(obs)
				var r: Dictionary = core.step(a[0], a[1])
				obs = r.obs
				if r.done or r.truncated:
					if r.event == "goal":
						goals += 1
						steps += core.steps
						max_steps = maxi(max_steps, core.steps)
					else:
						fails.append("seed %d: %s at step %d, cell %s" % [seed, r.event, core.steps,
							Vector2i(core.pos / 32.0)])
					break
		print("| %d | %s | %d x %d | %d | %d | %d | %d | %d %% (%d/%d) | %.0f (%d) |" % [e.number, e.name,
			e.width, e.height, e.route_length, e.turns, e.dead_ends, e.score,
			roundi(100.0 * goals / EPISODES), goals, EPISODES, float(steps) / maxi(goals, 1), max_steps])
		for f in fails:
			print("    ", f)
	quit(0)
