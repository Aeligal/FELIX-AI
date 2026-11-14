## The observation's left-right mirror (sim_core.mirror_spec) is checked against an actually mirrored world:
## the same level flipped top to bottom (so the robot's left and right swap), driven with mirrored actions
## (turn and strafe negated). Every step, each mirrored-world value must equal sign[i] * obs[perm[i]].
##   godot --headless --path felix_sim --script res://tests/mirror_test.gd
extends SceneTree

const SimCore = preload("res://scripts/sim_core.gd")
const Config = preload("res://scripts/config.gd")

var checks := 0
var fails := 0


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		if fails <= 20:
			print("FAIL: ", what)


func _initialize() -> void:
	for f in ["res://levels/moving/moving01.txt", "res://levels/moving/moving02.txt", "res://levels/level03.txt",
			"res://levels/level05.txt"]:
		for guide in ["sensed", "oracle"]:
			for version in [4, 5]:
				_compare(FileAccess.get_file_as_string(f), f.get_file(), guide, version)
	print("mirror_test: %d checks, %d failed" % [checks, fails])
	quit(1 if fails > 0 else 0)


## The level flipped top to bottom: rows reversed, moving walls' y mirrored (positions are top-left corners).
func _mirror_text(text: String) -> String:
	var rows: Array = []
	var head: Array = []
	for line in text.split("\n"):
		if line.begins_with(";"):
			head.append(line)
		elif line.strip_edges() != "":
			rows.append(line)
	var h := rows.size()
	var out: Array = []
	for line in head:
		if not line.begins_with(";mover"):
			out.append(line)
			continue
		var parts: Array = line.split(" ")
		var size: Array = []
		for p in parts:
			if p.begins_with("size="):
				size = p.substr(5).split("x")
		for i in parts.size():
			var p: String = parts[i]
			if p.begins_with("from=") or p.begins_with("to="):
				var kv := p.split("=")
				var xy := kv[1].split(",")
				parts[i] = "%s=%s,%s" % [kv[0], xy[0], str(h - float(xy[1]) - float(size[1]))]
			elif p.begins_with("zone="):
				var z := p.substr(5).split(",")
				parts[i] = "zone=%s,%s,%s,%s" % [z[0], str(h - 1 - int(z[3])), z[2], str(h - 1 - int(z[1]))]
		out.append(" ".join(parts))
	rows.reverse()
	out.append_array(rows)
	return "\n".join(out)


func _core(text: String, guide: String, version: int):
	var c = SimCore.new()
	c.obs_version = version
	c.action_size = 3
	c.guide = guide
	c.gps_moving = false
	c.goal_rule = "touch"
	var err: String = c.load_level_text(text)
	if err != "":
		push_error(err)
	return c


func _compare(text: String, name: String, guide: String, version: int) -> void:
	var a = _core(text, guide, version)
	var b = _core(_mirror_text(text), guide, version)
	var oa: Array = a.reset(5)
	# Same start mirrored: B's heading = -A's (B's reset adds the same jitter as A's).
	var jitter: float = a.heading - a.base_heading
	b.base_heading = -a.heading - jitter
	var ob: Array = b.reset(5)
	var spec: Dictionary = a.mirror_spec()
	_check(spec.perm.size() == oa.size() and spec.sign.size() == oa.size(), "%s: spec size" % name)
	var hpx: float = a.level.height * Config.CELL_SIZE
	_check(absf(b.pos.y - (hpx - a.pos.y)) < 1e-3 and absf(angle_difference(b.heading, -a.heading)) < 1e-6,
		"%s: mirrored start" % name)
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	var worst := 0.0
	var worst_i := -1
	var worst_step := -1
	for s in 300:
		for i in oa.size():
			# The robot's own planner (sensed guide) breaks ties between equally short routes the same way in
			# both worlds, so its route can differ in the mirror: values 7-9 (route bearing, route left) are
			# only compared with the oracle guide.
			if guide == "sensed" and i >= 7 and i <= 9:
				continue
			var d := absf(float(ob[i]) - float(spec.sign[i]) * float(oa[spec.perm[i]]))
			if d > worst:
				worst = d
				worst_i = i
				worst_step = s
		if not a.episode_active or not b.episode_active:
			_check(a.episode_active == b.episode_active, "%s: both episodes end together (step %d)" % [name, s])
			break
		var f := rng.randf_range(0.3, 1.0)
		var t := rng.randf_range(-1.0, 1.0)
		var st := rng.randf_range(-1.0, 1.0)
		oa = a.step(f, t, st).obs
		ob = b.step(f, -t, -st).obs
	_check(worst < 1e-3, "%s guide %s v%d: mirrored world differs at value %d by %.4f (step %d)" % [
		name, guide, version, worst_i, worst, worst_step])
