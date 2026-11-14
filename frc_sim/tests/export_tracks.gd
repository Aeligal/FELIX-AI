## Robot trajectories from F.E.L.I.X. matches, for training the path predictor (vision/predictor/train_predictor.py).
##   godot --headless --path frc_sim --script res://tests/export_tracks.gd -- --model M.txt --matches N --seed S --out FILE.csv
## One row per robot every 0.2 s: match, robot, t, x, y, vx, vy, heading, team (0 blue, 1 red), own HUB active, other HUB active.
extends SceneTree

const GameCore = preload("res://scripts/game_core.gd")
const BotBrain = preload("res://scripts/bot_brain.gd")
const FelixObs = preload("res://scripts/felix_obs.gd")
const FelixPilot = preload("res://scripts/felix_pilot.gd")
const Mlp = preload("res://scripts/mlp.gd")


func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var model := Mlp.new()
	var mp: String = a[a.find("--model") + 1]
	if model.load_file(mp) != "":
		printerr("cannot read model ", mp)
		quit(1)
		return
	var n := int(a[a.find("--matches") + 1])
	var seed0 := int(a[a.find("--seed") + 1])
	var f := FileAccess.open(a[a.find("--out") + 1], FileAccess.WRITE)
	FelixObs.use_vision = false      # exact sensors: faster, and the same behaviour the predictor has to learn
	var core := GameCore.new()
	for m in n:
		core.reset(seed0 + m)
		var obs: Array = []
		var pilots: Array = []
		for i in 6:
			var fo := FelixObs.new()
			fo.reset(core, i)
			var p := FelixPilot.new()
			p.setup(core, i)
			fo.pilot = p
			obs.append(fo)
			pilots.append(p)
		var brains: Array = []
		for i in 6:
			var b := BotBrain.new()
			b.setup(core, i)
			brains.append(b)
		core.brains_ref = brains
		var tick := 0
		while not core.over:
			if tick % 10 == 0:
				for i in 6:
					pilots[i].decide(model.forward(obs[i].observe(core).slice(0, model.sizes[0])))
			var cmds: Array = []
			for i in 6:
				cmds.append(pilots[i].command(core, obs[i]))
			core.step(cmds)
			tick += 1
			if tick % 10 == 5:
				for i in 6:
					var r = core.robots[i]
					var other := "red" if r.alliance == "blue" else "blue"
					f.store_line("%d,%d,%.1f,%.3f,%.3f,%.3f,%.3f,%.3f,%d,%d,%d" % [m, i, core.t, r.pos.x, r.pos.y, r.vel.x, r.vel.y, r.heading,
						0 if r.alliance == "blue" else 1, 1 if core.hub_active(r.alliance) else 0, 1 if core.hub_active(other) else 0])
	f.close()
	quit(0)
