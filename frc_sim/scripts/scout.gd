## The opponent profile one F.E.L.I.X. robot builds during a match, from what it sees anyway: where the opponents
## are, which side they work, how fast they drive, how fast they score, how much they lean on it. It costs the robot
## nothing: it keeps playing, and every decision the numbers below are updated and given to its network
## (felix_obs.gd, the last SCOUT_EXTRA inputs), so the network can choose differently against different opponents.
## The profile is about the opposing ALLIANCE, not single robots: the camera's track numbers do not stay on one robot.
## Everything is in the robot's alliance frame (x from its own wall), so one network plays either colour.
extends RefCounted

const Rules = preload("res://scripts/rules.gd")

const SIZE := 12
const EVIDENCE := 0            # sightings so far / 300 (how much the rest can be trusted)
const IN_MY_ZONE := 1          # share of sightings in its alliance zone ...
const IN_NEUTRAL := 2          # ... in the NEUTRAL ZONE ...
const IN_THEIR_ZONE := 3       # ... in the opponents' zone (the three add up to 1)
const NEAR_MY_HUB := 4         # share of sightings within NEAR_HUB m of its HUB (defenders, ball thieves)
const RECENT_MY_ZONE := 5      # like IN_MY_ZONE, but the last RECENT_S seconds count most (a change of plan shows here)
const SIDE := 6                # where across the field they work the NEUTRAL ZONE: -1 .. 1, 0 = centre or unknown
const SIDE_SPREAD := 7         # how spread out across the field they are there (0 = one lane)
const SPEED := 8               # their mean speed / 5 m/s
const RECENT_SCORE_RATE := 9   # their points per second / 4, the last RECENT_S seconds count most
const SCORE_RATE := 10         # their points per second / 4 over the whole match
const CONTACT := 11            # share of the recent time an opponent was touching it

const NEAR_HUB := 3.0
const RECENT_S := 15.0
const FULL_EVIDENCE := 300.0
const RATE_SCALE := 4.0

var _t := 0.0
var _n := 0.0
var _zone := [0.0, 0.0, 0.0]
var _near_hub := 0.0
var _recent_zone := 0.0
var _side_n := 0.0
var _side_sum := 0.0
var _side_sq := 0.0
var _speed_sum := 0.0
var _points := 0.0
var _recent_rate := 0.0
var _contact := 0.0


## t: match time (s). sightings: the opponents it sees NOW, [position, velocity] in the field frame.
## opp_points: the opponents' score (public). contact: an opponent is touching it.
func update(t: float, alliance: String, sightings: Array, opp_points: float, contact: bool) -> void:
	var dt := t - _t
	if dt <= 0.0:
		return
	var k := 1.0 - exp(-dt / RECENT_S)
	_recent_rate += (maxf(opp_points - _points, 0.0) / dt - _recent_rate) * k
	_contact += ((1.0 if contact else 0.0) - _contact) * k
	_points = opp_points
	_t = t
	if sightings.is_empty():
		return
	var mine := 0.0
	var hub := Rules.hub_center(alliance)
	for sg in sightings:
		var p := Rules.for_alliance(sg[0], alliance)
		var z := 0 if p.x < Rules.ALLIANCE_ZONE_DEPTH else (2 if p.x > Rules.FIELD_LENGTH - Rules.ALLIANCE_ZONE_DEPTH else 1)
		_zone[z] += 1.0
		_n += 1.0
		_speed_sum += (sg[1] as Vector2).length()
		if (sg[0] as Vector2).distance_to(hub) < NEAR_HUB:
			_near_hub += 1.0
		if z == 0:
			mine += 1.0
		elif z == 1:
			var y := p.y / Rules.FIELD_WIDTH * 2.0 - 1.0
			_side_n += 1.0
			_side_sum += y
			_side_sq += y * y
	_recent_zone += (mine / sightings.size() - _recent_zone) * k


func features() -> PackedFloat32Array:
	var o := PackedFloat32Array()
	o.resize(SIZE)
	if _n > 0.0:
		o[EVIDENCE] = minf(_n / FULL_EVIDENCE, 1.0)
		o[IN_MY_ZONE] = _zone[0] / _n
		o[IN_NEUTRAL] = _zone[1] / _n
		o[IN_THEIR_ZONE] = _zone[2] / _n
		o[NEAR_MY_HUB] = _near_hub / _n
		o[RECENT_MY_ZONE] = clampf(_recent_zone, 0.0, 1.0)
		o[SPEED] = minf(_speed_sum / _n / 5.0, 1.2)
	if _side_n > 0.0:
		var mean := _side_sum / _side_n
		o[SIDE] = clampf(mean, -1.0, 1.0)
		o[SIDE_SPREAD] = clampf(sqrt(maxf(_side_sq / _side_n - mean * mean, 0.0)), 0.0, 1.0)
	o[RECENT_SCORE_RATE] = clampf(_recent_rate / RATE_SCALE, 0.0, 1.0)
	if _t > 0.0:
		o[SCORE_RATE] = clampf(_points / _t / RATE_SCALE, 0.0, 1.0)
	o[CONTACT] = clampf(_contact, 0.0, 1.0)
	return o
