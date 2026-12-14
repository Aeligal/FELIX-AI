## Finds demo seeds worth recording: plays the main.gd demo match (BLUE = MODEL, RED = MECO-style script, the same
## loop as main.gd --model MODEL --opponent meco) headless for each seed and prints the final scores.
##   godot --headless --path frc_sim --script res://tests/find_demo_seed.gd -- MODEL FIRST_SEED COUNT [STYLE]
## STYLE: RED's strategy, "meco" (default) or a style_brain.gd style (defence, hoard, cycle, zone).
extends SceneTree

const GameCore = preload("res://scripts/game_core.gd")
const FelixObs = preload("res://scripts/felix_obs.gd")
const FelixPilot = preload("res://scripts/felix_pilot.gd")
const Mlp = preload("res://scripts/mlp.gd")
const AiMatch = preload("res://scripts/ai_match.gd")
const Style = preload("res://scripts/style_brain.gd")


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	var model := Mlp.new()
	var err := model.load_file(args[0])
	if err != "":
		printerr(err)
		quit(1)
		return
	var first := int(args[1])
	var style: String = args[3] if args.size() > 3 else "meco"
	for s in range(first, first + int(args[2])):
		var core := GameCore.new()
		core.reset(s)
		var obs: Array = []
		var pilots: Array = []
		for i in core.robots.size():
			var fo := FelixObs.new()
			fo.reset(core, i)
			var p := FelixPilot.new()
			p.setup(core, i)
			fo.pilot = p
			obs.append(fo)
			pilots.append(p)
		var decide := 0
		var used := [0, 0, 0, 0, 0, 0, 0]   # BLUE's decisions per behaviour
		while not core.over:
			if decide <= 0:
				for i in core.robots.size():
					if core.robots[i].alliance == "red":
						pilots[i].decide(Style.decide(style, core, obs[i], i))
					else:
						pilots[i].decide(model.forward(obs[i].observe(core).slice(0, model.sizes[0])))
						used[pilots[i].behaviour] += 1
				decide = AiMatch.TICKS
			decide -= 1
			var cmds: Array = []
			for i in core.robots.size():
				cmds.append(pilots[i].command(core, obs[i]))
			core.step(cmds)
		var mix := ""
		var total := 0
		for u in used:
			total += u
		for k in used.size():
			mix += "  %s %d%%" % [FelixPilot.NAMES[k], roundi(100.0 * used[k] / maxi(total, 1))]
		print("seed %d  blue %d  red %d  margin %+d  |%s" % [s, int(core.score.blue.total), int(core.score.red.total), int(core.score.blue.total - core.score.red.total), mix])
	quit(0)
