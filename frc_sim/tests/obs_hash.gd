## Prints a hash of every observation of a short all-F.E.L.I.X. match (fixed seed and actions). A speed-up of the
## observation code must leave it unchanged: run before and after.
##   godot --headless --path frc_sim --script res://tests/obs_hash.gd
extends SceneTree

const AiMatch = preload("res://scripts/ai_match.gd")


func _initialize() -> void:
	var out := PackedStringArray()
	for seed in [11, 12, 14]:
		var m := AiMatch.new()
		var h := hash(m.handle(JSON.stringify({"cmd": "reset", "seed": seed, "felix": [0, 1, 2, 3, 4, 5]})))
		var rng := RandomNumberGenerator.new()
		rng.seed = seed
		var acts: Array = []
		for s in 150:
			if s % 10 == 0:
				acts = []
				for i in 6:
					var a: Array = []
					for k in 7:
						a.append(snappedf(rng.randf_range(-1, 1), 0.01))
					acts.append(a)
			h = hash([h, m.handle(JSON.stringify({"cmd": "step", "actions": acts}))])
		out.append(str(h))
	print("OBS HASH ", " ".join(out))
	quit(0)
