## F.E.L.I.X. Simulator: rendering, HUD, maze selector, keyboard (human
## mode) and the TCP server (AI mode).
## All game LOGIC is in sim_core.gd; this file only drives it and draws it.
##
## Keys: F1 = human mode, F2 = AI mode; driving (human mode): W / S or up / down = forward / back,
##       A / D = slide left / right (strafe), left / right arrows or Q / E = turn,
##       N = new random maze, R = random mazes, M = random mazes with moving
##       walls, [ and ] = easier / harder (or previous / next hand-made level),
##       1..9 = hand-made level.
## Command line (after --):  --ai  --port N  --bind ADDR  --realtime  --speed N
##                           --random  --moving  --difficulty D  --maze N  --level N  --moving-level N
extends Node2D

const Config = preload("res://scripts/config.gd")
const SimCore = preload("res://scripts/sim_core.gd")
const AiProtocol = preload("res://scripts/ai_protocol.gd")
const AiServer = preload("res://scripts/ai_server.gd")
const LevelManager = preload("res://scripts/level_manager.gd")
const MazeGenerator = preload("res://scripts/maze_generator.gd")

const STEP_DT := 1.0 / Config.CONTROL_HZ
const RED := Color(0.95, 0.2, 0.2)
const GREEN := Color(0.2, 0.85, 0.3)
const YELLOW := Color(1.0, 0.85, 0.3)
const TOP_BAR_HEIGHT := 92.0   # selector row + two HUD lines (px)
const MARGIN := 12.0           # around the maze (px)

# Driving keys are read by polling these actions (not ui_*), so the GUI
# never sees or steals them.
const DRIVE_KEYS := {"felix_forward": [KEY_UP, KEY_W], "felix_back": [KEY_DOWN, KEY_S],
	"felix_left": [KEY_LEFT, KEY_Q], "felix_right": [KEY_RIGHT, KEY_E],
	"felix_strafe_left": [KEY_A], "felix_strafe_right": [KEY_D]}

var core := SimCore.new()
var levels := LevelManager.new(core)
var protocol := AiProtocol.new(core, levels)
var server := AiServer.new()
var mode := "human"            # "human" | "ai" | "error"
var headless := false

# Set these before adding the node to the tree to override the saved
# selection (tests do this so they never touch the player's settings).
var forced_level := 0          # --level N: hand-made level N
var forced_random := false     # --random / --difficulty / --maze: random mazes
var forced_difficulty := 0
var forced_maze := -1
var forced_moving := false     # --moving: random mazes with moving walls
var forced_moving_level := 0   # --moving-level N
var persist_settings := true   # save the selection to user://felix_settings.cfg
var gps_plain_check: CheckBox
var gps_moving_check: CheckBox
var spectate := false          # --spectate: watch-only window for training (F1/F2 do nothing)

# Command-line options.
var port := Config.DEFAULT_PORT
var bind_address := Config.DEFAULT_BIND
var speed := 0.0               # AI steps per real-time step; 0 = as fast as possible

# Counters per mode and maze kind ("human:random:3", "ai:level:4"), for the session.
var stats := {}

# Human mode timing.
var accum := 0.0               # real time not yet simulated
var goal_freeze := 0.0         # > 0 while showing the goal message
var prev_pos := Vector2.ZERO   # state before the last step, for smooth drawing
var prev_heading := 0.0

# AI mode.
var held_line = null           # a step request waiting for its pacing slot
var step_credit := 0.0
var steps_this_second := 0
var steps_per_second := 0
var second_timer := 0.0
var report_timer := 0.0

# Messages / effects / UI.
var message_timer := 0.0
var flash := 0.0
var hud_label: Label
var message_label: Label
var brand_label: Label
var level_label: Label
var level_dropdown: OptionButton       # random mazes, hand-made levels, moving levels (see maze_items)
var maze_items: Array[Dictionary] = [] # one per dropdown entry: {"source", "family" or "set", "n"}
var difficulty_dropdown: OptionButton
var new_maze_button: Button
var new_each_check: CheckBox
var prev_button: Button                # easier / previous level
var next_button: Button                # harder / next level


# Counters of the current mode and what is in the simulation.
var attempts: int:
	get: return _stats().attempts
var wall_hits: int:
	get: return _stats().wall_hits
var successes: int:
	get: return _stats().successes


func _ready() -> void:
	headless = DisplayServer.get_name() == "headless"
	if not headless:
		get_window().title = "F.E.L.I.X. Simulator"
	_setup_drive_actions()
	_parse_args()
	_build_ui()
	get_viewport().size_changed.connect(_layout)
	_restore_selection()
	var err := levels.load_selected()
	if err != "":
		printerr("Could not load the saved selection (", err, "); using random mazes, difficulty 1")
		levels.source = "random"
		levels.difficulty = 1
		levels.maze_seed = 1
		err = levels.load_selected()
	if err != "":
		_fatal(err)
		return
	levels.selection_changed.connect(_on_selection_changed)
	_refresh_level_ui()
	_layout()
	if "--ai" in OS.get_cmdline_user_args():
		_start_ai_mode()
	else:
		_start_human_mode()


func _fatal(text: String) -> void:
	mode = "error"
	printerr("LEVEL ERROR: ", text)
	_show_message("Level error: " + text, RED, 1e9)
	if headless:
		get_tree().quit(1)


func _setup_drive_actions() -> void:
	for action in DRIVE_KEYS:
		if not InputMap.has_action(action):
			InputMap.add_action(action)
			for k in DRIVE_KEYS[action]:
				var ev := InputEventKey.new()
				ev.physical_keycode = k
				InputMap.action_add_event(action, ev)


func _parse_args() -> void:
	# The simulator program's defaults (2026-10-15, owner's request): no GPS in plain mazes (the AI
	# explores with its own map), GPS with moving walls, and a time limit that fits the maze.
	# --guide oracle restores the original GPS-everywhere setup. A client's hello can change both.
	core.guide = "auto"
	core.gps_plain = false      # 2026-10-15 (owner): NO GPS by default in ANY maze type; FELIX only
	core.gps_moving = false     # knows the goal. Opt in with the window switches or --gps-* on.
	core.time_limit = "route"
	core.goal_rule = "touch"
	var args := OS.get_cmdline_user_args()
	var i := 0
	while i < args.size():
		var a := args[i]
		var value: String = args[i + 1] if i + 1 < args.size() else ""
		match a:
			"--port":
				port = int(value)
				i += 1
			"--bind":
				bind_address = value
				i += 1
			"--speed":
				speed = maxf(float(value), 0.0)
				i += 1
			"--level":
				forced_level = maxi(int(value), 0)
				i += 1
			"--random":
				forced_random = true
			"--difficulty":
				forced_random = true
				forced_difficulty = int(value)
				i += 1
			"--maze":
				forced_random = true
				forced_maze = maxi(int(value), 0)
				i += 1
			"--moving":
				forced_random = true
				forced_moving = true
			"--moving-level":
				forced_moving_level = maxi(int(value), 0)
				i += 1
			"--realtime":
				speed = 1.0
			"--gps-plain", "--gps-moving":
				if value in ["on", "off"]:
					core.set("gps_plain" if a == "--gps-plain" else "gps_moving", value == "on")
				else:
					printerr(a, " must be on or off")
				i += 1
			"--goal":
				if value in ["center", "touch"]:
					core.goal_rule = value
				else:
					printerr("--goal must be center or touch")
				i += 1
			"--guide":
				if value in ["oracle", "sensed", "auto"]:
					core.guide = value
				else:
					printerr("--guide must be oracle, sensed or auto")
				i += 1
			"--spectate":
				spectate = true
				persist_settings = false
			"--ai":
				pass
			_:
				printerr("Unknown argument ignored: ", a)
		i += 1


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey and event.pressed and not event.echo) or mode == "error":
		return
	var key: InputEventKey = event
	if spectate and (key.keycode == KEY_F1 or key.keycode == KEY_F2):
		_show_message("Training view: watching only (switching modes would stop the training)", YELLOW, 2.0)
	elif key.keycode == KEY_F1 and mode != "human":
		_start_human_mode()
	elif key.keycode == KEY_F2 and mode != "ai":
		_start_ai_mode()
	elif key.physical_keycode == KEY_N:
		_ui(func(): levels.new_maze())
	elif key.physical_keycode == KEY_R:
		_ui(func(): return levels.select_random(-1, -1, ""))
	elif key.physical_keycode == KEY_M:
		_ui(func(): return levels.select_random(-1, -1, "moving"))
	# '[' / ']' by character (any keyboard layout) or by key position.
	elif key.unicode == 91 or key.physical_keycode == KEY_BRACKETLEFT:     # [
		_step_selection(-1)
	elif key.unicode == 93 or key.physical_keycode == KEY_BRACKETRIGHT:    # ]
		_step_selection(1)
	else:
		# Digit keys: by key position (AZERTY gives & e " ... without Shift) or keypad.
		var digit := -1
		if key.physical_keycode >= KEY_1 and key.physical_keycode <= KEY_9:
			digit = key.physical_keycode - KEY_0
		elif key.keycode >= KEY_KP_1 and key.keycode <= KEY_KP_9:
			digit = key.keycode - KEY_KP_0
		if digit > 0 and digit <= levels.count():
			_ui(func(): return levels.select_level(digit, ""))


# ---------------------------------------------------------------- selection

## Runs a selection change from the UI and shows its error, if any.
func _ui(change: Callable) -> void:
	if mode == "error":
		return
	var err = change.call()
	if typeof(err) == TYPE_STRING and err != "":
		_show_message(err, RED, 3.0)
	_refresh_level_ui()


## [ and ]: difficulty for random mazes, previous / next hand-made level otherwise.
func _step_selection(delta: int) -> void:
	if levels.source == "random":
		_ui(func(): return levels.select_random(clampi(levels.difficulty + delta, 1, levels.difficulty_count(levels.family))))
	else:
		_ui(func(): return levels.select_level(clampi(levels.selected + delta, 1, levels.count(levels.level_set)), levels.level_set))


## Called whenever the selection changes (window or the AI's set_level / set_maze).
func _on_selection_changed() -> void:
	_save_selection()
	if mode == "human":
		_load_level_now()
		_new_human_attempt()
	elif not core.episode_active:
		_load_level_now()       # nothing running: show the new maze right away
	elif levels.episode_from_selection:
		_show_message("Changed: the AI's next episode uses %s" % levels.selected_name(), YELLOW, 2.5)
	_refresh_level_ui()


func _load_level_now() -> void:
	var err: String = levels.load_selected()
	if err != "":
		_show_message(err, RED, 4.0)
	prev_pos = core.pos
	prev_heading = core.heading
	_refresh_level_ui()
	_layout()


func _restore_selection() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(Config.SETTINGS_PATH) == OK:
		levels.source = str(cfg.get_value("maze", "source", "random"))
		levels.family = str(cfg.get_value("maze", "family", ""))
		if levels.family != "moving":
			levels.family = ""
		levels.level_set = str(cfg.get_value("level", "set", ""))
		if levels.level_set != "moving" or levels.count("moving") == 0:
			levels.level_set = ""
		levels.difficulty = clampi(int(cfg.get_value("maze", "difficulty", 1)), 1, levels.difficulty_count(levels.family))
		levels.maze_seed = maxi(int(cfg.get_value("maze", "seed", 1)), 0)
		levels.new_each_attempt = bool(cfg.get_value("maze", "new_each_attempt", true))
		levels.selected = clampi(int(cfg.get_value("level", "selected", 1)), 1, maxi(levels.count(levels.level_set), 1))
		if levels.source != "level" or levels.count() == 0:
			levels.source = "random"
	if forced_level > 0:
		if forced_level <= levels.count():
			levels.source = "level"
			levels.level_set = ""
			levels.selected = forced_level
		else:
			printerr("Level %d does not exist (1..%d); ignored" % [forced_level, levels.count()])
	if forced_moving_level > 0:
		if forced_moving_level <= levels.count("moving"):
			levels.source = "level"
			levels.level_set = "moving"
			levels.selected = forced_moving_level
		else:
			printerr("Moving level %d does not exist (1..%d); ignored" % [forced_moving_level, levels.count("moving")])
	if forced_random:
		levels.source = "random"
		levels.family = "moving" if forced_moving else ""
		levels.difficulty = clampi(levels.difficulty, 1, levels.difficulty_count(levels.family))
		if forced_difficulty > 0:
			levels.difficulty = clampi(forced_difficulty, 1, levels.difficulty_count(levels.family))
		if forced_maze >= 0:
			levels.maze_seed = forced_maze


func _save_selection() -> void:
	if not persist_settings:
		return
	var cfg := ConfigFile.new()
	cfg.load(Config.SETTINGS_PATH)   # keep any other settings
	cfg.set_value("maze", "source", levels.source)
	cfg.set_value("maze", "family", levels.family)
	cfg.set_value("level", "set", levels.level_set)
	cfg.set_value("maze", "difficulty", levels.difficulty)
	cfg.set_value("maze", "seed", levels.maze_seed)
	cfg.set_value("maze", "new_each_attempt", levels.new_each_attempt)
	cfg.set_value("level", "selected", levels.selected)
	cfg.save(Config.SETTINGS_PATH)


## Counters are per mode and per kind of maze: each hand-made level, and
## each random-maze difficulty.
func _stats() -> Dictionary:
	var what := "level:%s:%d" % [levels.loaded_set, levels.loaded] if levels.loaded > 0 else \
		"random:%s:%d" % [levels.loaded_info.get("family", ""), levels.loaded_info.get("difficulty", 0)]
	var key := "%s:%s" % [mode, what]
	if not stats.has(key):
		stats[key] = {"attempts": 0, "wall_hits": 0, "successes": 0, "best_time": -1.0}
	return stats[key]


func _record_goal(seconds: float) -> void:
	var s := _stats()
	s.successes += 1
	if s.best_time < 0.0 or seconds < s.best_time:
		s.best_time = seconds


# ---------------------------------------------------------------- human mode

func _start_human_mode() -> void:
	server.stop()
	held_line = null
	mode = "human"
	core.max_steps = 0          # no time limit for humans
	_load_level_now()           # in case the AI left another maze loaded
	_new_human_attempt()


func _new_human_attempt() -> void:
	_stats().attempts += 1
	core.reset(attempts)
	prev_pos = core.pos
	prev_heading = core.heading
	accum = 0.0
	goal_freeze = 0.0


func _human_process(delta: float) -> void:
	if goal_freeze > 0.0:
		goal_freeze -= delta
		if goal_freeze <= 0.0:
			if levels.source == "random" and levels.new_each_attempt:
				levels.new_maze()      # a fresh maze; the signal starts the attempt
			else:
				_new_human_attempt()
		return
	accum = minf(accum + delta, 0.25)   # never try to catch up more than 5 steps
	while accum >= STEP_DT:
		accum -= STEP_DT
		var forward := 0.0
		if Input.is_action_pressed("felix_forward"):
			forward += 1.0
		if Input.is_action_pressed("felix_back"):
			forward -= 1.0
		var turn := 0.0
		if Input.is_action_pressed("felix_right"):
			turn += 1.0             # positive = clockwise = right
		if Input.is_action_pressed("felix_left"):
			turn -= 1.0
		var strafe := 0.0
		if Input.is_action_pressed("felix_strafe_right"):
			strafe += 1.0
		if Input.is_action_pressed("felix_strafe_left"):
			strafe -= 1.0
		prev_pos = core.pos
		prev_heading = core.heading
		var r: Dictionary = core.step(forward, turn, strafe)
		if r.event == "wall_hit":
			_stats().wall_hits += 1
			_wall_effect(r.hit == "moving_wall")
			_new_human_attempt()     # teleport back to the start of the same maze
			return
		if r.event == "goal":
			var t := core.steps * STEP_DT
			_record_goal(t)
			var next := "  Next: a new maze." if levels.source == "random" and levels.new_each_attempt else ""
			_show_message("Goal! Time: %.2f s.%s" % [t, next], GREEN, Config.GOAL_RESET_SECONDS)
			goal_freeze = Config.GOAL_RESET_SECONDS
			prev_pos = core.pos
			prev_heading = core.heading
			return


# ------------------------------------------------------------------- AI mode

func _start_ai_mode() -> void:
	mode = "ai"
	core.max_steps = Config.MAX_EPISODE_STEPS
	core.episode_active = false
	_load_level_now()
	held_line = null
	step_credit = 0.0
	var err := server.start(bind_address, port)
	if err != OK:
		var text := "Cannot listen on %s:%d (error %d). Is the port in use? Close the other game or run: pkill -f \"Godot.*--ai\"" % [bind_address, port, err]
		printerr(text)
		_show_message(text, RED, 1e9)
		if headless:
			get_tree().quit(1)
		return
	print("AI mode: listening on %s:%d (speed: %s), showing %s" % [bind_address, port,
		"as fast as possible" if speed == 0.0 else "%sx real time" % str(speed), levels.selected_name()])


func _ai_process(delta: float) -> void:
	for event in server.poll_connection():
		if event == "disconnected":
			print("AI client disconnected; waiting for a new one")
			held_line = null
			core.episode_active = false
			core.obs_version = 1      # the next client starts with the default observation
			core.action_size = 2      # and the default actions
			core.planner = "auto"
			levels.interrupted = false
		else:
			print("AI client connected from ", server.client_address)
	if not server.has_client():
		if levels.loaded_key != levels.selection_key():
			_load_level_now()
		return
	var paced := speed > 0.0
	if paced:
		step_credit = minf(step_credit + delta * Config.CONTROL_HZ * speed, 1.0 + Config.CONTROL_HZ * speed * 0.1)
	# Serve requests until this frame's time budget is used. Lockstep: the
	# client waits for each reply, so we spin briefly waiting for the next line.
	var budget_usec := 50000 if headless else 12000
	var deadline := Time.get_ticks_usec() + budget_usec
	while server.has_client() and Time.get_ticks_usec() < deadline:
		if held_line == null:
			held_line = server.read_line()
			if held_line == null:
				continue
		# Pacing applies to steps only (a cheap text check is enough here).
		if paced and held_line.contains("\"step\"") and step_credit < 1.0:
			break
		var key_before: String = levels.loaded_key
		var res: Dictionary = protocol.handle_line(held_line)
		held_line = null
		server.send_line(res.reply)
		if levels.loaded_key != key_before:
			_layout()            # a reset loaded another maze
			_refresh_level_ui()
		if res.kind == "reset":
			_stats().attempts += 1
		elif res.kind == "step":
			steps_this_second += 1
			step_credit -= 1.0
			if res.result.event == "wall_hit":
				_stats().wall_hits += 1
				_wall_effect(res.result.get("hit", "") == "moving_wall")
			elif res.result.event == "goal":
				var t := core.steps * STEP_DT
				_record_goal(t)
				_show_message("Goal reached in %.2f s" % t, GREEN, 1.5)
			elif res.result.event == "level_changed":
				_load_level_now()   # the episode is over: show the new selection
		if res.close:
			print("AI client sent close")
			server.drop_client()
			core.episode_active = false
			core.obs_version = 1
			core.planner = "auto"


# --------------------------------------------------------- frame + drawing

func _process(delta: float) -> void:
	# Keep the GPS switches in step with the core (a connected AI can change the guide).
	if gps_plain_check != null:
		gps_plain_check.set_pressed_no_signal(core.guide == "oracle" or (core.guide == "auto" and core.gps_plain))
		gps_moving_check.set_pressed_no_signal(core.guide == "oracle" or (core.guide == "auto" and core.gps_moving))
	if mode == "human":
		_human_process(delta)
	elif mode == "ai":
		_ai_process(delta)
	message_timer -= delta
	if message_timer <= 0.0:
		message_label.text = ""
	flash = maxf(flash - delta * 2.0, 0.0)
	second_timer += delta
	if second_timer >= 1.0:
		steps_per_second = steps_this_second if mode == "ai" else Config.CONTROL_HZ
		steps_this_second = 0
		second_timer = 0.0
	report_timer += delta
	if headless and mode == "ai" and report_timer >= 5.0:
		report_timer = 0.0
		print("[AI] %s | %s | episodes %d, goals %d, wall hits %d, %d steps/s" % [
			"connected" if server.has_client() else "waiting", levels.loaded_info.get("name", "?"),
			attempts, successes, wall_hits, steps_per_second])
	_update_hud()
	if not headless:
		queue_redraw()


func _wall_effect(moving := false) -> void:
	_show_message(Config.MOVING_WALL_MESSAGE if moving else Config.WALL_MESSAGE, RED, Config.WALL_MESSAGE_SECONDS)
	flash = 0.6


func _show_message(text: String, color: Color, seconds: float) -> void:
	message_label.text = text
	message_label.add_theme_color_override("font_color", color)
	message_timer = seconds


func _update_hud() -> void:
	if mode == "error":
		return
	var s := _stats()
	var best := "-" if s.best_time < 0.0 else "%.2f s" % s.best_time
	var what := ""
	if levels.loaded > 0:
		what = ("Moving level %d" if levels.loaded_set == "moving" else "Level %d") % levels.loaded
	else:
		what = "%s mazes" % MazeGenerator.difficulty_name(levels.loaded_info.get("difficulty", 1),
			levels.loaded_info.get("family", ""))
	var line1 := "Mode: %s   %s:  Attempts: %d   Wall hits: %d   Successes: %d   Best: %s   Time: %.1f s" % [
		mode.to_upper(), what, s.attempts, s.wall_hits, s.successes, best, core.steps * STEP_DT]
	var line2 := "F1 human   F2 AI   N new maze   R random   M moving   [ ] easier/harder   1-%d levels" % levels.count()
	if mode == "ai":
		var state := "off"
		if server.has_client():
			state = "connected (%s)" % server.client_address
		elif server.listening:
			state = "waiting for client on %s:%d" % [bind_address, port]
		line2 = "AI: %s   Steps/s: %d   %s" % [state, steps_per_second, line2]
		if spectate:
			line2 = "TRAINING VIEW (1 of the training simulators, watch only)   AI: %s   Steps/s: %d" % [state, steps_per_second]
	hud_label.text = line1 + "\n" + line2


func _refresh_level_ui() -> void:
	if level_dropdown == null:
		return
	var random := levels.source == "random"
	for i in maze_items.size():
		var it: Dictionary = maze_items[i]
		if (random and it.source == "random" and it.family == levels.family) or \
				(not random and it.source == "level" and it.set == levels.level_set and it.n == levels.selected):
			level_dropdown.select(i)
	# The difficulty list belongs to the current kind of random maze.
	var fam: String = levels.family
	if difficulty_dropdown.get_meta("family", "?") != fam:
		difficulty_dropdown.clear()
		for d in range(1, levels.difficulty_count(fam) + 1):
			difficulty_dropdown.add_item("%d. %s" % [d, MazeGenerator.difficulty_name(d, fam)], d)
		difficulty_dropdown.set_meta("family", fam)
	difficulty_dropdown.select(levels.difficulty - 1)
	difficulty_dropdown.disabled = not random
	new_each_check.set_pressed_no_signal(levels.new_each_attempt)
	prev_button.disabled = (levels.difficulty <= 1) if random else (levels.selected <= 1)
	next_button.disabled = (levels.difficulty >= levels.difficulty_count(fam)) if random \
		else (levels.selected >= levels.count(levels.level_set))
	var info: Dictionary = levels.loaded_info
	var text := ""
	if random:
		text = ("Moving maze #%d" if fam == "moving" else "Maze #%d") % levels.maze_seed
	else:
		text = ("Moving level %d / %d" if levels.level_set == "moving" else "Level %d / %d") % [levels.selected,
			levels.count(levels.level_set)]
	if levels.loaded_key == levels.selection_key() and not info.is_empty():
		text += ":  route %d, turns %d, dead ends %d" % [info.route_length, info.turns, info.dead_ends]
		if info.get("movers", 0) > 0:
			text += ", moving walls %d" % info.movers
		else:
			text += "  (score %d)" % info.score
	elif not info.is_empty():
		text += "   - the AI is driving %s" % info.name
	level_label.text = text


func _build_ui() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var top := VBoxContainer.new()
	top.position = Vector2(MARGIN, 6)
	layer.add_child(top)

	# Selector: [Maze: Random | Level 1..] [Difficulty] [<] [>] [New maze] [x] new each attempt   label
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	top.add_child(row)
	level_dropdown = OptionButton.new()
	maze_items = [{"source": "random", "family": "", "label": "Random maze"},
		{"source": "random", "family": "moving", "label": "Random moving maze"}]
	for set in ["", "moving"]:
		for i in levels.count(set):
			var e: Dictionary = levels.entry(i + 1, set)
			maze_items.append({"source": "level", "set": set, "n": i + 1, "label": "%s %d: %s%s" % [
				"Moving" if set == "moving" else "Level", i + 1, e.name, "" if e.error == "" else "  - INVALID"]})
	for i in maze_items.size():
		level_dropdown.add_item(maze_items[i].label, i)
	level_dropdown.item_selected.connect(func(index: int):
		var it: Dictionary = maze_items[index]
		_ui(func(): return levels.select_random(-1, -1, it.family) if it.source == "random" else levels.select_level(it.n, it.set)))
	row.add_child(level_dropdown)
	difficulty_dropdown = OptionButton.new()
	difficulty_dropdown.item_selected.connect(func(index: int): _ui(func(): return levels.select_random(index + 1)))
	row.add_child(difficulty_dropdown)
	prev_button = Button.new()
	prev_button.text = "<"
	prev_button.tooltip_text = "Easier / previous level  ( [ )"
	prev_button.pressed.connect(func(): _step_selection(-1))
	row.add_child(prev_button)
	next_button = Button.new()
	next_button.text = ">"
	next_button.tooltip_text = "Harder / next level  ( ] )"
	next_button.pressed.connect(func(): _step_selection(1))
	row.add_child(next_button)
	new_maze_button = Button.new()
	new_maze_button.text = "New maze"
	new_maze_button.tooltip_text = "Generate the next random maze  ( N )"
	new_maze_button.pressed.connect(func(): _ui(func(): levels.new_maze()))
	row.add_child(new_maze_button)
	new_each_check = CheckBox.new()
	new_each_check.text = "New maze each attempt"
	new_each_check.tooltip_text = "Human: a new maze after reaching the goal. AI: a new maze every episode."
	new_each_check.toggled.connect(func(on: bool):
		levels.set_new_each_attempt(on)
		_save_selection())
	row.add_child(new_each_check)
	# GPS switches (the "auto" guide): both default OFF (F.E.L.I.X. navigates with its own map and
	# only knows where the goal is). Opt in per maze type; it takes effect at once.
	gps_plain_check = CheckBox.new()
	gps_plain_check.text = "GPS: plain mazes"
	gps_plain_check.tooltip_text = "On: the route guide comes from the whole maze (green dot). Off: F.E.L.I.X. only has its own map and must explore."
	gps_plain_check.toggled.connect(func(on: bool):
		core.guide = "auto"
		core.gps_plain = on
		queue_redraw())
	row.add_child(gps_plain_check)
	gps_moving_check = CheckBox.new()
	gps_moving_check.text = "GPS: moving walls"
	gps_moving_check.tooltip_text = "On: GPS-style route guide in mazes with moving walls. Off: its own map there too."
	gps_moving_check.toggled.connect(func(on: bool):
		core.guide = "auto"
		core.gps_moving = on
		queue_redraw())
	row.add_child(gps_moving_check)
	for c in [gps_plain_check, gps_moving_check]:
		c.disabled = spectate   # the watch-only training window must not change what is being trained
	level_label = Label.new()
	level_label.add_theme_font_size_override("font_size", 15)
	row.add_child(level_label)
	# The arrow keys must keep driving the robot: no selector control may take
	# keyboard focus (a focused control would also react to the arrows).
	for c in [level_dropdown, difficulty_dropdown, prev_button, next_button, new_maze_button, new_each_check,
			gps_plain_check, gps_moving_check]:
		c.focus_mode = Control.FOCUS_NONE

	hud_label = Label.new()
	hud_label.add_theme_font_size_override("font_size", 14)
	top.add_child(hud_label)

	brand_label = Label.new()
	brand_label.text = "F.E.L.I.X."
	brand_label.add_theme_font_size_override("font_size", 14)
	brand_label.add_theme_color_override("font_color", Color(0.55, 0.75, 1.0))
	layer.add_child(brand_label)

	message_label = Label.new()
	message_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	message_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	message_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	message_label.add_theme_font_size_override("font_size", 22)
	message_label.add_theme_constant_override("outline_size", 6)
	message_label.add_theme_color_override("font_outline_color", Color.BLACK)
	layer.add_child(message_label)


## Scales and centres the maze in the space below the top bar.
func _layout() -> void:
	_layout_for(get_viewport_rect().size)


func _layout_for(view: Vector2) -> void:
	brand_label.position = Vector2(view.x - 90.0, view.y - 26.0)
	var area := Rect2(MARGIN, TOP_BAR_HEIGHT, view.x - 2.0 * MARGIN, view.y - TOP_BAR_HEIGHT - MARGIN - 14.0)
	message_label.position = Vector2(area.position.x, area.position.y + area.size.y * 0.5 - 30.0)
	message_label.size = Vector2(area.size.x, 60.0)
	if core.level.width == 0 or area.size.x <= 0.0 or area.size.y <= 0.0:
		return
	var world := Vector2(core.level.width, core.level.height) * Config.CELL_SIZE
	var s := minf(area.size.x / world.x, area.size.y / world.y)
	scale = Vector2(s, s)
	position = area.position + (area.size - world * s) * 0.5


func _draw() -> void:
	if mode == "error":
		return
	var cs := Config.CELL_SIZE
	var lv = core.level
	for y in lv.height:
		for x in lv.width:
			var color := Color(0.18, 0.2, 0.25) if lv.is_wall(x, y) else Color(0.85, 0.85, 0.8)
			draw_rect(Rect2(x * cs, y * cs, cs, cs), color)
	draw_rect(Rect2(Vector2(lv.start) * cs, Vector2(cs, cs)), Color(0.55, 0.7, 1.0))
	draw_rect(Rect2(Vector2(lv.goal) * cs, Vector2(cs, cs)), Color(0.35, 0.85, 0.4))
	# "sensed" guide: show what F.E.L.I.X. itself knows. Fog = never seen by its rays;
	# red outline = cells it currently believes are blocked; blue line = its own planned route.
	if mode == "ai" and core.uses_sensed() and core.smap.w == lv.width and core.smap.h == lv.height:
		for y in lv.height:
			for x in lv.width:
				var st: int = core.smap.cell_state(x, y)
				if st == 0:
					draw_rect(Rect2(x * cs, y * cs, cs, cs), Color(0.05, 0.05, 0.1, 0.55))
				elif st == 2:
					draw_rect(Rect2(x * cs + 2, y * cs + 2, cs - 4, cs - 4), Color(0.9, 0.2, 0.2, 0.5), false, 2.0)
		if core.smap.tracker == null:
			for i in core.smap.dyn:   # moving walls F.E.L.I.X. currently knows about (exact rectangles)
				draw_rect(core.smap.dyn[i].rect.grow(2.0), Color(0.9, 0.2, 0.2, 0.8), false, 2.0)
		var pts := PackedVector2Array()
		for i in core.smap.path:
			pts.append(core.smap._sub_center(i))
		if pts.size() >= 2:
			draw_polyline(pts, Color(0.2, 0.4, 1.0, 0.7), 2.0)

	# Smooth motion in human mode: blend between the last two control steps.
	var p := core.pos
	var h := core.heading
	if mode == "human" and goal_freeze <= 0.0:
		var t := clampf(accum / STEP_DT, 0.0, 1.0)
		p = prev_pos.lerp(core.pos, t)
		h = lerp_angle(prev_heading, core.heading, t)

	# Moving walls: predictable ones in dark orange, random ones in purple.
	for i in core.movers.count():
		var mc := Color(0.75, 0.4, 0.1) if core.movers.defs[i].kind == "patrol" else Color(0.55, 0.3, 0.8)
		draw_rect(core.movers.rect(i), mc)
		draw_rect(core.movers.rect(i), Color(0.1, 0.1, 0.1), false, 1.5)

	# Predictive working memory (observation version 5): for each tracked thing, its path over the last
	# 6 s (thin grey), where F.E.L.I.X. believes it is (red outline; dashed-looking pale when out of sight)
	# and where it predicts it will be in 1, 2 and 3 s (fading cyan boxes, grown by the uncertainty),
	# with the confidence in % next to it.
	if mode == "ai" and core.tracker_on():
		var font := ThemeDB.fallback_font
		for t in core.tracker.tracks:
			var trail := PackedVector2Array()
			for hp in t.hist:
				trail.append(Vector2(hp.x, hp.y))
			if trail.size() >= 2:
				draw_polyline(trail, Color(0.3, 0.3, 0.3, 0.6), 1.0)
			var path := PackedVector2Array([t.center])
			path.append_array(PackedVector2Array(t.future))
			if path.size() >= 2:
				draw_polyline(path, Color(0.1, 0.75, 0.9, 0.4 + 0.5 * t.conf), 1.5)
			for k in [4, 8, 12]:
				if k <= t.future.size():
					draw_rect(core.tracker.predicted_rect(t, k), Color(0.1, 0.75, 0.9, (0.15 + 0.6 * t.conf) * (1.0 - k / 16.0)), false, 1.5)
			var out_of_sight: bool = t.seen < core.tracker.step
			draw_rect(t.rect_at(t.center).grow(2.0), Color(0.9, 0.2, 0.2, 0.35 if out_of_sight else 0.9), false, 2.0)
			draw_string(font, t.center + Vector2(-10, -t.size.y * 0.5 - 4), "%d%%" % roundi(t.conf * 100.0),
				HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(0.05, 0.3, 0.45))

	# What the AI "sees": the 7 rays (+ the 3 rear rays with observation version 4) and the waypoint.
	var max_range := Config.RAY_MAX_CELLS * cs
	var angles: Array[float] = Config.RAY_ANGLES_DEG.duplicate()
	if core.obs_version >= 4:
		angles.append_array(Config.REAR_RAY_ANGLES_DEG)
	for a in angles:
		var ang := h + deg_to_rad(a)
		var d: float = core.cast_ray(p, ang, max_range)
		draw_line(p, p + Vector2(cos(ang), sin(ang)) * d, Color(1, 0.6, 0.1, 0.35), 1.0)
	if not (mode == "ai" and core.uses_sensed()):
		draw_circle(core.waypoint, 3.0, Color(0.1, 0.6, 0.1, 0.8))   # the GPS-style guide's waypoint

	# The robot: a circle plus a heading line.
	draw_circle(p, Config.ROBOT_RADIUS, Color(0.95, 0.55, 0.1))
	draw_line(p, p + Vector2(cos(h), sin(h)) * (Config.ROBOT_RADIUS + 6), Color.BLACK, 3.0)

	if flash > 0.0:
		draw_rect(Rect2(0, 0, lv.width * cs, lv.height * cs), Color(1, 0, 0, flash * 0.5))
