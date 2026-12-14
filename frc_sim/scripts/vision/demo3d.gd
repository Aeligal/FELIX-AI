## The two-window demo (run by main3d.gd --demo):
##   window 1 "F.E.L.I.X. MODEL": the 3D match, the six robots driven by F.E.L.I.X.
##   window 2 "CAMERA MODEL": what each robot's camera sees (the real rendered frame), the detections the camera model
##            makes on it (boxes, team, range, heading), AprilTags and the pose they give, the tracks FELIX keeps
##            (also of robots it cannot see right now, with their predicted path), and the speed of every step.
## --vision live (default): frames -> Python camera brain -> detections -> world model -> FELIX's inputs.
## --vision emu: no rendering needed for FELIX; the geometric emulator gives the detections (the dashboard still shows frames).
extends Node

const Rules = preload("res://scripts/rules.gd")
const GameCore = preload("res://scripts/game_core.gd")
const BotBrain = preload("res://scripts/bot_brain.gd")
const FelixObs = preload("res://scripts/felix_obs.gd")
const FelixPilot = preload("res://scripts/felix_pilot.gd")
const Mlp = preload("res://scripts/mlp.gd")
const Labels = preload("res://scripts/vision/labels.gd")
const Spec = preload("res://scripts/vision/camera_spec.gd")
const CameraLink = preload("res://scripts/vision/camera_link.gd")
const WorldModel = preload("res://scripts/vision/world_model.gd")

const BLUE := Color(0.35, 0.6, 1.0)
const RED := Color(1.0, 0.4, 0.4)
const CLS_COL := [Color(1, 0.9, 0.2), Color(0.3, 0.6, 1.0), Color(1.0, 0.3, 0.3)]
const TICKS := 10

var core
var world
var main
var args: Array
var brains: Array = []
var obs: Array = []
var pilots: Array = []
var model: Mlp = null
var rival: Mlp = null
var link = null
var live := false
var speed := 1
var paused := false
var selected := 0
var textures: Array = []
var tile_results: Array = []         # per robot: the newest result dict from the brain (or emulator)
var tile_truth: Array = []
var _decide := 0
var _cap_state := 0
var _cap_clock := 0.0
var _cap_cams: Array = []
var _restart := -1.0
var hud: Label
var stream = null                      # --stream-port P: also send the match to a viewer (state_stream.gd)
var acc := {"tp": [0, 0, 0], "fp": [0, 0, 0], "fn": [0, 0, 0], "team_ok": 0, "team_n": 0, "frames": 0}   # per class: ball, robot_blue, robot_red
var real_classes: Dictionary = {}     # 2026 TBA alliance score quantiles (assets/real_scores_2026.json)
var dash: Control
var win: Window
var perf := {"render_ms": 0.0, "read_ms": 0.0, "step_ms": 0.0, "obs_ms": 0.0, "fps": 0.0, "cam_hz": 0.0}
var _cam_count := 0
var _cam_t := 0.0
var _font: Font
var _seed := 1
var _shot_clock := 0.0
var _rec_n := 0
var _model_arg := ""
var _rival_arg := ""
var _rng := RandomNumberGenerator.new()


func start(main_node, game_core, w, a: Array) -> void:
	main = main_node
	core = game_core
	world = w
	args = a
	_font = ThemeDB.fallback_font
	_rng.randomize()
	_model_arg = a[a.find("--model") + 1] if a.has("--model") else "latest"
	_rival_arg = a[a.find("--rival") + 1] if a.has("--rival") else ""
	speed = int(a[a.find("--speed") + 1]) if a.has("--speed") else 1
	live = not (a.has("--vision") and a[a.find("--vision") + 1] == "emu")
	if live:
		link = CameraLink.new()
		var port := int(a[a.find("--brain-port") + 1]) if a.has("--brain-port") else 9300
		if not link.connect_to("127.0.0.1", port, world.tags):
			printerr("camera brain not reachable on port %d: falling back to the emulator" % port)
			link = null
			live = false
	for i in 6:
		var img := Image.create(Spec.W, Spec.H, false, Image.FORMAT_RGB8)
		textures.append(ImageTexture.create_from_image(img))
		tile_results.append({})
		tile_truth.append({})
	if a.has("--stream-port"):
		stream = load("res://scripts/vision/state_stream.gd").new()
		print("stream on port ", a[a.find("--stream-port") + 1], ": ", stream.listen(int(a[a.find("--stream-port") + 1])))
	_build_ui()
	_new_match()
	print("demo: model %s, vision %s" % [model.path if model != null else "none (scripted)", "live camera brain" if live else "emulator"])


func _build_ui() -> void:
	var cl := CanvasLayer.new()
	main.add_child(cl)
	var rf := FileAccess.open("res://assets/real_scores_2026.json", FileAccess.READ)
	if rf != null:
		real_classes = JSON.parse_string(rf.get_as_text()).get("classes", {})
	hud = Label.new()
	hud.position = Vector2(14, 10)
	hud.add_theme_font_size_override("font_size", 20)
	hud.add_theme_color_override("font_outline_color", Color.BLACK)
	hud.add_theme_constant_override("outline_size", 6)
	cl.add_child(hud)
	main.get_viewport().gui_embed_subwindows = false
	single = args.has("--single")
	if single:
		_build_single(cl)
		return
	win = Window.new()
	win.title = "CAMERA MODEL  -  what the cameras see and compute"
	win.size = Vector2i(1500, 800)
	win.position = Vector2i(40, 60)
	win.content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
	win.content_scale_size = Vector2i(1700, 900)
	win.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_KEEP
	win.close_requested.connect(func(): win.hide())
	dash = Control.new()
	dash.set_anchors_preset(Control.PRESET_FULL_RECT)
	dash.draw.connect(_draw_dash)
	win.add_child(dash)
	main.add_child(win)
	if args.has("--camera-fullscreen"):
		win.mode = Window.MODE_FULLSCREEN
	main.get_window().title = "F.E.L.I.X. MODEL  -  the match"


## One fullscreen window for people walking by: the six camera views and their numbers fill the screen, the 3D match runs
## in a corner, and a live training panel shows both models' progress (read from the training logs when they exist).
func _build_single(cl: CanvasLayer) -> void:
	cams_only = args.has("--cameras-only")
	TS = 1.94 if cams_only else 1.4
	if args.has("--cam-hz"):
		cam_period = 1.0 / maxf(float(args[args.find("--cam-hz") + 1]), 1.0)
	TW = Spec.W * TS
	TH = Spec.H * TS
	var w: Window = main.get_window()
	w.title = "F.E.L.I.X.  -  camera model + match"
	w.content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
	w.content_scale_size = Vector2i(1920, 1080)
	w.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_KEEP
	if OS.has_feature("movie"):   # Movie Maker records the window: exactly 1920x1080, not the screen's size
		w.mode = Window.MODE_WINDOWED
		w.size = Vector2i(1920, 1080)
	else:
		w.mode = Window.MODE_FULLSCREEN
	main.get_viewport().disable_3d = true          # the big window draws only the dashboard; the match is the small view
	hud.visible = false
	dash = Control.new()
	dash.position = Vector2.ZERO
	dash.size = Vector2(1920, 1080)
	dash.draw.connect(_draw_dash)
	cl.add_child(dash)
	if cams_only:
		return
	pip = SubViewportContainer.new()
	pip.stretch = true
	pip.position = Vector2(14, 814)
	pip.size = Vector2(462, 260)
	var sv := SubViewport.new()
	sv.size = Vector2i(924, 520)
	sv.world_3d = main.get_viewport().world_3d
	sv.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	var pc := Camera3D.new()
	pc.fov = 52.0
	pc.far = 60.0
	sv.add_child(pc)
	pip.add_child(sv)
	cl.add_child(pip)
	pc.look_at_from_position(Vector3(Rules.CENTER.x, 12.5, Rules.CENTER.y + 8.5), Vector3(Rules.CENTER.x, 0, Rules.CENTER.y), Vector3.UP)
	pc.current = true


func _load(p: String) -> Mlp:
	var m := Mlp.new()
	if p != "" and m.load_file(p) == "" and (m.sizes[-1] == FelixPilot.ACTION_SIZE or m.sizes[-1] == FelixPilot.BASE_ACTIONS) and m.sizes[0] <= FelixObs.OBS_SIZE:
		return m
	return null


func _newest(dir: String) -> String:
	var newest := ""
	var nt := 0
	for f in DirAccess.get_files_at(dir):
		if f.begins_with("frc_") and f.ends_with(".txt"):
			var t := FileAccess.get_modified_time(dir.path_join(f))
			if t > nt:
				nt = t
				newest = dir.path_join(f)
	return newest


func _new_match() -> void:
	core.reset(_seed)
	_seed += 1
	if args.has("--robot"):    # all six robots are copies of this robot (assets/robots/NAME.json)
		var rf := FileAccess.open("res://assets/robots/%s.json" % args[args.find("--robot") + 1], FileAccess.READ)
		if rf != null:
			var spec = JSON.parse_string(rf.get_as_text())
			for r in core.robots:
				r.apply_profile(spec)
	var p := _model_arg
	if p == "latest" or DirAccess.dir_exists_absolute(p):
		p = _newest(p if DirAccess.dir_exists_absolute(p) else ProjectSettings.globalize_path("res://").path_join("../felix/models"))
	model = _load(p)
	rival = null
	if _rival_arg != "" and model != null:
		var pool: Array = []
		for part in _rival_arg.split(",", false):
			var q := part.strip_edges()
			if DirAccess.dir_exists_absolute(q):
				for f in DirAccess.get_files_at(q):
					if f.ends_with(".txt"):
						pool.append(q.path_join(f))
			elif FileAccess.file_exists(q):
				pool.append(q)
		while rival == null and not pool.is_empty():
			var k := _rng.randi_range(0, pool.size() - 1)
			rival = _load(pool[k])
			pool.remove_at(k)
	obs = []
	pilots = []
	brains = []
	for i in 6:
		var fo := FelixObs.new()
		fo.reset(core, i)
		if live and fo.vision != null:
			fo.vision.live = true
		var pl := FelixPilot.new()
		pl.setup(core, i)
		fo.pilot = pl
		obs.append(fo)
		pilots.append(pl)
		var b := BotBrain.new()
		b.setup(core, i)
		brains.append(b)
	core.brains_ref = brains
	_decide = 0
	_restart = -1.0


func _run(m: Mlp, o: PackedFloat32Array) -> PackedFloat32Array:
	return m.forward(o.slice(0, m.sizes[0]))


func _physics_process(dt: float) -> void:
	if core.over:
		if _restart < 0.0:
			_restart = 6.0
		_restart -= dt
		if _restart <= 0.0:
			_new_match()
		return
	if paused:
		return
	var t0 := Time.get_ticks_usec()
	for k in speed:
		if model != null and _decide <= 0:
			var to := Time.get_ticks_usec()
			for i in 6:
				var m: Mlp = rival if rival != null and core.robots[i].alliance == "red" else model
				pilots[i].decide(_run(m, obs[i].observe(core)))
			perf.obs_ms = lerpf(perf.obs_ms, (Time.get_ticks_usec() - to) / 1000.0, 0.1)
			_decide = TICKS
		_decide -= 1
		var cmds: Array = []
		for i in 6:
			cmds.append(pilots[i].command(core, obs[i]) if model != null else brains[i].command(core))
		core.step(cmds)
		if core.over:
			break
	perf.step_ms = lerpf(perf.step_ms, (Time.get_ticks_usec() - t0) / 1000.0, 0.1)
	world.sync_state()
	if main.look_through >= 0:
		main.view_cam.global_transform = world.cameras[main.look_through].global_transform
		main.view_cam.fov = rad_to_deg(Spec.HFOV)


func _process(dt: float) -> void:
	perf.fps = lerpf(perf.fps, 1.0 / maxf(dt, 0.001), 0.1)
	# 1. a reply from the camera brain
	if link != null:
		var rep = link.poll()
		if rep != null:
			_apply_reply(rep)
	# 2. the camera schedule: ~10 frames per second of game time, rendered one frame, read back the next
	_cap_clock += dt * speed
	_cam_t += dt
	if _cap_state == 1:
		var rt := 0.0
		for vp in world.viewports:
			rt += RenderingServer.viewport_get_measured_render_time_cpu(vp.get_viewport_rid()) + RenderingServer.viewport_get_measured_render_time_gpu(vp.get_viewport_rid())
		perf.render_ms = lerpf(perf.render_ms, rt, 0.1)
		var t0 := Time.get_ticks_usec()
		var imgs: Array = []
		for vp in world.viewports:
			imgs.append(vp.get_texture().get_image())
		perf.read_ms = lerpf(perf.read_ms, (Time.get_ticks_usec() - t0) / 1000.0, 0.1)
		for i in 6:
			var im: Image = imgs[i]
			if im.get_format() != Image.FORMAT_RGB8:
				im.convert(Image.FORMAT_RGB8)
			textures[i].update(im)
		_cam_count += 1
		if _cam_t >= 1.0:
			perf.cam_hz = _cam_count / _cam_t
			_cam_count = 0
			_cam_t = 0.0
		if link != null and not link.busy:
			link.send_frames(imgs, _cap_cams, core.t)
		elif link == null:
			for i in 6:   # emulator mode: the dashboard still shows what the emulator "detected"
				tile_results[i] = obs[i].vision.last if obs[i].vision != null else {}
		for i in 6:
			tile_truth[i] = Labels.frame_truth(core, i)
			_tally(i)
		acc.frames += 1
		_cap_state = 0
	elif _cap_clock >= cam_period and not paused and not core.over:
		_cap_clock = 0.0
		_cap_cams = []
		for i in 6:
			var cp: Dictionary = Spec.pose(core.robots[i])
			_cap_cams.append({"robot": i, "cam": [cp.pos.x, cp.pos.y, cp.h, cp.yaw]})
		for vp in world.viewports:
			vp.render_target_update_mode = SubViewport.UPDATE_ONCE
		_cap_state = 1
	_update_hud()
	if stream != null:
		stream.broadcast(core)
	dash.queue_redraw()
	if args.has("--record"):
		# fixed-step recording (run with --fixed-fps 30): both windows, every frame, until the match is over
		RenderingServer.force_draw(false)
		var rd: String = args[args.find("--record") + 1]
		DirAccess.make_dir_recursive_absolute(rd)
		main.get_viewport().get_texture().get_image().save_png(rd.path_join("m%06d.png" % _rec_n))
		if win != null:
			win.get_texture().get_image().save_png(rd.path_join("c%06d.png" % _rec_n))
		_rec_n += 1
		var max_n := int(args[args.find("--record") + 2]) if args.size() > args.find("--record") + 2 else 1000000
		if core.over or _rec_n >= max_n:
			get_tree().quit()
	if args.has("--shot"):
		_shot_clock += dt
		var shot_at := float(args[args.find("--shot") + 2]) if args.size() > args.find("--shot") + 2 else 20.0
		if _shot_clock > shot_at:
			var d: String = args[args.find("--shot") + 1]
			DirAccess.make_dir_recursive_absolute(d)
			main.get_viewport().get_texture().get_image().save_png(d.path_join("match.png"))
			if win != null:
				win.get_texture().get_image().save_png(d.path_join("camera.png"))
			get_tree().quit()


func _apply_reply(rep: Dictionary) -> void:
	for k in rep.results.size():
		var res: Dictionary = rep.results[k]
		var i: int = res.robot
		var dets: Array = []
		for d in res.detections:
			d["fresh"] = false
			dets.append(d)
		var cp: Array = rep.cams[k].cam
		var cam := {"pos": Vector2(cp[0], cp[1]), "h": cp[2], "yaw": cp[3]}
		var result := {"t": rep.t, "detections": dets, "tags": res.tags, "botpose": res.botpose, "limelight": res.get("limelight", {})}
		tile_results[i] = result
		if obs[i].vision != null:
			obs[i].vision.inject(result, cam)
			obs[i].vision.sense(core)


func _unhandled_input(e: InputEvent) -> void:
	if e is InputEventKey and e.pressed and not e.echo:
		match e.keycode:
			KEY_P:
				paused = not paused
			KEY_R:
				_new_match()
			KEY_Q:
				selected = (selected + 1) % 6
			KEY_EQUAL, KEY_PLUS:
				speed = mini(speed * 2, 8)
			KEY_MINUS:
				speed = maxi(speed / 2, 1)


## Scores this camera's detections against the ground truth (box overlap > 0.3 = the same object).
func _tally(i: int) -> void:
	var res: Dictionary = tile_results[i] if tile_results[i] is Dictionary else {}
	if res.is_empty() or not res.has("detections"):
		return
	var truth: Array = tile_truth[i].objects
	var used := {}
	for d in res.detections:
		var best := -1
		var best_iou := 0.3
		var db: Array = [d.cx - d.w / 2.0, d.cy - d.h / 2.0, d.cx + d.w / 2.0, d.cy + d.h / 2.0]
		for k in truth.size():
			if used.has(k):
				continue
			var tb: Array = truth[k].box
			var iw := minf(db[2], tb[2]) - maxf(db[0], tb[0])
			var ih := minf(db[3], tb[3]) - maxf(db[1], tb[1])
			if iw <= 0.0 or ih <= 0.0:
				continue
			var inter: float = iw * ih
			var iou: float = inter / ((db[2] - db[0]) * (db[3] - db[1]) + (tb[2] - tb[0]) * (tb[3] - tb[1]) - inter)
			if iou > best_iou:
				best_iou = iou
				best = k
		if best >= 0:
			used[best] = true
			var tcls: int = truth[best].cls
			if (tcls == 0) == (d.cls == 0):
				acc.tp[tcls] += 1
				if tcls > 0:
					acc.team_n += 1
					if d.cls == tcls:
						acc.team_ok += 1
			else:
				acc.fp[d.cls] += 1
		else:
			acc.fp[d.cls] += 1
	for k in truth.size():
		if not used.has(k):
			acc.fn[truth[k].cls] += 1


## Percentile of an alliance score among the real 2026 alliance scores of one kind of event.
func _pct(cls: String, score: float) -> float:
	var q: Array = real_classes.get(cls, {}).get("quantiles", [])
	if q.is_empty():
		return -1.0
	var n := 0
	for v in q:
		if v <= score:
			n += 1
	return clampf((n - 1) * 1.0, 0.0, 100.0)


func _update_hud() -> void:
	var tl: float = core.time_left()
	var s := "F.E.L.I.X. MODEL     %d:%02d  %s     BLUE %d - %d RED     x%d\n" % [int(tl) / 60, int(tl) % 60, core.phase(), core.score.blue.total, core.score.red.total, speed]
	var tl2: float = Rules.MATCH_END - tl
	var proj_b: float = core.score.blue.total * Rules.MATCH_END / maxf(tl2, 1.0) if tl2 > 45.0 else float(core.score.blue.total)
	var proj_r: float = core.score.red.total * Rules.MATCH_END / maxf(tl2, 1.0) if tl2 > 45.0 else float(core.score.red.total)
	if not real_classes.is_empty() and tl2 > 30.0:
		s += "vs the real 2026 season (alliance totals%s): BLUE %d = top %.0f%% of all qualification matches, %.0f%% of worlds-division quals | RED %d = top %.0f%%, %.0f%%\n" % [
			" pace-projected" if tl2 > 45.0 else "", proj_b, 100.0 - _pct("All qualification matches", proj_b), 100.0 - _pct("World championship division qualifications", proj_b),
			proj_r, 100.0 - _pct("All qualification matches", proj_r), 100.0 - _pct("World championship division qualifications", proj_r)]
	s += "vision: %s     keys: 0 overview, 1-6 look through a camera, Q next robot in the dashboard, P pause, R new match, +/- speed" % ("live camera brain" if live else "emulator")
	hud.text = s


# ---------------------------------------------------------------------------------------------------------------------
# The "CAMERA MODEL" window
# ---------------------------------------------------------------------------------------------------------------------
var TS := 1.28                                  # tile scale (1.4 in the single fullscreen window)
var TW := Spec.W * 1.28
var TH := Spec.H * 1.28
var cams_only := false                          # --cameras-only (with --single): nothing but the six camera views, as large as the screen allows
var cam_period := 0.1                           # --cam-hz N: camera frames per second of game time (default 10)
var single := false                             # --single: ONE fullscreen window: cameras + a corner view of the 3D match
var pip: SubViewportContainer
var _train_txt := {}
var _train_clock := 99.0


func _t(at: Vector2, s: String, size := 14, c := Color.WHITE) -> void:
	dash.draw_string(_font, at, s, HORIZONTAL_ALIGNMENT_LEFT, -1, size, c)


func _draw_dash() -> void:
	dash.draw_rect(Rect2(Vector2.ZERO, Vector2(1920, 1080) if single else Vector2(1700, 900)), Color(0.07, 0.07, 0.09))
	if single and not cams_only:
		_draw_training_panel()
	_t(Vector2(14, 28), "CAMERA MODEL  -  six Limelight-style cameras, 320x240, %.0f deg wide, one per robot" % rad_to_deg(Spec.HFOV), 20)
	for i in 6:
		var col := i % 3
		var row := i / 3
		var o := Vector2(14 + col * (TW + 12), 44 + row * (TH + 44))
		_draw_tile(i, o)
	if not cams_only:
		_draw_side()


func _draw_tile(i: int, o: Vector2) -> void:
	var r = core.robots[i]
	var tc: Color = BLUE if r.alliance == "blue" else RED
	dash.draw_rect(Rect2(o - Vector2(2, 2), Vector2(TW + 4, TH + 4)), tc, false, 2.0 if i != selected else 4.0)
	dash.draw_texture_rect(textures[i], Rect2(o, Vector2(TW, TH)), false)
	var res: Dictionary = tile_results[i]
	var nb := 0
	var nr := 0
	if not res.is_empty():
		for d in res.detections:
			var x0: float = d.cx - d.w / 2.0
			var y0: float = d.cy - d.h / 2.0
			var c: Color = CLS_COL[d.cls]
			dash.draw_rect(Rect2(o + Vector2(x0, y0) * TS, Vector2(d.w, d.h) * TS), c, false, 1.5)
			if d.cls > 0:
				nr += 1
				var a: float = d.rel_heading
				var ctr := o + Vector2(d.cx, d.cy) * TS
				dash.draw_line(ctr, ctr + Vector2(sin(a), -0.0) * 22.0 * TS * 0.5 - Vector2(0, 0), Color.WHITE, 1.0)
				_t(o + Vector2(x0, y0 - 3) * TS, "%s %.1fm %+.0f°" % ["BLUE" if d.cls == 1 else "RED", d.range, rad_to_deg(a)], 12, c)
			else:
				nb += 1
		for t in res.tags:
			var pts := PackedVector2Array()
			for c in t.corners:
				pts.append(o + Vector2(c[0], c[1]) * TS)
			pts.append(pts[0])
			dash.draw_polyline(pts, Color(0.2, 1, 0.3), 2.0)
			_t(pts[0] + Vector2(2, -4), "tag %d" % t.id, 12, Color(0.3, 1, 0.4))
	var tr: Dictionary = tile_truth[i]
	var tb := 0
	var trb := 0
	if not tr.is_empty():
		for ob in tr.objects:
			if ob.cls == 0:
				tb += 1
			else:
				trb += 1
	_t(o + Vector2(4, 16), "%s %d  %s" % [r.alliance.to_upper(), r.number, FelixPilot.NAMES[pilots[i].behaviour] if model != null else "scripted"], 15, tc)
	var line := "robots %d/%d  balls %d/%d  tags %d" % [nr, trb, nb, tb, res.tags.size() if not res.is_empty() else 0]
	if not res.is_empty() and res.get("limelight", {}).has("tv"):
		var ll: Dictionary = res.limelight
		line += "    LL tv %d tx %+.1f ty %+.1f ta %.2f%% %s tid %d tl %.0fms" % [ll.tv, ll.tx, ll.ty, ll.ta, ll.tclass, ll.tid, ll.tl]
	_t(o + Vector2(0, TH + 15), line, 12)
	if not res.is_empty() and res.get("botpose") != null:
		var bp: Dictionary = res.botpose
		var err := Vector2(bp.x, bp.y).distance_to(r.pos)
		_t(o + Vector2(0, TH + 31), "botpose %.2f, %.2f  yaw %.0f°  (%d tags, %.1f px)  error %.2f m" % [bp.x, bp.y, rad_to_deg(bp.yaw), bp.tags, bp.reproj_px, err], 13, Color(0.5, 1, 0.55))
	elif not res.is_empty() and res.get("tags", []).size() > 0:
		_t(o + Vector2(0, TH + 31), "botpose: tags seen, solving...", 13, Color(0.7, 0.7, 0.7))
	else:
		_t(o + Vector2(0, TH + 31), "botpose: no tag in view (dead reckoning)", 13, Color(0.7, 0.7, 0.7))


## Reads the last numbers of both trainings from their logs (laptop paths relative to the project).
func _read_training() -> void:
	var base := ProjectSettings.globalize_path("res://")
	_train_txt = {"felix": "", "cam": ""}
	for name in ["frc_realism.csv"]:
		var f := FileAccess.open(base.path_join("../felix/logs/" + name), FileAccess.READ)
		if f == null:
			continue
		var lines := f.get_as_text().strip_edges().split("\n")
		if lines.size() < 2:
			continue
		var first := lines[1].split(",")
		var last := lines[lines.size() - 1].split(",")
		var margin := ""
		for k in range(lines.size() - 1, 0, -1):
			var c := lines[k].split(",")
			if c.size() > 9 and c[8] != "":
				margin = "  |  vs scripted drivers: +%.0f points, %.0f%% wins" % [float(c[8]), 100.0 * float(c[9])]
				break
		_train_txt.felix = "%s  generation %s   %.1f h of training   %.0f points per match (first generation %.0f)%s" % [
			"realistic field", last[0], float(last[1]) / 3600.0, float(last[6]), float(first[6]), margin]
		break
	var cf := FileAccess.open(base.path_join("../vision/camera.out"), FileAccess.READ)
	if cf != null:
		var ls := cf.get_as_text().split("\n")
		for k in range(ls.size() - 1, -1, -1):
			if ls[k].begins_with("epoch"):
				_train_txt.cam = ls[k].replace("held-out", "").replace("  ", " ")
				break


func _draw_training_panel() -> void:
	_train_clock += get_process_delta_time()
	if _train_clock > 20.0:
		_train_clock = 0.0
		_read_training()
	var x := 500.0
	var y := 838.0
	var tl: float = core.time_left()
	var pb: float = core.score.blue.total
	var pr: float = core.score.red.total
	_t(Vector2(x, y), "THE MATCH   %d:%02d  %s     BLUE %d - %d RED" % [int(tl) / 60, int(tl) % 60, core.phase(), pb, pr], 26, Color(1, 0.9, 0.4))
	y += 30
	if not real_classes.is_empty():
		var top: float = 100.0 - _pct("All qualification matches", maxf(pb, pr))
		_t(Vector2(x, y), "leading alliance = top %.0f%% of all real 2026 qualification matches, top %.0f%% at the world championship divisions" % [top, 100.0 - _pct("World championship division qualifications", maxf(pb, pr))], 17)
	y += 38
	if _train_txt.get("felix", "") != "" or _train_txt.get("cam", "") != "":   # no training logs here (a recording): no panel
		_t(Vector2(x, y), "LIVE TRAINING ON THIS LAPTOP", 22, Color(0.5, 1, 0.55))
		y += 28
		_t(Vector2(x, y), "F.E.L.I.X. (drives from camera numbers):  " + (_train_txt.get("felix", "") if _train_txt.get("felix", "") != "" else "log not found on this machine"), 16)
		y += 24
		_t(Vector2(x, y), "Camera model:  " + (_train_txt.get("cam", "") if _train_txt.get("cam", "") != "" else "log not found on this machine"), 16)
		y += 24
	_t(Vector2(x, y), "%.0f fps   cameras %.1f Hz   detection F1 live: ball %.2f  robot %.2f" % [perf.fps, perf.cam_hz, _f1(0), (_f1(1) + _f1(2)) / 2.0], 16, Color(0.75, 0.75, 0.8))


func _f1(c: int) -> float:
	var tp: int = acc.tp[c]
	var p := float(tp) / maxf(tp + acc.fp[c], 1)
	var r := float(tp) / maxf(tp + acc.fn[c], 1)
	return 2.0 * p * r / maxf(p + r, 0.001)


func _draw_side() -> void:
	var x := 14 + 3 * (TW + 12) + 6
	var y := 44.0
	_t(Vector2(x, y), "SPEED (ms per step)", 16, Color(1, 0.9, 0.4))
	y += 22
	var rows: Array = [["render 6 cameras", perf.render_ms], ["read back 6 frames", perf.read_ms], ["game + FELIX step", perf.step_ms], ["FELIX observe + net x6", perf.obs_ms]]
	if link != null:
		rows.append_array([["camera brain (net + tags)", link.stats.brain_ms], ["  of it: the network", link.stats.infer_ms], ["round trip, frames to numbers", link.stats.rtt_ms]])
	for rw in rows:
		_t(Vector2(x, y), "%-30s %6.1f" % [rw[0], rw[1]], 14)
		y += 19
	_t(Vector2(x, y), "window %.0f fps   cameras %.1f Hz" % [perf.fps, perf.cam_hz], 14)
	y += 24
	_t(Vector2(x, y), "LIVE ACCURACY vs ground truth (%d frames x 6 cameras)" % acc.frames, 14, Color(1, 0.9, 0.4))
	y += 19
	for c in 3:
		var tp: int = acc.tp[c]
		var prec := float(tp) / maxf(tp + acc.fp[c], 1)
		var rec := float(tp) / maxf(tp + acc.fn[c], 1)
		_t(Vector2(x, y), "%-11s precision %3.0f%%  recall %3.0f%%  F1 %.2f" % [Labels.CLASSES[c], prec * 100.0, rec * 100.0, 2.0 * prec * rec / maxf(prec + rec, 0.001)], 13)
		y += 17
	_t(Vector2(x, y), "robot team right: %.0f%% (%d)" % [100.0 * acc.team_ok / maxf(acc.team_n, 1), acc.team_n], 13)
	y += 26
	var r = core.robots[selected]
	_t(Vector2(x, y), "TRACKS seen by %s %d (Q = next)" % [r.alliance.to_upper(), r.number], 16, Color(1, 0.9, 0.4))
	y += 22
	var vis = obs[selected].vision
	if vis != null:
		var ests: Array = vis.model.estimates(core.t)
		_t(Vector2(x, y), "id team   x      y     speed  seen  sigma", 12, Color(0.7, 0.7, 0.7))
		y += 17
		for e in ests:
			var c: Color = BLUE if e.team == "blue" else RED
			_t(Vector2(x, y), "%2d %-5s %5.1f %5.1f  %4.1f  %s  %.1fm" % [e.id, e.team, e.pos.x, e.pos.y, e.vel.length(), "now " if e.seen else "%.1fs" % e.age, e.sigma], 13, c)
			y += 17
		y += 8
		_t(Vector2(x, y), "robots it cannot see are still tracked and", 12, Color(0.7, 0.7, 0.7))
		y += 15
		_t(Vector2(x, y), "predicted (white dots on the map, +0.5..2 s)", 12, Color(0.7, 0.7, 0.7))
		y += 24
		_draw_map(Vector2(x, y), 400.0, ests)
		y += 400.0 * Rules.FIELD_WIDTH / Rules.FIELD_LENGTH + 14
		_t(Vector2(x, y), "balls in view: %d   tags in view: %d" % [vis.model.balls.size(), vis.last.tags.size() if not vis.last.is_empty() else 0], 13)


## Top-down map of what the selected robot believes (tracks, predicted paths) next to the truth (hollow rings).
func _draw_map(o: Vector2, w: float, ests: Array) -> void:
	var s := w / Rules.FIELD_LENGTH
	var h := Rules.FIELD_WIDTH * s
	dash.draw_rect(Rect2(o, Vector2(w, h)), Color(0.16, 0.16, 0.19))
	for rc in core.field.solids:
		dash.draw_rect(Rect2(o + rc.position * s, rc.size * s), Color(0.3, 0.3, 0.36))
	var me = core.robots[selected]
	var cam: Dictionary = Spec.pose(me)
	# the camera's view cone
	var half := Spec.HFOV / 2.0
	var p0: Vector2 = o + cam.pos * s
	for sign in [-1.0, 1.0]:
		var a: float = cam.yaw + sign * half
		dash.draw_line(p0, p0 + Vector2(cos(a), sin(a)) * Spec.BALL_RANGE * s, Color(0.4, 0.8, 0.4, 0.6), 1.0)
	for r in core.robots:
		var c: Color = BLUE if r.alliance == "blue" else RED
		dash.draw_arc(o + r.pos * s, 0.43 * s, 0, TAU, 14, c.darkened(0.2), 1.0)
		if r == me:
			dash.draw_circle(o + r.pos * s, 0.43 * s, c)
	for e in ests:
		var c2: Color = BLUE if e.team == "blue" else RED
		dash.draw_circle(o + e.pos * s, 0.35 * s, c2 if e.seen else c2.darkened(0.4))
		dash.draw_line(o + e.pos * s, o + (e.pos + Vector2(cos(e.heading), sin(e.heading)) * 0.8) * s, Color.WHITE, 2.0)
		var prev: Vector2 = e.pos
		for p in e.preds:
			dash.draw_line(o + prev * s, o + p * s, Color(1, 1, 1, 0.5), 1.0)
			dash.draw_circle(o + p * s, 2.0, Color.WHITE)
			prev = p
		if not e.seen:
			dash.draw_arc(o + e.pos * s, e.sigma * s, 0, TAU, 20, Color(1, 1, 1, 0.35), 1.0)
	for b in obs[selected].vision.model.balls:
		dash.draw_circle(o + b.pos * s, 2.0, Color(1, 0.9, 0.2))
