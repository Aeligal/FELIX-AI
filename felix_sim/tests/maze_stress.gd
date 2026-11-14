## Generates many mazes per difficulty and checks every one from scratch.
##   godot --headless --path felix_sim --script res://tests/maze_stress.gd -- --count 500
## Exit code 0 = every maze valid.
extends SceneTree

const Config = preload("res://scripts/config.gd")
const SimCore = preload("res://scripts/sim_core.gd")
const MazeGenerator = preload("res://scripts/maze_generator.gd")
const LevelStats = preload("res://scripts/level_stats.gd")


func _initialize() -> void:
	var count := 200
	var args := OS.get_cmdline_user_args()
	var i := args.find("--count")
	if i >= 0 and i + 1 < args.size():
		count = int(args[i + 1])
	var total_bad := 0
	for d in range(1, MazeGenerator.difficulty_count() + 1):
		var bad := 0
		var retries := 0
		var max_route := 0
		var max_steps := 0
		var t0 := Time.get_ticks_msec()
		for seed in count:
			var r := MazeGenerator.generate(seed, d)
			var core := SimCore.new()
			if not r.ok or core.load_level_text(r.text) != "" or core.level.first_narrow_cell() != Vector2i(-1, -1):
				bad += 1
				printerr("maze %d difficulty %d: %s" % [seed, d, r.get("error", "fails validation")])
				continue
			retries += r.attempts - 1
			max_steps = maxi(max_steps, r.scripted_steps)
			max_route = maxi(max_route, LevelStats.compute(core.level).route_length)
		total_bad += bad
		print("difficulty %d (%s): %d/%d valid, %d needed a retry, longest route %d cells, slowest scripted drive %d/%d steps, %.0f ms/maze" % [
			d, MazeGenerator.difficulty_name(d), count - bad, count, retries, max_route, max_steps,
			Config.MAX_EPISODE_STEPS, float(Time.get_ticks_msec() - t0) / count])
	quit(1 if total_bad > 0 else 0)
