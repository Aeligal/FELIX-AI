## Fixed benchmark for moving walls: the SAME 100 new mazes per difficulty for
## every driver, so differences are skill, not luck (maze seeds 7 000 000+,
## never used in training or exams).
##   godot --headless --path felix_sim --script res://tests/moving_benchmark.gd -- --model PATH [--difficulty D] [--count N]
##   --model scripted = the plain scripted driver (ignores moving walls: avoids them only by luck)
##   --details: for every moving-wall hit, print which kind of wall, from which side, and what the robot was doing
## The network is run here exactly like felix_agent runs it (tanh layers, the
## model file's weights); 11-input models get the first 11 observation values.
extends SceneTree

const MazeGenerator = preload("res://scripts/maze_generator.gd")
const Scripted = preload("res://scripts/scripted_policy.gd")

var sizes: Array = []
var params := PackedFloat64Array()


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	var model := _arg(args, "--model", "scripted")
	var count := int(_arg(args, "--count", "100"))
	var only := int(_arg(args, "--difficulty", "0"))
	var details := "--details" in args
	var why := {}
	if model != "scripted":
		var lines := FileAccess.get_file_as_string(model).split("\n")
		sizes = Array(lines[2].split(" ", false)).map(func(x): return int(x))
		for w in " ".join(lines.slice(5)).split(" ", false):
			params.append(float(w))
	for d in range(1, 4):
		if only > 0 and d != only:
			continue
		var c := {"goal": 0, "moving_wall": 0, "wall": 0, "timeout": 0}
		for s in range(7000000, 7000000 + count):
			var core = MazeGenerator.generate(s, d, "moving").core
			core.obs_version = 3 if model != "scripted" and sizes[0] == 23 else 2
			var obs: Array = core.reset(s)
			while true:
				var a: Array = Scripted.act(obs) if model == "scripted" else _forward(obs.slice(0, sizes[0]))
				var r: Dictionary = core.step(clampf(a[0], -1.0, 1.0), clampf(a[1], -1.0, 1.0))
				obs = r.obs
				if r.done or r.truncated:
					c[r.event if r.event != "wall_hit" else r.hit] += 1
					if details and r.hit == "moving_wall":
						var k := _describe_hit(core)
						why[k] = why.get(k, 0) + 1
					break
		print("%s | Moving %d | goals %d/%d | hit by moving walls %d | hit static walls %d | timeouts %d" % [
			model.get_file(), d, c.goal, count, c.moving_wall, c.wall, c.timeout])
		if details:
			var keys := why.keys()
			keys.sort_custom(func(a, b): return why[a] > why[b])
			for k in keys:
				print("    %3d  %s" % [why[k], k])
			why.clear()
	quit()


## "<kind> wall, hit from the <front|side|back>, robot <driving|standing|reversing>"
func _describe_hit(core) -> String:
	var best := 1e9
	var kind := "?"
	var angle := 0.0
	for i in core.movers.count():
		var rc: Rect2 = core.movers.rect(i)
		var p: Vector2 = core.pos
		var q := Vector2(clampf(p.x, rc.position.x, rc.end.x), clampf(p.y, rc.position.y, rc.end.y))
		if p.distance_to(q) < best:
			best = p.distance_to(q)
			kind = "predictable" if core.movers.defs[i].kind == "patrol" else "random"
			angle = absf(angle_difference(core.heading, (q - p).angle()))
	var side := "front" if angle < PI / 4 else ("side" if angle < 3 * PI / 4 else "back")
	var doing := "driving" if core.speed > 5.0 else ("reversing" if core.speed < -5.0 else "standing")
	return "%s wall, hit from the %s, robot %s" % [kind, side, doing]


func _arg(args: PackedStringArray, name: String, default: String) -> String:
	var i := args.find(name)
	return args[i + 1] if i >= 0 and i + 1 < args.size() else default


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
