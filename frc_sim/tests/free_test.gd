## The FREE behaviour (felix_pilot.gd): the network sets its own target point, facing and intake.
##   godot --headless --path frc_sim --script res://tests/free_test.gd
extends SceneTree

const AiMatch = preload("res://scripts/ai_match.gd")
const GameCore = preload("res://scripts/game_core.gd")
const FelixObs = preload("res://scripts/felix_obs.gd")
const FelixPilot = preload("res://scripts/felix_pilot.gd")
const Rules = preload("res://scripts/rules.gd")
const Fuel = preload("res://scripts/fuel.gd")

var fails := 0


func _check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


## [collect, score, climb, defend, herd, refill, lane, FREE gate, target x, target y, facing, intake]
func _free(tx: float, ty: float, facing := 0.0, intake := 0.0, gate := 0.6) -> PackedFloat32Array:
	return PackedFloat32Array([1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, gate, tx, ty, facing, intake])


## A match where robot `index` gets `act` for `seconds`; the others keep collecting. Returns [core, pilot, obs].
func _drive(index: int, act: PackedFloat32Array, seconds: float, seed := 9) -> Array:
	var core := GameCore.new()
	core.reset(seed)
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
	var collect := PackedFloat32Array([1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0])
	var intake_seen := {}
	while core.t < seconds:
		if int(round(core.t / core.DT)) % AiMatch.TICKS == 0:
			for i in core.robots.size():
				obs[i].observe(core)
				pilots[i].decide(act if i == index else collect)
		var cmds: Array = []
		for i in core.robots.size():
			cmds.append(pilots[i].command(core, obs[i]))
		intake_seen[cmds[index].intake] = true
		core.step(cmds)
	return [core, pilots[index], obs[index], intake_seen]


func _initialize() -> void:
	_check(FelixPilot.FREE_ACTIONS == 12 and FelixPilot.BASE_ACTIONS == 7 and FelixPilot.NAMES[FelixPilot.FREE] == "free", "12 outputs: the 7 earlier ones + the FREE gate and its 4 settings")

	# Choosing.
	var core := GameCore.new()
	core.reset(3)
	var p := FelixPilot.new()
	p.setup(core, 0)
	p.since = 5.0
	p.decide(PackedFloat32Array([0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.4]))
	_check(p.behaviour == FelixPilot.SCORE and absf(p.lane - 0.8) < 1e-5, "a 7-output model (older champions) chooses as before")
	p.since = 5.0
	p.decide(PackedFloat32Array([1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.9, 0.9, 0.5, -1.0]))
	_check(p.behaviour == FelixPilot.COLLECT, "gate 0 (a widened older model): FREE is never chosen, the 6 scores decide")
	p.since = 5.0
	p.decide(PackedFloat32Array([1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, FelixPilot.FREE_GATE - 0.01, 0.0, 0.0, 0.0, 0.0]))
	_check(p.behaviour == FelixPilot.COLLECT, "just under the gate: not FREE")
	p.since = 5.0
	p.decide(_free(-0.6, 0.5))
	_check(p.behaviour == FelixPilot.FREE and p.since == 0.0, "gate above %.2f: FREE, whatever the six scores say" % FelixPilot.FREE_GATE)
	var want := Vector2(0.2 * Rules.FIELD_LENGTH, 0.75 * Rules.FIELD_WIDTH)
	_check(p.free_target.distance_to(want) < 0.01, "target -0.6, 0.5 = 20%% of the length from its wall, 75%% across (%s)" % str(p.free_target))
	p.since = 5.0
	p.decide(_free(-0.6, 0.5, 0.0, 0.0, FelixPilot.FREE_GATE - 0.05))
	_check(p.behaviour == FelixPilot.FREE, "it stays FREE a little under the gate (no flickering)")
	p.since = 5.0
	p.decide(PackedFloat32Array([0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]))
	_check(p.behaviour == FelixPilot.REFILL, "gate closed: back to the best of the six")
	var pr := FelixPilot.new()
	pr.setup(core, 3)
	pr.since = 5.0
	pr.decide(_free(-0.6, 0.5, 0.25))
	_check(pr.free_target.distance_to(Rules.for_alliance(want, "red")) < 0.01 and absf(angle_difference(pr.free_face, PI * 0.25 + PI)) < 1e-4,
		"RED: the same numbers mean the mirrored point and facing")
	p.since = 5.0
	p.decide(_free(5.0, -5.0))
	_check(Rect2(0, 0, Rules.FIELD_LENGTH, Rules.FIELD_WIDTH).grow(-0.3).has_point(p.free_target), "a target outside the field is pulled inside")

	# Doing: it goes there, faces the way asked, and the intake follows the last number.
	var r: Array = _drive(0, _free(-0.7, 0.5, 0.5, 0.0), 8.0)
	var rb = r[0].robots[0]
	var goal := Vector2(0.15 * Rules.FIELD_LENGTH, 0.75 * Rules.FIELD_WIDTH)
	_check(rb.pos.distance_to(goal) < 0.6, "it drives to its target (%.2f m away after 8 s)" % rb.pos.distance_to(goal))
	_check(absf(angle_difference(rb.heading, PI * 0.5)) < 0.35, "it faces the way asked (%.0f deg, asked 90)" % rad_to_deg(rb.heading))
	_check(r[3].has(true) and not r[3].has(false), "intake on by default")
	_check(r[2].observe(r[0]).slice(97, 103) == PackedFloat32Array([0, 0, 0, 0, 0, 0]), "observation: none of the six behaviours is marked while FREE")
	r = _drive(0, _free(-0.7, 0.5, 0.5, -1.0), 3.0)
	_check(r[3].has(false) and not r[3].has(true), "intake off when the last number is clearly negative")
	r = _drive(0, _free(-0.44, 0.0), 4.0)
	_check(true, "a target inside its HUB does not break the route planner")

	# Something no coded behaviour does: plough through the NEUTRAL ZONE balls sideways, intake off, towards its side.
	var base: Array = _plough(31, false)
	var plough: Array = _plough(31, true)
	var own := func(c) -> int:
		var n := 0
		for i in c.fuel.n:
			if c.fuel.state[i] == Fuel.FLOOR and c.fuel.pos[i].x < Rules.CENTER.x - 1.0:
				n += 1
		return n
	_check(plough[1].behaviour == FelixPilot.FREE, "FREE holds for a whole drive")
	_check(own.call(plough[0]) > own.call(base[0]) + 5, "ploughing sideways with the intake off moves balls to its side (%d there, %d without)" % [own.call(plough[0]), own.call(base[0])])

	# The training connection: 12 numbers per robot; 7 still accepted (older tools); anything else refused.
	var m := AiMatch.new()
	var h = JSON.parse_string(m.handle(JSON.stringify({"cmd": "hello"})))
	_check(int(h.action_size) == FelixPilot.ACTION_SIZE, "hello: action_size")
	m.handle(JSON.stringify({"cmd": "reset", "seed": 2, "felix": [0]}))
	_check(not JSON.parse_string(m.handle(JSON.stringify({"cmd": "step", "actions": [Array(_free(0.0, 0.0))]}))).has("error"), "step with 12 numbers")
	_check(m.pilots[0].behaviour == FelixPilot.FREE, "... and the robot is FREE")
	_check(not JSON.parse_string(m.handle(JSON.stringify({"cmd": "step", "actions": [[1, 0, 0, 0, 0, 0, 0]]}))).has("error"), "step with 7 numbers")
	_check(JSON.parse_string(m.handle(JSON.stringify({"cmd": "step", "actions": [[1, 0, 0, 0, 0, 0, 0, 0, 0]]}))).has("error"), "9 numbers: refused")
	print("free_test: %d failure(s)" % fails)
	quit(1 if fails > 0 else 0)


## Robot 0: 7 s to a point just past the centre line, then 7 s back towards its own side, turned sideways, intake off
## (plough false: it waits like the others, for comparison).
func _plough(seed: int, plough: bool) -> Array:
	var core := GameCore.new()
	core.reset(seed)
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
	var idle := PackedFloat32Array([0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0])
	while core.t < 14.0:
		if int(round(core.t / core.DT)) % AiMatch.TICKS == 0:
			for i in core.robots.size():
				obs[i].observe(core)
				pilots[i].decide((_free(0.12, 0.0, 0.5, -1.0) if core.t < 7.0 else _free(-0.45, 0.0, 0.5, -1.0)) if i == 0 and plough else idle)
		var cmds: Array = []
		for i in core.robots.size():
			cmds.append(pilots[i].command(core, obs[i]))
		core.step(cmds)
	return [core, pilots[0], obs[0]]
