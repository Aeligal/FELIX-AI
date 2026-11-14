## Drives the real main scene in human mode by "pressing" arrow keys.
##   godot --headless --path felix_sim --script res://tests/human_mode_test.gd
## Phase 1: hold Up -> wall hit, red message, robot back at start.
## Phase 2: press keys chosen by the scripted policy -> goal, green message.
## Phase 3: selector with hand-made levels: real key events for ] [ and digits,
##          the buttons, the dropdown; the arrow keys still drive afterwards;
##          per-level counters; the maze fits the window below the top bar.
## Phase 4: random mazes: R, N, [ ], the difficulty dropdown, and a new maze
##          after reaching the goal (driven by scripted key presses).
extends SceneTree

const Config = preload("res://scripts/config.gd")
const Scripted = preload("res://scripts/scripted_policy.gd")

var main
var phase := 1
var elapsed := 0.0
var failures := 0
var saw_goal_message := false
var sub := 0                 # step inside phase 3
var level1_attempts := 0
var maze_before := 0
var diff_before := 0
var attempts_before_goal := 0


func _initialize() -> void:
	Engine.time_scale = 4.0      # run the real-time game 4x faster
	main = load("res://scenes/main.tscn").instantiate()
	main.forced_level = 1           # always level 1, and never touch the saved setting
	main.persist_settings = false
	root.add_child(main)


func check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		failures += 1


func _release_all() -> void:
	for a in ["felix_forward", "felix_back", "felix_left", "felix_right"]:
		Input.action_release(a)


func _process(delta: float) -> bool:
	elapsed += delta
	if phase == 1:
		Input.action_press("felix_forward")
		if main.wall_hits > 0:
			_release_all()
			check(main.message_label.text == Config.WALL_MESSAGE, "red wall message shown")
			check(main.core.pos == main.core.start_position(), "robot is back at the start")
			check(main.attempts == 2, "attempt counter went up (now %d)" % main.attempts)
			phase = 2
			elapsed = 0.0
		elif elapsed > 20.0:
			check(false, "wall hit happened within 20 s")
			return _finish()
	elif phase == 2:
		_release_all()
		if main.goal_freeze <= 0.0:
			var a: Array[float] = Scripted.act(main.core.build_observation())
			if a[0] > 0.5:
				Input.action_press("felix_forward")
			if a[1] > 0.25:
				Input.action_press("felix_right")
			elif a[1] < -0.25:
				Input.action_press("felix_left")
		if main.message_label.text.begins_with("Goal!"):
			saw_goal_message = true
		if main.successes > 0 and main.goal_freeze <= 0.0:
			check(saw_goal_message, "green goal message shown")
			check(main.core.pos == main.core.start_position(), "reset to start after the goal pause")
			phase = 3
			elapsed = 0.0
			sub = 0
	elif phase == 3:
		return _level_phase()
		if elapsed > 120.0:
			check(false, "goal reached within 120 s (wall hits so far: %d)" % main.wall_hits)
			return _finish()
	return false


## Sends a real key press + release through the whole input pipeline (GUI first).
func _tap(keycode: Key, unicode := 0) -> void:
	for pressed in [true, false]:
		var ev := InputEventKey.new()
		ev.keycode = keycode
		ev.physical_keycode = keycode
		ev.unicode = unicode
		ev.pressed = pressed
		Input.parse_input_event(ev)


func _arrow(keycode: Key, pressed: bool) -> void:
	var ev := InputEventKey.new()
	ev.keycode = keycode
	ev.physical_keycode = keycode
	ev.pressed = pressed
	Input.parse_input_event(ev)


func _level_phase() -> bool:
	var lv = main.levels
	match sub:
		0:
			level1_attempts = main.attempts
			check(lv.count() >= 6 and main.level_dropdown.item_count == 2 + lv.count() + lv.count("moving"),
				"dropdown: 2 random kinds + %d levels + %d moving levels" % [lv.count(), lv.count("moving")])
			for c in [main.level_dropdown, main.difficulty_dropdown, main.prev_button, main.next_button,
					main.new_maze_button, main.new_each_check]:
				check(c.focus_mode == Control.FOCUS_NONE, "%s never takes keyboard focus" % c.get_class())
			_tap(KEY_BRACKETRIGHT, 93)                          # ]
		1:
			check(lv.source == "level" and lv.selected == 2 and lv.loaded == 2, "] selects and loads level 2")
			check(main.core.level.name == "Wide Serpentine", "level 2 is in the simulation")
			check(main.core.pos == main.core.start_position(), "robot at level 2's start")
			check(main.attempts == 1 and main.wall_hits == 0 and main.successes == 0, "level 2 has its own counters")
			check(main.level_label.text.begins_with("Level 2 / %d" % lv.count()), "label: " + main.level_label.text)
			check(main.level_label.text.contains("score 83"), "label shows the difficulty score")
			_arrow(KEY_UP, true)                                 # drive with a real arrow key event
		8:
			_arrow(KEY_UP, false)
			check(main.core.pos.distance_to(main.core.start_position()) > 5.0,
				"Up arrow still drives after using the selector (moved %.1f px)" % main.core.pos.distance_to(main.core.start_position()))
			check(lv.selected == 2, "Up arrow did not change the level")
			_tap(KEY_3, 51)                                      # 3
		9:
			check(lv.selected == 3 and lv.loaded == 3, "key 3 jumps to level 3")
			_tap(KEY_BRACKETLEFT, 91)                            # [
		10:
			check(lv.selected == 2, "[ goes back to level 2")
			main.next_button.pressed.emit()                     # mouse click on >
		11:
			check(lv.selected == 3, "> button selects level 3")
			main.prev_button.pressed.emit()
		12:
			check(lv.selected == 2, "< button selects level 2")
			main.level_dropdown.item_selected.emit(7)           # dropdown: Level 6 (after the 2 random kinds)
		13:
			check(lv.selected == 6 and lv.loaded == 6, "dropdown selects level 6")
			for view in [Vector2(1280, 820), Vector2(700, 450), Vector2(1600, 500)]:
				main._layout_for(view)
				var world: Vector2 = Vector2(main.core.level.width, main.core.level.height) * Config.CELL_SIZE * main.scale.x
				var top_left: Vector2 = main.position
				check(top_left.y >= main.TOP_BAR_HEIGHT - 0.01 and top_left.x >= 0.0
					and top_left.x + world.x <= view.x + 0.01 and top_left.y + world.y <= view.y + 0.01,
					"%dx%d maze fits a %dx%d window below the top bar (at %s, scale %.2f)" % [main.core.level.width,
					main.core.level.height, view.x, view.y, top_left, main.scale.x])
			check(main.hud_label.get_global_rect().end.y <= main.TOP_BAR_HEIGHT,
				"HUD text ends above the maze (%.0f px)" % main.hud_label.get_global_rect().end.y)
			_tap(KEY_9, 57)                                      # no level 9: ignored
		14:
			check(lv.selected == 6, "key 9 with only %d levels is ignored" % lv.count())
			_tap(KEY_1, 49)
		15:
			check(lv.selected == 1, "key 1 goes back to level 1")
			check(main.successes == 1, "level 1 kept its success count")
			check(main.attempts == level1_attempts + 1, "level 1 kept its attempts (+1 new attempt)")
			# ---- random mazes
			_tap(KEY_R, 114)                                     # R
		16:
			check(lv.source == "random" and lv.loaded == 0, "R switches to random mazes")
			check(main.level_dropdown.selected == 0, "dropdown shows Random maze")
			check(main.core.level.name.begins_with("Random maze #%d" % lv.maze_seed), "simulation has %s" % main.core.level.name)
			check(main.level_label.text.begins_with("Maze #%d" % lv.maze_seed), "label: " + main.level_label.text)
			maze_before = lv.maze_seed
			_tap(KEY_N, 110)                                     # N
		17:
			check(lv.maze_seed == maze_before + 1 and main.core.level.name.begins_with("Random maze #%d" % (maze_before + 1)),
				"N makes the next maze (#%d)" % lv.maze_seed)
			check(main.core.pos == main.core.start_position(), "robot at the new maze's start")
			main.new_maze_button.pressed.emit()
		18:
			check(lv.maze_seed == maze_before + 2, "New maze button: next maze")
			diff_before = lv.difficulty
			_tap(KEY_BRACKETRIGHT, 93)
		19:
			check(lv.difficulty == mini(diff_before + 1, lv.difficulty_count()), "] = harder in random mode (%d)" % lv.difficulty)
			main.difficulty_dropdown.item_selected.emit(0)
			check(lv.difficulty == 1 and main.core.level.name.contains("Easy"), "difficulty dropdown: Easy")
			main.new_each_check.button_pressed = true          # toggled signal
			check(lv.new_each_attempt, "checkbox: new maze each attempt")
			maze_before = lv.maze_seed
			attempts_before_goal = main.successes
			elapsed = 0.0
		20:
			# Drive this Easy maze to the goal with scripted key presses. The stand-in "human" (the
			# scripted driver) follows the GPS-style guide: this test is about keyboard handling,
			# not navigation (the program's default is no GPS).
			main.core.guide = "oracle"
			_release_all()
			if main.goal_freeze <= 0.0 and lv.maze_seed == maze_before:
				var a: Array[float] = Scripted.act(main.core.build_observation())
				if a[0] > 0.5:
					Input.action_press("felix_forward")
				if a[1] > 0.25:
					Input.action_press("felix_right")
				elif a[1] < -0.25:
					Input.action_press("felix_left")
			if lv.maze_seed == maze_before + 1:
				check(main.successes == attempts_before_goal + 1, "goal reached on the random maze")
				check(main.core.level.name.begins_with("Random maze #%d" % lv.maze_seed), "after the goal: a new maze (#%d)" % lv.maze_seed)
				check(main.core.pos == main.core.start_position(), "robot at the new maze's start")
				return _finish()
			if elapsed > 120.0:
				check(false, "goal on the random maze within 120 s")
				return _finish()
			return false
	sub += 1
	return false


func _finish() -> bool:
	print("human mode test: %d failures" % failures)
	quit(1 if failures > 0 else 0)
	return true
