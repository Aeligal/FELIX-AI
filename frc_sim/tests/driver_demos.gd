## F.E.L.I.X. DRIVER: record teacher demos (and DAgger data) and evaluate a driver network.
## The teacher is the coded driver (bot_brain.gd: A* + local steering) sending robot 0 to random goals while
## five other robots wander. Robot specs (speed, accel, turn rate, size) are random every episode, so one net
## has to fit many robots. Only the drive is simulated (no FUEL, no scoring): it is cheap and game-independent.
##   godot --headless --path frc_sim --script res://tests/driver_demos.gd -- record --out FILE --episodes 100 --seed 1
##        [--model NET --beta 0.5]      beta = share of goals the NET drives (DAgger); labels are always the teacher's
##   godot --headless --path frc_sim --script res://tests/driver_demos.gd -- eval --episodes 40 --seed 9000 [--model NET]
## Demo file line: 30 observation numbers, then forward strafe turn (felix_imitate --obs 30 --act 3).
extends SceneTree

const DriverObs = preload("res://scripts/driver_obs.gd")
const Mlp = preload("res://scripts/mlp.gd")
const DriverGym = preload("res://scripts/driver_gym.gd")

func _initialize() -> void:
	var a := OS.get_cmdline_user_args()
	var mode: String = a[0] if a.size() > 0 else "eval"
	var episodes := int(_opt(a, "--episodes", "20"))
	var seed0 := int(_opt(a, "--seed", "1"))
	var goals_n := int(_opt(a, "--goals", "6"))
	var beta := float(_opt(a, "--beta", "0.0"))
	var model_path := _opt(a, "--model", "")
	var net = null
	if model_path != "":
		net = Mlp.new()
		var err: String = net.load_file(model_path)
		if err != "" or net.sizes[0] != DriverObs.OBS_SIZE or net.sizes[-1] != DriverObs.ACTION_SIZE:
			printerr("bad model: %s (need %d -> %d)" % [err, DriverObs.OBS_SIZE, DriverObs.ACTION_SIZE])
			quit(1)
			return
		if mode == "eval":
			beta = 1.0
	var out: FileAccess = null
	if mode == "record":
		out = FileAccess.open(_opt(a, "--out", "driver_demos.txt"), FileAccess.WRITE)
	var g := DriverGym.new()
	var t0 := Time.get_ticks_msec()
	for e in episodes:
		g.episode(seed0 + e, goals_n, net, beta, out)
	if out != null:
		out.close()
	print("DRIVER %s (%s): %d goals, reached %.1f%%, mean time to goal %.2f s (reached ones), contact %.2f s per goal%s  [%.0f s]" % [
		mode, model_path.get_file() if net != null else "coded teacher", g.n_goals, 100.0 * g.n_reached / maxi(g.n_goals, 1),
		g.sum_time / maxi(g.n_reached, 1), g.contact_ticks * g.core.DT / maxi(g.n_goals, 1),
		", %d samples" % g.samples if mode == "record" else "", (Time.get_ticks_msec() - t0) / 1000.0])
	quit(0)


static func _opt(a: PackedStringArray, key: String, def: String) -> String:
	var i := a.find(key)
	return a[i + 1] if i >= 0 and i + 1 < a.size() else def
