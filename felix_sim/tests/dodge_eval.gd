## Dodge skill: starts a model in the path of a moving wall (dodge practice start, unseen seeds) and counts,
## among the starts where standing still WOULD be hit within 3 s (checked by simulating it), how often the
## model gets clear for 3 s, and how it moved (slid sideways = |strafe| > 0.3, backed up, drove on).
##   godot --headless --path felix_sim --script res://tests/dodge_eval.gd -- /full/path/model.txt [--count 60]
extends SceneTree

const MazeGenerator = preload("res://scripts/maze_generator.gd")
const Config = preload("res://scripts/config.gd")
const SECONDS := 3

var sizes: Array = []
var params := PackedFloat64Array()


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	_load(args[0])
	var n := int(args[args.find("--count") + 1]) if args.has("--count") else 60
	var tot := {"threats": 0, "clear": 0, "slid": 0, "slid_clear": 0}
	for d in [1, 2, 3]:
		var st := {"threats": 0, "clear": 0, "slid": 0, "slid_clear": 0}
		for k in n:
			_try(1900000000 + d * 10000 + k, d, st)
		for key in st:
			tot[key] += st[key]
		_print("Moving %d" % d, st)
	_print("All", tot)
	quit(0)


func _print(name: String, st: Dictionary) -> void:
	print("%-9s real threats %3d: got clear %5.1f%%; slid sideways in %5.1f%% of them (clear when sliding: %s)" % [
		name, st.threats, 100.0 * st.clear / maxi(1, st.threats), 100.0 * st.slid / maxi(1, st.threats),
		("%.1f%%" % (100.0 * st.slid_clear / st.slid)) if st.slid > 0 else "-"])


func _try(seed: int, d: int, st: Dictionary) -> void:
	var c = MazeGenerator.generate(seed, d, "moving").core
	c.obs_version = 5 if sizes[0] == 112 else 4 if sizes[0] == 58 else 3
	c.action_size = 3
	c.guide = "auto"
	c.gps_plain = false
	c.gps_moving = false
	c.goal_rule = "touch"
	c.time_limit = "long"
	var pa := OS.get_cmdline_user_args().find("--planner")
	if pa >= 0:
		c.planner = OS.get_cmdline_user_args()[pa + 1]   # old, tracked, predictive (auto = tracked with 112 inputs)
	c.start_dodge = true
	var obs: Array = c.reset(seed)
	if c.pos == c.start_position():
		return                      # no dodge spot found: not a test case
	# Would standing still be hit?
	var saved: Dictionary = c.save_state()
	var threat := false
	for t in SECONDS * Config.CONTROL_HZ:
		var r: Dictionary = c.step(0.0, 0.0, 0.0)
		if r.done or r.truncated:
			threat = r.event == "wall_hit"
			break
	if not threat:
		return
	c.load_state(saved)
	obs = c.build_observation()
	st.threats += 1
	var slid := false
	var hit := false
	for t in SECONDS * Config.CONTROL_HZ:
		var act := _forward(obs)
		var s: float = clampf(act[2], -1, 1) if act.size() > 2 else 0.0
		if absf(s) > 0.3:
			slid = true
		var r: Dictionary = c.step(clampf(act[0], -1, 1), clampf(act[1], -1, 1), s)
		obs = r.obs
		if r.done or r.truncated:
			hit = r.event == "wall_hit"
			break
	if not hit:
		st.clear += 1
	if slid:
		st.slid += 1
		if not hit:
			st.slid_clear += 1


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
