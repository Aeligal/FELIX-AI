## The opponents' habits in this match: where on the field they turn up, and where an opponent at a place, moving a
## certain way, usually is 2 s later (measured on 4 opponent styles, learning as the match goes: 3-11% closer than assuming it stays put, and
## 42-47% closer than a straight line at its current speed).
## A robot learns them from its own sightings while it plays (felix_obs.gd adds every opponent it sees, 5 times a
## second) and its network gets them as SIZE inputs, so it can go where the opponents are not and expect them where
## they usually come from. One add is two array writes and features() reads a handful of cells: it costs nothing
## next to the camera. The grid is in the field frame; lanes are counted from the robot's own side.
extends RefCounted

const Rules = preload("res://scripts/rules.gd")

const SIZE := 8
const LANE := 0          # 4 values: share of their NEUTRAL ZONE sightings in each quarter across the field (sum 1)
const AT_ME := 4         # how often they are where it stands (0..1, 1 = their most visited place)
const AT_TARGET := 5     # how often they are where it wants to go (its ball target)
const AHEAD := 6         # 2 values: where the nearest opponent is expected in HORIZON s, from where it is now, / 8 m, robot frame

const CELL := 2.0
const PRIOR := 4.0       # a move counts fully once it was seen many more times than this
const HORIZON := 2.0     # s: the moves it learns
const DIRS := 5          # an opponent's direction of travel: 4 quarters, or (almost) standing
const COLS := 9          # ceil(16.54 / 2)
const ROWS := 5          # ceil(8.07 / 2)

var _count := PackedFloat32Array()
var _move := PackedVector2Array()    # per cell and direction: sum of the displacements HORIZON s later
var _move_n := PackedFloat32Array()
var _pending: Array = []             # sightings waiting for their HORIZON: [time, track id, pos, key]
var _lane := [0.0, 0.0, 0.0, 0.0]
var _max := 0.0
var _total := 0.0


func _init() -> void:
	_count.resize(COLS * ROWS)
	_move.resize(COLS * ROWS * DIRS)
	_move_n.resize(COLS * ROWS * DIRS)


func _cell(p: Vector2) -> int:
	return clampi(int(p.y / CELL), 0, ROWS - 1) * COLS + clampi(int(p.x / CELL), 0, COLS - 1)


func _key(p: Vector2, v: Vector2) -> int:
	var d := 4 if v.length() < 0.4 else (int(round(v.angle() / (PI / 2.0))) + 4) % 4
	return _cell(p) * DIRS + d


## One sighting of an opponent at match time t (field frame). id: its track number, so the same robot seen again
## HORIZON s later teaches where robots at that place, moving that way, end up.
func add(t: float, id: int, pos: Vector2, vel: Vector2) -> void:
	var c := _cell(pos)
	_count[c] += 1.0
	_max = maxf(_max, _count[c])
	_total += 1.0
	if pos.x > Rules.ALLIANCE_ZONE_DEPTH and pos.x < Rules.FIELD_LENGTH - Rules.ALLIANCE_ZONE_DEPTH:
		_lane[clampi(int(pos.y / Rules.FIELD_WIDTH * 4.0), 0, 3)] += 1.0
	while not _pending.is_empty() and _pending[0][0] < t - HORIZON - 0.3:
		_pending.pop_front()          # its robot was not seen again in time
	for k in _pending.size():
		var e: Array = _pending[k]
		if e[1] == id and e[0] <= t - HORIZON + 0.05:
			_move[e[3]] += pos - e[2]
			_move_n[e[3]] += 1.0
			_pending.remove_at(k)
			break
	_pending.append([t, id, pos, _key(pos, vel)])


## How often opponents were seen around pos: 0 = never, 1 = their most visited place.
func density(pos: Vector2) -> float:
	return _count[_cell(pos)] / _max if _max > 0.0 else 0.0


func mean_density() -> float:
	return _total / _count.size() / _max if _max > 0.0 else 0.0


## Where an opponent seen at pos with velocity vel is expected `seconds` later: what opponents there, moving that
## way, did so far in this match; while few were seen, mostly half its current speed (robots rarely keep going straight).
func predict(pos: Vector2, vel: Vector2, seconds := HORIZON) -> Vector2:
	var k := _key(pos, vel)
	# The mean move seen so far, pulled towards "half its current speed" while only a few were seen (PRIOR of them).
	var guess := vel * 0.5 * HORIZON
	return pos + (_move[k] + guess * PRIOR) / (_move_n[k] + PRIOR) * (seconds / HORIZON)


## me, target, nearest_opponent (+ its velocity): field frame (Vector2.INF = none); fwd, rt: the robot's forward and right directions.
func features(alliance: String, me: Vector2, fwd: Vector2, rt: Vector2, target: Vector2, nearest_opponent: Vector2, opponent_vel := Vector2.ZERO) -> PackedFloat32Array:
	var o := PackedFloat32Array()
	o.resize(SIZE)
	if _total == 0.0:
		return o
	var lanes: float = _lane[0] + _lane[1] + _lane[2] + _lane[3]
	if lanes > 0.0:
		for k in 4:
			o[LANE + k] = _lane[3 - k if alliance == "red" else k] / lanes
	o[AT_ME] = density(me)
	if target != Vector2.INF:
		o[AT_TARGET] = density(target)
	if nearest_opponent != Vector2.INF:
		var d := (predict(nearest_opponent, opponent_vel) - nearest_opponent) / 8.0
		o[AHEAD] = clampf(d.dot(fwd), -1.2, 1.2)
		o[AHEAD + 1] = clampf(d.dot(rt), -1.2, 1.2)
	return o
