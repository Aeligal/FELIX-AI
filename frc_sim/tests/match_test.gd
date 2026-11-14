## Checks the REBUILT simulator against the manual and itself:
##   godot --headless --path frc_sim --script res://tests/match_test.gd
extends SceneTree

const Rules = preload("res://scripts/rules.gd")
const GameCore = preload("res://scripts/game_core.gd")
const Fuel = preload("res://scripts/fuel.gd")
const BotBrain = preload("res://scripts/bot_brain.gd")
const Field = preload("res://scripts/field.gd")

var checks := 0
var fails := 0


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	_field_layout()
	_staging()
	_timeline()
	_shot_scores()
	_capacity_and_intake()
	_trench_and_bump()
	_foul_outside_zone()
	_climb()
	_g408()
	var a := _full_match(7)
	var b := _full_match(7)
	_check(a == b, "same seed, same match (%s vs %s)" % [a, b])
	print("match_test: %d checks, %d failed" % [checks, fails])
	quit(1 if fails > 0 else 0)


func _field_layout() -> void:
	var f := Field.new()
	_check(absf(Rules.FIELD_LENGTH - 16.54) < 0.01 and absf(Rules.FIELD_WIDTH - 8.07) < 0.01, "field 16.54 x 8.07 m")
	_check(f.hubs.size() == 2 and f.towers.size() == 2 and f.depots.size() == 2 and f.outposts.size() == 2, "1 HUB, TOWER, DEPOT, OUTPOST per alliance")
	_check(f.bumps.size() == 4 and f.trench_arms.size() == 4, "4 BUMPS, 4 TRENCHES")
	_check(absf(f.hubs.blue.get_center().x - (Rules.ALLIANCE_ZONE_DEPTH + Rules.HUB_SIZE / 2.0)) < 1e-4, "blue HUB on its zone edge")
	_check(f.hubs.red.get_center().distance_to(Vector2(Rules.FIELD_LENGTH, Rules.FIELD_WIDTH) - f.hubs.blue.get_center()) < 1e-4, "red = blue rotated 180 degrees")
	# Across the HUB line: guardrail - trench - bump - HUB - bump - trench - guardrail, no gaps or overlaps.
	var ys: Array = []
	for r in f.solids + f.trench_arms + f.bumps:
		if r.has_point(Vector2(f.hubs.blue.get_center().x, r.get_center().y)):
			ys.append([r.position.y, r.end.y])
	ys.sort()
	var cover := 0.0
	for seg in ys:
		cover += seg[1] - seg[0]
	_check(absf(cover - Rules.FIELD_WIDTH) < 0.01, "the HUB line spans the field width exactly (%.3f m)" % cover)
	for clear in f.trench_arms:
		_check(absf(clear.size.y - Rules.TRENCH_CLEAR_WIDTH) < 1e-4, "TRENCH clearance 50.34 in wide")


func _staging() -> void:
	var c := GameCore.new()
	c.reset(3)
	var states := {}
	for i in c.fuel.n:
		states[c.fuel.state[i]] = states.get(c.fuel.state[i], 0) + 1
	_check(c.fuel.n == 504, "504 FUEL")
	_check(states.get(Fuel.CHUTE, 0) == 48, "24 FUEL in each OUTPOST chute")
	_check(states.get(Fuel.HELD, 0) == 48, "8 preloaded per robot")
	var in_depot := 0
	var in_box := 0
	var box := Rect2(Rules.CENTER - Rules.NEUTRAL_BOX / 2.0, Rules.NEUTRAL_BOX)
	for i in c.fuel.n:
		if c.fuel.state[i] == Fuel.FLOOR:
			if c.field.depots.blue.has_point(c.fuel.pos[i]) or c.field.depots.red.has_point(c.fuel.pos[i]):
				in_depot += 1
			elif box.has_point(c.fuel.pos[i]):
				in_box += 1
	_check(in_depot == 48, "24 FUEL in each DEPOT (%d)" % in_depot)
	_check(in_box == 360, "360 in the NEUTRAL ZONE box (%d)" % in_box)
	for r in c.robots:
		_check(Rules.in_alliance_zone(r.pos.x - Rules.side(r.alliance) * r.half_size, r.alliance), "%s starts in its zone" % c.label(r))


func _timeline() -> void:
	var c := GameCore.new()
	c.reset(5, 0)
	var seen := {}
	while not c.over:
		seen[c.phase()] = true
		if c.t > 31.0 and c.t < 129.0:
			_check(c.hub_active("blue") != c.hub_active("red"), "exactly one HUB active in SHIFTS (t=%.1f)" % c.t) if int(c.t * 50) % 250 == 0 else null
		c.step([])
	for p in ["AUTO", "TRANSITION", "SHIFT 1", "SHIFT 2", "SHIFT 3", "SHIFT 4", "END GAME"]:
		_check(seen.has(p), "phase %s happens" % p)
	_check(absf(c.t - 160.0) < 0.05, "match lasts 2:40 (%.2f)" % c.t)
	# Nobody scored in AUTO: the shift order is a coin flip, and HUBS alternate.
	_check(c.first_inactive in ["blue", "red"], "SHIFT order decided")
	var fi: String = c.first_inactive
	var other := "red" if fi == "blue" else "blue"
	_check(not c.hub_active(fi, 40.0) and c.hub_active(other, 40.0), "SHIFT 1: AUTO winner's HUB inactive")
	_check(c.hub_active(fi, 60.0) and not c.hub_active(other, 60.0), "SHIFT 2 swaps")
	_check(c.hub_active("blue", 140.0) and c.hub_active("red", 140.0), "END GAME: both active")


## Fixed shooter: a robot standing still, facing its HUB, within range, scores (nearly) every preloaded ball; out of
## range, moving, or not facing the HUB, it does not fire at all.
func _shot_scores() -> void:
	var c := GameCore.new()
	var hub := Rules.hub_center("blue")
	for d in [2.4, 2.8]:
		c.reset(9)
		var r = c.robots[0]
		r.pos = hub - Vector2(d, 0)
		r.heading = 0.0
		for k in 150:
			c.step([{"shoot": true, "intake": false}])
		_check(c.score.blue.auto_fuel >= 7, "standing, aimed, %.1f m: at least 7 of 8 score (%d)" % [d, c.score.blue.auto_fuel])
	for case in [["out of range", Vector2(3.8, 0), 0.0, {}], ["facing away", Vector2(2.6, 0), PI / 2.0, {}],
			["driving", Vector2(2.6, 0), 0.0, {"strafe": 0.6}]]:
		c.reset(9)
		var r = c.robots[0]
		r.pos = hub - case[1]
		r.heading = case[2]
		for k in 40:
			var cmd: Dictionary = {"shoot": k >= 10, "intake": false}   # (driving: already moving when it tries)
			cmd.merge(case[3])
			c.step([cmd])
		_check(r.held.size() == 8, "%s: it does not fire (%d of 8 left)" % [case[0], r.held.size()])
	# Scored FUEL comes back out of the HUB into the NEUTRAL ZONE (spread out).
	c.reset(9)
	var rs = c.robots[0]
	rs.pos = hub - Vector2(2.6, 0)
	rs.heading = 0.0
	for k in 300:
		c.step([{"shoot": true, "intake": false}])
	var out_side := 0
	var far := 0
	for i in c.fuel.n:
		if c.fuel.state[i] == Fuel.FLOOR and c.fuel.pos[i].x > hub.x + Rules.HUB_SIZE / 2.0 and c.fuel.pos[i].x < Rules.CENTER.x:
			out_side += 1
			if c.fuel.pos[i].distance_to(hub) > 3.5:
				far += 1
	_check(out_side >= 6, "scored FUEL exits the HUB towards the NEUTRAL ZONE (%d)" % out_side)
	_check(far >= 2, "and spreads out (%d further than 3.5 m)" % far)


## Random capacity 15-40 per robot, and the intake takes at most 4 balls per second.
func _capacity_and_intake() -> void:
	var caps := {}
	for seed in range(20, 30):
		var c := GameCore.new()
		c.reset(seed)
		for r in c.robots:
			_check(r.capacity >= GameCore.CAPACITY_RANGE.x and r.capacity <= GameCore.CAPACITY_RANGE.y, "capacity in range (%d)" % r.capacity)
			caps[r.capacity] = true
	_check(caps.size() == 1 and caps.has(40), "capacity 40 for every robot (owner's choice; random 15-40 is optional)")
	var c2 := GameCore.new()
	c2.reset(31, 0)
	var r2 = c2.robots[0]
	r2.capacity = 40
	r2.pos = Vector2(Rules.CENTER.x - Rules.NEUTRAL_BOX.x / 2.0 - r2.half_size - 0.1, Rules.CENTER.y)
	r2.heading = 0.0
	for k in 100:   # 2 s driving slowly into the NEUTRAL ZONE pile
		c2.step([{"forward": 0.25, "intake": true}])
	_check(r2.held.size() <= 9 and r2.held.size() >= 4, "intake rate: about 4 balls per second (%d in 2 s)" % r2.held.size())


func _trench_and_bump() -> void:
	var c := GameCore.new()
	for tall in [false, true]:
		c.reset(11, 0)
		var r = c.robots[0]
		r.height = 26.0 * Rules.IN if tall else 22.0 * Rules.IN
		var arm: Rect2 = c.field.trench_arms[0]
		r.pos = Vector2(arm.position.x - 1.0, arm.get_center().y)
		r.heading = 0.0
		for k in 150:
			c.step([{"forward": 0.6, "intake": false}])
		var passed: bool = r.pos.x > arm.end.x
		_check(passed != tall, "%s robot %s the TRENCH" % ["26 in" if tall else "22 in", "is stopped by" if tall else "drives under"])
	c.reset(12, 0)
	var r2 = c.robots[0]
	var bump: Rect2 = c.field.bumps[0]
	r2.pos = Vector2(bump.position.x - 0.6, bump.get_center().y)
	r2.heading = 0.0
	var top := 0.0
	for k in 100:
		c.step([{"forward": 1.0, "intake": false}])
		if bump.has_point(r2.pos):
			top = maxf(top, r2.vel.length())
	_check(top > 0.5 and top <= r2.bump_speed + 1e-3, "slow over the BUMP (%.2f m/s)" % top)
	_check(r2.pos.x > bump.end.x, "and over it")


func _foul_outside_zone() -> void:
	var c := GameCore.new()
	c.reset(13)
	var r = c.robots[0]
	var hub := Rules.hub_center("blue")
	r.pos = hub + Vector2(2.4, 0)   # in range, standing, facing its HUB - but in the NEUTRAL ZONE
	r.heading = PI
	c.step([{"shoot": true}])
	_check(c.fouls.size() == 1 and c.score.red.foul_points == Rules.MAJOR_FOUL, "G407: shooting from the NEUTRAL ZONE is a MAJOR FOUL for the opponent")


## G408: a robot parked at its HUB's exits catching the released FUEL is fouled; one away from them is not.
func _g408() -> void:
	var c := GameCore.new()
	c.reset(16)
	var hub := Rules.hub_center("blue")
	var shooter = c.robots[1]
	shooter.pos = hub - Vector2(2.6, 0)
	shooter.heading = 0.0
	for k in 100:
		c.step([{"intake": false}, {"shoot": true, "intake": false}])
	_check(c.fouls.is_empty(), "shooting from the zone: no foul")
	# Blue 1 parked at its HUB's exits, sweeping along them with the intake on, while blue 2 keeps scoring.
	var r = c.robots[0]
	r.heading = PI
	for k in 250:
		r.pos = hub + Vector2(Rules.HUB_SIZE / 2.0 + r.half_size + 0.2, 0.45 * sin(k * 0.15))
		r.vel = Vector2.ZERO
		if k % 60 == 0:
			for j in 8:   # refill blue 2 with FUEL from the field so it keeps shooting
				for i in c.fuel.n:
					if c.fuel.state[i] == Fuel.CHUTE:
						c.fuel.state[i] = Fuel.HELD
						shooter.held.append(i)
						break
		c.step([{"intake": true}, {"shoot": true, "intake": false}])
	var g408 := 0
	for f in c.fouls:
		if str(f[3]).begins_with("G408"):
			g408 += 1
	_check(g408 >= 1 and c.score.red.foul_points > 0, "G408: catching FUEL at the HUB exits is fouled (%d fouls)" % g408)


func _climb() -> void:
	var c := GameCore.new()
	c.climbing_enabled = true   # (off by default for training)
	c.reset(15, 0)
	var r = c.robots[0]
	var tower: Rect2 = c.field.towers.blue
	r.pos = Vector2(tower.end.x + r.half_size + 0.01, tower.get_center().y)
	for k in 200:
		c.step([{"climb": 3}])
	_check(r.climbed == 1 and c.score.blue.tower == 15, "AUTO climb: LEVEL 1, 15 points (%d, %d)" % [r.climbed, c.score.blue.tower])
	while c.t < Rules.ENDGAME_START + 1.0:
		c.step([{"climb": 0}])
	_check(r.climbed == 0, "it comes down for TELEOP")
	r.pos = Vector2(tower.end.x + r.half_size + 0.01, tower.get_center().y)
	while not c.over:
		c.step([{"climb": 3}])
	_check(r.climbed == 3 and c.score.blue.tower == 15 + 30, "END GAME LEVEL 3: +30 (%d)" % c.score.blue.tower)


## A whole match with 6 scripted robots: FUEL is conserved, nobody is inside a wall, both sides score.
func _full_match(seed: int) -> String:
	var c := GameCore.new()
	c.reset(seed)
	var brains: Array = []
	for i in 6:
		var b := BotBrain.new()
		b.setup(c, i)
		brains.append(b)
	c.brains_ref = brains
	var t0 := Time.get_ticks_msec()
	while not c.over:
		var cmds: Array = []
		for b in brains:
			cmds.append(b.command(c))
		c.step(cmds)
		if int(c.t * 50) % 500 == 0:
			var held := 0
			for r in c.robots:
				held += r.held.size()
			var counted: int = c.fuel.count(Fuel.FLOOR) + c.fuel.count(Fuel.AIR) + c.fuel.count(Fuel.IN_HUB) + c.fuel.count(Fuel.CHUTE)
			_check(counted + held == 504 and c.fuel.count(Fuel.HELD) == held, "FUEL conserved at t=%.0f" % c.t)
			for r in c.robots:
				for s in c.field.robot_obstacles(r.height):
					_check(not s.grow(-0.05).has_point(r.pos), "%s not inside an element" % c.label(r))
	var secs := (Time.get_ticks_msec() - t0) / 1000.0
	var s = c.score
	print("match seed %d: blue %d (fuel %d+%d, inactive %d, tower %d, fouls +%d)  red %d (fuel %d+%d, inactive %d, tower %d, fouls +%d)  fouls %d  [%.1f s for 160 s]" % [
		seed, s.blue.total, s.blue.auto_fuel, s.blue.teleop_fuel, s.blue.inactive_fuel, s.blue.tower, s.blue.foul_points,
		s.red.total, s.red.auto_fuel, s.red.teleop_fuel, s.red.inactive_fuel, s.red.tower, s.red.foul_points, c.fouls.size(), secs])
	var kinds := {}
	for f in c.fouls:
		kinds[f[3]] = kinds.get(f[3], 0) + 1
	print("   fouls by rule: ", kinds)
	_check(s.blue.auto_fuel + s.blue.teleop_fuel > 20 and s.red.auto_fuel + s.red.teleop_fuel > 20, "both alliances score FUEL")
	_check(s.blue.tower == 0 and s.red.tower == 0, "climbing is off by default: no TOWER points")
	return "%d-%d" % [s.blue.total, s.red.total]
