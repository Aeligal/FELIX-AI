## The Limelight emulator: what the camera model would report, computed from the game state, WITHOUT rendering.
## Same output as the real pipeline (camnet detections + AprilTags), so FELIX trains on thousands of fast headless
## matches and plays the same way on the rendered camera. Its misses and noise come from `calib` (measured on the
## trained camera model's held-out frames: tools/calibrate_emulator.py writes vision/emulator_calib.json).
## Detection dict: {cls (0 ball, 1 blue robot, 2 red robot), cx, cy, w, h (px), score, range (m), rel_heading (rad),
##                  fresh (ball just released by a HUB), truth_id}
extends RefCounted

const Labels = preload("res://scripts/vision/labels.gd")
const Spec = preload("res://scripts/vision/camera_spec.gd")

# Defaults (a moderately good detector); replaced by the measured values when emulator_calib.json is present.
var calib := {
	"centre_px": 1.2, "range_pct": 0.08, "heading_deg": 12.0, "team_err": 0.02, "false_pos": 0.03,
	"recall": {"ball": [0.97, 0.9, 0.75, 0.5, 0.25], "robot": [0.99, 0.99, 0.97, 0.93, 0.85]},   # per 1.5 m bin from 0
	"min_ball_px": 3.0, "min_robot_px": 6.0,
}
var rng := RandomNumberGenerator.new()


func _init(seed := 1) -> void:
	rng.seed = seed


func load_calib(path: String) -> bool:
	if not FileAccess.file_exists(path):
		return false
	var d = JSON.parse_string(FileAccess.get_file_as_string(path))
	if d is Dictionary:
		calib.merge(d, true)
		return true
	return false


func _recall(kind: String, rng_m: float) -> float:
	var arr: Array = calib.recall[kind]
	var k := clampi(int(rng_m / 1.5), 0, arr.size() - 1)
	return arr[k]


## Detections for robot i's camera right now.
func sense(core, i: int) -> Dictionary:
	var truth: Dictionary = Labels.frame_truth(core, i)
	var dets: Array = []
	var fu = core.fuel
	for o in truth.objects:
		var is_robot: bool = o.cls > 0
		var w: float = o.box[2] - o.box[0]
		var h: float = o.box[3] - o.box[1]
		if maxf(w, h) < (calib.min_robot_px if is_robot else calib.min_ball_px):
			continue
		if rng.randf() > _recall("robot" if is_robot else "ball", o.range):
			continue
		var s: float = calib.centre_px
		var cls: int = o.cls
		if is_robot and rng.randf() < calib.team_err:
			cls = 3 - cls
		dets.append({"cls": cls, "cx": (o.box[0] + o.box[2]) / 2.0 + rng.randfn(0.0, s), "cy": (o.box[1] + o.box[3]) / 2.0 + rng.randfn(0.0, s),
			"w": w, "h": h, "score": clampf(0.9 - o.range * 0.05, 0.3, 0.99), "range": o.range * (1.0 + rng.randfn(0.0, calib.range_pct)),
			"rel_heading": wrapf(o.rel_heading + deg_to_rad(rng.randfn(0.0, calib.heading_deg)), -PI, PI) if is_robot else 0.0,
			"truth_id": o.id, "fresh": o.get("fresh", false)})
	# A few false detections (floor reflections, tags taken for balls...).
	if rng.randf() < calib.false_pos:
		dets.append({"cls": 0, "cx": rng.randf_range(0, Spec.W), "cy": rng.randf_range(Spec.H * 0.4, Spec.H), "w": 6.0, "h": 6.0, "score": 0.35,
			"range": rng.randf_range(1.0, 5.0), "rel_heading": 0.0, "truth_id": -2})
	var tags: Array = []
	for t in truth.tags:
		var px: Array = []
		for c in t.corners:
			px.append([c[0] + rng.randfn(0.0, 0.4), c[1] + rng.randfn(0.0, 0.4)])
		tags.append({"id": t.id, "corners": px})
	return {"t": core.t, "detections": dets, "tags": tags}
