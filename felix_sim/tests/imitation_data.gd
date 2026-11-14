## Records teacher demonstrations for imitation learning (felix_imitate).
## The teacher is the look-ahead reference driver (lookahead_policy.gd): it may
## peek one second into the future. Each line written is one step:
##   18 observation values (version 2, what F.E.L.I.X. sees)  +  2 teacher actions
##
##   godot --headless --path felix_sim --script res://tests/imitation_data.gd -- \
##       --out data.txt --episodes 200 --first-seed 1000 [--student model.txt --teacher-share 0.3]
## With --student, the STUDENT drives (except a --teacher-share of the steps,
## where the teacher drives) and every visited state is labelled with the
## teacher's action (DAgger), so the student also learns to recover from its
## own mistakes. A fifth of the episodes are static random mazes (so the
## student keeps its plain maze driving); the rest are moving mazes of
## difficulties 1-3.
extends SceneTree

const Config = preload("res://scripts/config.gd")
const MazeGenerator = preload("res://scripts/maze_generator.gd")
const Lookahead = preload("res://scripts/lookahead_policy.gd")
const Scripted = preload("res://scripts/scripted_policy.gd")
const Reactive = preload("res://scripts/reactive_policy.gd")

var sizes: Array = []
var params := PackedFloat64Array()


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	var out_path := _arg(args, "--out", "imitation.txt")
	var episodes := int(_arg(args, "--episodes", "100"))
	var first_seed := int(_arg(args, "--first-seed", "1000"))
	var student := _arg(args, "--student", "")
	var teacher_share := float(_arg(args, "--teacher-share", "1.0" if student == "" else "0.3"))
	# Steps where the teacher does something else than plain driving (waits, backs off,
	# dodges) are the rare, important ones: write them this many times.
	var avoid_weight := int(_arg(args, "--avoid-weight", "4"))
	var avoid_rows := 0
	var reactive := _arg(args, "--teacher", "lookahead") == "reactive"
	if student != "":
		_load_model(student)
	var f := FileAccess.open(out_path, FileAccess.WRITE)
	if f == null:
		printerr("cannot write ", out_path)
		quit(1)
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = first_seed * 31 + 7
	var rows := 0
	var goals := 0
	for ep in episodes:
		var seed := first_seed + ep
		var static_maze := ep % 5 == 4
		var r: Dictionary = MazeGenerator.generate(seed, 1 + seed % (5 if static_maze else 3), "" if static_maze else "moving")
		if not r.ok:
			continue
		var core = r.core
		core.obs_version = 2
		core.max_steps = Config.MAX_EPISODE_STEPS
		var obs: Array = core.reset(seed)
		while true:
			var teacher: Array = Reactive.act(obs) if reactive else Lookahead.act(core)
			var line := PackedStringArray()
			for v in obs:
				line.append("%.6f" % v)
			line.append("%.4f" % teacher[0])
			line.append("%.4f" % teacher[1])
			var plain: Array = Scripted.act(obs)
			var copies := avoid_weight if (absf(plain[0] - teacher[0]) > 0.01 or absf(plain[1] - teacher[1]) > 0.01) else 1
			if copies > 1:
				avoid_rows += 1
			for c in copies:
				f.store_line(" ".join(line))
				rows += 1
			var a: Array = teacher
			if student != "" and rng.randf() >= teacher_share:
				a = _forward(obs)
			var res: Dictionary = core.step(clampf(a[0], -1.0, 1.0), clampf(a[1], -1.0, 1.0))
			obs = res.obs
			if res.done or res.truncated:
				if res.event == "goal":
					goals += 1
				break
	f.close()
	print("wrote %d rows from %d episodes (%d reached the goal, %d avoidance steps x%d) to %s" % [rows, episodes, goals,
		avoid_rows, avoid_weight, out_path])
	quit(0)


func _arg(args: PackedStringArray, name: String, default: String) -> String:
	var i := args.find(name)
	return args[i + 1] if i >= 0 and i + 1 < args.size() else default


## Minimal copy of the C++ network (felix-mlp file): tanh layers.
func _load_model(path: String) -> void:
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
