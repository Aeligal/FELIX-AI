## Why does a model fail? Drives a model on unseen mazes (default program settings: no GPS, goal
## touch, 5-minute limit) and classifies every failure:
##   moving-wall hit: where the wall touched the robot (front / side / rear), what the robot was doing
##                    (driving / waiting / reversing), whether the wall was closing in, and whether
##                    the robot could see it during the last second (rays or tracker);
##   static-wall hit: what the robot was doing;
##   timeout:         stalled near the goal (< 2 cells), looping (most time in already-visited cells),
##                    or stuck elsewhere.
##   godot --headless --path felix_sim --script res://tests/failure_report.gd -- /full/path/model.txt [--count 30] [--predict] [--soft] [--planner old|tracked|predictive]
## --levels: the 4 hand-made moving levels instead (failures also say at which cell they happened).
extends SceneTree

const MazeGenerator = preload("res://scripts/maze_generator.gd")
const Config = preload("res://scripts/config.gd")
const SimCore = preload("res://scripts/sim_core.gd")

var sizes: Array = []
var params := PackedFloat64Array()
var counts := {}


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	_load(args[0])
	var n := int(args[args.find("--count") + 1]) if args.has("--count") else 30
	if args.has("--levels"):
		var only := int(args[args.find("--level") + 1]) if args.has("--level") else 0
		for lv in ([only] if only > 0 else [1, 2, 3, 4]):
			counts = {}
			for k in n:
				_drive(600 + k, -lv, "level")
			var keys := counts.keys()
			keys.sort()
			print("Moving level %d (%d drives):" % [lv, n])
			for key in keys:
				print("    %3d  %s" % [counts[key], key])
		quit(0)
		return
	for spec in [[1, "moving"], [2, "moving"], [3, "moving"], [3, ""], [5, ""]]:
		counts = {}
		for k in n:
			_drive(600 + k, spec[0], spec[1])
		var name: String = ("Moving %d" % spec[0]) if spec[1] != "" else ("plain %s" % ("Narrow" if spec[0] == 3 else "Expert"))
		var keys := counts.keys()
		keys.sort()
		var parts := PackedStringArray()
		for key in keys:
			parts.append("%s %d" % [key, counts[key]])
		print("%s (%d drives): %s" % [name, n, ", ".join(parts)])
	quit(0)


func _add(key: String) -> void:
	counts[key] = counts.get(key, 0) + 1


func _drive(seed: int, d: int, fam: String) -> void:
	var c
	if fam == "level":
		c = SimCore.new()
		c.load_level("res://levels/moving/moving%02d.txt" % -d)
	else:
		c = MazeGenerator.generate(seed, d, fam).core
	c.obs_version = 5 if sizes[0] == 112 else 4 if sizes[0] == 58 else 3
	c.guide = "auto"
	c.gps_plain = false
	c.gps_moving = false
	c.goal_rule = "touch"
	c.time_limit = "long"
	var pa := OS.get_cmdline_user_args().find("--planner")
	if pa >= 0:
		c.planner = OS.get_cmdline_user_args()[pa + 1]   # old, tracked, predictive (auto = tracked with 112 inputs)
	var ua := OS.get_cmdline_user_args()
	for opt in [["--time-cost", "time_cost"], ["--lane-cost", "lane_cost"], ["--route-keep", "mem_route_keep"], ["--hard-steps", "hard_steps"]]:
		var at := ua.find(opt[0])
		if at >= 0 and at + 1 < ua.size():
			c.smap.set(opt[1], int(ua[at + 1]) if opt[1] == "hard_steps" else float(ua[at + 1]))
	c.max_steps = Config.MAX_EPISODE_STEPS
	c.action_size = sizes[-1]
	c.smap.predict = OS.get_cmdline_user_args().has("--predict")
	c.smap.doubt_on = not OS.get_cmdline_user_args().has("--no-doubt")
	c.smap.soft = OS.get_cmdline_user_args().has("--soft")
	var obs: Array = c.reset(seed)           # steps in the last second with a moving wall in view
	var recent: Array = []
	var cells := {}
	var act := [0.0, 0.0]
	var prev_movers: Array = c.movers.pos.duplicate()
	var trace: Array = []
	while true:
		act = _forward(obs)
		prev_movers = c.movers.pos.duplicate()
		var res: Dictionary = c.step(clampf(act[0], -1, 1), clampf(act[1], -1, 1), clampf(act[2], -1, 1) if act.size() > 2 else 0.0)
		obs = res.obs
		trace.append("t=%5.2f pos=(%.2f,%.2f) head=%4d act=(%+.2f,%+.2f,%+.2f) wp=(%.1f,%.1f) movers=%s" % [c.steps / 20.0,
			c.pos.x / Config.CELL_SIZE, c.pos.y / Config.CELL_SIZE, int(rad_to_deg(c.heading)), act[0], act[1],
			act[2] if act.size() > 2 else 0.0, c.waypoint.x / Config.CELL_SIZE, c.waypoint.y / Config.CELL_SIZE,
			str(c.movers.pos.map(func(m): return "(%.2f,%.2f)" % [m.x / Config.CELL_SIZE, m.y / Config.CELL_SIZE]))])
		if OS.get_cmdline_user_args().has("--map") and c.steps % 40 == 0:
			var cells_s := ""
			for xy in [Vector2i(16, 5), Vector2i(16, 6), Vector2i(16, 7), Vector2i(16, 8), Vector2i(17, 9)]:
				cells_s += " %d,%d:%d/%.0f" % [xy.x, xy.y, c.smap.cell_state(xy.x, xy.y), c.smap.doubt[xy.y * c.smap.w + xy.x]]
			var pts: Array = c.smap.route_from(c.pos, 12.0).map(func(q): return "%d,%d" % [int(q.x / 32), int(q.y / 32)])
			print("t=%5.1f pos=(%.1f,%.1f) stuck=%d dist=%.1f cells%s route %s" % [c.steps / 20.0, c.pos.x / 32, c.pos.y / 32, c.smap._stuck, c.sensed_dist, cells_s, " ".join(PackedStringArray(pts.slice(0, 24, 2)))])
		if trace.size() > 30:
			trace.pop_front()
		var visible: bool = obs[18] > 0.5 or c.smap.dyn.size() > 0
		recent.append(visible)
		if recent.size() > Config.CONTROL_HZ:
			recent.pop_front()
		var cc := Vector2i(c.pos / Config.CELL_SIZE)
		cells[cc] = cells.get(cc, 0) + 1
		if not (res.done or res.truncated):
			continue
		if res.event == "goal":
			_add("goal")
			return
		if OS.get_cmdline_user_args().has("--trace"):
			print("--- seed %d: %s %s" % [seed, res.event, res.get("hit", "")])
			for line in trace.slice(trace.size() - 30, trace.size(), 3):
				print("  ", line)
		var at := (" at cell %d,%d" % [int(c.pos.x / Config.CELL_SIZE), int(c.pos.y / Config.CELL_SIZE)]) if fam == "level" else ""
		var doing := "driving" if act[0] > 0.2 else ("reversing" if act[0] < -0.2 else "waiting")
		if res.event == "wall_hit" and res.hit == "moving_wall":
			# The wall touching the robot, where it touched, and whether it was closing in.
			var best := -1
			var best_d := INF
			for i in c.movers.count():
				var rc: Rect2 = c.movers.rect(i)
				var q := Vector2(clampf(c.pos.x, rc.position.x, rc.end.x), clampf(c.pos.y, rc.position.y, rc.end.y))
				if c.pos.distance_to(q) < best_d:
					best_d = c.pos.distance_to(q)
					best = i
			var rc: Rect2 = c.movers.rect(best)
			var q := Vector2(clampf(c.pos.x, rc.position.x, rc.end.x), clampf(c.pos.y, rc.position.y, rc.end.y))
			var ang := absf(rad_to_deg(angle_difference(c.heading, (q - c.pos).angle())))
			var where := "front" if ang < 45.0 else ("side" if ang < 135.0 else "rear")
			var v: Vector2 = c.movers.pos[best] - prev_movers[best]
			var closing := v.dot((c.pos - q).normalized()) > 0.05
			var seen := recent.count(true) > 0
			_add("moving-wall hit: %s, %s, wall %s, %s" % [where, doing, "closing in" if closing else "not closing", "was seen" if seen else "NOT seen"] + at)
		elif res.event == "wall_hit":
			_add("static-wall hit: %s" % doing + at)
		else:
			var over := 0
			for k in cells:
				over += maxi(0, cells[k] - 60)
			if c.path_dist < 2.0:
				_add("timeout: stalled near the goal" + at)
			elif float(over) / c.steps > 0.5:
				_add("timeout: looping / lingering" + at)
			else:
				_add("timeout: stuck elsewhere" + at)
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
