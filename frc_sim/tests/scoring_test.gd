## Checks scoring.gd (FELIX_RULES=random: different scoring rules every match): the default is 2026 REBUILT, the
## HUB timing follows the drawn shift length or stays open, pieces score the drawn points (times the AUTO bonus),
## an inactive HUB can cost a point, TOWER points scale, F.E.L.I.X. observes the rules.
##   godot --headless --path frc_sim --script res://tests/scoring_test.gd
extends SceneTree

const GameCore = preload("res://scripts/game_core.gd")
const Scoring = preload("res://scripts/scoring.gd")
const Rules = preload("res://scripts/rules.gd")
const FelixObs = preload("res://scripts/felix_obs.gd")

var fails := 0


func _check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _rng(s: int) -> RandomNumberGenerator:
	var g := RandomNumberGenerator.new()
	g.seed = s
	return g


func _initialize() -> void:
	Scoring.use_default()
	_check(Scoring.PIECE_POINTS == Rules.FUEL_POINTS and Scoring.AUTO_MULT == 1 and is_equal_approx(Scoring.SHIFT_LENGTH, Rules.SHIFT_LENGTH)
		and Scoring.ALTERNATE and Scoring.INACTIVE_POINTS == 0 and not Scoring.CLIMB_ON, "default = 2026 rules (no climbing in training)")
	var always := 0
	var penalty := 0
	var climb := 0
	for s in 400:
		Scoring.randomize(_rng(s))
		_check(Scoring.PIECE_POINTS >= 1 and Scoring.PIECE_POINTS <= 5 and Scoring.AUTO_MULT >= 1 and Scoring.AUTO_MULT <= 3, "points in range")
		_check(Scoring.SHIFT_LENGTH >= 10.0 and Scoring.SHIFT_LENGTH <= 40.0, "shift length in range")
		always += 0 if Scoring.ALTERNATE else 1
		penalty += 1 if Scoring.INACTIVE_POINTS < 0 else 0
		climb += 1 if Scoring.CLIMB_ON else 0
	_check(always > 80 and always < 160, "HUBS always open about 30%% (%d / 400)" % always)
	_check(penalty > 60 and penalty < 140, "inactive penalty about 25%% (%d / 400)" % penalty)
	_check(climb > 150 and climb < 250, "climbing about half (%d / 400)" % climb)

	var core = GameCore.new()
	core.reset(3)
	core.first_inactive = "blue"
	# 2026: 25 s shifts, blue inactive in SHIFT 1
	Scoring.use_default()
	_check(not core.hub_active("blue", 31.0) and core.hub_active("blue", 56.0), "2026 shifts")
	Scoring.SHIFT_LENGTH = 10.0
	_check(not core.hub_active("blue", 31.0) and core.hub_active("blue", 41.0) and not core.hub_active("blue", 51.0), "10 s shifts")
	Scoring.ALTERNATE = false
	_check(core.hub_active("blue", 31.0) and core.hub_active("red", 31.0), "always open")
	# points
	Scoring.use_default()
	Scoring.PIECE_POINTS = 3
	Scoring.AUTO_MULT = 2
	core.t = 5.0
	_check(core._score_fuel("blue") == 6, "AUTO: points x bonus")
	core.t = 40.0
	_check(core._score_fuel("red") == 3, "active HUB: the piece points")
	Scoring.INACTIVE_POINTS = -1
	var before: int = core.score.blue.total
	_check(core._score_fuel("blue") == -1 and core.score.blue.total == before - 1, "inactive HUB with a penalty: -1")
	Scoring.TOWER_SCALE = 2.0
	_check(Scoring.tower_teleop(3) == 60 and Scoring.tower_auto() == 30, "TOWER points scaled")
	# F.E.L.I.X. sees the rules
	Scoring.use_default()
	var fo = FelixObs.new()
	fo.reset(core, 0)
	var o1: Array = Array(fo.observe(core))
	Scoring.PIECE_POINTS = 4
	var o2: Array = Array(fo.observe(core))
	_check(o1.size() == FelixObs.OBS_SIZE and o1 != o2, "the rules are in its observation")
	Scoring.use_default()
	print("scoring_test: ", "PASS" if fails == 0 else "%d FAIL" % fails)
	quit(1 if fails else 0)
