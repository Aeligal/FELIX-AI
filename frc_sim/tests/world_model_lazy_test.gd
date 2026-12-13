## The cheap path of the world model (estimates without predicted paths + pred_at for the few that are needed)
## gives exactly the numbers of the full one.
##   godot --headless --path frc_sim --script res://tests/world_model_lazy_test.gd
extends SceneTree

const AiMatch = preload("res://scripts/ai_match.gd")
const WorldModel = preload("res://scripts/vision/world_model.gd")


func _initialize() -> void:
	var m := AiMatch.new()
	m.handle(JSON.stringify({"cmd": "reset", "seed": 12, "felix": [0, 1, 2, 3, 4, 5]}))
	var acts: Array = []
	for i in 6:
		acts.append([0.9, 0.1, 0, 0.3, 0, 0, 0.2 * i - 0.5])
	var fails := 0
	var checked := 0
	for s in 80:
		m.handle(JSON.stringify({"cmd": "step", "actions": acts}))
		for i in 6:
			var wm = m.obs[i].vision.model
			var full: Array = wm.estimates(m.core.t)
			var lazy: Array = wm.estimates(m.core.t, false)
			if full.size() != lazy.size():
				fails += 1
				continue
			for k in full.size():
				if full[k].pos != lazy[k].pos or full[k].vel != lazy[k].vel or not lazy[k].preds.is_empty():
					fails += 1
				for h in WorldModel.HORIZONS.size():
					checked += 1
					if wm.pred_at(lazy[k].tr, m.core.t, WorldModel.HORIZONS[h]) != full[k].preds[h]:
						fails += 1
	print("checked %d predictions, %d differences" % [checked, fails])
	print("ALL PASS" if fails == 0 and checked > 500 else "FAIL")
	quit(0 if fails == 0 and checked > 500 else 1)
