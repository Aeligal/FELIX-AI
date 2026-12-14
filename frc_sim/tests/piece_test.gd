## Checks piece.gd (FELIX_PIECES=random: a different game piece every match, so F.E.L.I.X. is not tied to 2026's
## yellow balls): ranges, the default is the 2026 FUEL, big pieces mean fewer on the field and fewer held, cubes
## and cones slide to a stop sooner than balls roll, a match plays with a random piece, F.E.L.I.X. observes it.
##   godot --headless --path frc_sim --script res://tests/piece_test.gd
extends SceneTree

const GameCore = preload("res://scripts/game_core.gd")
const Piece = preload("res://scripts/piece.gd")
const Rules = preload("res://scripts/rules.gd")
const FelixObs = preload("res://scripts/felix_obs.gd")
const BotBrain = preload("res://scripts/bot_brain.gd")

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
	Piece.use_default()
	_check(is_equal_approx(Piece.DIAMETER, Rules.FUEL_DIAMETER) and Piece.TOTAL == Rules.FUEL_TOTAL and Piece.SHAPE == 0,
		"default = the 2026 FUEL")
	var shapes := {}
	for s in 300:
		Piece.randomize(_rng(s))
		shapes[Piece.SHAPE] = true
		_check(Piece.DIAMETER >= 0.08 and Piece.DIAMETER <= 0.35, "size in range (%.2f)" % Piece.DIAMETER)
		_check(Piece.TOTAL >= 200 and Piece.TOTAL <= Rules.FUEL_TOTAL, "count in range (%d)" % Piece.TOTAL)
		_check(is_equal_approx(Piece.RADIUS, Piece.DIAMETER / 2.0), "radius")
	_check(shapes.size() == 5, "all 5 shapes come up")
	# bigger piece: fewer on the field, fewer held
	Piece.randomize(_rng(1)); Piece.set_size(0.10); var small_total: int = Piece.TOTAL; var small_cap: float = Piece.CAP_SCALE
	Piece.set_size(0.30)
	_check(Piece.TOTAL < small_total and Piece.CAP_SCALE < small_cap, "big pieces: fewer on the field and per robot")
	# a cube stops sooner than a ball
	Piece.use_default(); var ball_decel: float = Piece.ROLL_DECEL
	Piece.set_shape(2)
	_check(Piece.ROLL_DECEL > 2.0 * ball_decel, "a cube slides to a stop, a ball rolls on")
	# a match with a random piece: staged with that many, capacity scaled, F.E.L.I.X. sees it
	Piece.randomize(_rng(5)); Piece.set_size(0.30)
	var core = GameCore.new()
	core.reset(3)
	_check(core.fuel.n == Piece.TOTAL, "staged with the piece count (%d vs %d)" % [core.fuel.n, Piece.TOTAL])
	var fo = FelixObs.new()
	fo.reset(core, 0)
	var o: Array = Array(fo.observe(core))
	_check(o.size() == FelixObs.OBS_SIZE, "observation size")
	var tail: Array = o.slice(FelixObs.BASE_SIZE + FelixObs.VISION_EXTRA + FelixObs.ROBOT_EXTRA).slice(0, FelixObs.GAME_EXTRA)
	_check(absf(tail[0] - 0.30 / 0.35) < 1e-4, "it observes the piece size")
	var brains: Array = []
	for i in core.robots.size():
		var b = BotBrain.new()
		b.setup(core, i)
		brains.append(b)
	core.brains_ref = brains
	for k in 300:
		core.step(brains.map(func(b): return b.command(core)))
	_check(core.t > 5.0, "the match runs with that piece")
	Piece.use_default()
	print("piece_test: ", "PASS" if fails == 0 else "%d FAIL" % fails)
	quit(1 if fails else 0)
