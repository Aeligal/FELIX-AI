## Turns one request line (JSON) into one reply line (JSON).
## No sockets here, so it can be tested directly. The server (ai_server.gd)
## only moves bytes; this file decides what they mean.
##
##   -> {"cmd":"hello"}
##   <- {"ok":true,"protocol":1,"obs_size":11,"action_size":2,"control_hz":20,
##       "levels":6,"level":0,"difficulties":5,"source":"random","difficulty":1,"maze_seed":1}
##   -> {"cmd":"reset","seed":1234}                      (drive on what the window has selected)
##   -> {"cmd":"reset","seed":1234,"maze":{"seed":42,"difficulty":3}}   (a specific generated maze)
##   <- {"obs":[...],"level":0,"name":"...","route_length":31.5,"maze_seed":42,"difficulty":3}
##   -> {"cmd":"step","action":[f,t]}                   ([f,t,s] after a hello with "action_size":3; s = strafe, + = right)
##   <- {"obs":[...],"reward":r,"done":b,"truncated":b,"event":e,"progress":p}
##   -> {"cmd":"set_level","level":3}                    (select hand-made level 3)
##   <- {"ok":true,"level":3,"name":"..."}
##   -> {"cmd":"set_maze","difficulty":4,"seed":7}       (select random mazes; both optional)
##   <- {"ok":true,"difficulty":4,"maze_seed":7,"name":"..."}
##   -> {"cmd":"close"}                                  <- {"ok":true}  (then the server disconnects)
## Anything wrong                                        <- {"error":"..."}  (connection stays open)
##
## Moving walls (added later, all optional):
##   hello may ask for {"cmd":"hello","obs_version":2}: 18 observation values
##   hello may also set "guide":"oracle"|"sensed" (where obs 7-9 come from, see sim_core.gd)
##   and "time_limit":"fixed"|"route" (600 steps, or scaled to the maze)
##   hello may set "gps_plain"/"gps_moving": true|false (which mazes get the GPS with "auto")
##   and "goal":"center"|"touch" (centre inside the goal cell, or the body touching it)
##   reset may have "start_near_goal": cells (training only: start that close to the goal)
##   reset may have "start_dodge": true (training only: start in the path of a moving wall)
##   (the 11 + 7 ray rates) for this connection; the reply then has "obs_size":18.
##   hello reply also has "moving_difficulties" and "moving_levels".
##   reset "maze" may have "family":"moving" (random mazes with moving walls);
##   set_level may have "set":"moving" (levels/moving/movingNN.txt);
##   set_maze may have "family":"moving" or "family":"" ;
##   step replies have "hit":"wall" or "moving_wall" after a wall_hit.
##
## "level" is the hand-made level number, 0 for a generated maze. "progress"
## is the fraction of the route driven (0..1). If the selection changes in
## the window while an episode that uses the selection is running, the next
## step does not move the robot: it ends the episode with truncated = true and
## event = "level_changed" (reward 0). Episodes on a maze the client asked
## for are not affected by the window.
## Everything after protocol 1's hello/reset/step/close was added later as
## optional extras, so old clients still work.
extends RefCounted

const Config = preload("res://scripts/config.gd")

var core     # the shared SimCore
var levels   # the shared LevelManager (null = single level, as in Part 1)


func _init(sim_core, level_manager = null) -> void:
	core = sim_core
	levels = level_manager


## Returns {"reply": String, "close": bool, "kind": "reset"|"step"|"set_level"|"", "result": Dictionary}
func handle_line(line: String) -> Dictionary:
	var out := {"reply": "", "close": false, "kind": "", "result": {}}
	var json := JSON.new()
	if json.parse(line) != OK:
		out.reply = _error("malformed JSON: %s" % json.get_error_message())
		return out
	var msg = json.data
	if typeof(msg) != TYPE_DICTIONARY or not msg.has("cmd") or typeof(msg.cmd) != TYPE_STRING:
		out.reply = _error("expected a JSON object with a string field \"cmd\"")
		return out

	match msg.cmd:
		"hello":
			# Only a hello that asks changes the observation (a plain hello, e.g. a ping, keeps it).
			if msg.has("obs_version"):
				var version = msg.obs_version
				if not _is_whole(version) or int(version) < 1 or int(version) > 5:
					out.reply = _error("\"obs_version\" must be 1 (11 values), 2 (18), 3 (23), 4 (58: rear rays + memory) or 5 (112: two-layer memory)")
					return out
				core.obs_version = int(version)
			if msg.has("action_size"):
				if not _is_whole(msg.action_size) or not int(msg.action_size) in [Config.ACTION_SIZE, Config.ACTION_SIZE_STRAFE]:
					out.reply = _error("\"action_size\" must be 2 ([forward, turn]) or 3 ([forward, turn, strafe])")
					return out
				core.action_size = int(msg.action_size)
			if msg.has("guide"):
				if not (msg.guide is String) or not (msg.guide in ["oracle", "sensed", "auto"]):
					out.reply = _error("\"guide\" must be \"oracle\" (route from the full maze), \"sensed\" (the robot's own map) or \"auto\" (sensed in plain mazes, oracle with moving walls)")
					return out
				core.guide = msg.guide
			for key in ["gps_plain", "gps_moving"]:
				if msg.has(key):
					if typeof(msg[key]) != TYPE_BOOL:
						out.reply = _error("\"%s\" must be true or false" % key)
						return out
					core.set(key, msg[key])
			if msg.has("planner"):
				if not (msg.planner is String) or not (msg.planner in ["old", "tracked", "predictive", "auto"]):
					out.reply = _error("\"planner\" must be \"old\", \"tracked\" (the working memory's moving things), \"predictive\" (also around where they will be) or \"auto\" (tracked with obs_version 5)")
					return out
				core.planner = msg.planner
			if msg.has("goal"):
				if not (msg.goal is String) or not (msg.goal in ["center", "touch"]):
					out.reply = _error("\"goal\" must be \"center\" or \"touch\"")
					return out
				core.goal_rule = msg.goal
			if msg.has("time_limit"):
				if not (msg.time_limit is String) or not (msg.time_limit in ["fixed", "route", "long"]):
					out.reply = _error("\"time_limit\" must be \"fixed\", \"route\" or \"long\"")
					return out
				core.time_limit = msg.time_limit
			var hello := {"ok": true, "protocol": Config.PROTOCOL_VERSION,
				"obs_size": core.obs_size(), "action_size": core.action_size,
				"control_hz": Config.CONTROL_HZ, "obs_version": core.obs_version,
				"guide": core.guide, "time_limit": core.time_limit, "gps_plain": core.gps_plain,
				"gps_moving": core.gps_moving, "goal": core.goal_rule, "planner": core.planner}
			# The left-right mirror of the observation and action (for a mirror-symmetric policy).
			var mirror: Dictionary = core.mirror_spec()
			hello["mirror_perm"] = mirror.perm
			hello["mirror_sign"] = mirror.sign
			hello["mirror_action_sign"] = mirror.action_sign
			if levels != null:
				hello["levels"] = levels.count()
				hello["level"] = levels.selected if levels.source == "level" else 0
				hello["difficulties"] = levels.difficulty_count()
				hello["source"] = levels.source
				hello["difficulty"] = levels.difficulty
				hello["maze_seed"] = levels.maze_seed
				hello["family"] = levels.family
				hello["moving_difficulties"] = levels.difficulty_count("moving")
				hello["moving_levels"] = levels.count("moving")
			out.reply = JSON.stringify(hello, "", false)
		"reset":
			var seed_value = msg.get("seed", 0)
			if not _is_number(seed_value):
				out.reply = _error("\"seed\" must be a number")
				return out
			if levels != null:
				var err := ""
				if msg.has("maze"):
					var m = msg.maze
					if typeof(m) != TYPE_DICTIONARY or not _is_whole(m.get("seed")) or not _is_whole(m.get("difficulty")) \
							or typeof(m.get("family", "")) != TYPE_STRING:
						out.reply = _error("\"maze\" must be {\"seed\": whole number >= 0, \"difficulty\": 1..N, optional \"family\": \"moving\"}")
						return out
					err = levels.begin_maze_episode(int(m.seed), int(m.difficulty), str(m.get("family", "")))
				else:
					err = levels.begin_selected_episode()
				if err != "":
					out.reply = _error("cannot load the maze: " + err)
					return out
			var near = msg.get("start_near_goal", 0.0)
			if not _is_number(near) or float(near) < 0.0:
				out.reply = _error("\"start_near_goal\" must be a number of cells >= 0")
				return out
			core.start_near_goal = float(near)   # training only; every other reset starts normally
			var dodge = msg.get("start_dodge", false)
			if typeof(dodge) != TYPE_BOOL:
				out.reply = _error("\"start_dodge\" must be true or false")
				return out
			core.start_dodge = dodge             # training only: start in a moving wall's path
			var reply := {"obs": core.reset(int(seed_value))}
			if levels != null:
				var info: Dictionary = levels.loaded_info
				reply["level"] = levels.loaded
				reply["name"] = info.name
				reply["route_length"] = core.start_path_dist
				reply["moving_walls"] = core.movers.count()
				if levels.loaded == 0:
					reply["maze_seed"] = info.seed
					reply["difficulty"] = info.difficulty
					reply["family"] = info.family
				else:
					reply["set"] = levels.loaded_set
			out.kind = "reset"
			out.reply = JSON.stringify(reply, "", false)
		"step":
			if not core.episode_active:
				out.reply = _error("no active episode: send reset first")
				return out
			var action = msg.get("action")
			if typeof(action) != TYPE_ARRAY or action.size() != core.action_size:
				out.reply = _error("\"action\" must be an array of %d numbers" % core.action_size)
				return out
			for v in action:
				if not _is_number(v):
					out.reply = _error("\"action\" must contain only numbers")
					return out
			var r: Dictionary
			if levels != null and levels.interrupted:
				# The selection was changed in the window during this episode:
				# end it without moving. The next reset uses the new selection.
				levels.interrupted = false
				core.episode_active = false
				core.last_event = "level_changed"
				r = {"obs": core.build_observation(), "reward": 0.0, "done": false,
					"truncated": true, "event": "level_changed", "progress": core.progress(), "hit": ""}
			else:
				r = core.step(float(action[0]), float(action[1]), float(action[2]) if action.size() > 2 else 0.0)
			out.kind = "step"
			out.result = r
			var step_reply := {"obs": r.obs, "reward": r.reward, "done": r.done,
				"truncated": r.truncated, "event": r.event, "progress": r.progress}
			if r.hit != "":
				step_reply["hit"] = r.hit
			out.reply = JSON.stringify(step_reply, "", false)
		"set_level":
			var n = msg.get("level")
			if not _is_number(n):
				out.reply = _error("\"level\" must be a number (1-based)")
				return out
			if levels == null:
				out.reply = _error("this server has only one level")
				return out
			if core.episode_active:
				out.reply = _error("an episode is running: send set_level between episodes (after done or truncated, before reset)")
				return out
			if not _is_whole(n):
				out.reply = _error("\"level\" must be a whole number")
				return out
			var set = msg.get("set", "")
			if typeof(set) != TYPE_STRING:
				out.reply = _error("\"set\" must be \"\" or \"moving\"")
				return out
			var err: String = levels.select_level(int(n), set)
			if err != "":
				out.reply = _error(err)
				return out
			out.kind = "set_level"
			out.reply = JSON.stringify({"ok": true, "level": levels.selected, "set": levels.level_set,
				"name": levels.selected_name()}, "", false)
		"set_maze":
			if levels == null:
				out.reply = _error("this server has no maze generator")
				return out
			if core.episode_active:
				out.reply = _error("an episode is running: send set_maze between episodes")
				return out
			for key in ["difficulty", "seed"]:
				if msg.has(key) and not _is_whole(msg[key]):
					out.reply = _error("\"%s\" must be a whole number" % key)
					return out
			var fam = msg.get("family", "keep")
			if typeof(fam) != TYPE_STRING:
				out.reply = _error("\"family\" must be \"\" or \"moving\"")
				return out
			var err: String = levels.select_random(int(msg.get("difficulty", -1)), int(msg.get("seed", -1)), fam)
			if err != "":
				out.reply = _error(err)
				return out
			if msg.has("new_each_attempt"):
				levels.set_new_each_attempt(bool(msg.new_each_attempt))
			out.kind = "set_level"
			out.reply = JSON.stringify({"ok": true, "difficulty": levels.difficulty, "maze_seed": levels.maze_seed,
				"family": levels.family, "name": levels.selected_name()}, "", false)
		"close":
			out.reply = JSON.stringify({"ok": true}, "", false)
			out.close = true
		_:
			out.reply = _error("unknown cmd '%s'" % msg.cmd)
	return out


func _is_number(v) -> bool:
	return typeof(v) == TYPE_INT or typeof(v) == TYPE_FLOAT


func _is_whole(v) -> bool:
	return _is_number(v) and float(v) == floorf(float(v)) and absf(float(v)) < 2147483648.0


func _error(text: String) -> String:
	return JSON.stringify({"error": text}, "", false)
