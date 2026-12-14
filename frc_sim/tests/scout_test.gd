## scout.gd: the opponent profile a F.E.L.I.X. robot builds during a match, and its place in the observation.
##   godot --headless --path frc_sim --script res://tests/scout_test.gd
extends SceneTree

const Scout = preload("res://scripts/scout.gd")
const Rules = preload("res://scripts/rules.gd")
const AiMatch = preload("res://scripts/ai_match.gd")
const FelixObs = preload("res://scripts/felix_obs.gd")

var fails := 0


func _check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


## Feeds the same sightings every 0.2 s from t0 to t1. pts_per_s: the opponents' scoring rate in that time.
func _feed(s: Scout, alliance: String, t0: float, t1: float, sightings: Array, pts_per_s := 0.0, contact := false, points0 := 0.0) -> float:
	var t := t0
	var points := points0
	while t < t1 - 1e-6:
		t += 0.2
		points += pts_per_s * 0.2
		s.update(t, alliance, sightings, points, contact)
	return points


func _initialize() -> void:
	var s := Scout.new()
	var f := s.features()
	var zero := true
	for v in f:
		zero = zero and v == 0.0
	_check(f.size() == Scout.SIZE and zero, "a new profile is %d zeros" % Scout.SIZE)

	# Opponents camping at BLUE's HUB.
	var at_hub: Vector2 = Rules.hub_center("blue") + Vector2(-1.2, 0.5)
	_feed(s, "blue", 0.0, 30.0, [[at_hub, Vector2.ZERO]])
	f = s.features()
	_check(f[Scout.EVIDENCE] > 0.3, "evidence grows with sightings (%.2f)" % f[Scout.EVIDENCE])
	_check(f[Scout.IN_MY_ZONE] > 0.95 and f[Scout.IN_NEUTRAL] < 0.05 and f[Scout.IN_THEIR_ZONE] < 0.05, "opponents in my zone")
	_check(f[Scout.NEAR_MY_HUB] > 0.95, "opponents at my HUB")
	_check(f[Scout.SPEED] == 0.0, "standing opponents: speed 0")

	# The same situation seen by RED gives the same numbers (alliance frame).
	var sr := Scout.new()
	_feed(sr, "red", 0.0, 30.0, [[Rules.for_alliance(at_hub, "red"), Vector2.ZERO]])
	var same := true
	var fr := sr.features()
	for k in Scout.SIZE:
		same = same and absf(f[k] - fr[k]) < 1e-5
	_check(same, "RED's profile of the mirrored situation is the same")

	# Opponents change plan mid-match: the recent value follows, the whole-match value averages.
	s = Scout.new()
	var far := Vector2(Rules.FIELD_LENGTH - 2.0, 4.0)
	_feed(s, "blue", 0.0, 60.0, [[far, Vector2.ZERO]])
	_check(s.features()[Scout.IN_THEIR_ZONE] > 0.95 and s.features()[Scout.RECENT_MY_ZONE] < 0.05, "60 s in their own zone")
	_feed(s, "blue", 60.0, 80.0, [[at_hub, Vector2.ZERO]])
	f = s.features()
	_check(absf(f[Scout.IN_MY_ZONE] - 0.25) < 0.03, "whole match: 25%% of sightings in my zone (%.2f)" % f[Scout.IN_MY_ZONE])
	_check(f[Scout.RECENT_MY_ZONE] > 0.7, "recent: they moved into my zone (%.2f)" % f[Scout.RECENT_MY_ZONE])

	# Which side of the NEUTRAL ZONE they work, and how fast they drive.
	s = Scout.new()
	_feed(s, "blue", 0.0, 20.0, [[Vector2(Rules.CENTER.x, 1.0), Vector2(2.5, 0.0)], [Vector2(Rules.CENTER.x + 1.0, 1.4), Vector2(0.0, 2.5)]])
	f = s.features()
	_check(f[Scout.IN_NEUTRAL] > 0.95 and f[Scout.SIDE] < -0.6 and f[Scout.SIDE_SPREAD] < 0.2, "they work the low-y side (%.2f, spread %.2f)" % [f[Scout.SIDE], f[Scout.SIDE_SPREAD]])
	_check(absf(f[Scout.SPEED] - 0.5) < 0.02, "speed 2.5 m/s -> 0.5 (%.2f)" % f[Scout.SPEED])
	sr = Scout.new()
	_feed(sr, "red", 0.0, 20.0, [[Vector2(Rules.CENTER.x, 1.0), Vector2.ZERO]])
	_check(sr.features()[Scout.SIDE] > 0.6, "for RED the same field side is the other side of its frame")
	s = Scout.new()
	_feed(s, "blue", 0.0, 20.0, [[Vector2(Rules.CENTER.x, 0.8), Vector2.ZERO], [Vector2(Rules.CENTER.x, Rules.FIELD_WIDTH - 0.8), Vector2.ZERO]])
	f = s.features()
	_check(absf(f[Scout.SIDE]) < 0.05 and f[Scout.SIDE_SPREAD] > 0.6, "both sides: centre, wide spread (%.2f)" % f[Scout.SIDE_SPREAD])

	# Their scoring rate: recent against the whole match.
	s = Scout.new()
	var pts := _feed(s, "blue", 0.0, 60.0, [], 2.0)
	f = s.features()
	_check(absf(f[Scout.SCORE_RATE] - 0.5) < 0.03 and absf(f[Scout.RECENT_SCORE_RATE] - 0.5) < 0.05, "2 points/s -> 0.5 (%.2f, recent %.2f)" % [f[Scout.SCORE_RATE], f[Scout.RECENT_SCORE_RATE]])
	_feed(s, "blue", 60.0, 100.0, [], 0.0, false, pts)
	f = s.features()
	_check(f[Scout.RECENT_SCORE_RATE] < 0.05 and f[Scout.SCORE_RATE] > 0.25, "they stopped scoring: recent %.2f, match %.2f" % [f[Scout.RECENT_SCORE_RATE], f[Scout.SCORE_RATE]])
	_check(f[Scout.EVIDENCE] == 0.0, "no sightings: no evidence")

	# Being defended: an opponent in contact with it.
	s = Scout.new()
	_feed(s, "blue", 0.0, 40.0, [], 0.0, true)
	_check(s.features()[Scout.CONTACT] > 0.9, "always in contact")
	_feed(s, "blue", 40.0, 80.0, [], 0.0, false)
	_check(s.features()[Scout.CONTACT] < 0.1, "contact fades when it stops")

	# In the observation: the last SCOUT_EXTRA values; they fill in during a match and stay in range.
	_check(FelixObs.OBS_SIZE == FelixObs.BASE_SIZE + FelixObs.VISION_EXTRA + FelixObs.ROBOT_EXTRA + FelixObs.GAME_EXTRA + FelixObs.SCOUT_EXTRA + FelixObs.HABIT_EXTRA + FelixObs.MEMORY_EXTRA
		and FelixObs.SCOUT_EXTRA == Scout.SIZE, "observation = the earlier values + the profile")
	var m := AiMatch.new()
	var r = JSON.parse_string(m.handle(JSON.stringify({"cmd": "reset", "seed": 5, "felix": [0, 1, 2, 3, 4, 5]})))
	var tail: Array = r.obs[0].slice(FelixObs.SCOUT_AT, FelixObs.SCOUT_AT + Scout.SIZE)
	_check(tail.max() == 0.0 and tail.min() == 0.0, "match start: empty profile")
	var act := [1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]
	var acts := [act, act, act, act, act, act]
	for k in 150:
		r = JSON.parse_string(m.handle(JSON.stringify({"cmd": "step", "actions": acts})))
	var seen := 0
	var in_range := true
	for i in 6:
		tail = r.obs[i].slice(FelixObs.SCOUT_AT, FelixObs.SCOUT_AT + Scout.SIZE)
		if tail[Scout.EVIDENCE] > 0.0:
			seen += 1
			_check(absf(tail[Scout.IN_MY_ZONE] + tail[Scout.IN_NEUTRAL] + tail[Scout.IN_THEIR_ZONE] - 1.0) < 1e-4, "robot %d: the three zones add up to 1" % i)
		for v in tail:
			in_range = in_range and v >= -1.2 and v <= 1.2
	_check(seen >= 3, "after 30 s most robots have seen opponents (%d of 6)" % seen)
	_check(in_range, "all values within -1.2 .. 1.2")
	print("scout_test: %d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
