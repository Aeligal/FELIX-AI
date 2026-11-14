## Records one REBUILT match as a telemetry log (JSON Lines) for tools and challenges:
##   godot --headless --path frc_sim --script res://tests/export_match_log.gd -- MODEL OUT.jsonl [--seed N]
## Line 1: {"type":"header", field, robots, ...}. Then one {"type":"frame"} per decision (robots, scores, HUB
## states; ball positions every 0.5 s) and {"type":"event"} lines (score, foul, climb). MODEL drives all 6 robots
## ("scripted" = the scripted drivers). Frames come at the training decision rate (AiMatch.CONTROL_HZ).
extends SceneTree

const AiMatch = preload("res://scripts/ai_match.gd")
const Mlp = preload("res://scripts/mlp.gd")
const Rules = preload("res://scripts/rules.gd")
const Fuel = preload("res://scripts/fuel.gd")
const FelixPilot = preload("res://scripts/felix_pilot.gd")


func _r3(x: float) -> float:
	return snappedf(x, 0.001)


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	var seed := int(args[args.find("--seed") + 1]) if args.has("--seed") else 7000003
	var model: Mlp = null
	if args[0] != "scripted":
		model = Mlp.new()
		model.load_file(args[0])
	var f := FileAccess.open(args[1], FileAccess.WRITE)
	var am := AiMatch.new()
	var felix: Array = [0, 1, 2, 3, 4, 5] if model != null else []
	var r = JSON.parse_string(am.handle(JSON.stringify({"cmd": "reset", "seed": seed, "felix": felix})))
	var c = am.core
	var field := {"length_m": _r3(Rules.FIELD_LENGTH), "width_m": _r3(Rules.FIELD_WIDTH), "alliance_zone_depth_m": _r3(Rules.ALLIANCE_ZONE_DEPTH)}
	for key in ["hubs", "towers", "depots"]:
		var d := {}
		for a in ["blue", "red"]:
			var rc: Rect2 = c.field.get(key)[a]
			d[a] = [_r3(rc.position.x), _r3(rc.position.y), _r3(rc.size.x), _r3(rc.size.y)]
		field[key] = d
	field["bumps"] = c.field.bumps.map(func(rc): return [_r3(rc.position.x), _r3(rc.position.y), _r3(rc.size.x), _r3(rc.size.y)])
	field["trenches"] = c.field.trench_arms.map(func(rc): return [_r3(rc.position.x), _r3(rc.position.y), _r3(rc.size.x), _r3(rc.size.y)])
	var robots: Array = []
	for rb in c.robots:
		robots.append({"id": robots.size(), "alliance": rb.alliance, "number": rb.number, "size_m": _r3(rb.half_size * 2.0), "capacity": rb.capacity})
	f.store_line(JSON.stringify({"type": "header", "game": "FRC 2026 REBUILT (frc_sim replica)", "units": "metres, seconds, radians",
		"frame_rate_hz": AiMatch.CONTROL_HZ, "seed": seed, "driver": "F.E.L.I.X. " + args[0].get_file() if model != null else "scripted",
		"field": field, "robots": robots, "behaviours": FelixPilot.NAMES}))
	var last_fouls := 0
	var last_points := [0, 0, 0, 0, 0, 0]
	var last_climb := [0, 0, 0, 0, 0, 0]
	var frame := 0
	while true:
		var acts: Array = []
		for k in felix.size():
			acts.append(Array(model.forward(PackedFloat32Array(r.obs[k]))))
		r = JSON.parse_string(am.handle(JSON.stringify({"cmd": "step", "actions": acts})))
		frame += 1
		var rows: Array = []
		for i in c.robots.size():
			var rb = c.robots[i]
			var row := {"id": i, "x": _r3(rb.pos.x), "y": _r3(rb.pos.y), "heading": _r3(rb.heading), "vx": _r3(rb.vel.x), "vy": _r3(rb.vel.y),
				"held": rb.held.size(), "climb_level": maxi(rb.climbing, rb.climbed)}
			if model != null:
				row["behaviour"] = FelixPilot.NAMES[am.pilots[i].behaviour]
			rows.append(row)
		var fr := {"type": "frame", "t": _r3(c.t), "phase": c.phase(), "hub_active": {"blue": c.hub_active("blue"), "red": c.hub_active("red")},
			"score": {"blue": c.score.blue.total, "red": c.score.red.total}, "robots": rows}
		if frame % 5 == 0:
			var balls: Array = []
			for i in c.fuel.n:
				if c.fuel.state[i] == Fuel.FLOOR or c.fuel.state[i] == Fuel.AIR:
					balls.append([_r3(c.fuel.pos[i].x), _r3(c.fuel.pos[i].y)])
			fr["balls"] = balls
		f.store_line(JSON.stringify(fr))
		for i in c.robots.size():
			var s: Dictionary = c.stats[i]
			if s.fuel_points > last_points[i]:
				f.store_line(JSON.stringify({"type": "event", "t": _r3(c.t), "kind": "score", "robot": i, "points": s.fuel_points - last_points[i]}))
				last_points[i] = s.fuel_points
			var lvl: int = c.robots[i].climbed
			if lvl > last_climb[i]:
				f.store_line(JSON.stringify({"type": "event", "t": _r3(c.t), "kind": "climb", "robot": i, "level": lvl}))
				last_climb[i] = lvl
		while last_fouls < c.fouls.size():
			var fo: Array = c.fouls[last_fouls]
			f.store_line(JSON.stringify({"type": "event", "t": _r3(fo[0]), "kind": "foul", "alliance": fo[1], "robot_label": fo[2], "rule": fo[3], "points_to_opponent": fo[4]}))
			last_fouls += 1
		if r.done:
			f.store_line(JSON.stringify({"type": "end", "t": _r3(c.t), "score": r.result.score}))
			break
	f.close()
	print("wrote %s: %d frames, final %s" % [args[1], frame, str(r.result.score)])
	quit(0)
