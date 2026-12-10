## One REBUILT match: 6 robots, 504 FUEL, the match clock, HUB shifts, scoring and the main fouls.
## No rendering: main.gd draws it, tests and (later) the training server drive it headless.
##
## Per robot and physics tick, a command: {"forward", "turn", "strafe" (-1..1, robot-relative), "intake"
## (bool), "shoot" (bool), "shot_speed" (m/s, or -1 = the exit speed that reaches its own HUB from here,
## no lead), "climb" (0 = no, 1..3 = TOWER LEVEL to climb when touching its TOWER)}.
extends RefCounted

const Rules = preload("res://scripts/rules.gd")
const Piece = preload("res://scripts/piece.gd")
const Scoring = preload("res://scripts/scoring.gd")
const Field = preload("res://scripts/field.gd")
const Fuel = preload("res://scripts/fuel.gd")
const Robot = preload("res://scripts/robot.gd")
const KnownMap = preload("res://scripts/known_map.gd")

static var _known_maps := {}          # "radius:height" -> KnownMap (built once per process)

const DT := 1.0 / 50.0
const OUTPOST_FEED_INTERVAL := 0.4    # s between FUEL the human player passes through the OUTPOST opening
const OUTPOST_REACH := 1.0            # m: a robot this close to its OUTPOST opening gets fed
const SHOT_SPREAD_ANGLE := deg_to_rad(1.0)   # shot direction noise (1 standard deviation)
const SHOT_SPREAD_SPEED := 0.02               # shot speed noise, fraction (1 standard deviation)
const CAPACITY_RANGE := Vector2i(40, 40)      # each robot's FUEL capacity, drawn at the start of every match
                                              # (owner, 2026-10-19 evening: back to 40 for all; (15, 40) = random)
const G408_RANGE := 2.5               # m from a HUB centre: catching FUEL it just released there is a G408 foul

var field := Field.new()
var fuel := Fuel.new()
var robots: Array = []                # Robot, blue 1-3 then red 1-3
var brains_ref: Array = []
# Climbing is OFF for training (owner, 2026-10-19: it taught nothing useful for strategy; robots only climbed).
# The TOWER stays on the field as an obstacle. true = REBUILT's climbing rules (tests use it).
var climbing_enabled := false            # scripted drivers (bot_brain.gd) in use, so they can share targets
var t := 0.0
var over := false
var rng := RandomNumberGenerator.new()
var first_inactive := ""              # alliance whose HUB is inactive in SHIFT 1 (decided after AUTO)
var auto_fuel := {"blue": 0, "red": 0}
var score := {}                       # alliance -> {"auto_fuel", "teleop_fuel", "inactive_fuel", "tower", "foul_points", "total"}
var fouls: Array = []                 # [time, against alliance, robot label, rule, points]
var _foul_cooldown := {}              # "label:rule" -> time of the last foul (one per 3 s burst)
var _contact_time := {}               # "i:j" -> seconds two robots have been touching
var _outpost_timer := {"blue": 0.0, "red": 0.0}
var stats: Array = []                 # per robot: what it did itself (for individual credit)
var _caught := {}                     # robot index -> times it took a ball just released by a HUB (G408)


## New match. preload: FUEL per robot at the start (<= 8).
func reset(seed: int, preload_per_robot := 8) -> void:
	rng.seed = seed
	t = 0.0
	over = false
	first_inactive = ""
	auto_fuel = {"blue": 0, "red": 0}
	fouls = []
	_foul_cooldown = {}
	_contact_time = {}
	_outpost_timer = {"blue": 0.0, "red": 0.0}
	_caught = {}
	for a in ["blue", "red"]:
		score[a] = {"auto_fuel": 0, "teleop_fuel": 0, "inactive_fuel": 0, "tower": 0, "foul_points": 0, "total": 0}
	robots = []
	var preloads: Array[int] = []
	for a in ["blue", "red"]:
		for k in 3:
			var r := Robot.new()
			r.alliance = a
			r.number = k + 1
			# On the ROBOT STARTING LINE (the alliance zone edge), bumpers inside the zone, facing the field.
			var p := Vector2(Rules.ALLIANCE_ZONE_DEPTH - r.half_size - 0.05, [1.0, 2.6, 6.6][k])
			r.pos = Rules.for_alliance(p, a)
			r.heading = 0.0 if a == "blue" else PI
			r.capacity = rng.randi_range(CAPACITY_RANGE.x, CAPACITY_RANGE.y)
			if not climbing_enabled:
				r.climb_levels = 0
			robots.append(r)
			preloads.append(mini(preload_per_robot, Rules.FUEL_PRELOAD_MAX))
	stats = []
	for r in robots:
		stats.append({"fuel_points": 0, "climb_points": 0, "foul_points": 0, "collected": 0, "shots": 0, "shots_in_zone": 0,
			"ally_contact": 0.0})
	var held: Array = fuel.stage(field, preloads, seed)
	for i in robots.size():
		robots[i].held.assign(held[i])


func label(r) -> String:
	return "%s %d" % [r.alliance, r.number]


func phase() -> String:
	if t < Rules.AUTO_END:
		return "AUTO"
	if t < Rules.TRANSITION_END:
		return "TRANSITION"
	if t < Rules.ENDGAME_START:
		return "SHIFT %d" % (int((t - Rules.TRANSITION_END) / Scoring.SHIFT_LENGTH) + 1)
	if t < Rules.MATCH_END:
		return "END GAME"
	return "OVER"


func time_left() -> float:
	return maxf(0.0, Rules.MATCH_END - t)


## Is this alliance's HUB active at time `at`? Both are during AUTO, the TRANSITION SHIFT and END GAME; in
## SHIFTS 1-4 they alternate, starting with the AUTO winner's HUB inactive (scoring.gd: shift length, or always open).
func hub_active(alliance: String, at := -1.0) -> bool:
	if at < 0.0:
		at = t
	if at < Rules.TRANSITION_END or at >= Rules.ENDGAME_START or not Scoring.ALTERNATE:
		return true
	var shift := int((at - Rules.TRANSITION_END) / Scoring.SHIFT_LENGTH)   # 0..3 in 2026
	var inactive_first := alliance == (first_inactive if first_inactive != "" else "blue")
	return (shift % 2 == 1) == inactive_first


func step(commands: Array) -> void:
	if over:
		return
	for i in robots.size():
		var r = robots[i]
		var c: Dictionary = commands[i] if i < commands.size() else {}
		if not r.downtime.is_empty() and r.is_dead(t):
			c = {}   # realism: a broken robot just sits there (and holds still: no intake, no shot, no climb)
			c["intake"] = false
		r.drive(DT, c.get("forward", 0.0), c.get("turn", 0.0), c.get("strafe", 0.0), field)
		r.intake_on = c.get("intake", true)
		_climb(r, int(c.get("climb", 0)))
		_shoot(r, c.get("shoot", false), c.get("shot_speed", -1.0))
	_robot_contacts()
	_robots_and_fuel()
	_outposts()
	fuel.step(DT, field)
	for ev in fuel.scored:
		var pts := _score_fuel(ev[0])
		if ev[1] >= 0 and robots[ev[1]].alliance == ev[0]:
			stats[ev[1]].fuel_points += pts
	t += DT
	if first_inactive == "" and t >= Rules.AUTO_END + Rules.AUTO_SCORING_GRACE:
		if auto_fuel.blue != auto_fuel.red:
			first_inactive = "blue" if auto_fuel.blue > auto_fuel.red else "red"
		else:
			first_inactive = "blue" if rng.randf() < 0.5 else "red"
	if t >= Rules.MATCH_END:
		_final_tower_points()
		over = true


## Returns the points this FUEL earned (scoring.gd: points per piece, AUTO bonus, inactive HUB penalty).
func _score_fuel(hub: String) -> int:
	var s: Dictionary = score[hub]
	var pts: int = Scoring.PIECE_POINTS
	if t <= Rules.AUTO_END + Rules.AUTO_SCORING_GRACE:
		s.auto_fuel += 1
		auto_fuel[hub] += 1
		pts *= Scoring.AUTO_MULT
	elif hub_active(hub) or hub_active(hub, t - Rules.INACTIVE_GRACE):
		s.teleop_fuel += 1
	else:
		s.inactive_fuel += 1
		pts = Scoring.INACTIVE_POINTS
	s.total += pts
	return pts


## The known field for this robot's size (shared by every robot of that size).
func known_map(r) -> KnownMap:
	var key := "%.3f:%.3f" % [r.radius(), r.height]
	if not _known_maps.has(key):
		_known_maps[key] = KnownMap.new(field, r.radius(), r.height)
	return _known_maps[key]


func _foul(r, rule: String, points: int) -> void:
	var key := "%s:%s" % [label(r), rule]
	if _foul_cooldown.has(key) and t - _foul_cooldown[key] < 3.0:
		return
	_foul_cooldown[key] = t
	var other := "red" if r.alliance == "blue" else "blue"
	stats[robots.find(r)].foul_points += points
	fouls.append([t, r.alliance, label(r), rule, points])
	score[other].foul_points += points
	score[other].total += points


func _shoot(r, want: bool, speed: float) -> void:
	r.shoot_cooldown -= DT
	if not want or r.held.is_empty() or r.shoot_cooldown > 0.0 or r.climbing > 0 or r.climbed > 0:
		return
	# The shooter only fires when the robot is stopped, in range and (fixed shooter) facing its HUB.
	if not r.shot_ready(Rules.hub_center(r.alliance)):
		return
	r.shoot_cooldown = 1.0 / r.shot_rate
	# G407: a robot may only launch FUEL into its HUB with its bumpers at least partly in its ALLIANCE ZONE.
	var near_edge: float = r.pos.x - r.half_size if r.alliance == "blue" else r.pos.x + r.half_size
	var k := robots.find(r)
	stats[k].shots += 1
	if not Rules.in_alliance_zone(near_edge, r.alliance):
		_foul(r, "G407 launched outside its ALLIANCE ZONE", Rules.MAJOR_FOUL)
	else:
		stats[k].shots_in_zone += 1
	var hub := Rules.hub_center(r.alliance)
	var dir: Vector2 = r.forward_dir()
	var muzzle: Vector2 = r.pos + dir * (r.half_size * 0.5)
	if r.turret:
		# Aim at where the HUB will be relative to the robot when the ball arrives: the ball keeps the robot's
		# velocity, so aim at hub - velocity x flight time (a few fixed-point steps).
		muzzle = r.pos
		var aim := hub
		for _it in 4:
			var d := muzzle.distance_to(aim)
			var v: float = r.ballistic_speed(d)
			if v < 0.0:
				break
			aim = hub - r.vel * (d / (v * cos(r.hood_angle)))
		dir = (aim - muzzle).normalized()
		if speed < 0.0:
			speed = r.ballistic_speed(muzzle.distance_to(aim))
	if speed < 0.0:
		speed = r.ballistic_speed(muzzle.distance_to(hub))
		if speed < 0.0:
			speed = r.shot_speed_range.y
	speed = clampf(speed, r.shot_speed_range.x, r.shot_speed_range.y)
	# Real shooters are not perfect: a little spread in direction and exit speed.
	dir = dir.rotated(rng.randfn(0.0, SHOT_SPREAD_ANGLE * r.spread_scale * Piece.SPREAD))
	speed *= 1.0 + rng.randfn(0.0, SHOT_SPREAD_SPEED * r.spread_scale * Piece.SPREAD)
	var i: int = r.held.pop_back()
	var horiz: Vector2 = dir * speed * cos(r.hood_angle) + r.vel
	fuel.launch(i, muzzle, r.shot_height, horiz, speed * sin(r.hood_angle), r.alliance, k)
	r.shots += 1


func _climb(r, level: int) -> void:
	if r.climbing > 0:
		r.climb_timer -= DT
		if r.climb_timer <= 0.0:
			r.climbed = r.climbing
			r.climbing = 0
			if t < Rules.AUTO_END:
				var others := 0
				for o in robots:
					if o.alliance == r.alliance and o.climbed_in_auto:
						others += 1
				if others < Rules.TOWER_AUTO_L1_MAX_ROBOTS:
					r.climbed_in_auto = true
					stats[robots.find(r)].climb_points += Scoring.tower_auto()
					score[r.alliance].tower += Scoring.tower_auto()
					score[r.alliance].total += Scoring.tower_auto()
		return
	# A robot that climbed in AUTO comes back down for TELEOP (it may climb again in END GAME).
	if r.climbed > 0 and r.climbed_in_auto and t >= Rules.AUTO_END and t < Rules.ENDGAME_START:
		r.climbed = 0
	if level <= 0 or r.climbed > 0 or r.climb_levels <= 0:
		return
	var in_auto := t < Rules.AUTO_END
	if not in_auto and t < Rules.ENDGAME_START:
		return   # TELEOP climbs only count at the end: allowed from END GAME on
	var tower: Rect2 = field.towers[r.alliance]
	var q := Vector2(clampf(r.pos.x, tower.position.x, tower.end.x), clampf(r.pos.y, tower.position.y, tower.end.y))
	if r.pos.distance_to(q) > r.half_size + 0.05:
		return   # must touch its own TOWER
	level = 1 if in_auto else mini(level, r.climb_levels)
	r.climbing = level
	r.climb_timer = r.climb_time[level - 1]
	r.vel = Vector2.ZERO


func _final_tower_points() -> void:
	for r in robots:
		if r.climbed > 0:   # (a robot that climbed in AUTO came down for TELEOP; this is its END GAME climb)
			var pts: int = Scoring.tower_teleop(r.climbed)
			stats[robots.find(r)].climb_points += pts
			score[r.alliance].tower += pts
			score[r.alliance].total += pts


## Robots are circles for contacts: they push each other apart. Fouls: G420 (END GAME: no contact with an
## opponent touching its own TOWER) and G418 (no PIN for more than 3 s: touching an opponent that is
## stuck against a wall or element).
func _robot_contacts() -> void:
	for i in robots.size():
		for j in range(i + 1, robots.size()):
			var a = robots[i]
			var b = robots[j]
			var d: Vector2 = b.pos - a.pos
			var need: float = a.radius() + b.radius()
			var key := "%d:%d" % [i, j]
			if d.length() >= need:
				_contact_time.erase(key)
				continue
			var nrm: Vector2 = d.normalized() if d.length() > 1e-6 else Vector2.RIGHT
			var push: float = (need - d.length()) / 2.0
			var a_stuck: bool = a.climbing > 0 or a.climbed > 0
			var b_stuck: bool = b.climbing > 0 or b.climbed > 0
			if not a_stuck:
				a.pos -= nrm * (push * (2.0 if b_stuck else 1.0))
			if not b_stuck:
				b.pos += nrm * (push * (2.0 if a_stuck else 1.0))
			if a.alliance == b.alliance:
				stats[i].ally_contact += DT   # seconds spent bumping into a teammate
				stats[j].ally_contact += DT
				continue
			_contact_time[key] = _contact_time.get(key, 0.0) + DT
			if t >= Rules.ENDGAME_START:
				for pair in [[a, b], [b, a]]:
					var victim = pair[1]
					var tower: Rect2 = field.towers[victim.alliance]
					if tower.grow(victim.half_size + 0.05).has_point(victim.pos):
						_foul(pair[0], "G420 contact with an opponent at its TOWER", Rules.MAJOR_FOUL)
			if _contact_time[key] > Rules.PIN_LIMIT:
				# The one pushing (moving towards the other) pins the one that cannot move away.
				var pinner = a if a.vel.dot(nrm) > b.vel.dot(-nrm) else b
				_foul(pinner, "G418 PIN longer than 3 s", Rules.MINOR_FOUL)
				_contact_time[key] = 0.0


## Intake: floor FUEL in a robot's intake mouth is collected (up to capacity). Bodies push floor FUEL.
func _robots_and_fuel() -> void:
	for r in robots:
		r.intake_cooldown -= DT
		var rr: float = r.radius() + Piece.RADIUS
		var box := Rect2(r.pos - Vector2.ONE * (rr + Piece.DIAMETER), Vector2.ONE * 2.0 * (rr + Piece.DIAMETER))
		for i in fuel.n:
			if fuel.state[i] != Fuel.FLOOR or not box.has_point(fuel.pos[i]):
				continue
			if r.intake_on and r.held.size() < r.capacity and r.climbing == 0 and r.climbed == 0 \
					and r.intake_cooldown <= 0.0 and r.intake_rect_contains(fuel.pos[i]):
				r.intake_cooldown = r.intake_interval
				fuel.state[i] = Fuel.HELD
				r.held.append(i)
				var ri := robots.find(r)
				stats[ri].collected += 1
				if fuel.fresh[i] > 0.0:
					fuel.fresh[i] = 0.0
					# Only near a HUB (camping at its exits); a stray released ball met further out is incidental.
					if r.pos.distance_to(field.hubs.blue.get_center()) < G408_RANGE or r.pos.distance_to(field.hubs.red.get_center()) < G408_RANGE:
						_g408(r, ri)
				continue
			var d: Vector2 = fuel.pos[i] - r.pos
			if d.length() < rr:
				var nrm: Vector2 = d.normalized() if d.length() > 1e-6 else r.forward_dir()
				fuel.pos[i] = r.pos + nrm * rr
				var away: float = maxf(r.vel.dot(nrm), 0.0)
				fuel.vel[i] = nrm * (away * 1.1 + 0.1) + (fuel.vel[i] - nrm * fuel.vel[i].dot(nrm)) * 0.5
				fuel.awake[i] = 1


## True if FUEL a HUB just released is about to enter this robot's intake near a HUB: a driver who knows G408
## switches the intake off for that moment (used by the scripted drivers and F.E.L.I.X.'s coded skills).
func fresh_ball_ahead(r) -> bool:
	if r.pos.distance_to(field.hubs.blue.get_center()) >= G408_RANGE + 0.5 and r.pos.distance_to(field.hubs.red.get_center()) >= G408_RANGE + 0.5:
		return false
	var fwd: Vector2 = r.intake_dir()
	var rt: Vector2 = r.right_dir()
	for i in fuel.n:
		if fuel.state[i] != Fuel.FLOOR or fuel.fresh[i] <= 0.0:
			continue
		var rel: Vector2 = fuel.pos[i] - r.pos
		var ahead := rel.dot(fwd)
		if ahead > 0.0 and ahead < r.half_size + 0.6 and absf(rel.dot(rt)) < r.intake_width / 2.0 + 0.1:
			return true
	return false


## G408 "Don't catch FUEL": a robot may not take control of FUEL a HUB just released. Each catch is a MINOR
## FOUL (one per 3 s); 5 or more catches within 10 s is camping at the HUB to collect ("strategic"): MAJOR.
func _g408(r, ri: int) -> void:
	var times: Array = _caught.get(ri, [])
	times.append(t)
	while not times.is_empty() and t - times[0] > 10.0:
		times.pop_front()
	_caught[ri] = times
	if times.size() >= 5:
		_foul(r, "G408 camping at the HUB to catch released FUEL", Rules.MAJOR_FOUL)
	else:
		_foul(r, "G408 caught FUEL released by the HUB", Rules.MINOR_FOUL)


## OUTPOST: the human player passes FUEL from the chute through the floor opening to a robot of their
## alliance waiting in front of it.
func _outposts() -> void:
	for a in ["blue", "red"]:
		_outpost_timer[a] -= DT
		if _outpost_timer[a] > 0.0:
			continue
		var opening: Rect2 = field.outposts[a]
		var c := opening.get_center()
		var waiting := false
		for r in robots:
			if r.alliance == a and r.pos.distance_to(c) < OUTPOST_REACH + r.half_size and r.held.size() < r.capacity:
				waiting = true
		if not waiting:
			continue
		for i in fuel.n:
			if fuel.state[i] == Fuel.CHUTE and fuel.owner[i] == a:
				var s := Rules.side(a)
				fuel.drop(i, c + Vector2(s * (Piece.RADIUS + 0.06), 0.0), Vector2(s * 1.2, 0.0))
				fuel.owner[i] = ""
				_outpost_timer[a] = OUTPOST_FEED_INTERVAL
				break


func ranking_points(alliance: String) -> Dictionary:
	var other := "red" if alliance == "blue" else "blue"
	var s: Dictionary = score[alliance]
	var fuel_in := int(s.auto_fuel) + int(s.teleop_fuel)
	var rp := {"win": 0, "energized": fuel_in >= Rules.RP_ENERGIZED, "supercharged": fuel_in >= Rules.RP_SUPERCHARGED,
		"traversal": int(s.tower) >= Rules.RP_TRAVERSAL}
	if s.total > score[other].total:
		rp.win = 3
	elif s.total == score[other].total:
		rp.win = 1
	return rp
