## Where a training match spends its time (per decision step, all 6 robots driven by F.E.L.I.X., random actions).
##   godot --headless --path frc_sim --script res://tests/step_profile.gd
## Set the same environment as the training run (FELIX_ROBOT, FELIX_PIECES, ...) to profile that run.
extends SceneTree

const AiMatch = preload("res://scripts/ai_match.gd")
const FelixPilot = preload("res://scripts/felix_pilot.gd")


func _initialize() -> void:
	var m := AiMatch.new()
	m.handle(JSON.stringify({"cmd": "reset", "seed": 11, "felix": [0, 1, 2, 3, 4, 5]}))
	var rng := RandomNumberGenerator.new()
	rng.seed = 1
	var t := {"decide": 0, "command": 0, "core": 0, "observe": 0, "json": 0}
	var steps := 200
	for s in steps:
		var a := Time.get_ticks_usec()
		for i in 6:
			var act := PackedFloat32Array()
			for k in FelixPilot.ACTION_SIZE:
				act.append(rng.randf_range(-1, 1))
			m.pilots[i].decide(act)
		var b := Time.get_ticks_usec()
		t.decide += b - a
		var cmds: Array = []
		cmds.resize(6)
		for tick in AiMatch.TICKS:
			a = Time.get_ticks_usec()
			for i in 6:
				cmds[i] = m.pilots[i].command(m.core, m.obs[i])
			b = Time.get_ticks_usec()
			m.core.step(cmds)
			t.command += b - a
			t.core += Time.get_ticks_usec() - b
		a = Time.get_ticks_usec()
		var o: Array = m._observe()
		b = Time.get_ticks_usec()
		JSON.stringify({"obs": o})
		t.observe += b - a
		t.json += Time.get_ticks_usec() - b
	var total := 0
	for k in t:
		total += t[k]
	for k in t:
		print("%-8s %7.2f ms/step  %4.0f%%" % [k, t[k] / 1000.0 / steps, 100.0 * t[k] / total])
	print("total    %7.2f ms/step" % (total / 1000.0 / steps))
	quit(0)
