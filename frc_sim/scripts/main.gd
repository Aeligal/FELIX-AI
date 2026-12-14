## FRC 2026 REBUILT simulator window: draws the field, the robots and every FUEL ball, runs the match
## (scripted robots drive all 6 by default) and lets you drive BLUE 1 yourself.
##
## Keys: H = you drive BLUE 1 (again: back to the scripted driver); W A S D = move (screen directions),
##       Q / E = turn, Space = shoot (exit speed set for the distance), C = climb (LEVEL 3), I = intake on/off,
##       R = new match, P = pause, 1 / 2 / 3 / 4 = speed x1 / x2 / x4 / x8, F = full screen.
## The view scales with the window (project setting: stretch mode canvas_items, aspect kept): drag the window
## bigger and the field gets bigger.
## Command line (after --): --seed N  --speed N
##   --model PATH   demo: all 6 robots driven by that F.E.L.I.X. model; when the file is a folder or ends in
##                  "latest", the newest models/frc_*.txt is used and re-read before every match; matches loop.
##   --rival LIST   demo: the RED alliance is driven by an earlier F.E.L.I.X. instead (like the training league):
##                  LIST = model files and / or folders, comma-separated; every match picks one of their models
##                  at random. BLUE keeps --model. No robot shares anything with another (no communication).
##   --opponent meco   demo: the RED alliance is the MECO-style scripted strategy (meco_style_brain.gd, written by
##                  DRIFT, not MECO's model) on the same coded skills; BLUE keeps --model.
##   --ai --port N [--bind ADDR]   training server (headless): see ai_match.gd
extends Node2D

const Rules = preload("res://scripts/rules.gd")
const Piece = preload("res://scripts/piece.gd")
const GameCore = preload("res://scripts/game_core.gd")
const Fuel = preload("res://scripts/fuel.gd")
const BotBrain = preload("res://scripts/bot_brain.gd")
const FelixObs = preload("res://scripts/felix_obs.gd")
const FelixPilot = preload("res://scripts/felix_pilot.gd")
const Mlp = preload("res://scripts/mlp.gd")
const AiServer = preload("res://scripts/ai_server.gd")
const AiMatch = preload("res://scripts/ai_match.gd")
const Meco = preload("res://scripts/meco_style_brain.gd")

const SCALE := 70.0                    # px per metre
const ORIGIN := Vector2(60, 110)       # field corner (x = 0, y = 0) on screen
const BLUE := Color(0.2, 0.45, 1.0)
const RED := Color(0.95, 0.25, 0.25)
const FUEL_COLOR := Color(1.0, 0.85, 0.1)

var core := GameCore.new()
var brains: Array = []
var human := false
var paused := false
var speed := 1
var seed := 1
var _human_intake := true
var _font: Font
var model_arg := ""                   # demo: model file, or "latest"
var model: Mlp = null
var rival_arg := ""                   # demo: models for the RED alliance (files / folders, comma-separated)
var rival: Mlp = null
var meco := false                      # demo: RED = MECO-style scripted strategy
var _rng := RandomNumberGenerator.new()
var felix_obs: Array = []
var _decide := 0                      # physics ticks until the next F.E.L.I.X. decision (10 Hz)
var pilots: Array = []
var _restart_in := -1.0
var server: AiServer = null
var _perf_t := 0.0                    # demo performance log: real seconds, game seconds, frames
var _perf_game := 0.0
var _perf_frames := 0
var _ball_tex: Texture2D              # one small pre-drawn ball: cheap to draw 504 times (also in software rendering)
var protocol: AiMatch = null


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	if args.has("--seed"):
		seed = int(args[args.find("--seed") + 1])
	if args.has("--speed"):
		speed = clampi(int(args[args.find("--speed") + 1]), 1, 16)
	if args.has("--model"):
		model_arg = args[args.find("--model") + 1]
	meco = args.has("--opponent") and args[args.find("--opponent") + 1] == "meco"
	if args.has("--rival"):
		rival_arg = args[args.find("--rival") + 1]
	_rng.randomize()
	_font = ThemeDB.fallback_font
	RenderingServer.set_default_clear_color(Color(0.08, 0.08, 0.1))
	var img := Image.create(32, 32, false, Image.FORMAT_RGBA8)
	for y in 32:
		for x in 32:
			var d := Vector2(x + 0.5, y + 0.5).distance_to(Vector2(16, 16))
			img.set_pixel(x, y, Color(1, 1, 1, clampf(16.0 - d, 0.0, 1.0)))
	_ball_tex = ImageTexture.create_from_image(img)
	if model_arg != "" and not OS.has_feature("movie"):
		Engine.max_fps = 30   # the demo: smooth enough, and leaves the processor to the training (not when recording)
	if args.has("--ai"):
		var port := int(args[args.find("--port") + 1]) if args.has("--port") else 9201
		var bind := args[args.find("--bind") + 1] if args.has("--bind") else "127.0.0.1"
		server = AiServer.new()
		protocol = AiMatch.new()
		if server.start(bind, port) != OK:
			printerr("cannot listen on %s:%d" % [bind, port])
			get_tree().quit(1)
			return
		print("FRC simulator listening on %s:%d" % [bind, port])
		set_physics_process(false)
		return
	_new_match()


func _process(_delta: float) -> void:
	if server == null:
		_perf_t += _delta
		_perf_frames += 1
		if _perf_t >= 10.0:
			# Frames per second and how fast the match runs (1.0 = real time), for checking the demo remotely.
			var f := FileAccess.open("user://demo_perf.log", FileAccess.READ_WRITE if FileAccess.file_exists("user://demo_perf.log") else FileAccess.WRITE)
			if f != null:
				f.seek_end()
				f.store_line("%s fps %.1f match speed %.2f" % [Time.get_datetime_string_from_system(), _perf_frames / _perf_t, _perf_game / _perf_t])
			_perf_t = 0.0
			_perf_game = 0.0
			_perf_frames = 0
		return
	for ev in server.poll_connection():
		print("[AI] ", ev)
	for k in 200:   # answer every complete request that has arrived
		var line = server.read_line()
		if line == null:
			break
		server.send_line(protocol.handle(line) if line != "" else AiMatch._error("line too long"))


## The newest trained model (demo), or the given file.
func _load_model() -> void:
	var p := model_arg
	if p == "latest" or DirAccess.dir_exists_absolute(p):
		var dir := p if DirAccess.dir_exists_absolute(p) else ProjectSettings.globalize_path("res://").path_join("../felix/models")
		var newest := ""
		var newest_t := 0
		for f in DirAccess.get_files_at(dir):
			if f.begins_with("frc_") and f.ends_with(".txt"):
				var t := FileAccess.get_modified_time(dir.path_join(f))
				if t > newest_t:
					newest_t = t
					newest = dir.path_join(f)
		p = newest
	if p == "":
		model = null
		return
	model = _read_model(p)


## A model file that fits frc_sim, or null.
func _read_model(p: String) -> Mlp:
	var m := Mlp.new()
	if p != "" and m.load_file(p) == "" and m.sizes[0] <= FelixObs.OBS_SIZE and (m.sizes[-1] == FelixPilot.ACTION_SIZE or m.sizes[-1] == FelixPilot.BASE_ACTIONS):   # older models read the first inputs
		return m
	return null


## RED's model for this match: one of the --rival models, at random (null: RED plays --model too).
func _load_rival() -> void:
	var pool: Array = []
	for part in rival_arg.split(",", false):
		var p := part.strip_edges()
		if DirAccess.dir_exists_absolute(p):
			for f in DirAccess.get_files_at(p):
				if f.ends_with(".txt"):
					pool.append(p.path_join(f))
		elif FileAccess.file_exists(p):
			pool.append(p)
	rival = null
	while rival == null and not pool.is_empty():
		var k := _rng.randi_range(0, pool.size() - 1)
		rival = _read_model(pool[k])
		pool.remove_at(k)


func _new_match() -> void:
	core.reset(seed)
	seed += 1
	if model_arg != "":
		_load_model()
	if rival_arg != "" and model != null:
		_load_rival()
	felix_obs = []
	pilots = []
	for i in core.robots.size():
		var fo := FelixObs.new()
		fo.reset(core, i)
		var p := FelixPilot.new()
		p.setup(core, i)
		fo.pilot = p
		felix_obs.append(fo)
		pilots.append(p)
	_decide = 0
	_restart_in = -1.0
	brains = []
	for i in core.robots.size():
		var b := BotBrain.new()
		b.setup(core, i)
		brains.append(b)
	core.brains_ref = brains


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey and event.pressed and not event.echo):
		return
	match event.keycode:
		KEY_H:
			human = not human
		KEY_R:
			_new_match()
		KEY_P:
			paused = not paused
		KEY_F:
			var full := DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_FULLSCREEN
			DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED if full else DisplayServer.WINDOW_MODE_FULLSCREEN)
		KEY_I:
			_human_intake = not _human_intake
		KEY_1, KEY_2, KEY_3, KEY_4:
			speed = [1, 2, 4, 8][event.keycode - KEY_1]


func _physics_process(_delta: float) -> void:
	if core.over and model_arg != "":
		if _restart_in < 0.0:
			_restart_in = 5.0
		_restart_in -= _delta
		if _restart_in <= 0.0:
			_new_match()
	if paused or core.over:
		queue_redraw()
		return
	for k in speed:
		if model != null and _decide <= 0:
			for i in core.robots.size():
				if meco and core.robots[i].alliance == "red":
					pilots[i].decide(Meco.decide(core, felix_obs[i], i))
					continue
				var m: Mlp = rival if rival != null and core.robots[i].alliance == "red" else model
				pilots[i].decide(m.forward(felix_obs[i].observe(core).slice(0, m.sizes[0])))
			_decide = AiMatch.TICKS
		_decide -= 1
		var cmds: Array = []
		for i in core.robots.size():
			if human and i == 0:
				cmds.append(_human_command())
			elif model != null:
				cmds.append(pilots[i].command(core, felix_obs[i]))
			else:
				cmds.append(brains[i].command(core))
		core.step(cmds)
		_perf_game += GameCore.DT
		if core.over:
			break
	queue_redraw()


## Screen-direction driving for BLUE 1, turned into the robot-relative command the core takes.
func _human_command() -> Dictionary:
	var r = core.robots[0]
	var want := Vector2(float(Input.is_key_pressed(KEY_D)) - float(Input.is_key_pressed(KEY_A)),
		float(Input.is_key_pressed(KEY_S)) - float(Input.is_key_pressed(KEY_W)))
	if want.length() > 1.0:
		want = want.normalized()
	return {"forward": want.dot(r.forward_dir()), "strafe": want.dot(r.right_dir()),
		"turn": float(Input.is_key_pressed(KEY_E)) - float(Input.is_key_pressed(KEY_Q)),
		"intake": _human_intake, "shoot": Input.is_key_pressed(KEY_SPACE), "shot_speed": -1.0,
		"climb": 3 if Input.is_key_pressed(KEY_C) else 0}


func _p(m: Vector2) -> Vector2:
	return ORIGIN + m * SCALE


func _rect(r: Rect2, c: Color, filled := true, width := 2.0) -> void:
	draw_rect(Rect2(_p(r.position), r.size * SCALE), c, filled, -1.0 if filled else width)


func _text(at: Vector2, s: String, size := 16, c := Color.WHITE) -> void:
	draw_string(_font, at, s, HORIZONTAL_ALIGNMENT_LEFT, -1, size, c)


func _draw() -> void:
	var f = core.field
	# Carpet, ALLIANCE ZONES, centre line, NEUTRAL ZONE FUEL box.
	_rect(Rect2(Vector2.ZERO, Vector2(Rules.FIELD_LENGTH, Rules.FIELD_WIDTH)), Color(0.32, 0.32, 0.34))
	var carpet := Color(0.32, 0.32, 0.34)   # zone tints are opaque mixes (no see-through layers: cheaper to draw)
	_rect(Rect2(0, 0, Rules.ALLIANCE_ZONE_DEPTH, Rules.FIELD_WIDTH), carpet.lerp(BLUE, 0.12))
	_rect(Rect2(Rules.FIELD_LENGTH - Rules.ALLIANCE_ZONE_DEPTH, 0, Rules.ALLIANCE_ZONE_DEPTH, Rules.FIELD_WIDTH), carpet.lerp(RED, 0.12))
	draw_line(_p(Vector2(Rules.CENTER.x, 0)), _p(Vector2(Rules.CENTER.x, Rules.FIELD_WIDTH)), Color(1, 1, 1, 0.5), 2)
	for x in [Rules.ALLIANCE_ZONE_DEPTH, Rules.FIELD_LENGTH - Rules.ALLIANCE_ZONE_DEPTH]:
		draw_line(_p(Vector2(x, 0)), _p(Vector2(x, Rules.FIELD_WIDTH)), Color(1, 1, 1, 0.35), 1)
	_rect(Rect2(Rules.CENTER - Rules.NEUTRAL_BOX / 2.0, Rules.NEUTRAL_BOX), Color(1, 1, 1, 0.2), false, 1)
	# Elements.
	for b in f.bumps:
		_rect(b, Color(0.45, 0.36, 0.25))
	for a in f.trench_arms:
		_rect(a, Color(0.1, 0.1, 0.12, 0.45))
	for s in f.solids:
		_rect(s, Color(0.12, 0.12, 0.14))
	for a in ["blue", "red"]:
		var col: Color = BLUE if a == "blue" else RED
		var active: bool = core.hub_active(a)
		_rect(f.hubs[a], col if active else col.darkened(0.65))
		draw_circle(_p(f.hubs[a].get_center()), Rules.HUB_OPENING_RADIUS * SCALE, Color(0, 0, 0, 0.35))
		_rect(f.towers[a], col.darkened(0.3))
		_text(_p(f.towers[a].get_center()) + Vector2(-20, 5), "TOWER", 11)
		_rect(f.depots[a], Color(col, 0.5), false, 2)
		_rect(f.outposts[a].grow(0.04), Color(1, 1, 1, 0.9))
	_text(_p(Vector2(0.1, Rules.FIELD_WIDTH)) + Vector2(0, 18), "BLUE alliance wall", 13, BLUE)
	_text(_p(Vector2(Rules.FIELD_LENGTH - 2.2, Rules.FIELD_WIDTH)) + Vector2(0, 18), "RED alliance wall", 13, RED)
	# FUEL: floor balls, then flying ones (bigger the higher they are, with a shadow).
	var fu = core.fuel
	var rpx := Piece.RADIUS * SCALE
	for i in fu.n:
		if fu.state[i] == Fuel.FLOOR:
			_ball(_p(fu.pos[i]), rpx, FUEL_COLOR)
	# Robots.
	for r in core.robots:
		_draw_robot(r)
	for i in fu.n:
		if fu.state[i] == Fuel.AIR:
			_ball(_p(fu.pos[i]) + Vector2(3, 3), rpx, Color(0, 0, 0, 0.35))
			_ball(_p(fu.pos[i]), rpx * (1.0 + fu.z[i] * 0.35), FUEL_COLOR.lightened(0.3))
	_draw_hud()


func _ball(c: Vector2, r: float, col: Color) -> void:
	draw_texture_rect(_ball_tex, Rect2(c - Vector2(r, r), Vector2(2 * r, 2 * r)), false, col)


func _draw_robot(r) -> void:
	var col: Color = BLUE if r.alliance == "blue" else RED
	var c := _p(r.pos)
	var h: float = r.half_size * SCALE
	var fwd: Vector2 = r.forward_dir()
	var rt: Vector2 = r.right_dir()
	var pts := PackedVector2Array([c + (fwd + rt) * h, c + (fwd - rt) * h, c + (-fwd - rt) * h, c + (-fwd + rt) * h])
	draw_colored_polygon(pts, col)
	var inner := PackedVector2Array()
	for p in pts:
		inner.append(c + (p - c) * 0.72)
	draw_colored_polygon(inner, Color(0.15, 0.15, 0.17))
	draw_line(c + fwd * h * 0.2, c + fwd * h * 0.95, Color.WHITE, 3)                  # front (intake side)
	_text(c + Vector2(-6, 6), str(r.number), 15)
	_text(c + Vector2(-10, h + 14), "%d" % r.held.size(), 12, FUEL_COLOR)
	var k: int = core.robots.find(r)
	if model != null and k < pilots.size():
		_text(c + Vector2(4, h + 14), FelixPilot.NAMES[pilots[k].behaviour], 11, Color(0.85, 1, 0.85))
	if r.climbing > 0 or r.climbed > 0:
		_text(c + Vector2(-14, -h - 4), "L%d%s" % [maxi(r.climbing, r.climbed), "..." if r.climbing > 0 else ""], 12)


func _draw_hud() -> void:
	var tl: float = core.time_left()
	_text(Vector2(60, 34), "REBUILT 2026   %d:%02d   %s" % [int(tl) / 60, int(tl) % 60, core.phase()], 24)
	var s = core.score
	_text(Vector2(60, 64), "BLUE %d   (fuel %d + %d, tower %d, fouls +%d)%s" % [s.blue.total, s.blue.auto_fuel,
		s.blue.teleop_fuel, s.blue.tower, s.blue.foul_points, "   HUB ACTIVE" if core.hub_active("blue") else "   hub inactive"], 17, BLUE.lightened(0.3))
	_text(Vector2(60, 88), "RED  %d   (fuel %d + %d, tower %d, fouls +%d)%s" % [s.red.total, s.red.auto_fuel,
		s.red.teleop_fuel, s.red.tower, s.red.foul_points, "   HUB ACTIVE" if core.hub_active("red") else "   hub inactive"], 17, RED.lightened(0.3))
	var y := ORIGIN.y + Rules.FIELD_WIDTH * SCALE + 44
	if model_arg != "":
		_text(Vector2(700, 34), "%sF.E.L.I.X.: %s" % ["BLUE " if rival != null else "", _model_name(model) if model != null else "no trained model yet: scripted robots"], 15, Color(0.7, 1, 0.7))
		if meco:
			_text(Vector2(700, 56), "RED  MECO-style scripted strategy (built by DRIFT, not MECO's model)", 15, RED.lightened(0.4))
		elif rival != null:
			_text(Vector2(700, 56), "RED  earlier F.E.L.I.X.: %s" % _model_name(rival), 15, RED.lightened(0.4))
	_text(Vector2(60, y), "%s   speed x%d%s   |   H drive BLUE 1, WASD move, Q/E turn, Space shoot, C climb, I intake (%s), R new match, P pause, 1-4 speed, F full screen" % [
		"YOU drive BLUE 1" if human else ((("BLUE: F.E.L.I.X., RED: MECO-style script" if meco else "BLUE: F.E.L.I.X. now, RED: an earlier F.E.L.I.X. (no communication)") if (rival != null or meco) else "all 6 robots: F.E.L.I.X. (no communication)") if model != null else "all robots scripted"), speed, "  PAUSED" if paused else "",
		"on" if _human_intake else "off"], 14, Color(0.8, 0.8, 0.8))
	if not core.fouls.is_empty():
		var last: Array = core.fouls[-1]
		_text(Vector2(60, y + 22), "Last foul: %s - %s (+%d to the other alliance) at %.0f s" % [last[2], last[3], last[4], last[0]], 14, Color(1, 0.7, 0.4))
	if core.over:
		var w := "BLUE WINS" if s.blue.total > s.red.total else ("RED WINS" if s.red.total > s.blue.total else "TIE")
		_text(Vector2(ORIGIN.x + 380, ORIGIN.y + 280), "%s   %d - %d   (R = new match)" % [w, s.blue.total, s.red.total], 30)


func _model_name(m: Mlp) -> String:
	return m.path.get_file() + "  (" + Time.get_datetime_string_from_unix_time(m.modified).replace("T", " ") + " UTC)"
