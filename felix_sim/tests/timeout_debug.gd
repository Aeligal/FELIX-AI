## Debug: drive a model with the "sensed" guide on static mazes; for timeouts, show what it was doing.
##   godot --headless --path felix_sim --script res://tests/timeout_debug.gd -- --model PATH [--difficulty 3] [--goal touch]
extends SceneTree
const MazeGenerator = preload("res://scripts/maze_generator.gd")
const Config = preload("res://scripts/config.gd")
var sizes: Array = []
var params := PackedFloat64Array()

func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	var model := args[args.find("--model") + 1]
	var d := int(args[args.find("--difficulty") + 1]) if args.has("--difficulty") else 3
	var lines := FileAccess.get_file_as_string(model).split("\n")
	sizes = Array(lines[2].split(" ", false)).map(func(x): return int(x))
	for w in " ".join(lines.slice(5)).split(" ", false):
		params.append(float(w))
	for seed in range(500, 530):
		var r: Dictionary = MazeGenerator.generate(seed, d, "")
		var core = r.core
		core.obs_version = 3
		core.guide = "auto"
		core.time_limit = "route"
		core.goal_rule = args[args.find("--goal") + 1] if args.has("--goal") else "center"
		core.max_steps = Config.MAX_EPISODE_STEPS
		var obs: Array = core.reset(seed)
		var cells := {}
		var last_cells := {}
		var fwd_sum := 0.0
		var turn_abs := 0.0
		var res := {}
		var blocked_steps := 0
		while true:
			var a := _forward(obs)
			res = core.step(clampf(a[0], -1, 1), clampf(a[1], -1, 1))
			obs = res.obs
			var c := Vector2i(core.pos / Config.CELL_SIZE)
			cells[c] = true
			if core.steps > core.max_steps - 300:
				last_cells[c] = true
				fwd_sum += a[0]
				turn_abs += absf(a[1])
				if core.smap.blocked_now: blocked_steps += 1
			if res.done or res.truncated:
				break
		var line := "seed %d: %s after %d/%d steps, %d cells visited" % [seed, res.event, core.steps, core.max_steps, cells.size()]
		if res.event == "timeout":
			line += " | last 300 steps: %d cells, mean forward %.2f, mean |turn| %.2f, 'no route' %d, sensed dist %.1f, true dist %.1f" % [
				last_cells.size(), fwd_sum / 300, turn_abs / 300, blocked_steps, core.sensed_dist, core.path_dist]
		print(line)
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
