## Where one observation spends its time (felix_obs.gd).  godot --headless --path frc_sim --script res://tests/obs_profile.gd
extends SceneTree

const AiMatch = preload("res://scripts/ai_match.gd")
const Labels = preload("res://scripts/vision/labels.gd")
const KnownMap = preload("res://scripts/known_map.gd")
const FelixObs = preload("res://scripts/felix_obs.gd")
const Spec = preload("res://scripts/vision/camera_spec.gd")


func _initialize() -> void:
	var m := AiMatch.new()
	m.handle(JSON.stringify({"cmd": "reset", "seed": 11, "felix": [0, 1, 2, 3, 4, 5]}))
	var acts: Array = []
	for i in 6:
		acts.append([0.5, 0.1, 0, 0, 0, 0, 0.0])
	for s in 60:
		m.handle(JSON.stringify({"cmd": "step", "actions": acts}))
	var core = m.core
	var n := 50
	var t := {}
	var a := Time.get_ticks_usec()
	for k in n:
		for i in 6:
			m.obs[i].observe(core)
	t["observe (all)"] = Time.get_ticks_usec() - a
	a = Time.get_ticks_usec()
	for k in n:
		for i in 6:
			m.obs[i].vision.sense(core)
	t["vision.sense"] = Time.get_ticks_usec() - a
	a = Time.get_ticks_usec()
	var cams := 0
	for k in n:
		for i in 6:
			for c in core.robots[i].cameras:
				Spec.use(c)
				Labels.frame_truth(core, i)
				cams += 1
	t["labels.frame_truth"] = Time.get_ticks_usec() - a
	a = Time.get_ticks_usec()
	for k in n:
		for i in 6:
			m.obs[i].vision.model.estimates(core.t)
	t["model.estimates"] = Time.get_ticks_usec() - a
	a = Time.get_ticks_usec()
	for k in n:
		for i in 6:
			var r = core.robots[i]
			var km = core.known_map(r)
			for q in 4:
				for tg in KnownMap.TARGETS:
					km.route(tg, FelixObs.to_frame(r.pos, r.alliance))
	t["routes x20"] = Time.get_ticks_usec() - a
	a = Time.get_ticks_usec()
	for k in n:
		for i in 6:
			FelixObs._next_change(core, core.robots[i].alliance)
	t["next_change"] = Time.get_ticks_usec() - a
	a = Time.get_ticks_usec()
	for k in n:
		for i in 6:
			m.obs[i]._update_ball_memory(core, core.robots[i], {})
	t["ball_memory"] = Time.get_ticks_usec() - a
	for k in t:
		print("%-20s %7.3f ms per robot" % [k, t[k] / 1000.0 / n / 6])
	print("cameras per robot %.1f, fuel %d, t=%.1f" % [float(cams) / n / 6, core.fuel.n, core.t])
	quit(0)
