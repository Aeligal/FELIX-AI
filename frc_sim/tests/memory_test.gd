## Memory during a match: the network's own memory cells (felix_pilot.gd) and the opponents' habits (habits.gd).
##   godot --headless --path frc_sim --script res://tests/memory_test.gd
extends SceneTree

const AiMatch = preload("res://scripts/ai_match.gd")
const GameCore = preload("res://scripts/game_core.gd")
const FelixObs = preload("res://scripts/felix_obs.gd")
const FelixPilot = preload("res://scripts/felix_pilot.gd")
const Habits = preload("res://scripts/habits.gd")
const Rules = preload("res://scripts/rules.gd")

var fails := 0


func _check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _act(mem_value: float) -> PackedFloat32Array:
	var a := PackedFloat32Array([1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0])
	for k in FelixPilot.MEMORY:
		a.append(mem_value)
	return a


func _initialize() -> void:
	# --- The network's own memory: outputs it writes, inputs it reads back at the next decision. ---
	_check(FelixPilot.ACTION_SIZE == 12 + FelixPilot.MEMORY and FelixPilot.MEMORY == 8, "8 memory outputs after the 12 earlier ones")
	_check(FelixObs.OBS_SIZE == 172 + Habits.SIZE + FelixPilot.MEMORY, "inputs: 172 earlier + %d habits + 8 memory" % Habits.SIZE)
	_check(FelixPilot.fits(7) and FelixPilot.fits(12) and FelixPilot.fits(20) and not FelixPilot.fits(9), "models with 7, 12 or 20 outputs fit")
	var core := GameCore.new()
	core.reset(3)
	var p := FelixPilot.new()
	p.setup(core, 0)
	_check(p.memory.size() == 8 and Array(p.memory).max() == 0.0, "a match starts with an empty memory")
	p.decide(PackedFloat32Array([1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]))
	p.decide(PackedFloat32Array([1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]))
	p.decide(_act(0.0))
	_check(Array(p.memory).max() == 0.0 and Array(p.memory).min() == 0.0, "older models and outputs of 0 leave it empty (same play as before)")
	p.decide(_act(1.0))
	_check(p.memory[0] > 0.4 and p.memory[7] < 0.05 and p.memory[7] > 0.0, "one write: the fast cells jump (%.2f), the slow cells barely move (%.3f)" % [p.memory[0], p.memory[7]])
	for k in 9:
		p.decide(_act(1.0))
	var fast_up: float = p.memory[0]
	var slow_up: float = p.memory[7]
	_check(fast_up > 0.99 and slow_up > 0.1 and slow_up < 0.3, "2 s of writing: fast cells full (%.2f), slow cells part way (%.2f)" % [fast_up, slow_up])
	for k in 10:
		p.decide(_act(0.0))
	_check(p.memory[0] < 0.01 and p.memory[7] > slow_up * 0.7, "2 s later: the fast cells forgot, the slow cells still hold %.0f%%" % (100.0 * p.memory[7] / slow_up))
	p.decide(_act(-5.0))
	_check(Array(p.memory).min() >= -1.0, "values stay within -1 .. 1")

	# In the observation: the last 8 inputs are the memory as it was written.
	var fo := FelixObs.new()
	fo.reset(core, 0)
	fo.pilot = p
	var o := fo.observe(core)
	_check(o.slice(FelixObs.OBS_SIZE - 8) == p.memory, "the observation ends with its memory")

	# Over the training connection: write at one step, read it back at the next.
	var m := AiMatch.new()
	_check(int(JSON.parse_string(m.handle(JSON.stringify({"cmd": "hello"}))).action_size) == 20, "hello: action_size 20")
	var r = JSON.parse_string(m.handle(JSON.stringify({"cmd": "reset", "seed": 2, "felix": [0, 1]})))
	_check(r.obs[0].slice(FelixObs.OBS_SIZE - 8).max() == 0.0, "reset: memory empty")
	r = JSON.parse_string(m.handle(JSON.stringify({"cmd": "step", "actions": [Array(_act(1.0)), Array(_act(0.0))]})))
	_check(r.obs[0][FelixObs.OBS_SIZE - 8] > 0.4 and r.obs[1].slice(FelixObs.OBS_SIZE - 8).max() == 0.0, "what a robot wrote comes back to it, and only to it")

	# --- The opponents' habits: where they go and which way they move there, learned during the match. ---
	var h := Habits.new()
	var zero := true
	for v in h.features("blue", Vector2(3, 3), Vector2.RIGHT, Vector2.DOWN, Vector2.INF, Vector2.INF):
		zero = zero and v == 0.0
	_check(zero, "no sightings yet: %d zeros" % Habits.SIZE)
	# Opponents always run the low-y lane of the NEUTRAL ZONE: towards blue's side at 3 m/s, and back at 1 m/s.
	var t := 0.0
	for run in 40:
		for k in 30:
			h.add(t, run, Vector2(Rules.CENTER.x + 4.0 - 0.6 * k, 0.9) if run % 2 == 0 else Vector2(Rules.CENTER.x - 3.0 + 0.2 * k, 0.9), Vector2(-3.0, 0.0) if run % 2 == 0 else Vector2(1.0, 0.0))
			t += 0.2
	var here := Vector2(Rules.CENTER.x, 0.9)
	var f := h.features("blue", here, Vector2.RIGHT, Vector2.DOWN, here, here, Vector2(-3.0, 0.0))
	_check(f[Habits.LANE] > 0.95 and f[Habits.LANE + 1] + f[Habits.LANE + 2] + f[Habits.LANE + 3] < 0.05, "they use one lane of four (%.2f)" % f[Habits.LANE])
	_check(f[Habits.AT_ME] > 0.3 and f[Habits.AT_TARGET] > 0.3, "they are often where it stands and where it wants to go")
	var away := h.features("blue", Vector2(Rules.CENTER.x, 7.0), Vector2.RIGHT, Vector2.DOWN, Vector2(Rules.CENTER.x, 7.0), Vector2.INF)
	_check(away[Habits.AT_ME] == 0.0 and away[Habits.AT_TARGET] == 0.0 and away[Habits.AHEAD] == 0.0, "the far lane is free of them")
	_check(h.predict(here, Vector2(-3.0, 0.0)).distance_to(here + Vector2(-6.0, 0.0)) < 0.3, "predict: one driving towards -x there is expected 6 m further in 2 s")
	_check(h.predict(here, Vector2(1.0, 0.0)).distance_to(here + Vector2(2.0, 0.0)) < 0.2, "predict: one driving the other way at the same place is expected 2 m the other way")
	_check(h.predict(here, Vector2(-3.0, 0.0), 1.0).distance_to(here + Vector2(-3.0, 0.0)) < 0.15, "predict: half the time, half the way")
	_check(h.predict(Vector2(2.0, 6.0), Vector2(2.0, 0.0)) == Vector2(4.0, 6.0), "predict: nothing learned there yet, so half its speed (2 m/s for 2 s: 2 m)")
	_check(absf(f[Habits.AHEAD] + 0.75) < 0.04 and absf(f[Habits.AHEAD + 1]) < 0.01, "input: the nearest opponent will be 6 m towards -x (%.2f of 8 m, robot frame)" % f[Habits.AHEAD])
	var turned := h.features("blue", here, Vector2.DOWN, Vector2.LEFT, here, here, Vector2(-3.0, 0.0))
	_check(absf(turned[Habits.AHEAD]) < 0.01 and turned[Habits.AHEAD + 1] > 0.7, "the same move seen by a robot facing +y is to its right")
	var red := h.features("red", here, Vector2.RIGHT, Vector2.DOWN, here, here)
	_check(red[Habits.LANE + 3] > 0.95, "RED counts the lanes from its own side")

	# A real match, learning as it goes: do the habits say where opponents turn up, and where they will be in 2 s?
	for style in ["defence", "cycle", "hoard", "meco"]:
		OS.set_environment("FELIX_SCRIPTED", style)
		var am := AiMatch.new()
		am.handle(JSON.stringify({"cmd": "reset", "seed": 17, "felix": [0, 1, 2]}))
		var act := [1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]
		var hb := Habits.new()
		var hit := 0.0
		var all := 0.0
		var err_habit := 0.0
		var err_still := 0.0
		var err_line := 0.0
		var n_pred := 0.0
		var earlier: Array = []          # [step, robot, pos, predicted]
		for s in 700:
			am.handle(JSON.stringify({"cmd": "step", "actions": [act, act, act]}))
			while not earlier.is_empty() and earlier[0][0] <= s - 10:
				var e: Array = earlier.pop_front()
				var now: Vector2 = am.core.robots[e[1]].pos
				err_habit += (e[3] as Vector2).distance_to(now)
				err_still += (e[2] as Vector2).distance_to(now)
				err_line += (e[4] as Vector2).distance_to(now)
				n_pred += 1.0
			for i in [3, 4, 5]:
				var q = am.core.robots[i]
				if s >= 350:
					hit += hb.density(q.pos)
					all += 1.0
					earlier.append([s, i, q.pos, hb.predict(q.pos, q.vel), q.pos + q.vel * 2.0])
				hb.add(am.core.t, i, q.pos, q.vel)
		print("     %-8s density where opponents turn up %.2f (field average %.2f); position 2 s ahead: habits %.2f m, stays put %.2f m, straight line %.2f m" % [
			style, hit / all, hb.mean_density(), err_habit / n_pred, err_still / n_pred, err_line / n_pred])
		_check(hit / all > 2.0 * hb.mean_density(), "%s: opponents turn up where they were before (more than twice the field average)" % style)
		_check(err_habit < err_still and err_habit < err_line, "%s: the habits predict 2 s ahead better than 'stays put' and 'straight line'" % style)
	OS.set_environment("FELIX_SCRIPTED", "")
	print("memory_test: %d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
