## F.E.L.I.X.'s PREDICTIVE WORKING MEMORY (observation version 5, 2026-10-17): layer 2 of its memory.
##
## Layer 1 (sim_core.gd) is the short sensor history: the last 0.5-3 s of rays, speeds, heading and
## the robot's own path. This layer keeps, for each moving thing the robot has DETECTED, a track:
##   - its trajectory over the last HORIZON_STEPS (6 s) and where its direction changed;
##   - an estimated velocity (straight-line fit over the last 0.5 s of sightings);
##   - learned turning limits: a thing seen reversing along x or y at some coordinate (a patrol's
##     end) is predicted to reverse there again; seeing it beyond that point erases the limit;
##   - predictions of where it will be every 0.25 s up to 3 s ahead (constant velocity, bouncing
##     off the learned limits and off the walls on the robot's OWN map), with an uncertainty margin
##     that grows with time ahead;
##   - a CONFIDENCE (0..1) earned from its own record: every step, the prediction it made 1 s earlier
##     is compared with where the thing is actually seen (running error). Predictable things (patrols)
##     get high confidence, things that turn at random get less; confidence also fades while the
##     thing is out of sight and drops when the rays see its predicted spot empty.
## Unseen things are not dropped at once: the track keeps moving on its prediction (dead reckoning)
## for up to 6 s, so F.E.L.I.X. remembers a wall that went behind a corner and where it should be now.
##
## Input is only what the robot detects (rectangles of moving things in sight, no identities: each
## detection is matched to the nearest predicted track) and its own map. `kind` is there for later
## competitions (opponents, allies, game pieces); in the 2D simulator every track is an obstacle.
extends RefCounted

const Config = preload("res://scripts/config.gd")

const HORIZON_STEPS := 120       # 6 s: trajectories are kept this long; a track unseen this long is forgotten
const VEL_WINDOW := 10           # velocity: straight-line fit over the sightings of the last 0.5 s
const GATE_PX := 20.0            # a detection belongs to a track whose predicted centre is this close
const GATE_GROW_PX := 1.5        # ... plus this per step the track was not seen (it may have turned)
const GATE_MAX_PX := 80.0
const PRED_DT := 5               # predictions every 0.25 s ...
const PRED_SAMPLES := 12         # ... up to 3 s ahead
const CHECK_AHEAD := 20          # confidence: the 1 s prediction is checked against the next sightings
const ERR_SCALE := 12.0          # px: a running 1 s prediction error of 12 px gives quality e^-1
const SEEN_FADE := 40.0          # steps: confidence fades with e^-(unseen steps / 40) out of sight
const MISS_LIMIT := 3            # the rays saw the predicted spot empty this often: forgotten
const MIN_MOVE := 0.25           # px per step: slower than this counts as standing still
const KIND_OBSTACLE := 0


class Track:
	var id := 0
	var kind := 0                       # KIND_OBSTACLE (later: opponent, ally, game piece)
	var size := Vector2.ZERO
	var center := Vector2.ZERO          # estimated now (seen, or predicted while unseen), px
	var vel := Vector2.ZERO             # px per step
	var seen := 0                       # step of the last sighting
	var sightings := 0
	var hist: Array[Vector3] = []       # sightings of the last 6 s: (x, y, step)
	var turns: Array[Vector3] = []      # where its direction changed by more than 60 degrees: (x, y, step)
	var lo := Vector2(-INF, -INF)       # learned turning limits (centre coordinates)
	var hi := Vector2(INF, INF)
	var moving := Vector2.ZERO          # last clear direction along x / y: -1, 0 or +1
	var err := -1.0                     # running error (px) of its 1 s predictions; -1 = not checked yet
	var pending: Array[Vector3] = []    # 1 s predictions waiting to be checked: (x, y, step)
	var misses := 0
	var conf := 0.0
	var future: Array[Vector2] = []     # predicted centres PRED_DT, 2 PRED_DT, ... steps ahead
	var margin: Array[float] = []       # uncertainty (px) of each prediction

	func rect_at(c: Vector2) -> Rect2:
		return Rect2(c - size * 0.5, size)

	func copy() -> Track:
		var t := Track.new()
		for p in ["id", "kind", "size", "center", "vel", "seen", "sightings", "lo", "hi", "err", "misses", "conf", "moving"]:
			t.set(p, get(p))
		t.hist = hist.duplicate()
		t.turns = turns.duplicate()
		t.pending = pending.duplicate()
		t.future = future.duplicate()
		t.margin = margin.duplicate()
		return t


var tracks: Array[Track] = []
var step := 0
var _next_id := 1


func reset() -> void:
	tracks = []
	step = 0
	_next_id = 1


func save_state() -> Dictionary:
	var ts: Array[Track] = []
	for t in tracks:
		ts.append(t.copy())
	return {"tracks": ts, "step": step, "next_id": _next_id}


func load_state(s: Dictionary) -> void:
	tracks = []
	for t in s.tracks:
		tracks.append(t.copy())
	step = s.step
	_next_id = s.next_id


## One control step. detections: Array[Rect2] of the moving things detected now. rays: Array of
## [origin: Vector2, direction: Vector2, length: float] the robot's rays this step (to notice a
## predicted spot seen empty). smap: the robot's own map (sensed_map.gd), for the walls, or null.
func update(now: int, detections: Array, rays: Array, smap) -> void:
	step = now
	# Dead reckoning: every track moves on its prediction to this step.
	for t in tracks:
		if t.seen < step:
			var r: Array = _advance(t, t.center, t.vel, 1, smap)
			t.center = r[0]
			t.vel = r[1]
	# Match each detection to the nearest track (greedy, closest pairs first).
	var pairs: Array = []
	for di in detections.size():
		var c: Vector2 = detections[di].get_center()
		for ti in tracks.size():
			var t: Track = tracks[ti]
			var gate := minf(GATE_MAX_PX, GATE_PX + GATE_GROW_PX * (step - 1 - t.seen))
			var d := c.distance_to(t.center)
			if d < gate and absf(detections[di].size.x - t.size.x) < 4.0 and absf(detections[di].size.y - t.size.y) < 4.0:
				pairs.append([d, di, ti])
	pairs.sort_custom(func(a, b): return a[0] < b[0])
	var det_used := {}
	var trk_used := {}
	for p in pairs:
		if det_used.has(p[1]) or trk_used.has(p[2]):
			continue
		det_used[p[1]] = true
		trk_used[p[2]] = true
		_observe(tracks[p[2]], detections[p[1]])
	for di in detections.size():
		if not det_used.has(di):
			var t := Track.new()
			t.id = _next_id
			_next_id += 1
			t.kind = KIND_OBSTACLE
			t.size = detections[di].size
			t.center = detections[di].get_center()
			tracks.append(t)
			trk_used[tracks.size() - 1] = true
			_observe(t, detections[di])
	# Tracks not seen now: did a ray look right through where they should be?
	for ti in tracks.size():
		if trk_used.has(ti):
			continue
		var t: Track = tracks[ti]
		var core := t.rect_at(t.center).grow(-4.0)
		for r in rays:
			if core.size.x > 0.0 and core.size.y > 0.0 and _ray_crosses(r[0], r[1], r[2], core):
				t.misses += 1
				break
	var kept: Array[Track] = []
	for t in tracks:
		if step - t.seen <= HORIZON_STEPS and t.misses < MISS_LIMIT:
			kept.append(t)
	tracks = kept
	for t in tracks:
		_predict(t, smap)


func _observe(t: Track, rc: Rect2) -> void:
	var c := rc.get_center()
	t.size = rc.size
	t.misses = 0
	# Confidence: compare with the 1 s predictions made for this step (or just before it).
	var kept: Array[Vector3] = []
	for p in t.pending:
		if p.z <= step:
			if p.z > step - 3:
				var e := c.distance_to(Vector2(p.x, p.y))
				t.err = e if t.err < 0.0 else lerpf(t.err, e, 0.15)
		else:
			kept.append(p)
	t.pending = kept
	# A learned limit is wrong if the thing is seen clearly beyond it.
	if c.x > t.hi.x + 4.0:
		t.hi.x = INF
	if c.x < t.lo.x - 4.0:
		t.lo.x = -INF
	if c.y > t.hi.y + 4.0:
		t.hi.y = INF
	if c.y < t.lo.y - 4.0:
		t.lo.y = -INF
	t.hist.append(Vector3(c.x, c.y, step))
	while not t.hist.is_empty() and t.hist[0].z < step - HORIZON_STEPS:
		t.hist.pop_front()
	while not t.turns.is_empty() and t.turns[0].z < step - HORIZON_STEPS:
		t.turns.pop_front()
	var old_vel := t.vel
	t.vel = _fit_velocity(t)
	t.center = c
	t.seen = step
	t.sightings += 1
	# Direction changes: a big turn is remembered; a reversal along x or y teaches a turning limit
	# (the farthest point it reached that way in the last 1.5 s).
	if old_vel.length() > MIN_MOVE and t.vel.length() > MIN_MOVE:
		if absf(old_vel.angle_to(t.vel)) > PI / 3.0 and (t.turns.is_empty() or step - t.turns[-1].z > 10):
			t.turns.append(Vector3(c.x, c.y, step))
	for axis in 2:
		if t.vel[axis] < -MIN_MOVE:
			if t.moving[axis] > 0.0:
				t.hi[axis] = _extreme(t, axis, true)
			t.moving[axis] = -1.0
		elif t.vel[axis] > MIN_MOVE:
			if t.moving[axis] < 0.0:
				t.lo[axis] = _extreme(t, axis, false)
			t.moving[axis] = 1.0


func _extreme(t: Track, axis: int, highest: bool) -> float:
	var best := -INF if highest else INF
	for h in t.hist:
		if h.z >= step - 30:
			best = maxf(best, h[axis]) if highest else minf(best, h[axis])
	return best


## Least-squares slope of the sightings of the last VEL_WINDOW steps (px per step).
func _fit_velocity(t: Track) -> Vector2:
	var n := 0
	var st := 0.0
	var sx := Vector2.ZERO
	var stt := 0.0
	var stx := Vector2.ZERO
	for i in range(t.hist.size() - 1, -1, -1):
		var h: Vector3 = t.hist[i]
		if h.z < step - VEL_WINDOW:
			break
		var dt := h.z - step
		n += 1
		st += dt
		stt += dt * dt
		sx += Vector2(h.x, h.y)
		stx += Vector2(h.x, h.y) * dt
	if n < 2:
		return t.vel
	var den := n * stt - st * st
	if den <= 1e-9:
		return t.vel
	return (stx * n - sx * st) / den


## Moves position c with velocity v for `steps` steps, bouncing off the learned limits and off the
## walls of the robot's own map. Returns [position, velocity].
func _advance(t: Track, c: Vector2, v: Vector2, steps: int, smap) -> Array:
	for k in steps:
		var n := c + v
		for axis in 2:
			if v[axis] > 0.0 and n[axis] > t.hi[axis]:
				n[axis] = 2.0 * t.hi[axis] - n[axis]
				v[axis] = -v[axis]
			elif v[axis] < 0.0 and n[axis] < t.lo[axis]:
				n[axis] = 2.0 * t.lo[axis] - n[axis]
				v[axis] = -v[axis]
		if smap != null and _hits_known_wall(t.rect_at(n), smap):
			# Bounce: reverse whichever component the wall is in the way of.
			if not _hits_known_wall(t.rect_at(Vector2(c.x - v.x, c.y + v.y)), smap):
				v.x = -v.x
			elif not _hits_known_wall(t.rect_at(Vector2(c.x + v.x, c.y - v.y)), smap):
				v.y = -v.y
			else:
				v = -v
			n = c + v
			if _hits_known_wall(t.rect_at(n), smap):
				n = c
		c = n
	return [c, v]


func _hits_known_wall(rc: Rect2, smap) -> bool:
	var cs := Config.CELL_SIZE
	var r := rc.grow(-0.5)
	for y in range(int(floor(r.position.y / cs)), int(floor(r.end.y / cs)) + 1):
		for x in range(int(floor(r.position.x / cs)), int(floor(r.end.x / cs)) + 1):
			if smap.cell_state(x, y) == 2:   # SensedMap.BLOCKED (seen as a wall)
				return true
	return false


func _predict(t: Track, smap) -> void:
	t.future = []
	t.margin = []
	var c := t.center
	var v := t.vel
	if v.length() < MIN_MOVE * 0.5:
		v = Vector2.ZERO
	var err_1s := t.err if t.err >= 0.0 else 16.0
	for k in PRED_SAMPLES:
		var r: Array = _advance(t, c, v, PRED_DT, smap)
		c = r[0]
		v = r[1]
		t.future.append(c)
		var ahead := float((k + 1) * PRED_DT) / CHECK_AHEAD     # in seconds (CHECK_AHEAD steps = 1 s)
		t.margin.append(minf(Config.CELL_SIZE, err_1s * ahead))
	if t.seen == step:
		t.pending.append(Vector3(t.future[CHECK_AHEAD / PRED_DT - 1].x, t.future[CHECK_AHEAD / PRED_DT - 1].y, step + CHECK_AHEAD))
	# Confidence: own prediction record x how established the track is x how fresh x not seen empty.
	var quality := exp(-t.err / ERR_SCALE) if t.err >= 0.0 else 0.4
	var maturity := sqrt(minf(1.0, t.sightings / 10.0))
	var fresh := exp(-(step - t.seen) / SEEN_FADE)
	t.conf = clampf(quality * maturity * fresh * pow(0.5, t.misses), 0.0, 1.0)


## True if the ray from o along unit vector d, `length` px long, passes through rc.
static func _ray_crosses(o: Vector2, d: Vector2, length: float, rc: Rect2) -> bool:
	var tmin := 0.0
	var tmax := length
	for axis in 2:
		if absf(d[axis]) < 1e-9:
			if o[axis] < rc.position[axis] or o[axis] > rc.end[axis]:
				return false
		else:
			var t1: float = (rc.position[axis] - o[axis]) / d[axis]
			var t2: float = (rc.end[axis] - o[axis]) / d[axis]
			tmin = maxf(tmin, minf(t1, t2))
			tmax = minf(tmax, maxf(t1, t2))
			if tmin > tmax:
				return false
	return true


## Predicted rectangle of track t `k` samples ahead (k = 0: now), grown by its uncertainty.
func predicted_rect(t: Track, k: int) -> Rect2:
	if k <= 0 or t.future.is_empty():
		return t.rect_at(t.center)
	var i := mini(k, t.future.size()) - 1
	return t.rect_at(t.future[i]).grow(t.margin[i])


## The (up to) n tracks that matter most to a robot at p: smallest predicted distance over the next
## 3 s (the robot standing still), then soonest. Each entry: [track, closest distance px, steps until then].
func most_relevant(p: Vector2, n: int) -> Array:
	var rows: Array = []
	for t in tracks:
		if t.conf < 0.02:
			continue
		var best := _dist(p, t.rect_at(t.center))
		var when := 0
		for k in t.future.size():
			var d := _dist(p, t.rect_at(t.future[k]))
			if d < best - 0.5:
				best = d
				when = (k + 1) * PRED_DT
		rows.append([t, best, when])
	rows.sort_custom(func(a, b): return a[1] < b[1] or (a[1] == b[1] and a[2] < b[2]))
	return rows.slice(0, n)


static func _dist(p: Vector2, rc: Rect2) -> float:
	var q := Vector2(clampf(p.x, rc.position.x, rc.end.x), clampf(p.y, rc.position.y, rc.end.y))
	return p.distance_to(q)
