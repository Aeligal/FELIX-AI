## The MECO-style opponent (scripts/meco_style_brain.gd, written by DRIFT from AutoDrive's public README ideas):
##   godot --headless --path frc_sim --script res://tests/meco_style_test.gd
extends SceneTree

const GameCore = preload("res://scripts/game_core.gd")
const BotBrain = preload("res://scripts/bot_brain.gd")
const FelixObs = preload("res://scripts/felix_obs.gd")
const FelixPilot = preload("res://scripts/felix_pilot.gd")
const AiMatch = preload("res://scripts/ai_match.gd")
const Meco = preload("res://scripts/meco_style_brain.gd")
const Rules = preload("res://scripts/rules.gd")

var fails := 0


func _check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _pick(core, r, mem := 10.0, sees := true) -> int:
	var o := Meco.choose(core, r, mem, sees)
	for k in 6:
		if o[k] == 1.0:
			return k
	return -1


## RED = MECO-style (coded skills), BLUE = the standard scripted drivers. Returns [blue, red].
func _match(seed: int) -> Array:
	var core := GameCore.new()
	core.reset(seed)
	var brains: Array = []
	var pilots: Array = []
	var obs: Array = []
	for i in core.robots.size():
		var b := BotBrain.new()
		b.setup(core, i)
		brains.append(b)
		var fo := FelixObs.new()
		fo.reset(core, i)
		var p := FelixPilot.new()
		p.setup(core, i)
		fo.pilot = p
		obs.append(fo)
		pilots.append(p)
	core.brains_ref = brains.slice(0, 3)
	var tick := 0
	while not core.over:
		if tick % AiMatch.TICKS == 0:
			for i in range(3, 6):
				pilots[i].decide(Meco.decide(core, obs[i], i))
		var cmds: Array = []
		for i in 6:
			cmds.append(brains[i].command(core) if i < 3 else pilots[i].command(core, obs[i]))
		core.step(cmds)
		tick += 1
	return [core.score.blue.total, core.score.red.total]


func _initialize() -> void:
	var core := GameCore.new()
	core.reset(7000003)
	var r = core.robots[0]
	_check(_pick(core, r) == Meco.SCORE, "AUTO with the preload: score")
	r.held.clear()
	_check(_pick(core, r) == Meco.COLLECT, "AUTO empty: collect")
	core.t = Rules.AUTO_END + 1.0
	_check(_pick(core, r, 0.0, false) == Meco.REFILL, "nothing seen or remembered: refill")
	r.held.resize(r.capacity)
	_check(_pick(core, r) == Meco.SCORE, "full: score")
	r.held.resize(3)
	core.t = Rules.MATCH_END - Meco.DUMP_AT + 1.0
	_check(_pick(core, r) == Meco.SCORE, "last %.0f s with a few FUEL: score them" % Meco.DUMP_AT)
	_check(Meco.choose(core, core.robots[0], 10.0, true)[6] != Meco.choose(core, core.robots[2], 10.0, true)[6], "robots spread over lanes")
	var blue := 0.0
	var red := 0.0
	for k in 3:
		var s := _match(7000000 + k)
		print("  seed %d: standard %d - MECO-style %d" % [7000000 + k, s[0], s[1]])
		blue += s[0]; red += s[1]
	# 1.15: 2026-12-09 the labels stopped hiding things behind nearby robots; the standard drivers see more and went
	# 218 -> 232 a match (MECO-style 288 -> 287), the old 1.3 bar had been passed by 1.32
	_check(red > blue * 1.15, "MECO-style beats the standard scripted drivers clearly (%.0f vs %.0f)" % [red / 3, blue / 3])
	print("FAILED %d" % fails if fails else "ALL PASSED")
	quit(1 if fails else 0)
