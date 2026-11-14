## F.E.L.I.X.'s OWN map, built only from what its sensors have seen ("sensed" guide).
##
## With the "oracle" guide the simulator computes the route from the full maze (like
## a GPS arrow). With the "sensed" guide the robot only knows WHERE the goal is and
## where it is itself (odometry). It builds this map as it drives, from its own 7
## rays, and plans on it:
##   - a cell a ray stops in becomes BLOCKED (static wall or moving wall: the robot
##     cannot tell them apart, so both are treated as walls);
##   - every cell a ray passes through becomes FREE (so a moving wall that left a
##     cell is cleared again when the robot sees the cell empty);
##   - cells it has never seen are UNKNOWN and assumed open (optimistic planning):
##     the route goes through unexplored space, and dead ends have to be discovered.
## Moving walls are NOT written into the cell grid (2026-10-15 fix: a moving wall covering
## part of a cell was either missed - a ray through the free part marked the whole cell free -
## or blocked the whole cell, and stayed there after it moved). They are kept as their exact
## rectangles (`dyn`), refreshed every step while seen, forgotten DYN_MEMORY_STEPS after the
## last sighting, and the planner keeps the robot's centre ROBOT_RADIUS + DYN_MARGIN px away
## from them, at half-cell (16 px) resolution. If no route exists around the moving walls it
## sees, the planner ignores them (the way is only blocked for now: the robot has to wait).
extends RefCounted

const Config = preload("res://scripts/config.gd")
const NavField = preload("res://scripts/nav_field.gd")
const SUB := 2          # the planner works on half cells (16 px), so it can keep to the middle of corridors

const UNKNOWN := 0
const FREE := 1
const BLOCKED := 2
const INF := 1.0e9

var w := 0
var h := 0
var goal := Vector2i.ZERO
var state := PackedByteArray()
var seen_free := PackedByteArray()   # 1 = this cell was free at some time
var path := PackedInt32Array()       # planned route: half-cell indices from the robot to the goal
var remaining := PackedFloat64Array() # route length (cells) from each route point to the goal
var _path_pos := 0                   # route point nearest to the robot (last known)
var _dirty := true
var blocked_now := false             # last plan: no route without driving through a dynamic block
var _since_plan := 1000
const DYN_MEMORY_STEPS := 20         # a moving wall not seen for 1 s is forgotten
const DYN_MARGIN := 4.0              # px kept from a moving wall on top of the robot radius
# Prediction (2026-10-15, step 2 of the prediction plan): each moving wall's velocity is estimated
# from two consecutive sightings (only what the robot saw), and the planner keeps the route clear
# of the area the wall will sweep over the next PREDICT_STEPS (random walls turn every 1-3 s).
const PREDICT_STEPS := 20            # 1 s ahead
const PREDICT_SAMPLE := 4            # check the predicted position every 0.2 s
# OFF by default: measured 2026-10-15 on the current model, predicting made it WORSE (Moving 1/2/3
# goals 34/29/26 -> 29/23/16 of 40; crashes while reversing 18 -> 32). In 4-cell corridors the
# predicted sweep often blocks the corridor ahead, the plan flips to a detour behind the robot and it
# reverses into the wall's path. Kept for experiments (failure_report.gd --predict).
var predict := false
# Route memory (2026-10-16 experiment, OFF by default): in tight corridors the moving-wall margin
# often fills the whole width, so the route flips to a detour, then back when the wall moves, and the
# robot is never in the right place at the right time (timeouts). With `soft` on, moving walls are no
# longer solid for the planner: half cells near one cost SOFT_COST extra per step (a short wait beats a
# long detour), and the half cells of the previous route cost ROUTE_KEEP of normal (the plan sticks to
# the way it chose unless another is clearly better). Measure before switching on (failure_report.gd --soft).
var soft := false
const SOFT_COST := 3.0
const ROUTE_KEEP := 0.7
# Memory planner (2026-10-17, observation version 5): `tracker` = the predictive working memory
# (object_tracker.gd) replaces `dyn`. Things seen in the last hard_steps block their current place (as
# before); on top of that every half cell costs extra if a tracked thing is PREDICTED to be there at
# the time the robot would arrive (route length / PLAN_SPEED_PX), weighted by that track's confidence
# (time_cost), and a little extra where tracked things will pass or recently passed (lane_cost), so the
# route goes where the way will be clear, not just where it is clear now. Remembered things out of
# sight still count (their predictions), and the previous route is slightly preferred (mem_route_keep)
# so the plan does not flip back and forth.
var tracker = null
var hard_steps := 10
const PLAN_SPEED_PX := 80.0
# Measured 2026-10-17 (strafe model, 40 drives per kind): the route keep (0.85) caused static-wall hits
# even in plain mazes, the lane cost did not help: both are off. time_cost is set by sim_core: 0 for the
# "tracked" planner, PREDICTIVE_TIME_COST for "predictive".
const PREDICTIVE_TIME_COST := 3.0
var time_cost := 0.0
var lane_cost := 0.0
var mem_route_keep := 1.0
var plan_level := 0                  # last plan: 0 = around predicted sweeps, 1 = current positions, 2 = ignoring moving walls
var _zone_mode := 0                  # what near_mover() checks while planning (same levels)
var dyn := {}                        # mover index -> {"rect": Rect2 (exact, px), "seen": step}
var _dyn_dirty := false
var _unblocked := false              # a blocked cell became free since the last plan
var route_near := PackedByteArray()  # cells within one cell of the current planned route
# Doubt memory (2026-10-18): unknown space is planned as open, so a way the robot can never see into
# (e.g. a notch whose back wall a sliding door always hides) stays the "shortest route" forever: the
# plan flips to a longer way each time the door blocks it and back when the door is out of sight, and
# the robot shuttles between the two. A way through unknown space earns one unit of doubt per UNKNOWN
# cell (up to DOUBT_REACH cells of route ahead) each time
#   - the plan had to jump to a route at least FLIP_JUMP cells longer (that way just got blocked), or
#   - the robot stayed within STALL_RADIUS cells of one spot for STALL_STEPS while following it,
# and the planner charges DOUBT_COST x doubt per half cell there: a way that keeps not working gets
# more expensive until another one wins. Seeing a cell clears its doubt (it is no longer a promise).
const STALL_STEPS := 60
const STALL_RADIUS := 1.5
const FLIP_JUMP := 4.0
const DOUBT_REACH := 16.0
const DOUBT_COST := 2.0
var doubt_on := true
var doubt := PackedFloat32Array()
var _anchor := Vector2(INF, INF)
var _stuck := 0
static var plans := 0                # profiling counters (all maps together)
static var usec := 0              # steps since the last plan


func reset(level) -> void:
	w = level.width
	h = level.height
	goal = level.goal
	state = PackedByteArray()
	state.resize(w * h)
	state.fill(UNKNOWN)
	seen_free = PackedByteArray()
	seen_free.resize(w * h)
	seen_free.fill(0)
	path = PackedInt32Array()
	remaining = PackedFloat64Array()
	_path_pos = 0
	_dirty = true
	_since_plan = 1000
	_unblocked = false
	dyn = {}
	_dyn_dirty = false
	route_near = PackedByteArray()
	blocked_now = false
	doubt = PackedFloat32Array()
	doubt.resize(w * h)
	doubt.fill(0.0)
	_anchor = Vector2(INF, INF)
	_stuck = 0


func _cell(p: Vector2) -> Vector2i:
	return Vector2i(int(floor(p.x / Config.CELL_SIZE)), int(floor(p.y / Config.CELL_SIZE)))


func _inside(c: Vector2i) -> bool:
	return c.x >= 0 and c.y >= 0 and c.x < w and c.y < h


func mark(c: Vector2i, v: int) -> void:
	if not _inside(c):
		return
	var i := c.y * w + c.x
	if v == FREE:
		seen_free[i] = 1
		doubt[i] = 0.0
	if state[i] != v:
		# Unknown -> free changes nothing (unknown is already planned as open). A new wall only
		# matters if it touches the current route; a wall that disappeared may open a shorter way.
		if v == BLOCKED and (route_near.is_empty() or route_near[i] == 1):
			_dirty = true
		elif state[i] == BLOCKED:
			_unblocked = true
		state[i] = v


## One ray: from `origin` along `angle`, it saw nothing closer than `d` px (d < max = it hit something).
## hit_wall = false: what it hit is a moving wall (kept separately, see see_mover), so the hit
## cell is not marked blocked.
func add_ray(origin: Vector2, angle: float, d: float, max_dist: float, hit_wall := true) -> void:
	var dir := Vector2(cos(angle), sin(angle))
	var step := Config.CELL_SIZE / 4.0
	var t := 0.0
	while t < d - 1.0:
		mark(_cell(origin + dir * t), FREE)
		t += step
	if hit_wall and d < max_dist - 0.5:
		var hit := _cell(origin + dir * (d + 1.0))
		if hit != goal:
			mark(hit, BLOCKED)


func is_blocked(c: Vector2i, ignore_dynamic: bool) -> bool:
	if not _inside(c):
		return true
	var i := c.y * w + c.x
	return state[i] == BLOCKED and not (ignore_dynamic and seen_free[i] == 1)


## Recomputes the plan (only if a wall appeared or disappeared since the last one).
## A moving wall seen now (exact rectangle, px).
func see_mover(i: int, rc: Rect2, step: int) -> void:
	if not dyn.has(i) or dyn[i].rect != rc:
		_dyn_dirty = true
	var vel := Vector2.ZERO          # px per step, from consecutive sightings (smoothed)
	if dyn.has(i):
		vel = dyn[i].vel
		if dyn[i].seen == step - 1:
			vel = vel.lerp(rc.position - dyn[i].rect.position, 0.5)
	dyn[i] = {"rect": rc, "seen": step, "vel": vel}


## The rectangles a moving wall occupies now and (with prediction) over the next second.
func zones(i: int, with_prediction: bool) -> Array[Rect2]:
	var rc: Rect2 = dyn[i].rect
	var out: Array[Rect2] = [rc]
	if with_prediction and dyn[i].vel.length_squared() > 0.01:
		for t in range(PREDICT_SAMPLE, PREDICT_STEPS + 1, PREDICT_SAMPLE):
			out.append(Rect2(rc.position + dyn[i].vel * t, rc.size))
	return out


## Forgets moving walls not seen for DYN_MEMORY_STEPS.
func forget_movers(step: int) -> void:
	for i in dyn.keys():
		if step - dyn[i].seen > DYN_MEMORY_STEPS:
			dyn.erase(i)
			_dyn_dirty = true


## True if point p (the robot's centre) is too close to a known moving wall.
## (While planning: the predicted sweeps too, depending on the planning level.)
func near_mover(p: Vector2, extra := 0.0) -> bool:
	var lim := Config.ROBOT_RADIUS + DYN_MARGIN + extra
	if tracker != null:
		for rc in _hard_rects():
			var q := Vector2(clampf(p.x, rc.position.x, rc.end.x), clampf(p.y, rc.position.y, rc.end.y))
			if p.distance_squared_to(q) < lim * lim:
				return true
		return false
	for i in dyn:
		for rc in zones(i, _zone_mode == 0):
			var q := Vector2(clampf(p.x, rc.position.x, rc.end.x), clampf(p.y, rc.position.y, rc.end.y))
			if p.distance_squared_to(q) < lim * lim:
				return true
	return false


## Memory planner: where the things seen in the last hard_steps are now.
func _hard_rects() -> Array[Rect2]:
	var out: Array[Rect2] = []
	for t in tracker.tracks:
		if tracker.step - t.seen <= hard_steps:
			out.append(t.rect_at(t.center))
	return out


## Doubt memory: called every step with the robot's position (see STALL_STEPS).
func note_position(p: Vector2) -> void:
	if not doubt_on:
		return
	if p.distance_to(_anchor) > STALL_RADIUS * Config.CELL_SIZE:
		_anchor = p
		_stuck = 0
		return
	_stuck += 1
	if _stuck < STALL_STEPS or path.is_empty():
		return
	_stuck = 0
	if _add_doubt(path, remaining, _nearest(p)):
		_dirty = true


## One unit of doubt for each UNKNOWN cell on route `pts` from point k0, up to DOUBT_REACH cells on.
func _add_doubt(pts: PackedInt32Array, rem: PackedFloat64Array, k0: int) -> bool:
	var done := {}
	for k in range(k0, pts.size()):
		if rem[k0] - rem[k] > DOUBT_REACH:
			break
		var ci := (pts[k] / (w * SUB)) / SUB * w + (pts[k] % (w * SUB)) / SUB
		if state[ci] == UNKNOWN and not done.has(ci):
			done[ci] = true
			doubt[ci] += 1.0
	return not done.is_empty()


## At most every 3rd step (0.15 s), except right after a reset.
func plan(from: Vector2) -> void:
	_since_plan += 1
	if _unblocked and _since_plan >= 10:
		_dirty = true
	if _dyn_dirty or (tracker != null and not tracker.tracks.is_empty()):
		_dirty = true
	if not _dirty or _since_plan < 3:
		return
	_dirty = false
	_unblocked = false
	_dyn_dirty = false
	_since_plan = 0
	var t0 := Time.get_ticks_usec()
	plans += 1
	var old_path := path
	var old_rem := remaining
	var old_k := _nearest(from) if not path.is_empty() else -1
	var old_d := remaining[old_k] if old_k >= 0 else INF
	# Around where the moving walls are going; else around where they are; else ignore them (wait).
	plan_level = 0 if predict else 1
	_zone_mode = plan_level
	if soft or tracker != null:
		plan_level = 1   # one plan: moving walls are costly, not solid (no "blocked, wait" fallback needed)
	while plan_level < 2 and not _astar(from, false):
		plan_level += 1
		_zone_mode = plan_level
	blocked_now = plan_level == 2
	if blocked_now:
		_astar(from, true)
	if doubt_on and old_k >= 0 and not path.is_empty() and remaining[_nearest(from)] > old_d + FLIP_JUMP:
		if _add_doubt(old_path, old_rem, old_k):
			_dirty = true   # next plan (3 steps on) already counts the doubt
	_mark_route()
	usec += Time.get_ticks_usec() - t0


func _mark_route() -> void:
	route_near.resize(w * h)
	route_near.fill(0)
	for i in path:
		var c := Vector2i((i % (w * SUB)) / SUB, (i / (w * SUB)) / SUB)
		for dy in [-1, 0, 1]:
			for dx in [-1, 0, 1]:
				var n := Vector2i(c.x + dx, c.y + dy)
				if _inside(n):
					route_near[n.y * w + n.x] = 1


func _sub_center(i: int) -> Vector2:
	var sw := w * SUB
	return Vector2((i % sw + 0.5), (i / sw + 0.5)) * (Config.CELL_SIZE / SUB)


## A* on the half-cell grid from `from` to the goal cell. Half cells next to a wall cost
## extra, so the route keeps to the middle of corridors and away from corners (like the
## true-route planner's clearance). Fills `path` and `remaining`; false = no route.
func _astar(from: Vector2, ignore_dynamic: bool) -> bool:
	var sw0 := w * SUB
	var keep := PackedByteArray()        # route memory: the half cells of the previous route
	if soft or tracker != null:
		keep.resize(sw0 * h * SUB)
		keep.fill(0)
		for k in path:
			keep[k] = 1
	path = PackedInt32Array()
	remaining = PackedFloat64Array()
	_path_pos = 0
	var start := _sub_index(from)
	if start < 0:
		return false
	var sw := w * SUB
	var sh := h * SUB
	var pw := sw + 2   # padded grid: one blocked half cell all around (no bounds checks)
	var sb := PackedByteArray()
	sb.resize(pw * (sh + 2))
	sb.fill(1)
	for cy in h:
		for cx in w:
			var ci := cy * w + cx
			if state[ci] == BLOCKED and not (ignore_dynamic and seen_free[ci] == 1):
				continue
			for k in SUB * SUB:
				sb[(cy * SUB + k / SUB + 1) * pw + cx * SUB + k % SUB + 1] = 0
	# Moving walls: every half cell whose centre is closer than robot radius + margin to one of
	# them (exact rectangles, any partial overlap of a cell counts).
	var pen := PackedByteArray()         # soft: half cells near a moving wall (costly, not blocked)
	pen.resize(sw * sh)
	pen.fill(0)
	var timed := tracker != null and not ignore_dynamic
	var lane := PackedFloat32Array()     # memory planner: extra cost where tracked things will pass / passed
	var zr: Array = []                   # memory planner: per track [confidence, predicted rects (grown) 1..12]
	if timed:
		lane.resize(sw * sh)
		lane.fill(0.0)
		var hs0 := Config.CELL_SIZE / SUB
		var lim0 := Config.ROBOT_RADIUS + DYN_MARGIN
		for t in tracker.tracks:
			var rects: Array[Rect2] = []
			var marks: Array[Rect2] = []
			for k in range(1, tracker.PRED_SAMPLES + 1):
				rects.append(tracker.predicted_rect(t, k).grow(lim0))
			marks.append_array(rects)
			for j in range(t.hist.size() - 1, -1, -5):
				marks.append(t.rect_at(Vector2(t.hist[j].x, t.hist[j].y)).grow(lim0))
			zr.append([t.conf, rects])
			for rc in marks:
				for hy in range(maxi(0, int(floor(rc.position.y / hs0))), mini(sh, int(ceil(rc.end.y / hs0)))):
					for hx in range(maxi(0, int(floor(rc.position.x / hs0))), mini(sw, int(ceil(rc.end.x / hs0)))):
						lane[hy * sw + hx] = maxf(lane[hy * sw + hx], t.conf)
	if not ignore_dynamic:
		var hs := Config.CELL_SIZE / SUB
		var lim := Config.ROBOT_RADIUS + DYN_MARGIN
		var near_rects: Array[Rect2] = []
		if tracker != null:
			near_rects = _hard_rects()
		else:
			for i in dyn:
				var r0: Rect2 = dyn[i].rect
				for z in zones(i, _zone_mode == 0):
					r0 = r0.merge(z)
				near_rects.append(r0)
		for rc0 in near_rects:
			var rc := rc0.grow(lim)
			for hy in range(maxi(0, int(floor(rc.position.y / hs))), mini(sh, int(ceil(rc.end.y / hs)))):
				for hx in range(maxi(0, int(floor(rc.position.x / hs))), mini(sw, int(ceil(rc.end.x / hs)))):
					if near_mover(Vector2((hx + 0.5) * hs, (hy + 0.5) * hs)):
						sb[(hy + 1) * pw + hx + 1] = 1
	var g := PackedFloat64Array()
	g.resize(sw * sh)
	g.fill(INF)
	var came := PackedInt32Array()
	came.resize(sw * sh)
	came.fill(-1)
	var gx0 := goal.x * SUB
	var gy0 := goal.y * SUB
	var step := 1.0 / SUB
	var heap = NavField._Heap.new()
	g[start] = 0.0
	heap.push(0.0, start)
	var offs := [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1),
		Vector2i(1, 1), Vector2i(1, -1), Vector2i(-1, 1), Vector2i(-1, -1)]
	var found := -1
	while not heap.empty():
		var i: int = heap.pop()
		var x := i % sw
		var y := i / sw
		if x >= gx0 and x < gx0 + SUB and y >= gy0 and y < gy0 + SUB:
			found = i
			break
		var pi := (y + 1) * pw + x + 1
		for o in offs:
			var pn: int = pi + o.y * pw + o.x
			if sb[pn] == 1:
				continue
			var diag: bool = o.x != 0 and o.y != 0
			if diag and (sb[pi + o.x] == 1 or sb[pi + o.y * pw] == 1):
				continue
			var cost := step * (1.41421356 if diag else 1.0)
			if sb[pn + 1] + sb[pn - 1] + sb[pn + pw] + sb[pn - pw] + sb[pn + pw + 1] + sb[pn + pw - 1] \
					+ sb[pn - pw + 1] + sb[pn - pw - 1] > 0:
				cost += step * 2.0
			var nx: int = x + o.x
			var ny: int = y + o.y
			var n: int = ny * sw + nx
			if soft:
				if pen[n] == 1:
					cost += step * SOFT_COST
				if keep[n] == 1:
					cost *= ROUTE_KEEP
			if timed:
				cost += step * lane_cost * lane[n]
				# When would the robot get here? Is a tracked thing predicted to be here then?
				var k := int(round((g[i] + cost) * Config.CELL_SIZE / PLAN_SPEED_PX / (tracker.PRED_DT * Config.TICK_DT * Config.TICKS_PER_STEP)))
				if k >= 1 and k <= tracker.PRED_SAMPLES:
					var c := Vector2((nx + 0.5) * Config.CELL_SIZE / SUB, (ny + 0.5) * Config.CELL_SIZE / SUB)
					for z in zr:
						if z[1][k - 1].has_point(c):
							cost += step * time_cost * z[0]
				if keep[n] == 1:
					cost *= mem_route_keep
			if doubt_on:
				cost += step * DOUBT_COST * doubt[(ny / SUB) * w + nx / SUB]
			var ng: float = g[i] + cost
			if ng < g[n]:
				g[n] = ng
				came[n] = i
				# Octile distance to the goal cell (never more than the true cost).
				var dx := absi(nx - clampi(nx, gx0, gx0 + SUB - 1))
				var dy := absi(ny - clampi(ny, gy0, gy0 + SUB - 1))
				var hcost := step * (maxi(dx, dy) + 0.41421356 * mini(dx, dy))
				heap.push(ng + hcost, n)
	if found < 0:
		return false
	var rev: Array[int] = []
	var j := found
	while j >= 0:
		rev.append(j)
		j = came[j]
	rev.reverse()
	path = PackedInt32Array(rev)
	remaining.resize(path.size())
	remaining[path.size() - 1] = 0.0
	for k in range(path.size() - 2, -1, -1):
		remaining[k] = remaining[k + 1] + _sub_center(path[k]).distance_to(_sub_center(path[k + 1])) / Config.CELL_SIZE
	return true


func _sub_index(p: Vector2) -> int:
	var sx := int(floor(p.x / (Config.CELL_SIZE / SUB)))
	var sy := int(floor(p.y / (Config.CELL_SIZE / SUB)))
	if sx < 0 or sy < 0 or sx >= w * SUB or sy >= h * SUB:
		return -1
	return sy * w * SUB + sx


## Index of the route point nearest to p (searching ahead of the last one).
func _nearest(p: Vector2) -> int:
	var best := _path_pos
	var best_d := INF
	for k in range(_path_pos, mini(path.size(), _path_pos + 24)):
		var d := p.distance_squared_to(_sub_center(path[k]))
		if d < best_d:
			best_d = d
			best = k
	_path_pos = best
	return best


## Route length (cells) from p to the goal on the robot's map; INF = no known route.
func distance_from(p: Vector2) -> float:
	if path.is_empty():
		return INF
	var k := _nearest(p)
	return remaining[k] + p.distance_to(_sub_center(path[k])) / Config.CELL_SIZE


## Points along the planned route from p, up to `lookahead` cells ahead, nearest first.
func route_from(p: Vector2, lookahead: float) -> Array[Vector2]:
	var out: Array[Vector2] = []
	if path.is_empty():
		return out
	var k := _nearest(p)
	var travelled := 0.0
	while k + 1 < path.size() and travelled < lookahead:
		travelled += _sub_center(path[k]).distance_to(_sub_center(path[k + 1])) / Config.CELL_SIZE
		k += 1
		out.append(_sub_center(path[k]))
	return out


## True if a circle of radius r can go straight from a to b without entering a blocked cell.
func segment_is_clear(a: Vector2, b: Vector2, r: float) -> bool:
	var samples := int(ceil(a.distance_to(b) / 4.0))
	var cs := Config.CELL_SIZE
	for s in range(1, samples + 1):
		var p := a.lerp(b, float(s) / samples)
		if not blocked_now and near_mover(p, maxf(0.0, r - Config.ROBOT_RADIUS - DYN_MARGIN)):
			return false
		for y in range(int(floor((p.y - r) / cs)), int(floor((p.y + r) / cs)) + 1):
			for x in range(int(floor((p.x - r) / cs)), int(floor((p.x + r) / cs)) + 1):
				if not is_blocked(Vector2i(x, y), blocked_now):
					continue
				var closest := Vector2(clampf(p.x, x * cs, (x + 1) * cs), clampf(p.y, y * cs, (y + 1) * cs))
				if p.distance_squared_to(closest) < r * r:
					return false
	return true


func cell_state(x: int, y: int) -> int:
	return state[y * w + x] if x >= 0 and y >= 0 and x < w and y < h else BLOCKED
