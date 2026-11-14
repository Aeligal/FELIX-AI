## A scripted robot driver (the "standard opponent / ally" until F.E.L.I.X. learns): collect FUEL, drive
## into its ALLIANCE ZONE, face its HUB and shoot while the HUB is active, climb its TOWER near the end.
## It sees the true field state (it is a reference player, not a learner). Navigation: A* on a 0.25 m grid
## around the static field elements, re-planned twice a second.
extends RefCounted

const Rules = preload("res://scripts/rules.gd")
const Fuel = preload("res://scripts/fuel.gd")

const GRID := 0.25
const REPLAN := 0.5
const SHOOT_DIST := 2.6        # m from its HUB centre where it stops to shoot
const LOAD_BEFORE_SHOOTING := 18
const CLIMB_AT := 22.0         # s left when it heads for its TOWER

var robot_index := 0
var role := "scorer"           # "scorer" | "defender"
var climb_level := 3
var _path: Array[Vector2] = []
var _replan := 0.0
var _goal := Vector2.INF
var _mode := ""
var _blocked: PackedByteArray
var _cols := 0
var _rows := 0
var target_ball := -1          # the FUEL it is going for (teammates leave it alone)
var _ball_timer := 0.0
var _given_up := {}            # ball index -> time until which it is ignored
var _stuck := 0.0
var _wiggle := 0.0
var _wiggle_dir := 1.0
var avoid_robots := true       # false: only keeps away from teammates (to defend)
# Adapting to other robots (owner, 2026-10-19: "if this direction does not work, try another"):
const PLAN_AROUND := 4.5       # m: robots this close are obstacles when the route is planned
const BLOCK_TIME := 0.5        # s pushing into a robot before it gives up that direction
var _dyn := PackedByteArray()  # grid cells blocked by nearby robots for this plan
var _pushing := 0.0
var _backoff_t := 0.0
var _backoff_dir := Vector2.ZERO
var _extra := {}               # robot index -> extra clearance (m) after it blocked us, decays
var _hk := PackedFloat32Array()   # A* open list: binary min-heap (cost, cell)
var _hv := PackedInt32Array()       # false: only keeps away from teammates (to defend)


func setup(core, index: int) -> void:
	robot_index = index
	var r = core.robots[index]
	_cols = int(ceil(Rules.FIELD_LENGTH / GRID))
	_rows = int(ceil(Rules.FIELD_WIDTH / GRID))
	_blocked = PackedByteArray()
	_blocked.resize(_cols * _rows)
	var obstacles: Array[Rect2] = core.field.robot_obstacles(r.height)
	for cy in _rows:
		for cx in _cols:
			var p := Vector2((cx + 0.5) * GRID, (cy + 0.5) * GRID)
			var bad: bool = p.x < r.radius() or p.y < r.radius() or p.x > Rules.FIELD_LENGTH - r.radius() \
				or p.y > Rules.FIELD_WIDTH - r.radius()
			for rc in obstacles:
				if rc.grow(r.radius() + 0.05).has_point(p):
					bad = true
			_blocked[cy * _cols + cx] = 1 if bad else 0


func command(core) -> Dictionary:
	var r = core.robots[robot_index]
	var a: String = r.alliance
	var hub: Vector2 = Rules.hub_center(a)
	var out := {"forward": 0.0, "turn": 0.0, "strafe": 0.0, "intake": true, "shoot": false, "shot_speed": -1.0, "climb": 0}
	var face := Vector2.INF
	# 1. END GAME: climb.
	if climb_level > 0 and r.climb_levels > 0 and core.time_left() < CLIMB_AT:
		var tower: Rect2 = core.field.towers[a]
		# Each robot its own face of the TOWER: one side, the front, the other side.
		var s := Rules.side(a)
		var face_x: float = tower.end.x + r.half_size + 0.02 if a == "blue" else tower.position.x - r.half_size - 0.02
		var spots := [Vector2(tower.get_center().x, tower.position.y - r.half_size - 0.02),
			Vector2(face_x, tower.get_center().y), Vector2(tower.get_center().x, tower.end.y + r.half_size + 0.02)]
		var spot: Vector2 = spots[(r.number - 1) if s > 0.0 else (3 - r.number)]
		_set_goal(spot, "climb")
		out.climb = climb_level
		face = tower.get_center()
	# 2. Loaded: go shoot (in AUTO: the preload at once). While its HUB is inactive it keeps collecting up to
	# capacity and only heads back shortly before the HUB turns active again.
	elif r.held.size() > 0 and (core.t < Rules.AUTO_END or r.held.size() >= r.capacity
			or (r.held.size() >= mini(LOAD_BEFORE_SHOOTING, r.capacity) and core.hub_active(a, core.t + 4.0))):
		var spot := hub + Vector2(-Rules.side(a) * SHOOT_DIST, (r.number - 2) * 1.1)
		_set_goal(spot, "shoot")
		face = hub
		var facing := absf(angle_difference(r.heading, (hub - r.pos).angle())) < deg_to_rad(4.0)
		var in_zone := Rules.in_alliance_zone(r.pos.x - Rules.side(a) * r.half_size, a)
		var active: bool = core.hub_active(a) or core.hub_active(a, core.t + 1.0)
		out.shoot = facing and in_zone and active and r.pos.distance_to(spot) < 0.6
	# 3. Collect: its own target ball (the nearest one no teammate is after and that it has not given up on).
	else:
		if target_ball < 0 or core.fuel.state[target_ball] != Fuel.FLOOR or _ball_timer > 5.0:
			if target_ball >= 0 and _ball_timer > 5.0:
				_given_up[target_ball] = core.t + 20.0
			target_ball = _pick_ball(core, r)
			_ball_timer = 0.0
		_ball_timer += core.DT
		if target_ball >= 0:
			var b: Vector2 = core.fuel.pos[target_ball]
			_set_goal(b - (b - r.pos).normalized() * (r.half_size * 0.8), "collect")
			face = b
	out = _steer(core, r, face, out)
	if out.intake and core.fresh_ball_ahead(r):
		out.intake = false
	return out


func _pick_ball(core, r) -> int:
	var taken := {}
	for o in core.brains_ref:
		if o != self and o.target_ball >= 0 and core.robots[o.robot_index].alliance == r.alliance:
			taken[o.target_ball] = true
	var best := -1
	var best_d := INF
	for i in core.fuel.n:
		if core.fuel.state[i] != Fuel.FLOOR or taken.has(i) or _given_up.get(i, -1.0) > core.t or core.fuel.fresh[i] > 0.0:
			continue
		var p: Vector2 = core.fuel.pos[i]
		if _in_corner(core, p):
			continue   # wedged in a corner: an intake cannot square up to it
		var d: float = r.pos.distance_squared_to(p)
		if d < best_d:
			best_d = d
			best = i
	return best


## Near two of: an x wall, a y wall, a field element (within 0.3 m).
func _in_corner(core, p: Vector2) -> bool:
	var k := int(p.x < 0.3 or p.x > Rules.FIELD_LENGTH - 0.3) + int(p.y < 0.3 or p.y > Rules.FIELD_WIDTH - 0.3)
	for rc in core.field.solids:
		if rc.grow(0.3).has_point(p):
			k += 1
			break
	return k >= 2


func _set_goal(g: Vector2, mode: String) -> void:
	if mode != _mode or g.distance_to(_goal) > 0.5:
		_replan = 0.0
	_goal = g
	_mode = mode


func _steer(core, r, face: Vector2, out: Dictionary) -> Dictionary:
	_replan -= core.DT
	if _replan <= 0.0 and _goal != Vector2.INF:
		_replan = REPLAN
		_mark_robots(core, r)
		_path = _astar(r.pos, _goal)
		if _path.size() <= 1 and r.pos.distance_to(_goal) > 1.0:
			_dyn.fill(0)   # no way around them right now: plan through (and wait / push gently)
			_path = _astar(r.pos, _goal)
	while _path.size() > 1 and r.pos.distance_to(_path[0]) < GRID * 1.5:
		_path.pop_front()
	var target: Vector2 = _path[0] if not _path.is_empty() else _goal
	var want := Vector2.ZERO
	if target != Vector2.INF:
		var to: Vector2 = target - r.pos
		var dist: float = to.length()
		var slow := clampf(dist / 1.0, 0.15, 1.0) if _path.size() <= 1 else 1.0
		if dist > 0.12 or _path.size() > 1:
			want = to / dist * slow   # (at the goal it stops completely: a fixed shooter only fires standing still)
	# Keep a little away from other robots.
	for o in core.robots:
		if o == r or (not avoid_robots and o.alliance != r.alliance):
			continue
		var d: Vector2 = r.pos - o.pos
		var l := d.length()
		if l < 1.4 and l > 1e-3:
			want += d / l * (1.4 - l) * 0.8
	# Pushing into a robot for BLOCK_TIME: that way does not work - back away from it, give it a wider berth
	# in the next plans, and re-plan around it at once (instead of waiting for it to move).
	var blocker := -1
	if want.length() > 0.3:
		for j in core.robots.size():
			var o = core.robots[j]
			if o == r:
				continue
			var d: Vector2 = o.pos - r.pos
			if d.length() < r.radius() + o.radius() + 0.08 and want.normalized().dot(d.normalized()) > 0.3:
				blocker = j
	_pushing = _pushing + core.DT if blocker >= 0 else 0.0
	if _pushing > BLOCK_TIME:
		_pushing = 0.0
		_extra[blocker] = 0.6
		_backoff_t = 0.35
		_backoff_dir = (r.pos - core.robots[blocker].pos).normalized().rotated(core.rng.randf_range(-0.6, 0.6))
		_replan = 0.0
	for j in _extra.keys():
		_extra[j] -= core.DT * 0.15
		if _extra[j] <= 0.0:
			_extra.erase(j)
	if _backoff_t > 0.0:
		_backoff_t -= core.DT
		want = _backoff_dir
	# Stuck (wants to move, barely moves) for 1.5 s: slide sideways for half a second.
	if want.length() > 0.3 and r.vel.length() < 0.15:
		_stuck += core.DT
	else:
		_stuck = 0.0
	if _stuck > 1.5:
		_stuck = 0.0
		_wiggle = 0.5
		_wiggle_dir = -_wiggle_dir
		_replan = 0.0
	if _wiggle > 0.0:
		_wiggle -= core.DT
		want = want.orthogonal() * _wiggle_dir - want * 0.5
	if want.length() > 1.0:
		want = want.normalized()
	out.forward = want.dot(r.forward_dir())
	out.strafe = want.dot(r.right_dir())
	if face != Vector2.INF:
		var err := angle_difference(r.heading, (face - r.pos).angle())
		out.turn = clampf(err * 2.5, -1.0, 1.0)
	return out


## Cells around nearby robots (their footprint + ours + margin, more for one that blocked us) are obstacles for
## the next plan. The goal and start cells stay free.
func _mark_robots(core, r) -> void:
	_dyn.resize(_cols * _rows)
	_dyn.fill(0)
	for j in core.robots.size():
		var o = core.robots[j]
		if o == r or o.pos.distance_to(r.pos) > PLAN_AROUND:
			continue
		var rad: float = r.radius() + o.radius() + 0.1 + _extra.get(j, 0.0)
		var c0 := _cell(o.pos)
		var span := int(ceil(rad / GRID))
		for dy in range(-span, span + 1):
			for dx in range(-span, span + 1):
				var cx: int = c0 % _cols + dx
				var cy: int = c0 / _cols + dy
				if cx < 0 or cy < 0 or cx >= _cols or cy >= _rows:
					continue
				if _center(cy * _cols + cx).distance_to(o.pos) < rad:
					_dyn[cy * _cols + cx] = 1
	_dyn[_cell(r.pos)] = 0


func _cell(p: Vector2) -> int:
	var cx := clampi(int(p.x / GRID), 0, _cols - 1)
	var cy := clampi(int(p.y / GRID), 0, _rows - 1)
	return cy * _cols + cx


func _center(c: int) -> Vector2:
	return Vector2((c % _cols + 0.5) * GRID, (c / _cols + 0.5) * GRID)


## A* on the free cells (8 neighbours); the goal snaps to the nearest free cell. Returns cell centres.
func _astar(from: Vector2, to: Vector2) -> Array[Vector2]:
	var start := _cell(from)
	var goal := _cell(to)
	if _blocked[goal] == 1:
		var best := goal
		var best_d := INF
		for c in _blocked.size():
			if _blocked[c] == 0 and _center(c).distance_squared_to(to) < best_d:
				best_d = _center(c).distance_squared_to(to)
				best = c
		goal = best
	var n := _cols * _rows
	var g := PackedFloat32Array()
	g.resize(n)
	g.fill(INF)
	var came := PackedInt32Array()
	came.resize(n)
	came.fill(-1)
	var closed := PackedByteArray()
	closed.resize(n)
	g[start] = 0.0
	_hk = PackedFloat32Array()
	_hv = PackedInt32Array()
	_push(_center(start).distance_to(_center(goal)) / GRID, start)
	var gc := _center(goal)
	while not _hk.is_empty():
		var cur := _hv[0]
		_pop()
		if cur == goal:
			break
		if closed[cur] == 1:
			continue
		closed[cur] = 1
		var cx := cur % _cols
		var cy := cur / _cols
		for dy in [-1, 0, 1]:
			for dx in [-1, 0, 1]:
				if dx == 0 and dy == 0:
					continue
				var nx: int = cx + dx
				var ny: int = cy + dy
				if nx < 0 or ny < 0 or nx >= _cols or ny >= _rows:
					continue
				var nc := ny * _cols + nx
				if (_blocked[nc] == 1 or (not _dyn.is_empty() and _dyn[nc] == 1)) and nc != goal:
					continue
				var ng: float = g[cur] + (1.414 if dx != 0 and dy != 0 else 1.0)
				if ng < g[nc]:
					g[nc] = ng
					came[nc] = cur
					_push(ng + _center(nc).distance_to(gc) / GRID, nc)
	var path: Array[Vector2] = []
	var c := goal
	if came[goal] < 0 and goal != start:
		return [to]
	while c != start:
		path.push_front(_center(c))
		c = came[c]
	path.append(to)
	return path


func _push(k: float, v: int) -> void:
	_hk.append(k)
	_hv.append(v)
	var i := _hk.size() - 1
	while i > 0:
		var p := (i - 1) / 2
		if _hk[p] <= _hk[i]:
			break
		var tk := _hk[p]; _hk[p] = _hk[i]; _hk[i] = tk
		var tv := _hv[p]; _hv[p] = _hv[i]; _hv[i] = tv
		i = p


func _pop() -> void:
	var last := _hk.size() - 1
	_hk[0] = _hk[last]
	_hv[0] = _hv[last]
	_hk.resize(last)
	_hv.resize(last)
	var i := 0
	while true:
		var l := 2 * i + 1
		var m := i
		if l < last and _hk[l] < _hk[m]:
			m = l
		if l + 1 < last and _hk[l + 1] < _hk[m]:
			m = l + 1
		if m == i:
			break
		var tk := _hk[m]; _hk[m] = _hk[i]; _hk[i] = tk
		var tv := _hv[m]; _hv[m] = _hv[i]; _hv[i] = tv
		i = m
