## Vision layer check: scripted match, robot 0's camera + world model against the truth.
##   godot --headless --path frc_sim --script res://tests/vision_test.gd
extends SceneTree

const GameCore = preload("res://scripts/game_core.gd")
const BotBrain = preload("res://scripts/bot_brain.gd")
const FelixObs = preload("res://scripts/felix_obs.gd")


func _init() -> void:
	var core := GameCore.new()
	core.reset(5)
	var brains: Array = []
	for i in 6:
		var b := BotBrain.new()
		b.setup(core, i)
		brains.append(b)
	core.brains_ref = brains
	var fo := FelixObs.new()
	fo.reset(core, 0)
	var seen_n := 0
	var tot_n := 0
	var err_seen := []
	var err_unseen := []
	var err_pred := []
	var t0 := Time.get_ticks_usec()
	var obs_n := 0
	var truth_hist := []
	for tick in 50 * 100:
		var cmds: Array = []
		for i in 6:
			cmds.append(brains[i].command(core))
		core.step(cmds)
		if tick % 10 == 0:
			var o := fo.observe(core)
			obs_n += 1
			for e in fo.vision.model.estimates(core.t):
				var best := INF
				var bj := -1
				for j in range(1, 6):
					var d: float = core.robots[j].pos.distance_to(e.pos)
					if d < best and core.robots[j].alliance == e.team:
						best = d
				(err_seen if e.seen else err_unseen).append(best)
				if not e.seen and e.age > 0.9:
					pass
			tot_n += 5
			seen_n += fo.vision.model.estimates(core.t).size()
	var dt := (Time.get_ticks_usec() - t0) / 1000.0
	print("vision test: %d observations in %.0f ms (%.2f ms each, with the game step)" % [obs_n, dt, dt / obs_n])
	print("  tracks per observation %.2f of 5 other robots" % (float(seen_n) / obs_n))
	print("  position error, seen now: median %.2f m (n=%d); remembered: median %.2f m (n=%d)" % [_med(err_seen), err_seen.size(), _med(err_unseen), err_unseen.size()])
	quit(0)


func _med(a: Array) -> float:
	if a.is_empty():
		return -1.0
	a.sort()
	return a[a.size() / 2]
