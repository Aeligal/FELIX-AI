## Quick check of a model (no GPS anywhere, goal touch): 30 plain Narrow, 30 plain Expert and 30 Moving 3
## mazes, or with --moving 30 each of Moving 1-3; --long = 5-minute time limit (else "route").
##   godot --headless --path felix_sim --script res://tests/quick_eval.gd -- /full/path/model.txt [--moving] [--long]
extends SceneTree
const MazeGenerator = preload("res://scripts/maze_generator.gd")
var sizes: Array = []
var params := PackedFloat64Array()
func _initialize() -> void:
	var lines := FileAccess.get_file_as_string(OS.get_cmdline_user_args()[0]).split("\n")
	sizes = Array(lines[2].split(" ", false)).map(func(x): return int(x))
	for w in " ".join(lines.slice(5)).split(" ", false):
		params.append(float(w))
	var specs := [[3, ""], [5, ""], [3, "moving"]]
	if OS.get_cmdline_user_args().has("--moving"):
		specs = [[1, "moving"], [2, "moving"], [3, "moving"]]
	for spec in specs:
		var goals := 0
		var timeouts := 0
		var hits := 0
		var steps_sum := 0
		var goal_steps := 0
		var dist_cells := 0.0
		var revisit := 0.0
		for seed in range(500, 530):
			var r: Dictionary = MazeGenerator.generate(seed, spec[0], spec[1])
			var c = r.core
			c.obs_version = 3
			c.guide = "auto"
			c.gps_plain = false
			c.gps_moving = false
			c.time_limit = "long" if OS.get_cmdline_user_args().has("--long") else "route"
			c.goal_rule = "touch"
			c.max_steps = 600
			var o: Array = c.reset(seed)
			var last: Vector2 = c.pos
			var cells := {}
			var ep_steps := 0
			while true:
				var a := _forward(o)
				var res: Dictionary = c.step(clampf(a[0], -1, 1), clampf(a[1], -1, 1))
				o = res.obs
				steps_sum += 1
				ep_steps += 1
				dist_cells += c.pos.distance_to(last) / 32.0
				last = c.pos
				var cc := Vector2i(c.pos / 32.0)
				cells[cc] = cells.get(cc, 0) + 1
				if res.done or res.truncated:
					goal_steps += ep_steps if res.event == "goal" else 0
					# Share of the drive's steps spent in cells it had already spent >60 steps (3 s) in.
					var over := 0
					for k in cells:
						over += maxi(0, cells[k] - 60)
					revisit += float(over) / ep_steps
					goals += 1 if res.event == "goal" else 0
					timeouts += 1 if res.event == "timeout" else 0
					hits += 1 if res.event == "wall_hit" else 0
					break
		print("%s d%d: %d/30 goals, %d hits, %d timeouts | mean steps to the goal %.0f | distance %.1f cells per drive | lingering %.0f%% of steps" % [
			"moving" if spec[1] != "" else "plain", spec[0], goals, hits, timeouts, float(goal_steps) / maxi(1, goals), dist_cells / 30.0, 100.0 * revisit / 30.0])
	quit(0)
func _forward(x: Array) -> Array:
	var o := 0
	for l in sizes.size() - 1:
		var n_in: int = sizes[l]
		var n_out: int = sizes[l + 1]
		var y := []
		for j in n_out:
			var s := params[o + n_in * n_out + j]
			for i in n_in:
				s += params[o + j * n_in + i] * x[i]
			y.append(tanh(s))
		o += n_in * n_out + n_out
		x = y
	return x
