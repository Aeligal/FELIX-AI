## The training connection (one JSON object per line over TCP, like the maze simulator's):
##   -> {"cmd":"hello"}  <- {"ok":true,"protocol":1,"obs_size":103,"action_size":7,"robots":6,"control_hz":10}
##   (actions: felix_pilot.gd - the network picks a behaviour and a lane, coded skills drive)
##   -> {"cmd":"reset","seed":N,"felix":[0,1,2,3,4,5]}   robots F.E.L.I.X. drives (the others: scripted drivers;
##                                                        0-2 blue, 3-5 red)  <- {"obs":[[...87], ...]} one per listed robot
##   -> {"cmd":"step","actions":[[...6], ...]}  each held for 1 / control_hz s
##      <- {"obs":[...],"done":bool,"t":s} and, when done, "result": {"score":{"blue":..,"red":..}, "robots":[per robot stats]}
##   -> {"cmd":"close"}
## FELIX_SCRIPTED (environment): who drives the robots F.E.L.I.X. does not: "" = the scripted drivers (bot_brain.gd),
## "meco" = the MECO-style strategy (meco_style_brain.gd) on the coded skills, "mix" = MECO-style in odd-seed matches,
## "defence" / "hoard" / "cycle" / "zone" = that style (style_brain.gd), "styles" = by seed, one of: the scripted
## drivers, MECO-style and the four styles (so F.E.L.I.X. meets six kinds of opponents).
extends RefCounted

const GameCore = preload("res://scripts/game_core.gd")
const FelixObs = preload("res://scripts/felix_obs.gd")
const BotBrain = preload("res://scripts/bot_brain.gd")
const FelixPilot = preload("res://scripts/felix_pilot.gd")
const Meco = preload("res://scripts/meco_style_brain.gd")
const Style = preload("res://scripts/style_brain.gd")
const RandomRobot = preload("res://scripts/random_robot.gd")
const Piece = preload("res://scripts/piece.gd")
const Scoring = preload("res://scripts/scoring.gd")

const PROTOCOL := 1
const CONTROL_HZ := 5                # strategy decisions per second (the coded skills drive every tick)
const TICKS := 10                    # physics ticks (50 Hz) per decision

var core := GameCore.new()
var felix: Array[int] = []
var obs: Array = []                  # FelixObs per robot
var brains: Array = []
var pilots: Array = []               # FelixPilot per robot (used for F.E.L.I.X. robots)
var meco := false                    # this match: the other robots play the MECO-style strategy
var style := ""                      # this match's strategy for the other robots: "" = scripted drivers, "meco", or a style_brain.gd style


func handle(line: String) -> String:
	var msg = JSON.parse_string(line)
	if not (msg is Dictionary) or not msg.has("cmd"):
		return _error("expected a JSON object with \"cmd\"")
	match msg.cmd:
		"hello":
			return JSON.stringify({"ok": true, "protocol": PROTOCOL, "obs_size": FelixObs.OBS_SIZE,
				"action_size": FelixPilot.ACTION_SIZE, "robots": 6, "control_hz": CONTROL_HZ})
		"reset":
			_choose_piece(int(msg.get("seed", 1)))
			_choose_rules(int(msg.get("seed", 1)))
			core.reset(int(msg.get("seed", 1)))
			var mode := OS.get_environment("FELIX_SCRIPTED")
			var kinds: Array = ["", "meco"] + Style.STYLES
			style = "meco" if mode == "meco" or (mode == "mix" and int(msg.get("seed", 1)) % 2 == 1) else ""
			if mode == "styles":
				style = kinds[posmod(int(msg.get("seed", 1)), kinds.size())]
			elif Style.STYLES.has(mode):
				style = mode
			meco = style == "meco"
			_apply_realism(int(msg.get("seed", 1)), msg.get("felix", [0, 1, 2, 3, 4, 5]))
			_apply_robot_profile(msg.get("felix", [0, 1, 2, 3, 4, 5]), int(msg.get("seed", 1)))
			for r in core.robots:
				r.capacity = maxi(2, int(round(r.capacity * Piece.CAP_SCALE)))   # a robot holds fewer big pieces
				if not core.climbing_enabled:
					r.climb_levels = 0   # realism skills and robot profiles set a climb level after core.reset cleared it
			felix.assign(msg.get("felix", [0, 1, 2, 3, 4, 5]).map(func(x): return int(x)))
			obs = []
			brains = []
			pilots = []
			for i in core.robots.size():
				var fo := FelixObs.new()
				fo.reset(core, i)
				var p := FelixPilot.new()
				p.setup(core, i)
				p.driver = _driver_net()
				fo.pilot = p
				obs.append(fo)
				pilots.append(p)
				var b := BotBrain.new()
				b.setup(core, i)
				brains.append(b)
			core.brains_ref = [] if style != "" else brains.filter(func(b): return not felix.has(b.robot_index))
			return JSON.stringify({"obs": _observe()})
		"step":
			var acts: Array = msg.get("actions", [])
			if acts.size() != felix.size():
				return _error("\"actions\" needs one array per F.E.L.I.X. robot (%d)" % felix.size())
			var cmds: Array = []
			cmds.resize(core.robots.size())
			for k in felix.size():
				var a := PackedFloat32Array(acts[k])
				if a.size() != FelixPilot.ACTION_SIZE and a.size() != FelixPilot.BASE_ACTIONS:   # 7: tools from before FREE
					return _error("each action has %d numbers" % FelixPilot.ACTION_SIZE)
				pilots[felix[k]].decide(a)
			if style != "":
				for i in core.robots.size():
					if not felix.has(i):
						pilots[i].decide(Style.decide(style, core, obs[i], i))
			for tick in TICKS:
				for i in core.robots.size():
					cmds[i] = pilots[i].command(core, obs[i]) if (felix.has(i) or style != "") else brains[i].command(core)
				core.step(cmds)
				if core.over:
					break
			var reply := {"obs": _observe(), "done": core.over, "t": core.t}
			if core.over:
				var robots: Array = []
				for i in core.robots.size():
					var s: Dictionary = core.stats[i].duplicate()
					s["alliance"] = core.robots[i].alliance
					robots.append(s)
				reply["result"] = {"score": {"blue": core.score.blue.total, "red": core.score.red.total}, "robots": robots,
					"fouls": core.fouls.size()}
			return JSON.stringify(reply)
		"close":
			return JSON.stringify({"ok": true})
	return _error("unknown cmd \"%s\"" % str(msg.cmd))


## FELIX_REALISM=1 (environment of the simulator): every robot that F.E.L.I.X. does not drive becomes a team of random
## skill drawn from the distribution calibrated on the 2026 matches (realism/skill.json), possibly breaking down;
## F.E.L.I.X.'s own robots keep the default specs (FELIX_REALISM_FELIX_FAIL = chance scale of FELIX breaking down).
## FELIX_PIECES=random (environment): a different game piece every match (piece.gd); one match in four the 2026 FUEL,
## so that game stays learnt. Unset: always the 2026 FUEL.
func _choose_piece(seed: int) -> void:
	Piece.use_default()
	if OS.get_environment("FELIX_PIECES") != "random":
		return
	var rr := RandomNumberGenerator.new()
	rr.seed = seed * 15485863 + 11
	if rr.randf() >= 0.25:
		Piece.randomize(rr)


## FELIX_RULES=random (environment): different scoring rules every match (scoring.gd); one match in four 2026's,
## so that game stays learnt. Unset: 2026's. Climbing counts only when the drawn rules say so.
func _choose_rules(seed: int) -> void:
	Scoring.use_default()
	if OS.get_environment("FELIX_RULES") == "random":
		var rr := RandomNumberGenerator.new()
		rr.seed = seed * 32452843 + 5
		if rr.randf() >= 0.25:
			Scoring.randomize(rr)
	core.climbing_enabled = Scoring.CLIMB_ON


## FELIX_ROBOT=NAME: F.E.L.I.X.'s robots are assets/robots/NAME.json. FELIX_ROBOT=random: each of them gets its own
## random robot every match (random_robot.gd); random:NAME: one match in four all are NAME, the others random.
func _apply_robot_profile(felix_list: Array, seed := 1) -> void:
	var name := OS.get_environment("FELIX_ROBOT")
	if name == "":
		return
	var rr := RandomNumberGenerator.new()
	rr.seed = seed * 104729 + 7
	if name.begins_with("random"):
		var fixed := name.trim_prefix("random").trim_prefix(":")
		if fixed == "" or rr.randf() >= 0.25:
			for i in felix_list:
				core.robots[int(i)].apply_profile(RandomRobot.profile(rr))
			return
		name = fixed
	var f := FileAccess.open("res://assets/robots/%s.json" % name, FileAccess.READ)
	if f == null:
		return
	var spec = JSON.parse_string(f.get_as_text())
	for i in felix_list:
		core.robots[int(i)].apply_profile(spec)


func _apply_realism(seed: int, felix_list: Array) -> void:
	if OS.get_environment("FELIX_REALISM") != "1":
		return
	var rr := RandomNumberGenerator.new()
	rr.seed = seed * 7919 + 13
	var ff := float(OS.get_environment("FELIX_REALISM_FELIX_FAIL")) if OS.get_environment("FELIX_REALISM_FELIX_FAIL") != "" else 0.0
	var fx := felix_list.map(func(x): return int(x))
	for i in core.robots.size():
		if fx.has(i):
			if ff > 0.0:
				core.robots[i].apply_skill(1.0, rr, ff)
		else:
			core.robots[i].apply_skill(clampf(rr.randfn(0.6, 0.35), 0.05, 1.0), rr)


## FELIX_DRIVER=path/to/driver.txt (environment): F.E.L.I.X.'s robots drive with that driver net (felix_pilot.gd).
static var _driver_cache := {}
static func _driver_net():
	var path := OS.get_environment("FELIX_DRIVER")
	if path == "":
		return null
	if not _driver_cache.has(path):
		var m = load("res://scripts/mlp.gd").new()
		var err: String = m.load_file(path)
		if err != "":
			push_error(err)
			m = null
		_driver_cache[path] = m
	return _driver_cache[path]


func _observe() -> Array:
	var out: Array = []
	for i in felix:
		out.append(Array(obs[i].observe(core)))
	return out


static func _error(text: String) -> String:
	return JSON.stringify({"error": text})
