## Checks the moving-wall levels: each must load, and the look-ahead reference
## driver must reach the goal (fairness). Also shows how the plain scripted
## baseline (no look-ahead) does, to see how much the moving walls matter.
##   godot --headless --path felix_sim --script res://tests/moving_report.gd
extends SceneTree

const Config = preload("res://scripts/config.gd")
const SimCore = preload("res://scripts/sim_core.gd")
const Scripted = preload("res://scripts/scripted_policy.gd")
const Lookahead = preload("res://scripts/lookahead_policy.gd")
const LevelCatalog = preload("res://scripts/level_catalog.gd")
const LevelStats = preload("res://scripts/level_stats.gd")

const EPISODES := 10


func _initialize() -> void:
	var cat := LevelCatalog.new()
	cat.discover(Config.MOVING_LEVELS_DIR, "moving")
	print("| Level | Name | Size | Route | Moving walls (predictable / random) | Look-ahead driver | Plain scripted |")
	print("|---|---|---|---|---|---|---|")
	for e in cat.entries:
		var core := SimCore.new()
		var err := core.load_level(e.path)
		if err != "":
			print("| %d | %s | ERROR: %s |" % [e.number, e.name, err])
			continue
		var patrols := 0
		for d in core.level.mover_defs:
			if d.kind == "patrol":
				patrols += 1
		var la := _run(core, true)
		var sc := _run(core, false)
		print("| %d | %s | %d x %d | %d | %d / %d | %d/%d (mean %d steps) | %d/%d |" % [e.number, e.name,
			core.level.width, core.level.height, e.route_length, patrols, core.level.mover_defs.size() - patrols,
			la.goals, EPISODES, la.steps, sc.goals, EPISODES])
		for f in la.fails:
			print("    look-ahead: ", f)
	quit(0)


func _run(core, lookahead: bool) -> Dictionary:
	var goals := 0
	var steps := 0
	var fails := []
	for seed in range(1, EPISODES + 1):
		core.reset(seed)
		core.max_steps = Config.MAX_EPISODE_STEPS
		while true:
			var a: Array = Lookahead.act(core) if lookahead else Scripted.act(core.build_observation())
			var r: Dictionary = core.step(a[0], a[1])
			if r.done or r.truncated:
				if r.event == "goal":
					goals += 1
					steps += core.steps
				else:
					fails.append("seed %d: %s (%s) at step %d, cell %s" % [seed, r.event, r.hit, core.steps, Vector2i(core.pos / 32.0)])
				break
	return {"goals": goals, "steps": steps / maxi(goals, 1), "fails": fails}
