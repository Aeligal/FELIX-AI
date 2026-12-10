## The REBUILT field and its robots as a real 3D scene (Godot X = field x, Y = up, Z = field y), built from the same
## Rules / Field numbers as the 2D game and moved every frame from a GameCore. Six Limelight-style cameras (one per
## robot, camera_spec.gd) look at it through SubViewports, so a camera image is a real render.
## Tag layout is APPROXIMATE (the manual's drawing is not in the text): 12 tags per alliance (8 on the HUB, 2 on the
## TOWER, 2 on the OUTPOST), ids 1-12 blue and 13-24 red, 6.5 in squares, texture res://../vision/assets/tags.
extends Node3D

const Rules = preload("res://scripts/rules.gd")
const Piece = preload("res://scripts/piece.gd")
const Fuel = preload("res://scripts/fuel.gd")
const Spec = preload("res://scripts/vision/camera_spec.gd")
const TagLayout = preload("res://scripts/vision/tag_layout.gd")

const BLUE := Color(0.1, 0.3, 0.95)
const RED := Color(0.9, 0.12, 0.12)
const TAG_DIR := "res://assets/tags/"

var core
var robots_3d: Array = []
var viewports: Array = []                # SubViewport per robot
var cameras: Array = []                  # Camera3D per robot
var tags: Array = []                     # {id, pos: Vector3 (x, y, h), normal: Vector3, corners: Array[Vector3]}
var _fuel_mm: MultiMesh
var _hub_mats := {}
var _unseen := Transform3D(Basis(), Vector3(0, -50, 0))
var light_env: Environment
var sun: DirectionalLight3D


func _v3(p: Vector2, h := 0.0) -> Vector3:
	return Vector3(p.x, h, p.y)


func _mat(c: Color, rough := 0.85, emit := 0.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.roughness = rough
	if emit > 0.0:
		m.emission_enabled = true
		m.emission = c
		m.emission_energy_multiplier = emit
	return m


func _box(size: Vector3, at: Vector3, m: Material, parent: Node = self) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.material_override = m
	mi.position = at
	parent.add_child(mi)
	return mi


func _rect_box(r: Rect2, h0: float, h1: float, m: Material) -> MeshInstance3D:
	return _box(Vector3(r.size.x, h1 - h0, r.size.y), _v3(r.get_center(), (h0 + h1) / 2.0), m)


func build(game_core, with_cameras := true) -> void:
	core = game_core
	var env := WorldEnvironment.new()
	var e := Environment.new()
	light_env = e
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color(0.05, 0.05, 0.07)
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color(0.75, 0.75, 0.8)
	e.ambient_light_energy = 0.8
	env.environment = e
	add_child(env)
	sun = DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-60, 30, 0)
	sun.light_energy = 0.7
	add_child(sun)
	var f = core.field
	# Carpet, zone tints, lines.
	_box(Vector3(Rules.FIELD_LENGTH, 0.02, Rules.FIELD_WIDTH), _v3(Rules.CENTER, -0.01), _mat(Color(0.30, 0.30, 0.33), 1.0))
	_box(Vector3(Rules.ALLIANCE_ZONE_DEPTH, 0.004, Rules.FIELD_WIDTH), Vector3(Rules.ALLIANCE_ZONE_DEPTH / 2.0, 0.002, Rules.FIELD_WIDTH / 2.0),
		_mat(Color(0.30, 0.30, 0.33).lerp(BLUE, 0.22), 1.0))
	_box(Vector3(Rules.ALLIANCE_ZONE_DEPTH, 0.004, Rules.FIELD_WIDTH), Vector3(Rules.FIELD_LENGTH - Rules.ALLIANCE_ZONE_DEPTH / 2.0, 0.002, Rules.FIELD_WIDTH / 2.0),
		_mat(Color(0.30, 0.30, 0.33).lerp(RED, 0.22), 1.0))
	var white := _mat(Color(0.9, 0.9, 0.9), 1.0)
	_box(Vector3(0.06, 0.006, Rules.FIELD_WIDTH), Vector3(Rules.CENTER.x, 0.004, Rules.FIELD_WIDTH / 2.0), white)
	# Perimeter: alliance walls (tall, dark) and guardrails (low).
	var wall := _mat(Color(0.16, 0.17, 0.2))
	_box(Vector3(0.1, 1.8, Rules.FIELD_WIDTH), Vector3(-0.05, 0.9, Rules.FIELD_WIDTH / 2.0), wall)
	_box(Vector3(0.1, 1.8, Rules.FIELD_WIDTH), Vector3(Rules.FIELD_LENGTH + 0.05, 0.9, Rules.FIELD_WIDTH / 2.0), wall)
	var rail := _mat(Color(0.55, 0.57, 0.6))
	_box(Vector3(Rules.FIELD_LENGTH, 0.5, 0.1), Vector3(Rules.CENTER.x, 0.25, -0.05), rail)
	_box(Vector3(Rules.FIELD_LENGTH, 0.5, 0.1), Vector3(Rules.CENTER.x, 0.25, Rules.FIELD_WIDTH + 0.05), rail)
	# Static elements.
	for b in f.bumps:
		_rect_box(b, 0.0, 6.5 * Rules.IN, _mat(Color(0.42, 0.33, 0.22)))
	var solid := _mat(Color(0.22, 0.22, 0.26))
	for s in f.solids:
		var is_hub := false
		for a in ["blue", "red"]:
			if s == f.hubs[a] or s == f.towers[a]:
				is_hub = true
		if not is_hub:
			_rect_box(s, 0.0, 1.2, solid)          # TRENCH legs
	for a in f.trench_arms:
		_rect_box(a, Rules.TRENCH_CLEAR_HEIGHT, Rules.TRENCH_CLEAR_HEIGHT + 0.12, solid)
	for a in ["blue", "red"]:
		var col: Color = BLUE if a == "blue" else RED
		var hub: Rect2 = f.hubs[a]
		var hm := _mat(col.darkened(0.55), 0.7)
		_hub_mats[a] = hm
		_rect_box(hub, 0.0, Rules.HUB_OPENING_HEIGHT, hm)
		_box(Vector3(Rules.HUB_OPENING_RADIUS * 2.0, 0.05, Rules.HUB_OPENING_RADIUS * 2.0), _v3(hub.get_center(), Rules.HUB_OPENING_HEIGHT + 0.025), _mat(Color(0.02, 0.02, 0.02)))
		var tw: Rect2 = f.towers[a]
		_rect_box(tw, 0.0, 0.05, _mat(col.darkened(0.3)))
		var post := _mat(col.darkened(0.2))
		var sgn := Rules.side(a)
		for corner in [Vector2(tw.position.x, tw.position.y), Vector2(tw.position.x, tw.end.y), Vector2(tw.end.x, tw.position.y), Vector2(tw.end.x, tw.end.y)]:
			_box(Vector3(0.06, 1.6, 0.06), _v3(corner, 0.8), post)
		for h in Rules.RUNG_HEIGHTS:
			_box(Vector3(tw.size.x, 0.04, 0.04), _v3(Vector2(tw.position.x + (tw.size.x if false else 0.0) + tw.size.x / 2.0, tw.get_center().y), h), _mat(Color(0.85, 0.85, 0.2)))
		var dp: Rect2 = f.depots[a]
		_rect_box(dp, 0.0, 0.08, _mat(col.darkened(0.2)))
		var op: Rect2 = f.outposts[a]
		_box(Vector3(0.8, 1.1, 1.1), _v3(Vector2(0.4 if a == "blue" else Rules.FIELD_LENGTH - 0.4, op.get_center().y + 0.25), 0.55), _mat(col.darkened(0.4)))
	_add_tags()
	# FUEL: one MultiMesh for all 504.
	var sm := SphereMesh.new()
	sm.radius = Piece.RADIUS
	sm.height = Piece.DIAMETER
	sm.radial_segments = 10
	sm.rings = 5
	_fuel_mm = MultiMesh.new()
	_fuel_mm.transform_format = MultiMesh.TRANSFORM_3D
	_fuel_mm.mesh = sm
	_fuel_mm.instance_count = core.fuel.n
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = _fuel_mm
	mmi.material_override = _mat(Color(1.0, 0.85, 0.05), 0.6, 0.35)
	add_child(mmi)
	# Robots.
	for r in core.robots:
		robots_3d.append(_make_robot(r, robots_3d.size()))
	if with_cameras:
		for r in core.robots:
			_make_camera()
	sync_state()


func _make_robot(r, idx: int) -> Node3D:
	var n := Node3D.new()
	var col: Color = BLUE if r.alliance == "blue" else RED
	var s: float = r.half_size * 2.0
	_box(Vector3(s, 0.14, s), Vector3(0, 0.12, 0), _mat(col, 0.5), n)                              # bumpers
	_box(Vector3(s * 0.82, 0.30, s * 0.82), Vector3(0, 0.22, 0), _mat(Color(0.12, 0.12, 0.14)), n)  # chassis
	_box(Vector3(s * 0.22, r.height - 0.2, s * 0.6), Vector3(-s * 0.28, 0.2 + (r.height - 0.2) / 2.0, 0), _mat(Color(0.55, 0.57, 0.62)), n)   # shooter tower at the rear
	_box(Vector3(0.1, 0.12, s * 0.6), Vector3(s * 0.5 + 0.02, 0.22, 0), _mat(Color(0.2, 0.95, 0.35), 0.5, 0.5), n)    # intake bar (front): green
	_box(Vector3(0.05, 0.08, 0.05), Vector3(s * 0.2, r.height + 0.04, 0), _mat(Color(1, 1, 1)), n)
	for c in n.get_children():
		c.layers = 1 << (idx + 1)    # its own render layer: its own camera leaves it out (it sits inside the robot's frame)
	add_child(n)
	return n


func _make_camera() -> void:
	var vp := SubViewport.new()
	vp.size = Vector2i(Spec.W, Spec.H)
	vp.own_world_3d = false
	vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	vp.msaa_3d = Viewport.MSAA_DISABLED
	var cam := Camera3D.new()
	cam.cull_mask = 0xFFFFF & ~(1 << (cameras.size() + 1))
	cam.keep_aspect = Camera3D.KEEP_WIDTH
	cam.fov = rad_to_deg(Spec.HFOV)
	cam.near = 0.05
	cam.far = 30.0
	vp.add_child(cam)
	add_child(vp)
	RenderingServer.viewport_set_measure_render_time(vp.get_viewport_rid(), true)
	viewports.append(vp)
	cameras.append(cam)


## Tags from tag_layout.gd as textured quads.
func _add_tags() -> void:
	for t in TagLayout.tags(core.field):
		_tag(t)
		tags.append(t)


func _tag(t: Dictionary) -> void:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	var img := Image.load_from_file(ProjectSettings.globalize_path(TAG_DIR + "tag36h11_%d.png" % t.id))
	if img != null:
		m.albedo_texture = ImageTexture.create_from_image(img)
	var q := MeshInstance3D.new()
	var qm := QuadMesh.new()
	qm.size = Vector2.ONE * TagLayout.SIZE * 10.0 / 8.0   # the picture: 8 cells of tag (6.5 in) + a 1-cell white border each side
	q.mesh = qm
	q.material_override = m
	q.position = Vector3(t.pos.x, t.pos.z, t.pos.y)
	q.rotation.y = atan2(t.normal.x, t.normal.y)
	add_child(q)


## Random venue lighting (training a team camera): gyms and pits are darker, brighter or tinted compared with the default.
func randomize_lighting(rng: RandomNumberGenerator) -> void:
	light_env.ambient_light_energy = rng.randf_range(0.35, 1.3)
	light_env.ambient_light_color = Color(0.75, 0.75, 0.8).lerp(Color(rng.randf_range(0.6, 1.0), rng.randf_range(0.6, 1.0), rng.randf_range(0.6, 1.0)), 0.4)
	sun.light_energy = rng.randf_range(0.2, 1.4)
	sun.rotation_degrees = Vector3(rng.randf_range(-85, -30), rng.randf_range(-180, 180), 0)


## Camera v2 items (labels_v2.gd format): one mesh per item, replacing the previous set. Finish (roughness, metal) is random
## per item from `rng`; colour, size, place and yaw come from the item itself, so pictures and labels agree.
var _items_root: Node3D


func set_items(items: Array, rng: RandomNumberGenerator) -> void:
	if _items_root != null:
		_items_root.free()
	_items_root = Node3D.new()
	add_child(_items_root)
	for it in items:
		var s: float = it.size
		var mi := MeshInstance3D.new()
		var lift := 0.0                      # mesh centre above the item's bottom
		match int(it.shape):
			0:
				var m := SphereMesh.new()
				m.radius = s / 2.0
				m.height = s
				mi.mesh = m
				lift = s / 2.0
			1:
				var m := CylinderMesh.new()
				m.top_radius = 0.0
				m.bottom_radius = s / 2.0
				m.height = 1.2 * s
				mi.mesh = m
				lift = 0.6 * s
			2:
				var m := BoxMesh.new()
				m.size = Vector3(s, s, s)
				mi.mesh = m
				lift = s / 2.0
			3:
				var m := TorusMesh.new()
				m.outer_radius = s / 2.0
				m.inner_radius = 0.3 * s     # tube 0.2 s thick, lying flat
				mi.mesh = m
				lift = 0.1 * s
			4:
				var m := CylinderMesh.new()
				m.top_radius = 0.18 * s
				m.bottom_radius = 0.18 * s
				m.height = s
				mi.mesh = m
				lift = 0.18 * s
		var mat := _mat(it.color, rng.randf_range(0.25, 0.95))
		mat.metallic = rng.randf_range(0.0, 0.5) if rng.randf() < 0.3 else 0.0
		mi.material_override = mat
		mi.position = Vector3(it.pos.x, it.z + lift, it.pos.y)
		mi.rotation.y = -it.yaw
		if int(it.shape) == 4:
			mi.rotate_object_local(Vector3.FORWARD, PI / 2.0)   # cylinder axis (Y) -> lying along the item's yaw
		_items_root.add_child(mi)


## Moves everything to the state of the core.
func sync_state() -> void:
	for i in core.robots.size():
		var r = core.robots[i]
		var n: Node3D = robots_3d[i]
		n.position = Vector3(r.pos.x, 0.0, r.pos.y)
		n.rotation.y = -r.heading
		if i < cameras.size():
			var cp := Spec.pose(r)
			var from := Vector3(cp.pos.x, Spec.MOUNT_HEIGHT, cp.pos.y)
			var f := Vector3(cos(cp.yaw) * cos(Spec.PITCH), -sin(Spec.PITCH), sin(cp.yaw) * cos(Spec.PITCH))
			cameras[i].look_at_from_position(from, from + f, Vector3.UP)
	var fu = core.fuel
	for i in fu.n:
		var st: int = fu.state[i]
		if st == Fuel.FLOOR:
			_fuel_mm.set_instance_transform(i, Transform3D(Basis(), Vector3(fu.pos[i].x, Piece.RADIUS, fu.pos[i].y)))
		elif st == Fuel.AIR:
			_fuel_mm.set_instance_transform(i, Transform3D(Basis(), Vector3(fu.pos[i].x, fu.z[i], fu.pos[i].y)))
		else:
			_fuel_mm.set_instance_transform(i, _unseen)
	for a in ["blue", "red"]:
		var m: StandardMaterial3D = _hub_mats[a]
		var on: bool = core.hub_active(a)
		var col: Color = BLUE if a == "blue" else RED
		m.albedo_color = col if on else col.darkened(0.55)
		m.emission_enabled = on
		m.emission = col
		m.emission_energy_multiplier = 0.6
