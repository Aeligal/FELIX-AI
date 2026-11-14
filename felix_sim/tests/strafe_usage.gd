## How much does a model strafe? Drives it (no exploration noise: the network's own output) on unseen mazes
## under the program defaults and reports, per maze kind, the share of steps where the strafe output is
## "pressed" (|strafe| > 0.3, like holding A or D), left vs right, the average |strafe|, and how often it
## strafes while a moving wall is within the tracking range.
##   godot --headless --path felix_sim --script res://tests/strafe_usage.gd -- /full/path/model.txt [--count 20]
extends SceneTree

const MazeGenerator = preload("res://scripts/maze_generator.gd")
const Config = preload("res://scripts/config.gd")

var sizes: Array = []
var params := PackedFloat64Array()


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	_load(args[0])
	if sizes[sizes.size() - 1] < 3:
		print("This model has no strafe output (%d outputs)." % sizes[sizes.size() - 1])
		quit(0)
		return
	var n := int(args[args.find("--count") + 1]) if args.has("--count") else 20
	for spec in [[1, "moving"], [2, "moving"], [3, "moving"], [3, ""], [5, ""]]:
		var st := {"steps": 0, "left": 0, "right": 0, "abs": 0.0, "near": 0, "near_press": 0, "goals": 0, "hits": 0}
		for k in n:
			_drive(600 + k, spec[0], spec[1], st)
		var name: String = ("Moving %d" % spec[0]) if spec[1] != "" else ("plain %s" % ("Narrow" if spec[0] == 3 else "Expert"))
		var s: int = maxi(1, st.steps)
		print("%-13s %d drives, %5d steps: strafe pressed %4.1f%% of steps (A/left %4.1f%%, D/right %4.1f%%), mean |strafe| %.2f; near a moving wall: pressed %s; goals %d, wall hits %d" % [
			name, n, st.steps, 100.0 * (st.left + st.right) / s, 100.0 * st.left / s, 100.0 * st.right / s, st.abs / s,
			("%4.1f%% of %d steps" % [100.0 * st.near_press / maxi(1, st.near), st.near]) if st.near > 0 else "-", st.goals, st.hits])
	quit(0)


func _drive(seed: int, d: int, fam: String, st: Dictionary) -> void:
	var c = MazeGenerator.generate(seed, d, fam).core
	c.obs_version = 5 if sizes[0] == 112 else 4 if sizes[0] == 58 else 3
	c.action_size = 3
	c.guide = "auto"
	c.gps_plain = false
	c.gps_moving = false
	c.goal_rule = "touch"
	c.time_limit = "long"
	c.max_steps = Config.MAX_EPISODE_STEPS
	var obs: Array = c.reset(seed)
	while true:
		var act := _forward(obs)
		var s: float = clampf(act[2], -1, 1)
		st.steps += 1
		st.abs += absf(s)
		if s < -0.3:
			st.left += 1
		elif s > 0.3:
			st.right += 1
		if obs[18] > 0.5:          # a moving wall within the tracking range
			st.near += 1
			if absf(s) > 0.3:
				st.near_press += 1
		var res: Dictionary = c.step(clampf(act[0], -1, 1), clampf(act[1], -1, 1), s)
		obs = res.obs
		if res.done or res.truncated:
			if res.event == "goal":
				st.goals += 1
			elif res.event == "wall_hit":
				st.hits += 1
			return


func _load(path: String) -> void:
	var lines := FileAccess.get_file_as_string(path).split("\n")
	sizes = Array(lines[2].split(" ", false)).map(func(x): return int(x))
	for w in " ".join(lines.slice(5)).split(" ", false):
		params.append(float(w))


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
