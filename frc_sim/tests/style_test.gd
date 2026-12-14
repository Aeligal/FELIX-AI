## style_brain.gd: scripted opponents with clearly different styles, and FELIX_SCRIPTED=styles / =NAME in ai_match.gd.
##   godot --headless --path frc_sim --script res://tests/style_test.gd
extends SceneTree

const AiMatch = preload("res://scripts/ai_match.gd")
const Style = preload("res://scripts/style_brain.gd")
const Scout = preload("res://scripts/scout.gd")
const FelixObs = preload("res://scripts/felix_obs.gd")
const FelixPilot = preload("res://scripts/felix_pilot.gd")
const Rules = preload("res://scripts/rules.gd")

enum { COLLECT, SCORE, CLIMB, DEFEND, HERD, REFILL }
var fails := 0


func _check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _reset(mode: String, seed: int) -> AiMatch:
	OS.set_environment("FELIX_SCRIPTED", mode)
	var m := AiMatch.new()
	m.handle(JSON.stringify({"cmd": "reset", "seed": seed, "felix": [0, 1, 2]}))
	return m


## 100 s of a match: BLUE (F.E.L.I.X.'s seats) only collects and scores by the clock, RED plays `style`.
## Returns RED's share of decisions per behaviour, RED's mean x in its own frame / field length, RED's score, and
## BLUE's mean opponent profile.
func _play(style: String) -> Dictionary:
	var m := _reset(style, 21)
	var used := [0.0, 0.0, 0.0, 0.0, 0.0, 0.0]
	var x := 0.0
	var n := 0.0
	var reply := {}
	for s in 500:
		var act := [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]
		act[SCORE if m.core.hub_active("blue") and s % 50 > 25 else COLLECT] = 1.0
		reply = JSON.parse_string(m.handle(JSON.stringify({"cmd": "step", "actions": [act, act, act]})))
		if m.core.t < Rules.TRANSITION_END:
			continue
		for i in [3, 4, 5]:
			used[m.pilots[i].behaviour] += 1.0
			x += Rules.for_alliance(m.core.robots[i].pos, "red").x / Rules.FIELD_LENGTH
			n += 1.0
	for k in 6:
		used[k] /= n
	var profile := PackedFloat32Array()
	profile.resize(Scout.SIZE)
	for i in 3:
		for k in Scout.SIZE:
			profile[k] += reply.obs[i][FelixObs.OBS_SIZE - Scout.SIZE + k] / 3.0
	return {"used": used, "x": x / n, "score": float(m.core.score.red.total), "profile": profile}


func _initialize() -> void:
	_check(Style.STYLES == ["defence", "hoard", "cycle", "zone"], "four styles")
	# Who plays what.
	_check(_reset("defence", 4).style == "defence" and _reset("zone", 4).style == "zone", "FELIX_SCRIPTED=NAME: that style in every match")
	var seen := {}
	for seed in 12:
		seen[_reset("styles", seed).style] = true
	_check(seen.size() == 6 and seen.has("") and seen.has("meco") and seen.has("hoard"), "FELIX_SCRIPTED=styles: scripted drivers, MECO-style and the four styles in turn")
	_check(_reset("", 3).style == "" and _reset("meco", 3).meco and _reset("mix", 5).meco and not _reset("mix", 6).meco, "the earlier modes are unchanged")

	# A match of each: the styles look different on the field.
	var r := {}
	for st in Style.STYLES:
		r[st] = _play(st)
		var u: Array = r[st].used
		print("     %-8s collect %2.0f%%  score %2.0f%%  defend %2.0f%%  herd %2.0f%%  refill %2.0f%%   mean x %.2f   scored %d   profile: my zone %.2f  their zone %.2f  near my HUB %.2f  rate %.2f" % [
			st, 100 * u[COLLECT], 100 * u[SCORE], 100 * u[DEFEND], 100 * u[HERD], 100 * u[REFILL], r[st].x, int(r[st].score),
			r[st].profile[Scout.IN_MY_ZONE], r[st].profile[Scout.IN_THEIR_ZONE], r[st].profile[Scout.NEAR_MY_HUB], r[st].profile[Scout.SCORE_RATE]])
	_check(r.defence.used[DEFEND] > 0.4, "defence: DEFEND is its most used behaviour (two robots of three, less their scoring trips)")
	_check(r.hoard.used[HERD] > 0.4, "hoard: HERD is its most used behaviour")
	_check(r.cycle.used[DEFEND] == 0.0 and r.cycle.used[HERD] == 0.0 and r.cycle.used[SCORE] > 0.2, "cycle: only collects and scores")
	_check(r.zone.used[COLLECT] < 0.05 and r.zone.x < 0.25, "zone: stays on its own side (mean x %.2f; COLLECT only when the pilot gives up a stalled SCORE)" % r.zone.x)
	_check(r.defence.x > r.cycle.x and r.cycle.x > r.zone.x, "defence plays furthest forward, zone furthest back")
	for st in Style.STYLES:
		_check(r[st].score > 0.0, "%s scores (%d)" % [st, int(r[st].score)])

	# F.E.L.I.X.'s opponent profile (scout.gd) tells them apart.
	_check(r.defence.profile[Scout.NEAR_MY_HUB] > r.zone.profile[Scout.NEAR_MY_HUB] + 0.2, "profile: defence is at my HUB, zone is not")
	_check(r.zone.profile[Scout.IN_THEIR_ZONE] > r.defence.profile[Scout.IN_THEIR_ZONE] + 0.2, "profile: zone stays in its own zone")
	OS.set_environment("FELIX_SCRIPTED", "")
	print("style_test: %d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
