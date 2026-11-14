## Alliance score spread of scripted drivers whose skill is drawn like ai_match.gd does with FELIX_REALISM=1:
##   FELIX_REALISM_SHAPE=1.5 godot --headless --path frc_sim --script res://tests/realism_calib.gd -- N
## prints the quantiles of the alliance totals (compare with realism/data: real qualification matches).
extends SceneTree

const GameCore = preload("res://scripts/game_core.gd")
const BotBrain = preload("res://scripts/bot_brain.gd")


func _initialize() -> void:
	var n := 60
	var args := OS.get_cmdline_user_args()
	if args.size() > 0:
		n = int(args[0])
	var shape := float(OS.get_environment("FELIX_REALISM_SHAPE")) if OS.get_environment("FELIX_REALISM_SHAPE") != "" else 1.5
	var totals: Array = []
	for m in n:
		var c := GameCore.new()
		c.reset(1000 + m)
		var rr := RandomNumberGenerator.new()
		rr.seed = (1000 + m) * 7919 + 13
		for r in c.robots:
			r.apply_skill(clampf(rr.randfn(0.6, 0.35), 0.05, 1.0), rr)
		var brains: Array = []
		for i in 6:
			var b := BotBrain.new()
			b.setup(c, i)
			brains.append(b)
		c.brains_ref = brains
		while not c.over:
			var cmds: Array = []
			for b in brains:
				cmds.append(b.command(c))
			c.step(cmds)
		totals.append(c.score.blue.total)
		totals.append(c.score.red.total)
	totals.sort()
	var q := func(p): return totals[mini(totals.size() - 1, int(p / 100.0 * totals.size()))]
	print("CALIB shape=%.2f n=%d  p10 %d p25 %d p50 %d p75 %d p90 %d p99 %d max %d" % [shape, totals.size(), q.call(10), q.call(25), q.call(50), q.call(75), q.call(90), q.call(99), totals[-1]])
	quit()
