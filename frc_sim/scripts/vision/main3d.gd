## The 3D REBUILT game. Run it with:  godot --path frc_sim res://scenes/main3d.tscn -- <options>
##   (no options)        watch a scripted match from above; keys 1-6 = look through that robot's camera, 0 = overview
##   --model PATH        F.E.L.I.X. drives all six robots (like main.gd)
##   --capture N --out DIR [--seed S]   make N camera frames with ground-truth labels for the camera model
##   --camera-profile F  every camera is the one in JSON file F (camera_spec.load_profile); capture also randomises lighting
##   --v2                capture for camera model v2: random common items (5 shapes, any colour and size) are scattered too,
##                       labels from labels_v2.gd (shape + colour + size); lighting is randomised
##   --random-mount      capture: every 4 shots all cameras move to a new random mount (front or back, 0.25-0.7 m high,
##                       30 deg up to 15 deg down), so the camera model works on any robot's cameras (same lens)
##   --bench             time the six cameras (render + read back) at the current resolution and quit
extends Node3D

const Rules = preload("res://scripts/rules.gd")
const GameCore = preload("res://scripts/game_core.gd")
const BotBrain = preload("res://scripts/bot_brain.gd")
const Field3D = preload("res://scripts/vision/field_3d.gd")
const Labels = preload("res://scripts/vision/labels.gd")
const LabelsV2 = preload("res://scripts/vision/labels_v2.gd")
const Spec = preload("res://scripts/vision/camera_spec.gd")
const Field = preload("res://scripts/field.gd")

var core := GameCore.new()
var world: Field3D
var brains: Array = []
var args: Array
var seed_ := 1
var view_cam: Camera3D
var look_through := -1
var rng := RandomNumberGenerator.new()
var items: Array = []                    # camera v2 items in the field now (labels_v2.gd format)


func _ready() -> void:
	args = OS.get_cmdline_user_args()
	if args.has("--seed"):
		seed_ = int(args[args.find("--seed") + 1])
	rng.seed = seed_
	if args.has("--camera-profile") and not Spec.load_profile(args[args.find("--camera-profile") + 1]):
		get_tree().quit(1)
		return
	_new_match()
	world = Field3D.new()
	add_child(world)
	world.build(core, true)
	view_cam = Camera3D.new()
	view_cam.fov = 60.0
	view_cam.far = 60.0
	add_child(view_cam)
	_overview()
	view_cam.current = true
	if args.has("--viewer"):
		_run_viewer(args[args.find("--viewer") + 1])
		return
	if args.has("--demo"):
		var Demo = load("res://scripts/vision/demo3d.gd")
		var demo = Demo.new()
		add_child(demo)
		demo.start(self, core, world, args)
		set_physics_process(false)
		return
	if args.has("--bench"):
		await _bench()
		get_tree().quit()
	elif args.has("--capture"):
		await _capture(int(args[args.find("--capture") + 1]), args[args.find("--out") + 1])
		get_tree().quit()


## --viewer HOST:PORT: shows the match another instance plays (--demo --stream-port) from above; no simulation here.
var _viewer_stream = null
var _viewer_hud: Label


func _run_viewer(addr: String) -> void:
	set_physics_process(false)
	var parts := addr.split(":")
	_viewer_stream = load("res://scripts/vision/state_stream.gd").new()
	_viewer_stream.connect_to(parts[0], int(parts[1]) if parts.size() > 1 else 9400)
	var cl := CanvasLayer.new()
	add_child(cl)
	_viewer_hud = Label.new()
	_viewer_hud.position = Vector2(14, 10)
	_viewer_hud.add_theme_font_size_override("font_size", 22)
	_viewer_hud.add_theme_color_override("font_outline_color", Color.BLACK)
	_viewer_hud.add_theme_constant_override("outline_size", 6)
	cl.add_child(_viewer_hud)
	_viewer_hud.text = "connecting to %s ..." % addr
	get_window().title = "F.E.L.I.X. MODEL  -  the same match (viewer)"
	set_process(true)


func _process(_d: float) -> void:
	if _viewer_stream == null:
		return
	if _viewer_stream.receive(core):
		world.sync_state()
		var tl: float = core.time_left()
		_viewer_hud.text = "SAME MATCH AS THE WINDOWS CAMERA DEMO     %d:%02d  %s     BLUE %d - %d RED" % [int(tl) / 60, int(tl) % 60, core.phase(), core.score.blue.total, core.score.red.total]


func _new_match() -> void:
	core.reset(seed_)
	brains = []
	for i in core.robots.size():
		var b := BotBrain.new()
		b.setup(core, i)
		brains.append(b)
	core.brains_ref = brains


func _overview() -> void:
	view_cam.look_at_from_position(Vector3(Rules.CENTER.x, 11.5, Rules.CENTER.y + 7.5), Vector3(Rules.CENTER.x, 0, Rules.CENTER.y), Vector3.UP)


func _unhandled_input(e: InputEvent) -> void:
	if e is InputEventKey and e.pressed and not e.echo and e.keycode >= KEY_0 and e.keycode <= KEY_6:
		look_through = e.keycode - KEY_1
		if look_through < 0:
			_overview()


func _physics_process(_d: float) -> void:
	if args.has("--capture") or args.has("--bench"):
		return
	var cmds: Array = []
	for i in core.robots.size():
		cmds.append(brains[i].command(core))
	core.step(cmds)
	if core.over:
		seed_ += 1
		_new_match()
	world.sync_state()
	if look_through >= 0:
		view_cam.global_transform = world.cameras[look_through].global_transform
		view_cam.fov = rad_to_deg(Spec.HFOV)


func _step(n: int) -> void:
	for k in n:
		var cmds: Array = []
		for i in core.robots.size():
			cmds.append(brains[i].command(core))
		core.step(cmds)
		if core.over:
			seed_ += 1
			_new_match()


## Puts the robots at random free spots, facing random ways, moving: the scripted drivers cluster, this spreads the views.
func _scatter() -> void:
	for r in core.robots:
		for tries in 20:
			var p := Vector2(rng.randf_range(0.6, Rules.FIELD_LENGTH - 0.6), rng.randf_range(0.6, Rules.FIELD_WIDTH - 0.6))
			var res: Array = Field.push_out(p, r.radius(), core.field.robot_obstacles(r.height))
			var ok := true
			for q in core.robots:
				if q != r and q.pos.distance_to(res[0]) < 1.0:
					ok = false
			if ok:
				r.pos = res[0]
				break
		r.heading = rng.randf_range(-PI, PI)
		r.vel = Vector2.from_angle(rng.randf_range(-PI, PI)) * rng.randf_range(0.0, 3.5)


## Camera v2: 6-20 random items, most of them in front of some robot's camera (so frames show them), the rest anywhere.
## Sizes cover FRC game pieces (balls 0.15-0.25 m, cones, cubes, rings, pipes) and other objects; colours are any hue,
## plus greys / whites / blacks. Items sit on the floor, outside field structures.
const ITEM_SIZES := [Vector2(0.08, 0.45), Vector2(0.15, 0.4), Vector2(0.12, 0.45), Vector2(0.2, 0.45), Vector2(0.25, 1.0)]


func _scatter_items() -> void:
	items = []
	var obst: Array[Rect2] = core.field.robot_obstacles(0.1)
	for k in rng.randi_range(6, 20):
		var shape := rng.randi_range(0, 4)
		var size := rng.randf_range(ITEM_SIZES[shape].x, ITEM_SIZES[shape].y)
		var p: Vector2
		if rng.randf() < 0.75:
			var cam := Spec.pose(core.robots[rng.randi_range(0, core.robots.size() - 1)])   # in that camera's view
			p = cam.pos + Vector2.from_angle(cam.yaw + rng.randf_range(-0.45, 0.45)) * rng.randf_range(0.5, 6.0)
		else:
			p = Vector2(rng.randf_range(0.3, Rules.FIELD_LENGTH - 0.3), rng.randf_range(0.3, Rules.FIELD_WIDTH - 0.3))
		p = Field.push_out(p, size * 0.6, obst)[0]
		if p.x < 0.2 or p.y < 0.2 or p.x > Rules.FIELD_LENGTH - 0.2 or p.y > Rules.FIELD_WIDTH - 0.2:
			continue
		var col: Color
		if rng.randf() < 0.2:
			col = Color.from_hsv(0.0, rng.randf_range(0.0, 0.12), rng.randf_range(0.1, 0.95))   # grey, white, black
		else:
			col = Color.from_hsv(rng.randf(), rng.randf_range(0.35, 1.0), rng.randf_range(0.35, 1.0))
		items.append({"shape": shape, "pos": p, "z": 0.0, "size": size, "color": col, "yaw": rng.randf_range(-PI, PI)})


## Items a robot drove onto are moved out of the picture (robots do not push items in the simulation).
func _items_clear_of_robots() -> Array:
	var out: Array = []
	for it in items:
		var ok := true
		for r in core.robots:
			if r.pos.distance_to(it.pos) < r.radius() + it.size * 0.6:
				ok = false
		if ok:
			out.append(it)
	return out


func _render_cameras() -> Array:
	# The laptop's software renderer (Basic Render Driver, D3D12) hands back the PREVIOUS picture after one draw: draw twice there.
	# macOS too since Godot 4.7: without waiting for the draw to finish, the read-back is empty (frames of floor only).
	for k in 2:
		for vp in world.viewports:
			vp.render_target_update_mode = SubViewport.UPDATE_ONCE
		RenderingServer.force_draw(false)      # draw now, whether or not the (hidden) window is being presented
		await RenderingServer.frame_post_draw
	var imgs: Array = []
	for vp in world.viewports:
		imgs.append(vp.get_texture().get_image())
	return imgs


var _blank_run := 0


## A frame with (almost) no contrast shows nothing: the camera did not render. Such frames must not be used with their labels.
func _is_blank(img: Image) -> bool:
	var lo := 255.0
	var hi := 0.0
	for k in 64:
		var c := img.get_pixel((k * 37) % img.get_width(), (k * 91) % img.get_height())
		var v := (c.r + c.g + c.b) / 3.0 * 255.0
		lo = minf(lo, v)
		hi = maxf(hi, v)
	return hi - lo < 6.0


func _capture(n: int, out: String) -> void:
	var v2: bool = args.has("--v2")
	DirAccess.make_dir_recursive_absolute(out)
	var f := FileAccess.open(out.path_join("labels.jsonl"), FileAccess.WRITE)
	var done := 0
	var shot := 0
	while done < n:
		if shot % 4 == 0:
			_scatter()
			if args.has("--camera-profile") or v2:
				world.randomize_lighting(rng)
			if v2:
				_scatter_items()
			if args.has("--random-mount"):
				var back := rng.randf() < 0.5
				Spec.use({"mount_forward": rng.randf_range(0.25, 0.42) * (-1.0 if back else 1.0),
					"mount_side": rng.randf_range(-0.15, 0.15), "mount_yaw_deg": 180.0 if back else 0.0,
					"mount_height": rng.randf_range(0.25, 0.7), "pitch_deg": rng.randf_range(-30.0, 15.0)})
			_step(rng.randi_range(5, 60))   # let velocities and balls move, drivers react
		else:
			_step(rng.randi_range(10, 40))
		shot += 1
		world.sync_state()
		var shown: Array = _items_clear_of_robots() if v2 else []
		if v2:
			world.set_items(shown, rng)
		var imgs: Array = await _render_cameras()
		for i in imgs.size():
			var tr: Dictionary = LabelsV2.frame_truth(core, i, shown) if v2 else Labels.frame_truth(core, i)
			if tr.objects.is_empty() and tr.tags.is_empty() and rng.randf() > 0.1:
				continue
			if _is_blank(imgs[i]):
				_blank_run += 1
				if _blank_run >= 60:
					printerr("capture: the cameras render nothing (a hidden window?) - stopping; no frame without a picture was saved")
					f.close()
					return
				continue
			_blank_run = 0
			var name := "s%d_%06d_%d.png" % [seed_, done, i]
			imgs[i].save_png(out.path_join(name))
			var cam := Spec.pose(core.robots[i])
			# scene: frames between two scatters (same robots, light and mounts) are near-copies; camnet holds out whole scenes
			f.store_line(JSON.stringify({"file": name, "scene": (shot - 1) / 4, "robot": i, "t": core.t, "cam": [cam.pos.x, cam.pos.y, cam.h, cam.yaw],
				"objects": tr.objects, "tags": tr.tags}))
			done += 1
			if done >= n:
				break
		if done % 600 < 6:
			print("captured ", done, "/", n)
	f.close()


func _bench() -> void:
	_step(100)
	world.sync_state()
	var t_render := 0.0
	var t_read := 0.0
	var n := 60
	for k in n:
		world.sync_state()
		var t0 := Time.get_ticks_usec()
		for vp in world.viewports:
			vp.render_target_update_mode = SubViewport.UPDATE_ONCE
		RenderingServer.force_draw(false)
		var t1 := Time.get_ticks_usec()
		for vp in world.viewports:
			vp.get_texture().get_image()
		var t2 := Time.get_ticks_usec()
		t_render += t1 - t0
		t_read += t2 - t1
	print("BENCH %dx%d, 6 cameras: render %.1f ms/frame, read back %.1f ms/frame (%.1f ms per camera in all)" % [Spec.W, Spec.H, t_render / n / 1000.0, t_read / n / 1000.0, (t_render + t_read) / n / 6000.0])
