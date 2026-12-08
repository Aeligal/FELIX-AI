## felix_pilot.gd coded-skill guards:
##   godot --headless --path frc_sim --script res://tests/pilot_test.gd
extends SceneTree

const GameCore = preload("res://scripts/game_core.gd")
const FelixObs = preload("res://scripts/felix_obs.gd")
const FelixPilot = preload("res://scripts/felix_pilot.gd")
const Rules = preload("res://scripts/rules.gd")

var fails := 0


func _check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


## A robot told to SCORE at match time t holding `held` FUEL; commands for `secs` s without firing.
func _scoring(t: float, held: int, secs: float) -> int:
	var core := GameCore.new()
	core.reset(7000003)
	core.t = t
	var r = core.robots[0]
	r.held.resize(held)
	var fo := FelixObs.new()
	fo.reset(core, 0)
	var p := FelixPilot.new()
	p.setup(core, 0)
	fo.pilot = p
	p.behaviour = FelixPilot.SCORE
	p.since = 5.0
	for k in int(secs / core.DT):
		p.command(core, fo)
		r.held.resize(held)          # nothing leaves the robot: no FUEL comes out
	return p.behaviour


func _initialize() -> void:
	var core := GameCore.new()
	core.reset(7000003)
	var quiet := -1.0            # its HUB inactive and not active within 2 s
	var shift := -1.0            # its HUB inactive, active within 2 s
	var t := Rules.AUTO_END + 1.0
	while t < 120.0:
		if quiet < 0 and not core.hub_active("blue", t) and not core.hub_active("blue", t + 2.0):
			quiet = t
		if shift < 0 and not core.hub_active("blue", t) and core.hub_active("blue", t + 1.0):
			shift = t
		t += 0.1
	_check(_scoring(quiet, 0, 0.1) == FelixPilot.COLLECT, "SCORE with nothing to shoot: collect instead")
	_check(_scoring(quiet, 8, 5.0) == FelixPilot.COLLECT, "no FUEL out for %.0f s, HUB not about to open: collect" % FelixPilot.STALL_S)
	_check(_scoring(shift, 8, 5.0) == FelixPilot.SCORE, "HUB opens within 2 s: keeps waiting at the ring")
	print("FAILED %d" % fails if fails else "ALL PASSED")
	quit(1 if fails else 0)
