## F.E.L.I.X. as the strategist: its network chooses WHAT to do, coded skills do it (like the coded map).
## Network outputs (ACTION_SIZE = 20): six behaviour scores + a lane (-1..1, across the field in its alliance
## frame, so the three robots of an alliance can spread out), then the FREE gate and its four settings, then 8
## memory cells. Every decision (5 per second) the highest score wins, but the current behaviour is kept unless
## another scores clearly higher (no flickering). Models with only the first 7 outputs (BASE_ACTIONS) never go
## FREE; models with 7 or 12 outputs have no memory.
## Memory: what the network writes to outputs 12-19 comes back as its last 8 inputs at the next decision
## (felix_obs.gd), blended into what was there: cells 0-1 follow at once (half each decision), 2-4 over about 2 s,
## 5-7 over about 10 s, so it can hold what happened earlier in the match. It costs no extra computation: the same
## network, a few more numbers. Outputs of 0 leave the memory empty, so a widened older model plays as before.
##   COLLECT  go for the nearest ball its camera sees, else the best remembered ball cell (in its lane, not one an
##            ally is closer to); intake on
##   SCORE    drive to its shooting spot (on the ring around its HUB, angle = lane) and fire while its HUB is
##            active (the turret aims); waits there while the HUB is inactive
##   CLIMB    go to its own face of its TOWER (by robot number) and climb (AUTO: LEVEL 1, END GAME: LEVEL 3)
##   DEFEND   get between the opponent it sees nearest to the opponents' HUB and that HUB; backs off before 3 s of
##            contact (G418) and keeps away from robots at their TOWER in END GAME (G420)
##   HERD     get behind the best remembered NEUTRAL ZONE ball cell (opponent side) and push the balls towards its
##            own side with the intake off
##   REFILL   collect at its DEPOT (while it remembers balls there), else wait at its OUTPOST for the human player
##   FREE     (output 7 above FREE_GATE, whatever the six scores say) the network's own move: drive to the point
##            it names (outputs 8, 9: along and across the field in its alliance frame, -1..1), facing the way it
##            names (output 10 x 180 degrees), intake on unless output 11 is clearly negative. Nothing else is
##            coded, so it can do what no behaviour above does: plough balls sideways, park in a lane, wait at a
##            spot. A gate and not a seventh score: trained models' scores sit at 1.0, so a seventh score starting
##            at 0 would never be tried; a gate at 0 is a small step from FREE_GATE, which training noise reaches.
## Everything it uses about balls and robots is what its own sensors saw (felix_obs.gd memory); the field is known.
extends RefCounted

const Rules = preload("res://scripts/rules.gd")
const BotBrain = preload("res://scripts/bot_brain.gd")
const Fuel = preload("res://scripts/fuel.gd")
const DriverObs = preload("res://scripts/driver_obs.gd")

enum { COLLECT, SCORE, CLIMB, DEFEND, HERD, REFILL, FREE }
const NAMES := ["collect", "score", "climb", "defend", "herd", "refill", "free"]
const ACTION_SIZE := 20
const BASE_ACTIONS := 7          # the outputs of models from before FREE
const FREE_ACTIONS := 12         # ... and of models from before the memory
const MEMORY := 8
const MEMORY_RATE := [0.5, 0.5, 0.1, 0.1, 0.1, 0.02, 0.02, 0.02]   # share of a cell replaced per decision
const FREE_GATE := 0.25          # output 7 above this: FREE
const KEEP_MARGIN := 0.15        # another behaviour must score this much higher to take over
const MIN_COMMIT := 1.0          # s a behaviour is kept at least (no flickering between choices)
const SHOOT_RING := 2.8          # m from the HUB centre
const STALL_S := 4.0             # s in SCORE with no FUEL leaving the robot: give up and collect (unless its HUB opens now)

var index := 0
var behaviour := COLLECT
var lane := 0.0
var since := 0.0                 # seconds in the current behaviour
var nav := BotBrain.new()
var _herd_pushing := false
var _contact := 0.0
var _backoff := 0.0
var _spot := Vector2.INF        # SCORE: the shooting spot it chose (re-checked twice a second)
var _spot_t := -1.0
var _stall := 0.0                # s in SCORE since FUEL last left the robot
var _stall_held := -1
var memory := PackedFloat32Array([0, 0, 0, 0, 0, 0, 0, 0])   # its own notes, read back at the next decision
var free_target := Vector2.INF   # FREE: the point it named (field frame)
var free_face := 0.0             # FREE: the facing it named (field frame, radians)
var free_intake := true
var _alliance := "blue"
var _cell_cache := {}            # neutral_only -> [time, cell]: ball cells are chosen 5 times a second


var can_climb := true
var driver = null                # Mlp (driver_obs.gd -> forward, strafe, turn), or null = the coded steering drives


## FELIX_DRIVER_RECORD=FILE: DAgger inside real matches. While the net drives, the coded steering's command for the
## same state is written as the label (driver_demos.gd line format), every 2nd tick.
static var _rec: FileAccess = null
static var _rec_n := 0
func _record(core, o: PackedFloat32Array, teacher: Dictionary) -> void:
	if _rec == null:
		var path := OS.get_environment("FELIX_DRIVER_RECORD")
		if path == "":
			return
		_rec = FileAccess.open(path, FileAccess.READ_WRITE) if FileAccess.file_exists(path) else FileAccess.open(path, FileAccess.WRITE)
		_rec.seek_end()
	if int(round(core.t / core.DT)) % 2 != 0:
		return
	var line := PackedStringArray()
	for v in o:
		line.append("%.4f" % v)
	for v in [teacher.forward, teacher.strafe, teacher.turn]:
		line.append("%.4f" % clampf(v, -1.0, 1.0))
	_rec.store_line(" ".join(line))
	_rec_n += 1
	if _rec_n % 500 == 0:
		_rec.flush()


## Driver net (stage 4 of the driver plan): the coded skills still pick the goal and plan the A* route; the net
## turns goal + next waypoint + face point into the wheel command instead of the coded steering.
func _drive_with_net(core, r, face: Vector2, out: Dictionary) -> void:
	var wp: Vector2 = nav._goal
	for p in nav._path:
		if p.distance_to(r.pos) > 0.8:
			wp = p
			break
	var o := DriverObs.build(r, nav._goal, wp, face, core.field.robot_obstacles(r.height), core.robots,
		Vector2(Rules.FIELD_LENGTH, Rules.FIELD_WIDTH))
	var y: PackedFloat32Array = driver.forward(o)
	_record(core, o, out)
	out.forward = y[0]
	out.strafe = y[1]
	out.turn = y[2]

func setup(core, robot_index: int) -> void:
	index = robot_index
	can_climb = core.robots[robot_index].climb_levels > 0
	_alliance = core.robots[robot_index].alliance
	memory.fill(0.0)
	nav.setup(core, robot_index)
	behaviour = COLLECT
	since = 0.0


## Output counts of the models that can drive it.
static func fits(outputs: int) -> bool:
	return outputs == BASE_ACTIONS or outputs == FREE_ACTIONS or outputs == ACTION_SIZE


## A new decision from the network output.
func decide(out: PackedFloat32Array) -> void:
	if out.size() >= ACTION_SIZE:
		for k in MEMORY:
			memory[k] += (clampf(out[FREE_ACTIONS + k], -1.0, 1.0) - memory[k]) * MEMORY_RATE[k]
	if out.size() >= FREE_ACTIONS and out[7] > (FREE_GATE - KEEP_MARGIN if behaviour == FREE else FREE_GATE):
		var p := Vector2((clampf(out[8], -1.0, 1.0) + 1.0) / 2.0 * Rules.FIELD_LENGTH, (clampf(out[9], -1.0, 1.0) + 1.0) / 2.0 * Rules.FIELD_WIDTH)
		p = p.clamp(Vector2(0.4, 0.4), Vector2(Rules.FIELD_LENGTH - 0.4, Rules.FIELD_WIDTH - 0.4))
		free_target = Rules.for_alliance(p, _alliance)
		free_face = clampf(out[10], -1.0, 1.0) * PI + (PI if _alliance == "red" else 0.0)
		free_intake = out[11] > -0.3
		lane = clampf(out[6] * 2.0, -1.0, 1.0)
		if behaviour != FREE:
			behaviour = FREE
			since = 0.0
			_herd_pushing = false
		return
	var best := behaviour if ((can_climb or behaviour != CLIMB) and behaviour != FREE) else COLLECT
	if since < MIN_COMMIT and best == behaviour:
		lane = clampf(out[6] * 2.0, -1.0, 1.0)
		return
	for k in 6:
		if k == CLIMB and not can_climb:
			continue   # climbing is switched off: that choice does not exist
		if out[k] > out[best] + (KEEP_MARGIN if best == behaviour else 0.0):
			best = k
	if best != behaviour:
		behaviour = best
		since = 0.0
		_stall = 0.0
		_herd_pushing = false
	lane = clampf(out[6] * 2.0, -1.0, 1.0)


## This physics tick's command for the robot (game_core format). obs = its FelixObs (what it has sensed).
func command(core, obs) -> Dictionary:
	var r = core.robots[index]
	var a: String = r.alliance
	var s := Rules.side(a)
	since += core.DT
	if behaviour == SCORE:              # owner, 2026-12-08: do not sit at the HUB when no FUEL comes out
		_stall = 0.0 if r.held.size() < _stall_held else _stall + core.DT
		_stall_held = r.held.size()
		var opening: bool = not core.hub_active(a) and core.hub_active(a, core.t + 2.0)
		if r.held.is_empty() or (_stall > STALL_S and not opening):
			behaviour = COLLECT
			since = 0.0
			_stall = 0.0
	var out := {"forward": 0.0, "turn": 0.0, "strafe": 0.0, "intake": true, "shoot": false, "shot_speed": -1.0, "climb": 0}
	var face := Vector2.INF
	nav.avoid_robots = true
	# Shooting is allowed in every behaviour when it makes sense: in its zone, in range, HUB active (turret aims).
	var hub := Rules.hub_center(a)
	var near_edge: float = r.pos.x - s * r.half_size
	var can_shoot: bool = Rules.in_alliance_zone(near_edge, a) and r.ballistic_speed(r.pos.distance_to(hub)) > 0.0 \
		and (core.hub_active(a) or core.hub_active(a, core.t - Rules.INACTIVE_GRACE + 0.5))
	match behaviour:
		COLLECT:
			var g: Vector2 = obs.nearest_ball
			if g != Vector2.INF and (nav._in_corner(core, g) or _robot_near(core, r, obs, g, 0.8)):
				g = Vector2.INF   # in a corner, or another robot is already there: go for another one
			if g == Vector2.INF:
				g = _best_cell(core, r, obs, false)
			if g != Vector2.INF:
				nav._set_goal(g, "collect")
				face = g
		SCORE:
			var spot := _score_spot(core, r, obs, hub, s)
			nav._set_goal(spot, "score")
			face = hub
		CLIMB:
			var tower: Rect2 = core.field.towers[a]
			var rr: float = r.half_size + 0.02
			var spots := [Vector2(tower.get_center().x, tower.position.y - rr),
				Vector2(tower.end.x + rr if s > 0.0 else tower.position.x - rr, tower.get_center().y),
				Vector2(tower.get_center().x, tower.end.y + rr)]
			var spot: Vector2 = spots[(r.number - 1) if s > 0.0 else (3 - r.number)]
			nav._set_goal(spot, "climb")
			face = tower.get_center()
			out.climb = 3
		DEFEND:
			nav.avoid_robots = false
			var target := _defend_target(core, r, obs)
			if target != Vector2.INF:
				var their_hub := Rules.hub_center("red" if a == "blue" else "blue")
				var block: Vector2 = target + (their_hub - target).normalized() * (r.half_size * 2.2)
				if _backoff > 0.0:
					_backoff -= core.DT
					block = r.pos + (r.pos - target).normalized() * 1.5
				nav._set_goal(block, "defend")
				face = target
				_contact = _contact + core.DT if r.pos.distance_to(target) < r.half_size * 2.0 + 0.1 else 0.0
				if _contact > 2.0:
					_contact = 0.0
					_backoff = 1.0
		HERD:
			var cell := _best_cell(core, r, obs, true)
			if cell != Vector2.INF:
				var behind := cell + Vector2(s * 1.2, 0.0)          # on the opponents' side of the balls
				if not _herd_pushing and r.pos.distance_to(behind) < 0.5:
					_herd_pushing = true
				if _herd_pushing:
					var home := Vector2(cell.x - s * 3.5, cell.y)
					nav._set_goal(home, "herd")
					face = home
					out.intake = false
					if s * (r.pos.x - home.x) < 0.3:
						_herd_pushing = false
				else:
					nav._set_goal(behind, "herd-approach")
					face = cell
		FREE:
			nav._set_goal(free_target, "free")
			face = r.pos + Vector2.from_angle(free_face) * 4.0
			out.intake = free_intake
		REFILL:
			var depot: Rect2 = core.field.depots[a]
			var dc := depot.get_center()
			if obs.ball_mem[obs._mcell(dc)] >= 1.0:
				var g2: Vector2 = obs.nearest_ball if obs.nearest_ball != Vector2.INF and depot.grow(0.6).has_point(obs.nearest_ball) else dc
				nav._set_goal(g2 + Vector2(s * (r.half_size + 0.05), 0.0), "refill-depot")
				face = g2
			else:
				var op: Rect2 = core.field.outposts[a]
				nav._set_goal(op.get_center() + Vector2(s * (r.half_size + 0.15), 0.0), "refill-outpost")
				face = op.get_center()
	if r.intake_back and face != Vector2.INF and behaviour in [COLLECT, REFILL]:
		face = r.pos * 2.0 - face          # intake at the back: turn the back to what it picks up
	out = nav._steer(core, r, face, out)
	if driver != null and nav._goal != Vector2.INF:
		_drive_with_net(core, r, face, out)
	out.shoot = can_shoot and r.held.size() > 0
	if out.intake and core.fresh_ball_ahead(r):
		out.intake = false   # G408: never catch FUEL a HUB just released
	return out


## A free shooting spot near its preferred lane: 11 spots on the ring around its HUB (-55..+55 degrees). A spot
## another robot stands on (as it sees them) is skipped, and one a teammate is closer to costs more, so the
## three robots of an alliance spread out instead of pushing for the same spot. It keeps its spot unless that
## gets taken or another is clearly better.
func _score_spot(core, r, obs, hub: Vector2, s: float) -> Vector2:
	if core.t - _spot_t < 0.5 and _spot != Vector2.INF:
		return _spot
	_spot_t = core.t
	var pref := lane * 55.0
	var best := Vector2.INF
	var best_c := INF
	var cur_c := INF
	for k in range(-5, 6):
		var ang := deg_to_rad(k * 11.0)
		var p: Vector2 = hub + Vector2(-s * cos(ang), sin(ang) * s) * SHOOT_RING
		var c := absf(k * 11.0 - pref) / 11.0
		if _robot_near(core, r, obs, p, 0.95):
			c += 100.0
		for j in obs.seen_robots:
			if obs.seen_robots[j][3] == r.alliance:
				var qp: Vector2 = obs.seen_robots[j][0]
				if qp.distance_to(p) < r.pos.distance_to(p) - 0.3:
					c += 6.0
		if _spot != Vector2.INF and p.distance_to(_spot) < 0.05:
			cur_c = c
		if c < best_c:
			best_c = c
			best = p
	if _spot == Vector2.INF or cur_c > best_c + 2.0:
		_spot = best
	return _spot


## Another robot (as it sees them: position now, or remembered and moved on) within d of p.
func _robot_near(core, r, obs, p: Vector2, d: float) -> bool:
	for j in obs.seen_robots:
		var m: Array = obs.seen_robots[j]
		var q: Vector2 = m[0] + m[1] * (core.t - m[2])
		if q.distance_to(p) < d:
			return true
	return false


## The best remembered ball cell: count / (1 + distance / 3), in its lane, not one an ally is closer to.
## neutral_only: only cells in the NEUTRAL ZONE (HERD).
func _best_cell(core, r, obs, neutral_only: bool) -> Vector2:
	var cached: Array = _cell_cache.get(neutral_only, [-1.0, Vector2.INF])
	if core.t - cached[0] < 0.2:
		return cached[1]
	var found := _find_cell(core, r, obs, neutral_only)
	_cell_cache[neutral_only] = [core.t, found]
	return found


func _find_cell(core, r, obs, neutral_only: bool) -> Vector2:
	var a: String = r.alliance
	var lane_y := Rules.FIELD_WIDTH / 2.0 + lane * Rules.FIELD_WIDTH * 0.35 * (1.0 if a == "blue" else -1.0)
	var allies: Array[Vector2] = []
	for j in obs.seen_robots:
		if obs.seen_robots[j][3] == a:
			allies.append(obs.seen_robots[j][0])
	var best := Vector2.INF
	var best_s := 0.0
	for c in obs.ball_mem.size():
		if obs.ball_mem[c] < 1.0:
			continue
		var p := Vector2((c % obs.mem_cols + 0.5) * obs.MEM_CELL, (c / obs.mem_cols + 0.5) * obs.MEM_CELL)
		if neutral_only and absf(p.x - Rules.CENTER.x) > Rules.FIELD_LENGTH / 2.0 - Rules.ALLIANCE_ZONE_DEPTH:
			continue
		var d: float = r.pos.distance_to(p)
		var sc: float = obs.ball_mem[c] / (1.0 + d / 3.0) / (1.0 + absf(p.y - lane_y) / 2.0)
		for q in allies:
			if q.distance_to(p) < d - 0.5:
				sc *= 0.3
		if sc > best_s:
			best_s = sc
			best = p
	return best


## The seen opponent nearest to its own HUB (the likeliest to score next); not one at its TOWER in END GAME.
func _defend_target(core, r, obs) -> Vector2:
	var a: String = r.alliance
	var opp := "red" if a == "blue" else "blue"
	var their_hub := Rules.hub_center(opp)
	var best := Vector2.INF
	var best_d := INF
	for j in obs.seen_robots:
		if obs.seen_robots[j][3] != opp:
			continue
		var m: Array = obs.seen_robots[j]
		var p: Vector2 = m[0] + m[1] * (core.t - m[2])
		if core.t >= Rules.ENDGAME_START and core.field.towers[opp].grow(1.2).has_point(p):
			continue
		var d := p.distance_to(their_hub)
		if d < best_d:
			best_d = d
			best = p
	return best
