## Debug: drive the scripted policy with the "sensed" guide and print the robot's map when it crashes.
extends SceneTree
const MazeGenerator = preload("res://scripts/maze_generator.gd")
const Scripted = preload("res://scripts/scripted_policy.gd")
const Config = preload("res://scripts/config.gd")

func _initialize() -> void:
	for seed in [11, 12]:
		var r: Dictionary = MazeGenerator.generate(seed, 3, "")
		var core = r.core
		core.guide = "sensed"
		core.max_steps = 600
		var obs: Array = core.reset(seed)
		var res := {}
		for t in 600:
			res = core.step(Scripted.act(obs)[0], Scripted.act(obs)[1])
			obs = res.obs
			if res.done or res.truncated:
				break
		print("seed %d: %s after %d steps at cell %s, waypoint cell %s, bearing obs %.2f %.2f" % [seed, res.event, core.steps,
			Vector2i(core.pos / Config.CELL_SIZE), Vector2i(core.waypoint / Config.CELL_SIZE), obs[7], obs[8]])
		var rc := Vector2i(core.pos / Config.CELL_SIZE)
		for y in range(maxi(0, rc.y - 6), mini(core.level.height, rc.y + 7)):
			var line := ""
			for x in range(maxi(0, rc.x - 10), mini(core.level.width, rc.x + 11)):
				var real := "#" if core.level.is_wall(x, y) else "."
				var m: int = core.smap.cell_state(x, y)
				var c := "?" if m == 0 else ("o" if m == 1 else "X")
				if Vector2i(x, y) == rc: c = "R"
				elif Vector2i(x, y) == Vector2i(core.waypoint / Config.CELL_SIZE): c = "W"
				line += real + c + " "
			print(line)
	quit(0)
