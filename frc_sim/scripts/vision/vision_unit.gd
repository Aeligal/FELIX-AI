## One robot's camera brain, as FELIX sees it: Limelight-style detections (from the emulator or from the real rendered
## camera + camnet via `inject`) -> world model -> numbers. felix_obs.gd reads `balls` and `robots` from here.
extends RefCounted

const Spec = preload("res://scripts/vision/camera_spec.gd")
const Emulator = preload("res://scripts/vision/emulator.gd")
const WorldModel = preload("res://scripts/vision/world_model.gd")
const Rules = preload("res://scripts/rules.gd")
const Predictor = preload("res://scripts/vision/predictor.gd")

static var _predictor_shared = null
static var _predictor_tried := false

var index := 0
var team := "blue"
var emu: Emulator
var model := WorldModel.new()
var live := false                 # true: detections come from inject() (the real camera), not the emulator
var last: Dictionary = {}         # the last frame's result {t, detections, tags}
var frames := 0
var seen_t := -1.0
var pending := false              # live: a new injected frame waits to enter the world model


func setup(core, i: int, seed := 1) -> void:
	index = i
	team = core.robots[i].alliance
	emu = Emulator.new(seed * 131 + i)
	emu.load_calib(ProjectSettings.globalize_path("res://../vision/emulator_calib.json"))
	model.reset()
	model.field = core.field
	last = {}
	seen_t = -1.0
	# the learned path predictor (when vision/predictor.txt exists): for robots it cannot see
	if not _predictor_tried and OS.get_environment("FELIX_PREDICTOR") == "1":
		_predictor_tried = true
		var pr := Predictor.new()
		if pr.load_file(ProjectSettings.globalize_path("res://../vision/predictor.txt")):
			_predictor_shared = pr
	if _predictor_shared != null:
		var pi := Predictor.new()
		pi.mlp = _predictor_shared.mlp
		pi.core = core
		model.predictor = pi


## Looks through the camera now (emulator) and updates the world model. In live mode it only re-uses the newest injected frame.
## A robot with its own cameras (robot.cameras) looks through each in turn; each reports only what its "sees" lists
## (tags, robots, balls). Afterwards the camera in use (camera_spec.gd) is its last one: put the ball camera last.
func sense(core) -> void:
	var r = core.robots[index]
	if r.cameras.is_empty() or live:
		Spec.use({})
		_sense_one(core, r)
		return
	var balls: Array = []
	var all := {"t": core.t, "detections": [], "tags": []}
	for c in r.cameras:
		Spec.use(c)
		last = emu.sense(core, index)
		var sees: Array = c.get("sees", ["tags", "robots", "balls"])
		last.detections = last.detections.filter(func(d): return ("balls" if d.cls == 0 else "robots") in sees)
		if not "tags" in sees:
			last.tags = []
		last["cam"] = Spec.pose(r)
		model.update(last.detections, last.t, last.cam, team)
		balls.append_array(model.balls)
		all.detections.append_array(last.detections)
		all.tags.append_array(last.tags)
		all["cam"] = last.cam
	model.balls = balls
	last = all
	frames += 1


func _sense_one(core, r) -> void:
	if not live:
		last = emu.sense(core, index)
		# (G408: a ball a HUB just released is recognisable, it flies out of the exits: the emulator passes the flag on.)
		last["cam"] = Spec.pose(r)
	if live and not pending:
		return
	pending = false
	if last.is_empty():
		return
	var cam: Dictionary = last.cam
	model.update(last.detections, last.t, cam, team)
	frames += 1


## A frame result computed elsewhere (the Python camera brain on the rendered image).
func inject(result: Dictionary, cam: Dictionary) -> void:
	last = result
	last["cam"] = cam
	live = true
	pending = true
