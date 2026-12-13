## How well a F.E.L.I.X. robot keeps track of the other robots (vision/world_model.gd), measured in real matches:
## ghost tracks (it must not hold many more tracks than there are robots) and how far its estimate of a robot it
## lost sight of is from the nearest real robot of that team.
##   godot --headless --path frc_sim --script res://tests/tracking_test.gd [-- --predictor]   (--predictor: with the learned path predictor)
extends SceneTree

const AiMatch = preload("res://scripts/ai_match.gd")
const VisionUnit = preload("res://scripts/vision/vision_unit.gd")


func _initialize() -> void:
	if OS.get_cmdline_user_args().has("--predictor"):
		OS.set_environment("FELIX_PREDICTOR", "1")
	var tracks := 0.0
	var samples := 0
	var born := 0
	var err_recent := 0.0   # tracks unseen for up to 1 s
	var n_recent := 0
	var err_old := 0.0      # unseen 1 .. 6 s
	var n_old := 0
	for seed in [11, 12]:
		var m := AiMatch.new()
		m.handle(JSON.stringify({"cmd": "reset", "seed": seed, "felix": [0, 1, 2, 3, 4, 5]}))
		var rng := RandomNumberGenerator.new()
		rng.seed = seed
		var acts: Array = []
		for s in 250:
			if s % 15 == 0:
				acts = []
				for i in 6:
					acts.append([rng.randf(), rng.randf(), 0, rng.randf(), rng.randf(), rng.randf(), rng.randf_range(-1, 1)])
			m.handle(JSON.stringify({"cmd": "step", "actions": acts}))
			for i in 6:
				var wm = m.obs[i].vision.model
				tracks += wm.tracks.size()
				samples += 1
				for e in wm.estimates(m.core.t, false):
					if e.age < 0.05 or e.hits < 2:
						continue
					var best := INF
					for j in 6:
						if j != i and m.core.robots[j].alliance == e.team:
							best = minf(best, m.core.robots[j].pos.distance_to(e.pos))
					if e.age <= 1.0:
						err_recent += best
						n_recent += 1
					else:
						err_old += best
						n_old += 1
		for i in 6:
			born += m.obs[i].vision.model.next_id
	var per := tracks / samples
	var er := err_recent / maxf(n_recent, 1)
	var eo := err_old / maxf(n_old, 1)
	print("tracks held per robot %.1f (5 other robots exist); new tracks per robot per minute %.0f" % [per, born / 12.0 / (250 * 0.2 / 60.0)])
	print("lost robots: error %.2f m up to 1 s after the last sighting, %.2f m after 1-6 s" % [er, eo])
	var ok := per < 12.0 and er < 1.6   # with the broken learned predictor of 2026-10: 21 tracks, 1.8 m
	print("ALL PASS" if ok else "FAIL")
	quit(0 if ok else 1)
