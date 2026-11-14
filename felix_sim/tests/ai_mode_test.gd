## Drives the real main scene in AI mode with a real TCP client:
##   godot --headless --path felix_sim --script res://tests/ai_mode_test.gd
## Checks the hello/reset level fields, a level change in the UI during an
## episode (-> level_changed, next reset on the new level, UI follows), and
## set_level from the client (-> UI shows it). Never touches saved settings.
extends SceneTree

const PORT := 19417

var main
var client := StreamPeerTCP.new()
var buffer := ""
var failures := 0
var script_steps: Array[Callable] = []
var waiting := false
var last := {}
var frames := 0


func _initialize() -> void:
	main = load("res://scenes/main.tscn").instantiate()
	main.forced_level = 1
	main.persist_settings = false
	main.port = PORT
	main.bind_address = "127.0.0.1"
	root.add_child(main)
	script_steps = [
		func(): send({"cmd": "hello"}),
		func():
			check(int(last.levels) == main.levels.count() and int(last.level) == 1, "hello: levels %s, level %s" % [last.get("levels"), last.get("level")])
			send({"cmd": "reset", "seed": 3}),
		func():
			check(int(last.level) == 1 and last.obs.size() == 11, "reset reply: level 1")
			send({"cmd": "step", "action": [0.5, 0.0]}),
		func():
			check(last.event == "none", "first step normal")
			main._ui(func(): return main.levels.select_level(4))   # the user picks level 4, mid-episode
			check(main.levels.loaded == 1, "the running episode keeps level 1")
			check(main.message_label.text.contains("next episode"), "UI says the AI switches at its next episode")
			send({"cmd": "step", "action": [0.5, 0.0]}),
		func():
			check(last.event == "level_changed" and last.truncated == true and last.done == false,
				"next step: level_changed, truncated (got %s)" % last.get("event"))
			check(main.levels.loaded == 4, "after level_changed the window shows level 4")
			send({"cmd": "reset", "seed": 3}),
		func():
			check(int(last.level) == 4 and last.name == "Dead Ends", "next reset is on level 4: %s" % last.get("name"))
			check(main.attempts == 1, "level 4 has its own AI counters (episodes %d)" % main.attempts)
			send({"cmd": "set_level", "level": 2}),
		func():
			check(last.has("error"), "set_level during an episode is refused")
			send({"cmd": "step", "action": [1.0, 0.0]}),
		_drive_until_done,
		func():
			check(last.event == "wall_hit", "episode on level 4 ended by driving straight (%s)" % last.event)
			send({"cmd": "set_level", "level": 2}),
		func():
			check(last.get("ok") == true and int(last.level) == 2 and last.name == "Wide Serpentine", "set_level 2 between episodes")
			check(main.levels.selected == 2 and main.level_dropdown.selected == 3, "the selector shows level 2")
			check(main.levels.loaded == 2, "the window shows level 2 right away (no episode running)")
			send({"cmd": "set_level", "level": 99}),
		func():
			check(last.has("error") and str(last.error).contains("does not exist"), "set_level 99 is an error")
			send({"cmd": "reset", "seed": 1}),
		func():
			check(int(last.level) == 2, "reset after set_level is on level 2")
			send({"cmd": "close"}),
		func():
			check(last.get("ok") == true, "close")
			_finish(),
	]


## Full speed ahead until the episode ends (repeats itself until then).
func _drive_until_done() -> void:
	if last.done or last.truncated:
		script_steps.pop_front().call()   # go straight on to the next scripted step
		return
	script_steps.push_front(_drive_until_done)
	send({"cmd": "step", "action": [1.0, 0.0]})


func check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		failures += 1


func send(msg: Dictionary) -> void:
	client.put_data((JSON.stringify(msg) + "\n").to_utf8_buffer())
	waiting = true


func _process(_delta: float) -> bool:
	frames += 1
	if frames == 1:              # main._ready() has run by now
		main._start_ai_mode()
		client.connect_to_host("127.0.0.1", PORT)
	if frames > 3000:
		check(false, "test finished in time")
		_finish()
		return true
	client.poll()
	if client.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		return false
	if waiting:
		var n := client.get_available_bytes()
		if n > 0:
			buffer += client.get_utf8_string(n)
		var idx := buffer.find("\n")
		if idx < 0:
			return false
		last = JSON.parse_string(buffer.substr(0, idx))
		buffer = buffer.substr(idx + 1)
		waiting = false
	if script_steps.is_empty():
		return false
	var step: Callable = script_steps.pop_front()
	step.call()
	return false


func _finish() -> void:
	print("ai mode test: %d failures" % failures)
	quit(1 if failures > 0 else 0)
