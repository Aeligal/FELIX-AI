## FELIX's world model: turns the camera's detections into numbers and remembers what it cannot see.
##   Robots: tracks (team, position, velocity, heading) updated from detections; an unseen robot keeps moving along its
##   last velocity (which fades with time, or a learned predictor's path when one is loaded) while its uncertainty grows;
##   forgotten after MEMORY seconds. Same-team robots look alike, so tracks are matched by team and distance.
##   Balls: this frame's detections as field positions.
## Positions are field frame (x, y, metres). The camera pose is passed in with every update.
extends RefCounted

const Rules = preload("res://scripts/rules.gd")
const Field = preload("res://scripts/field.gd")
const Spec = preload("res://scripts/vision/camera_spec.gd")

const MEMORY := 6.0               # s an unseen robot is still tracked
const GATE := 1.4                 # m: a detection this close to a track's prediction is the same robot
const VEL_FADE := 1.6             # s: time constant of the assumed velocity of an unseen robot (it will turn, stop, brake)
const HORIZONS := [0.5, 1.0, 1.5, 2.0]
const ALPHA := 0.65               # position correction per detection
const BETA := 0.35                # velocity correction
const MAX_SPEED := 4.6

var tracks: Array = []            # {id, team, pos, vel, heading, seen_t, born_t, hits, sigma}
var balls: Array = []             # this frame: {pos: Vector2, range, bearing (rad, + right), fresh}
var next_id := 0
var predictor = null              # optional learned path predictor (predictor.gd): improves unseen robots
var field: Field = null


func reset() -> void:
	tracks = []
	balls = []
	next_id = 0


## One camera frame. dets: detection dicts (see emulator.gd); t: sim time of the capture; cam: camera pose.
func update(dets: Array, t: float, cam: Dictionary, own_team: String) -> void:
	balls = []
	var robot_dets: Array = []
	for d in dets:
		var p3 := Spec.unproject(cam, d.cx, d.cy, d.range)
		var p := Vector2(p3.x, p3.y)
		if d.cls == 0:
			var ang: float = atan((d.cx - Spec.W / 2.0) / Spec.FOCAL)
			balls.append({"pos": p, "range": d.range, "bearing": ang, "fresh": d.get("fresh", false)})
		else:
			# the box centre is the middle of the robot's side we see: push it back to the robot centre (half its depth)
			var dir: Vector2 = (p - cam.pos).normalized()
			robot_dets.append({"team": "blue" if d.cls == 1 else "red", "pos": p + dir * 0.35, "heading": wrapf(cam.yaw + d.rel_heading, -PI, PI), "score": d.score})
	# Match detections to tracks (greedy by distance, same team).
	var used := {}
	var pairs: Array = []
	for di in robot_dets.size():
		for ti in tracks.size():
			var tr: Dictionary = tracks[ti]
			if tr.team != robot_dets[di].team:
				continue
			var pred: Vector2 = _predict_pos(tr, t)
			var dist: float = pred.distance_to(robot_dets[di].pos)
			if dist < GATE + 0.4 * minf(t - tr.seen_t, 2.0):
				pairs.append([dist, di, ti])
	pairs.sort_custom(func(a, b): return a[0] < b[0])
	var det_used := {}
	for pr in pairs:
		if det_used.has(pr[1]) or used.has(pr[2]):
			continue
		det_used[pr[1]] = true
		used[pr[2]] = true
		_correct(tracks[pr[2]], robot_dets[pr[1]], t)
	for di in robot_dets.size():
		if det_used.has(di):
			continue
		var d: Dictionary = robot_dets[di]
		tracks.append({"id": next_id, "team": d.team, "pos": d.pos, "vel": Vector2.ZERO, "heading": d.heading, "seen_t": t, "born_t": t, "hits": 1, "sigma": 0.3})
		next_id += 1
	# Retire old tracks; an unseen track's stored position follows its prediction.
	var keep: Array = []
	for tr in tracks:
		if t - tr.seen_t <= MEMORY:
			keep.append(tr)
	tracks = keep


func _correct(tr: Dictionary, d: Dictionary, t: float) -> void:
	var dt := maxf(t - tr.seen_t, 0.02)
	var pred := _predict_pos(tr, t)
	var resid: Vector2 = d.pos - pred
	tr.pos = pred + resid * ALPHA
	if dt >= 0.05:
		tr.vel = (tr.vel + resid * (BETA / dt)).limit_length(MAX_SPEED)
	tr.heading = lerp_angle(tr.heading, d.heading, 0.6)
	tr.seen_t = t
	tr.hits += 1
	tr.sigma = lerpf(tr.sigma, 0.25, 0.5)


## Position of a track at time t (its velocity fades; walls and solid field parts stop it).
func _predict_pos(tr: Dictionary, t: float) -> Vector2:
	var age: float = t - tr.seen_t
	if age <= 0.0:
		return tr.pos
	if predictor != null:
		# A run of the predictor is the dearest thing in an observation and the same track is asked several times
		# per frame (once per detection it could match, once for the estimates): keep the answer while neither the
		# time nor the track changed (a track only changes in _correct, which moves seen_t).
		var c = tr.get("_pc")
		if c != null and c[0] == t and c[1] == tr.seen_t:
			return c[2]
		var pp := _clamp_field(tr.pos + predictor.displacement(tr, age))
		tr["_pc"] = [t, tr.seen_t, pp]
		return pp
	var p: Vector2 = tr.pos + tr.vel * VEL_FADE * (1.0 - exp(-age / VEL_FADE))
	return _clamp_field(p)


func _clamp_field(p: Vector2) -> Vector2:
	p = Vector2(clampf(p.x, 0.43, Rules.FIELD_LENGTH - 0.43), clampf(p.y, 0.43, Rules.FIELD_WIDTH - 0.43))
	if field != null:
		p = Field.push_out(p, 0.43, field.solids)[0]
	return p


## Uncertainty (m) of a track now: grows with the time since it was seen.
func sigma_at(tr: Dictionary, t: float) -> float:
	var age: float = t - tr.seen_t
	return tr.sigma + 0.35 * age + 0.5 * minf(tr.vel.length(), 4.0) * age * 0.3


## Estimates now: [{id, team, pos, vel, heading, age, sigma, preds: [Vector2 x4 at HORIZONS], seen, tr}]
## with_preds = false leaves preds empty (each one costs a run of the path predictor): ask pred_at for the few needed.
func estimates(t: float, with_preds := true) -> Array:
	var out: Array = []
	for tr in tracks:
		var age: float = t - tr.seen_t
		var pos := _predict_pos(tr, t)
		var fade := exp(-age / VEL_FADE)
		var vel: Vector2 = tr.vel * fade
		var preds: Array = []
		if with_preds:
			for h in HORIZONS:
				preds.append(pred_at(tr, t, h))
		out.append({"id": tr.id, "team": tr.team, "pos": pos, "vel": vel, "heading": tr.heading, "age": age, "sigma": sigma_at(tr, t),
			"preds": preds, "seen": age < 0.05, "hits": tr.hits, "tr": tr})
	return out


## Where a track will be h seconds after t.
func pred_at(tr: Dictionary, t: float, h: float) -> Vector2:
	var total_age: float = t - tr.seen_t + h
	if predictor != null:
		return _clamp_field(tr.pos + predictor.displacement(tr, total_age))
	return _clamp_field(tr.pos + tr.vel * VEL_FADE * (1.0 - exp(-total_age / VEL_FADE)))
