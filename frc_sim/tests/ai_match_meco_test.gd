## ai_match.gd with FELIX_SCRIPTED: who drives the robots F.E.L.I.X. does not.
##   godot --headless --path frc_sim --script res://tests/ai_match_meco_test.gd
extends SceneTree

const AiMatch = preload("res://scripts/ai_match.gd")
const FelixPilot = preload("res://scripts/felix_pilot.gd")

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


func _initialize() -> void:
	_check(not _reset("", 3).meco, "default: scripted drivers")
	_check(_reset("meco", 4).meco, "meco: MECO-style in every match")
	_check(_reset("mix", 5).meco and not _reset("mix", 6).meco, "mix: MECO-style in odd-seed matches only")

	# A whole match against MECO-style: the red robots (MECO-style) change behaviour and score.
	var m := _reset("meco", 7)
	var act := [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]
	act[0] = 1.0                             # F.E.L.I.X. robots just collect
	var seen := {}
	var reply := {}
	while not reply.get("done", false):
		reply = JSON.parse_string(m.handle(JSON.stringify({"cmd": "step", "actions": [act, act, act]})))
		for i in [3, 4, 5]:
			seen[m.pilots[i].behaviour] = true
	_check(seen.size() >= 2, "MECO-style robots switch behaviours (%d seen)" % seen.size())
	_check(float(reply.result.score.red) > 0.0, "MECO-style side scores (%d)" % int(reply.result.score.red))
	OS.set_environment("FELIX_SCRIPTED", "")
	print("ai_match_meco_test: %d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
