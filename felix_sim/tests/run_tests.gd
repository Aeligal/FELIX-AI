## Headless tests. Run from the top-level project folder:
##   godot --headless --path felix_sim --script res://tests/run_tests.gd
## Exit code 0 = all passed.
extends SceneTree

const Config = preload("res://scripts/config.gd")
const SimCore = preload("res://scripts/sim_core.gd")
const Scripted = preload("res://scripts/scripted_policy.gd")
const AiProtocol = preload("res://scripts/ai_protocol.gd")
const LevelCatalog = preload("res://scripts/level_catalog.gd")
const LevelStats = preload("res://scripts/level_stats.gd")
const LevelManager = preload("res://scripts/level_manager.gd")
const MazeGenerator = preload("res://scripts/maze_generator.gd")
const Movers = preload("res://scripts/movers.gd")
const Lookahead = preload("res://scripts/lookahead_policy.gd")

var failures := 0
var checks := 0


func _initialize() -> void:
	print("== Godot maze tests ==")
	test_level_validates()
	test_bad_levels_rejected()
	test_comment_lines()
	test_level_stats()
	test_all_levels_valid()
	test_scores_increase()
	test_scripted_every_level()
	test_every_level_obs_and_determinism()
	test_scripted_reaches_goal()
	test_wall_hit_and_reset()
	test_determinism()
	test_observation_ranges()
	test_protocol()
	test_protocol_levels()
	test_maze_generator()
	test_protocol_mazes()
	test_mover_parsing()
	test_mover_motion()
	test_mover_collisions_and_rays()
	test_obs_version_2()
	test_obs_version_3()
	test_moving_levels()
	test_moving_generator()
	test_protocol_moving()
	print("== %d checks, %d failures ==" % [checks, failures])
	quit(1 if failures > 0 else 0)


func check(cond: bool, what: String) -> void:
	checks += 1
	if not cond:
		failures += 1
		printerr("FAIL: ", what)


func new_core() -> SimCore:
	var core := SimCore.new()
	var err := core.load_level()
	check(err == "", "level01 loads: " + err)
	return core


func test_level_validates() -> void:
	var core := new_core()
	check(core.level.width == 24 and core.level.height == 14, "level01 is 24 x 14")
	check(core.level.cell_path_length(core.level.start, core.level.goal) > 0, "S->G path exists")
	print("level01: %dx%d, BFS path %d cells, nav path %.1f cells" % [core.level.width,
		core.level.height, core.level.cell_path_length(core.level.start, core.level.goal),
		core.nav.query(core.start_position()).dist])


func test_bad_levels_rejected() -> void:
	var core := SimCore.new()
	check(core.load_level_text("######\n#...G#\n#....#\n######\n") != "", "missing S is rejected")
	check(core.load_level_text("######\n#S...#\n#....#\n######\n") != "", "missing G is rejected")
	check(core.load_level_text("#######\n#S.#.G#\n#..#..#\n#######\n").contains("no path"), "blocked path is rejected")
	check(core.load_level_text("######\n#S.G.#\n#...#\n######\n") != "", "ragged rows are rejected")
	check(core.load_level_text("######\n#S.G.#\n#....#\n######\n") == "", "tiny valid level is accepted")
	check(core.load_level_text("#####\n#S.G#\n#####\n").contains("1 cell wide"), "1-cell-wide corridor is rejected")
	var wide := "#".repeat(Config.MAX_LEVEL_WIDTH + 1)
	var big := wide + "\n#S" + ".".repeat(Config.MAX_LEVEL_WIDTH - 3) + "#\n#" + ".".repeat(Config.MAX_LEVEL_WIDTH - 3) + "G#\n" + wide
	check(core.load_level_text(big).contains("maximum"), "level wider than %d cells is rejected" % Config.MAX_LEVEL_WIDTH)
	var tall := "####\n#S.#\n" + "#..#\n".repeat(Config.MAX_LEVEL_HEIGHT - 3) + "#.G#\n####"
	check(core.load_level_text(tall).contains("maximum"), "level taller than %d cells is rejected" % Config.MAX_LEVEL_HEIGHT)
	# 2-wide everywhere, but the two rooms only share a 1-cell (32 px) gap at an
	# offset: too tight for the robot's 18 px clearance on both sides.
	var offset := "#######\n#S.####\n#..####\n##..###\n##..###\n##..G##\n##...##\n#######"
	var err := core.load_level_text(offset)
	check(err.contains("fits through"), "offset gap too narrow for the robot is rejected (%s)" % err)


func test_comment_lines() -> void:
	var core := SimCore.new()
	var text := ";name=Tiny test\n; a second comment\n;name=ignored\n######\n#S.G.#\n#....#\n######\n"
	check(core.load_level_text(text) == "", "comment lines at the top are accepted")
	check(core.level.name == "Tiny test", "first ;name= sets the name (got '%s')" % core.level.name)
	check(core.level.height == 4, "comment lines are not map rows")
	check(core.load_level_text("######\n#S.G.#\n#....#\n######\n") == "" and core.level.name == "",
		"no comment = no name")
	check(core.load_level_text("######\n; late\n#S.G.#\n#....#\n######\n").contains("comment"),
		"comment after the map starts is rejected")
	var e := LevelCatalog.describe("res://levels/level01.txt", 1)
	check(e.name == "Level 1", "level01 without a name comment is called 'Level 1' (got '%s')" % e.name)


func test_level_stats() -> void:
	var core := SimCore.new()
	# An L-shaped 2-wide corridor: one turn, no dead ends.
	core.load_level_text("#######\n#S...##\n#....##\n####..#\n####..#\n####G.#\n#######")
	var st := LevelStats.compute(core.level)
	check(st.turns == 1 and st.dead_ends == 0, "L corridor: 1 turn, 0 dead ends (got %s)" % st)
	check(st.route_length == 7, "L corridor route length 7 (got %d)" % st.route_length)
	check(st.score == 7 + 3, "score = length + 3 x turns")
	# Same, plus a long side branch going down from the start.
	core.load_level_text("#######\n#S...##\n#....##\n#..#..#\n#..#..#\n#..#G.#\n#..####\n#..####\n#..####\n#..####\n#######")
	st = LevelStats.compute(core.level)
	check(st.dead_ends == 1 and st.turns == 1, "side branch counts as 1 dead end (got %s)" % st)


## Every level file: loads, S and G exist, a path with the robot's clearance
## exists, size limit, 2-wide corridors (all checked by load_level).
func test_all_levels_valid() -> void:
	var cat := LevelCatalog.new()
	var n := cat.discover()
	check(n >= 6, "at least 6 levels found (got %d)" % n)
	for e in cat.entries:
		check(e.error == "", "%s loads: %s" % [e.path, e.error])
		var core := SimCore.new()
		var err := core.load_level(e.path)
		check(err == "", "%s passes the clearance check: %s" % [e.path, err])
		check(core.level.width <= Config.MAX_LEVEL_WIDTH and core.level.height <= Config.MAX_LEVEL_HEIGHT,
			"%s within %dx%d" % [e.path, Config.MAX_LEVEL_WIDTH, Config.MAX_LEVEL_HEIGHT])
		check(core.level.start.x >= 0 and core.level.goal.x >= 0, "%s has S and G" % e.path)
		check(core.level.first_narrow_cell() == Vector2i(-1, -1), "%s has no 1-cell passage" % e.path)
		check(core.nav.query(core.start_position()).dist < 1e8, "%s: nav path from S" % e.path)
		check(e.path.get_file() == "level%02d.txt" % e.number, "%s is level number %d" % [e.path, e.number])
		print("  %-8s %-26s %2dx%-2d route %3d  turns %2d  dead ends %d  score %3d" % [
			e.path.get_file().get_basename(), e.name, e.width, e.height, e.route_length, e.turns, e.dead_ends, e.score])


func test_scores_increase() -> void:
	var cat := LevelCatalog.new()
	cat.discover()
	for i in range(1, cat.count()):
		check(cat.entries[i].score > cat.entries[i - 1].score,
			"difficulty score increases: level %d (%d) > level %d (%d)" % [i + 1, cat.entries[i].score, i, cat.entries[i - 1].score])


## Scripted baseline on every level: at least 18 of 20 seeds (90 %).
func test_scripted_every_level() -> void:
	var cat := LevelCatalog.new()
	cat.discover()
	for e in cat.entries:
		var core := SimCore.new()
		if core.load_level(e.path) != "":
			continue
		var goals := 0
		var steps := 0
		var fails := []
		for seed in range(1, 21):
			var r := run_scripted(core, seed)
			if r.event == "goal":
				goals += 1
				steps += core.steps
			else:
				fails.append("seed %d %s@%d" % [seed, r.event, core.steps])
		print("  scripted %s: %d/20 goals, mean %.0f steps %s" % [e.path.get_file(), goals,
			float(steps) / max(goals, 1), fails])
		check(goals >= 18, "scripted reaches the goal on %s in >= 18/20 seeds (got %d)" % [e.path.get_file(), goals])


## Every level: observations always 11 finite values in range, and the same
## seed + same actions give the same trajectory.
func test_every_level_obs_and_determinism() -> void:
	var cat := LevelCatalog.new()
	cat.discover()
	for e in cat.entries:
		var a := SimCore.new()
		var b := SimCore.new()
		if a.load_level(e.path) != "" or b.load_level(e.path) != "":
			continue
		var bad := 0
		for seed in [3, 77]:
			# Record the scripted policy's actions on core a, then replay them on b.
			var actions: Array = []
			var obs: Array = a.reset(seed)
			bad += obs_problems(obs)
			while true:
				var act: Array[float] = Scripted.act(obs)
				actions.append(act)
				var r := a.step(act[0], act[1])
				obs = r.obs
				bad += obs_problems(obs)
				if r.done or r.truncated:
					break
			check(run_actions(a, seed, actions) == run_actions(b, seed, actions),
				"%s seed %d: identical trajectories" % [e.path.get_file(), seed])
		var rng := RandomNumberGenerator.new()
		rng.seed = 11
		var random_actions: Array = []
		for i in 200:
			random_actions.append([rng.randf_range(-0.3, 1.0), rng.randf_range(-1.0, 1.0)])
		var ta := run_actions(a, 5, random_actions)
		check(ta == run_actions(b, 5, random_actions), "%s random actions: identical trajectories" % e.path.get_file())
		for t in ta.slice(1):
			bad += obs_problems(t[4])
		check(bad == 0, "%s: all observations size 11, finite, in range (%d bad)" % [e.path.get_file(), bad])


## Runs one episode with the scripted policy. Returns the final step result.
func run_scripted(core: SimCore, seed: int) -> Dictionary:
	var obs: Array = core.reset(seed)
	var r := {}
	while true:
		var a: Array[float] = Scripted.act(obs)
		r = core.step(a[0], a[1])
		obs = r.obs
		if r.done or r.truncated:
			return r
	return r


func test_scripted_reaches_goal() -> void:
	var core := new_core()
	var goals := 0
	var total_steps := 0
	for seed in range(1, 21):
		var r := run_scripted(core, seed)
		if r.event == "goal":
			goals += 1
			total_steps += core.steps
		else:
			print("  scripted seed %d ended with %s at step %d pos %s" % [seed, r.event, core.steps, core.pos])
	print("scripted: %d/20 goals, mean %.0f steps" % [goals, float(total_steps) / max(goals, 1)])
	check(goals >= 19, "scripted policy reaches the goal in >= 19/20 seeds")


func test_wall_hit_and_reset() -> void:
	var core := new_core()
	core.reset(0)
	var r := {}
	for i in 200:
		r = core.step(1.0, 0.0)          # full speed straight ahead
		if r.done or r.truncated:
			break
	check(r.event == "wall_hit", "driving straight ends with wall_hit (got %s)" % r.get("event"))
	check(r.done and not r.truncated, "wall hit sets done")
	check(r.reward < -4.0, "wall hit reward includes the -5 penalty (got %.2f)" % r.reward)
	check(not core.episode_active, "episode inactive after wall hit")
	core.reset(0)
	check(core.pos == core.start_position(), "reset puts the robot back on the start")
	check(core.steps == 0 and core.episode_active, "reset starts a fresh episode")


func test_determinism() -> void:
	var a := new_core()
	var b := new_core()
	for seed in [7, 42, 1234]:
		var rng := RandomNumberGenerator.new()
		rng.seed = 99
		var actions: Array = []
		for i in 300:
			actions.append([rng.randf_range(-0.2, 1.0), rng.randf_range(-1.0, 1.0)])
		var trace_a := run_actions(a, seed, actions)
		var trace_b := run_actions(b, seed, actions)
		check(trace_a == trace_b, "seed %d: identical trajectories" % seed)
		check(trace_a.size() > 2, "seed %d: trajectory not empty" % seed)
	# Different seeds give different start headings.
	a.reset(1)
	var h1 := a.heading
	a.reset(2)
	check(h1 != a.heading, "different seeds give different start headings")
	check(absf(angle_difference(a.base_heading, a.heading)) <= deg_to_rad(Config.START_JITTER_DEG) + 1e-6,
		"start jitter within +/- 10 degrees")


func run_actions(core: SimCore, seed: int, actions: Array) -> Array:
	var trace: Array = [core.reset(seed)]
	for a in actions:
		var r := core.step(a[0], a[1])
		trace.append([core.pos, core.heading, r.reward, r.event, r.obs])
		if r.done or r.truncated:
			break
	return trace


func test_observation_ranges() -> void:
	var core := new_core()
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var bad := 0
	var count := 0
	for ep in 10:
		var obs: Array = core.reset(ep)
		bad += obs_problems(obs)
		count += 1
		while true:
			var a: Array
			if ep % 2 == 0:
				a = Scripted.act(obs)
			else:
				a = [rng.randf_range(-1.0, 1.0), rng.randf_range(-1.0, 1.0)]
			var r := core.step(a[0], a[1])
			obs = r.obs
			bad += obs_problems(obs)
			count += 1
			if r.done or r.truncated:
				break
	print("observations checked: %d" % count)
	check(bad == 0, "all observations have size 11, no NaN, values in range (%d bad)" % bad)


func obs_problems(obs: Array) -> int:
	if obs.size() != Config.OBS_SIZE:
		printerr("  obs size ", obs.size())
		return 1
	var lo := [0, 0, 0, 0, 0, 0, 0, -1, -1, 0, -0.5]
	var hi := [1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1]
	for i in obs.size():
		var v: float = obs[i]
		if is_nan(v) or is_inf(v) or v < lo[i] - 1e-6 or v > hi[i] + 1e-6:
			printerr("  obs[%d] = %f out of range" % [i, v])
			return 1
	return 0


func test_protocol() -> void:
	var core := new_core()
	var p := AiProtocol.new(core)
	var hello = JSON.parse_string(p.handle_line('{"cmd":"hello"}').reply)
	check(hello.ok == true and int(hello.obs_size) == 11 and int(hello.action_size) == 2
		and int(hello.protocol) == 1 and int(hello.control_hz) == 20, "hello reply")
	var early = JSON.parse_string(p.handle_line('{"cmd":"step","action":[1,0]}').reply)
	check(early.has("error"), "step before reset is an error")
	check(JSON.parse_string(p.handle_line('this is not json').reply).has("error"), "malformed line is an error")
	check(JSON.parse_string(p.handle_line('[1,2]').reply).has("error"), "non-object is an error")
	check(JSON.parse_string(p.handle_line('{"cmd":"dance"}').reply).has("error"), "unknown cmd is an error")
	var reset = JSON.parse_string(p.handle_line('{"cmd":"reset","seed":1234}').reply)
	check(reset.obs.size() == 11, "reset returns 11 observations")
	check(JSON.parse_string(p.handle_line('{"cmd":"step","action":[1]}').reply).has("error"), "short action is an error")
	check(JSON.parse_string(p.handle_line('{"cmd":"step","action":[1,"x"]}').reply).has("error"), "non-number action is an error")
	var last = {}
	for i in 300:
		last = JSON.parse_string(p.handle_line('{"cmd":"step","action":[1.0,0.0]}').reply)
		if last.done or last.truncated:
			break
	check(last.event == "wall_hit" and last.done == true, "step reply reports wall_hit")
	check(last.has("reward") and last.has("truncated") and last.obs.size() == 11, "step reply has all fields")
	var after = JSON.parse_string(p.handle_line('{"cmd":"step","action":[1,0]}').reply)
	check(after.has("error"), "step after done is an error")
	var c := p.handle_line('{"cmd":"close"}')
	check(c.close, "close asks the server to disconnect")


func reply(p, line: String) -> Dictionary:
	return JSON.parse_string(p.handle_line(line).reply)


## Protocol additions for levels: hello fields, set_level, reset level,
## level_changed when the selection changes mid-episode.
func test_protocol_levels() -> void:
	var core := SimCore.new()
	var lm := LevelManager.new(core)
	lm.source = "level"
	lm.selected = 1
	check(lm.load_selected() == "", "level manager loads level 1")
	var p := AiProtocol.new(core, lm)
	var hello := reply(p, '{"cmd":"hello"}')
	check(int(hello.levels) == lm.count() and int(hello.level) == 1, "hello has levels=%d and level=1: %s" % [lm.count(), hello])
	check(int(hello.obs_size) == 11 and int(hello.protocol) == 1, "hello keeps the old fields")

	# set_level, then reset loads it.
	var sl := reply(p, '{"cmd":"set_level","level":3}')
	check(sl.get("ok") == true and int(sl.level) == 3 and sl.name == lm.entry(3).name, "set_level 3 reply: %s" % sl)
	var r := reply(p, '{"cmd":"reset","seed":5}')
	check(int(r.level) == 3 and r.name == "Narrow Switchbacks" and r.obs.size() == 11, "reset reply says level 3")
	check(core.level.name == "Narrow Switchbacks" and core.level.width == 25, "level 3 is in the simulation")

	# set_level errors.
	check(reply(p, '{"cmd":"set_level","level":4}').has("error"), "set_level during an episode is an error")
	check(lm.selected == 3, "...and changes nothing")
	reply(p, '{"cmd":"step","action":[0,0]}')
	check(core.episode_active, "the episode still runs after the refused set_level")
	core.episode_active = false
	for bad in ['{"cmd":"set_level","level":0}', '{"cmd":"set_level","level":%d}' % (lm.count() + 1),
			'{"cmd":"set_level","level":"two"}', '{"cmd":"set_level"}', '{"cmd":"set_level","level":2.5}']:
		var e := reply(p, bad)
		check(e.has("error"), "%s -> error (%s)" % [bad, e.get("error", "")])
	check(lm.selected == 3, "bad set_level requests change nothing")

	# The UI changes the level during an episode -> next step ends it.
	reply(p, '{"cmd":"reset","seed":6}')
	var s1 := reply(p, '{"cmd":"step","action":[0.5,0]}')
	check(s1.event == "none", "normal step first")
	check(lm.select(5) == "", "UI selects level 5 mid-episode")
	check(core.level.name == "Narrow Switchbacks", "the running episode keeps its level")
	var pos_before := core.pos
	var lc := reply(p, '{"cmd":"step","action":[1,0]}')
	check(lc.event == "level_changed" and lc.truncated == true and lc.done == false,
		"next step: truncated with event level_changed (%s)" % lc.event)
	check(lc.obs.size() == 11 and float(lc.reward) == 0.0, "level_changed reply has obs and reward 0")
	check(core.pos == pos_before, "the robot did not move on the level_changed step")
	check(reply(p, '{"cmd":"step","action":[1,0]}').has("error"), "step after level_changed is an error (episode over)")
	r = reply(p, '{"cmd":"reset","seed":6}')
	check(int(r.level) == 5 and core.level.name == "Zig-Zags and Staircases", "next reset loads level 5")
	var s2 := reply(p, '{"cmd":"step","action":[0.5,0]}')
	check(s2.event == "none", "steps on the new level are normal again")

	# Selecting the same level mid-episode changes nothing.
	check(lm.select(5) == "" and not lm.interrupted, "re-selecting the current level does not interrupt")

	# Determinism holds across a level switch: same level + seed + actions = same trajectory.
	var fresh := SimCore.new()
	fresh.load_level("res://levels/level05.txt")
	var acts: Array = []
	for i in 40:
		acts.append([0.8, 0.3 * sin(i * 0.3)])
	check(run_actions(core, 9, acts) == run_actions(fresh, 9, acts), "level 5 after switching = level 5 loaded fresh")


## Generated mazes: deterministic, always valid, always drivable in time.
func test_maze_generator() -> void:
	var a := MazeGenerator.generate(123, 3)
	var b := MazeGenerator.generate(123, 3)
	check(a.ok and b.ok and a.text == b.text, "same seed + difficulty = same maze")
	check(MazeGenerator.generate(124, 3).text != a.text, "another seed = another maze")
	check(MazeGenerator.generate(123, 4).text != a.text, "another difficulty = another maze")
	check(not MazeGenerator.generate(1, 0).ok and not MazeGenerator.generate(1, 6).ok, "difficulty out of range is refused")
	check(not MazeGenerator.generate(-1, 1).ok, "negative seed is refused")
	var per_difficulty := 30
	var mean_route: Array[float] = []
	for d in range(1, MazeGenerator.difficulty_count() + 1):
		var bad := 0
		var retries := 0
		var routes := 0.0
		var jitter_goals := 0
		var jitter_runs := 0
		for seed in range(1000, 1000 + per_difficulty):
			var r := MazeGenerator.generate(seed, d)
			if not r.ok:
				bad += 1
				printerr("  maze %d d%d: %s" % [seed, d, r.error])
				continue
			retries += r.attempts - 1
			# Check the text again from scratch, on a fresh core: every rule must hold.
			var core := SimCore.new()
			var err := core.load_level_text(r.text)
			if err != "" or core.level.width > Config.MAX_LEVEL_WIDTH or core.level.height > Config.MAX_LEVEL_HEIGHT \
					or core.level.first_narrow_cell() != Vector2i(-1, -1) or not core.level.name.begins_with("Random maze #%d" % seed):
				bad += 1
				printerr("  maze %d d%d fails validation: %s" % [seed, d, err])
				continue
			routes += LevelStats.compute(core.level).route_length
			# The scripted baseline from two other start headings.
			for js in [17, 18]:
				jitter_runs += 1
				if run_scripted(core, js).event == "goal":
					jitter_goals += 1
		mean_route.append(routes / per_difficulty)
		print("  generator d%d (%s): %d/%d valid, %d retries, mean route %.1f cells, scripted from other headings %d/%d" % [
			d, MazeGenerator.difficulty_name(d), per_difficulty - bad, per_difficulty, retries, routes / per_difficulty,
			jitter_goals, jitter_runs])
		check(bad == 0, "difficulty %d: every generated maze is valid" % d)
		check(jitter_goals >= jitter_runs * 0.95, "difficulty %d: scripted reaches >= 95%% of goals from other headings" % d)
	for i in range(1, mean_route.size()):
		check(mean_route[i] >= mean_route[i - 1] - 3.0, "routes get longer (or stay similar) with difficulty: %s" % [mean_route])


## Protocol with generated mazes: explicit mazes, set_maze, next-maze rule,
## progress, and the window never interrupting an explicitly requested maze.
func test_protocol_mazes() -> void:
	var core := SimCore.new()
	var lm := LevelManager.new(core)
	check(lm.source == "random" and lm.load_selected() == "", "default selection: a random maze")
	var p := AiProtocol.new(core, lm)
	var hello := reply(p, '{"cmd":"hello"}')
	check(int(hello.difficulties) == 5 and hello.source == "random" and int(hello.level) == 0, "hello reports the maze generator")

	var r := reply(p, '{"cmd":"reset","seed":4,"maze":{"seed":42,"difficulty":3}}')
	check(int(r.level) == 0 and int(r.maze_seed) == 42 and int(r.difficulty) == 3 and float(r.route_length) > 5.0,
		"reset with a maze: %s" % [{"level": r.get("level"), "maze_seed": r.get("maze_seed"), "route_length": r.get("route_length")}])
	check(r.name.begins_with("Random maze #42"), "reset reply names the maze")
	check(lm.maze_seed == 1 and lm.source == "random", "an explicit maze does not change the selection")
	var s := reply(p, '{"cmd":"step","action":[0.5,0]}')
	check(s.has("progress") and float(s.progress) >= 0.0 and float(s.progress) < 0.2, "step reply has progress (%s)" % s.get("progress"))
	# The window changes the selection: the explicit-maze episode keeps running.
	lm.new_maze()
	check(not lm.interrupted, "UI change does not interrupt an explicit-maze episode")
	check(reply(p, '{"cmd":"step","action":[0.5,0]}').event != "level_changed", "next step is normal")
	core.episode_active = false

	# Replays are identical: same maze + seed + actions.
	var t1 := []
	var t2 := []
	for t in [t1, t2]:
		reply(p, '{"cmd":"reset","seed":9,"maze":{"seed":77,"difficulty":4}}')
		for i in 60:
			var st := reply(p, '{"cmd":"step","action":[0.9,%f]}' % (0.4 * sin(i * 0.2)))
			t.append(st.obs)
			if st.done or st.truncated:
				break
	check(t1 == t2 and t1.size() > 5, "same maze + seed + actions = same trajectory")
	core.episode_active = false

	for bad in ['{"cmd":"reset","maze":{"seed":1}}', '{"cmd":"reset","maze":{"seed":1,"difficulty":9}}',
			'{"cmd":"reset","maze":{"seed":-3,"difficulty":1}}', '{"cmd":"reset","maze":"x"}',
			'{"cmd":"set_maze","difficulty":0}', '{"cmd":"set_maze","seed":1.5}']:
		check(reply(p, bad).has("error"), "%s -> error" % bad)

	# set_maze + plain resets: with new_each_attempt every episode is a new maze.
	var sm := reply(p, '{"cmd":"set_maze","difficulty":2,"seed":500,"new_each_attempt":true}')
	check(sm.get("ok") == true and int(sm.maze_seed) == 500 and int(sm.difficulty) == 2, "set_maze reply")
	var r1 := reply(p, '{"cmd":"reset","seed":1}')
	check(int(r1.maze_seed) == 500 and int(r1.difficulty) == 2, "plain reset uses the selected maze #500")
	core.episode_active = false
	var r2 := reply(p, '{"cmd":"reset","seed":1}')
	check(int(r2.maze_seed) == 501, "next plain reset: the next maze #501 (new maze each attempt)")
	core.episode_active = false
	reply(p, '{"cmd":"set_maze","new_each_attempt":false}')
	check(int(reply(p, '{"cmd":"reset","seed":1}').maze_seed) == 501, "without new_each_attempt the maze stays")
	# A selection change mid-episode (selection episode) -> level_changed.
	lm.new_maze()
	var lc := reply(p, '{"cmd":"step","action":[1,0]}')
	check(lc.event == "level_changed" and lc.truncated == true, "UI change during a selection episode: level_changed")
	check(int(reply(p, '{"cmd":"reset","seed":1}').maze_seed) == 502, "next reset is on the new maze")

	# Progress reaches 1 at the goal (scripted drive on an easy maze).
	var obs: Array = reply(p, '{"cmd":"reset","seed":2,"maze":{"seed":3,"difficulty":1}}').obs
	var last := {}
	for i in Config.MAX_EPISODE_STEPS:
		var a: Array[float] = Scripted.act(obs)
		last = reply(p, '{"cmd":"step","action":[%f,%f]}' % [a[0], a[1]])
		obs = last.obs
		if last.done or last.truncated:
			break
	check(last.event == "goal" and float(last.progress) == 1.0, "progress is 1 at the goal")



const TINY_ROOM := "######################\n#S...................#\n#....................#\n#....................#\n#....................#\n#...................G#\n######################\n"


func test_mover_parsing() -> void:
	var core := SimCore.new()
	var ok := ";mover patrol size=1x2 from=8,1 to=8,3 speed=1.0 phase=0.25\n;mover random size=1x1 zone=12,1,16,4 speed=1.2\n" + TINY_ROOM
	check(core.load_level_text(ok) == "" and core.movers.count() == 2, "patrol + random movers load")
	check(core.level.mover_defs[0].phase == 0.25 and core.level.mover_defs[1].kind == "random", "mover fields parsed")
	var bad := {
		";mover spin size=1x1 speed=1\n": "kind",
		";mover patrol size=1x2 from=8,1 to=8,3\n": "speed",
		";mover patrol size=1x2 from=8,1 to=8,3 speed=9\n": "at most",
		";mover patrol size=1x2 from=8,1 speed=1\n": "from=",
		";mover random size=6x6 zone=12,1,16,4 speed=1\n": "fit",
		";mover patrol size=1x2 from=8,0 to=8,3 speed=1\n": "overlaps a wall",
		";mover patrol size=2x2 from=1,1 to=1,3 speed=1\n": "covers S or G",
		";mover random size=1x1 zone=17,3,20,5 speed=1\n": "covers S or G",
	}
	for line in bad:
		var err := core.load_level_text(line + TINY_ROOM)
		check(err.contains(bad[line]), "%s-> rejected with '%s' (got '%s')" % [line, bad[line], err])


func test_mover_motion() -> void:
	var core := SimCore.new()
	core.load_level_text(";mover patrol size=1x2 from=8,1 to=8,3 speed=1.0\n;mover random size=1x1 zone=11,1,18,4 speed=1.5\n" + TINY_ROOM)
	core.reset(3)
	var m = core.movers
	check(m.pos[0] == Vector2(8, 1) * 32.0, "patrol starts at 'from' (phase 0)")
	# 2 cells at 1 cell/s: at 'to' after 2 s, back at 'from' after 4 s.
	for i in 40:
		core.step(0, 0)
	check(m.pos[0].distance_to(Vector2(8, 3) * 32.0) < 0.01, "patrol at 'to' after 2 s (%s)" % m.pos[0])
	for i in 40:
		core.step(0, 0)
	check(m.pos[0].distance_to(Vector2(8, 1) * 32.0) < 0.01, "patrol back at 'from' after 4 s")
	# Random mover: constant speed (every tick it moves exactly speed x dt, or
	# waits a tick when boxed in), never leaves its zone, same seed = same path.
	var zone: Rect2 = core.level.mover_defs[1].zone
	var bad_speed := 0
	core.reset(7)
	for i in 900:
		var before: Vector2 = m.pos[1]
		m.advance(Config.TICK_DT, core.level)
		var moved: float = before.distance_to(m.pos[1])
		if absf(moved - 1.5 * 32.0 * Config.TICK_DT) > 1e-3 and moved > 1e-9:
			bad_speed += 1
	var path_a := []
	var outside := 0
	core.reset(7)
	for i in 300:
		core.step(0, 0)
		if not zone.encloses(m.rect(1)):
			outside += 1
		path_a.append(m.pos[1])
	check(outside == 0, "random mover stays in its zone")
	check(bad_speed == 0, "random mover moves at its constant speed every tick (%d odd ticks)" % bad_speed)
	var turns := 0
	for i in range(2, path_a.size()):
		if absf((path_a[i] - path_a[i - 1]).angle_to(path_a[i - 1] - path_a[i - 2])) > 0.01:
			turns += 1
	check(turns >= 5, "random mover changes direction (%d times in 15 s)" % turns)
	core.reset(7)
	var same := true
	for i in 300:
		core.step(0, 0)
		same = same and m.pos[1] == path_a[i]
	check(same, "same seed = same random motion")
	core.reset(8)
	core.step(0, 0)
	core.step(0, 0)
	check(m.pos[1] != path_a[1], "another seed = another random motion")


func test_mover_collisions_and_rays() -> void:
	var core := SimCore.new()
	# A patrol block across the robot's way, barely moving (a 0.1-cell track).
	check(core.load_level_text(";mover patrol size=1x4 from=8,1 to=8.1,1 speed=0.1\n" + TINY_ROOM) == "", "test level loads")
	core.reset(0)
	core.heading = 0.0
	var obs := core.build_observation()
	core.pos.x = 8 * 32.0 - 100.0    # 100 px in front of the wall
	obs = core.build_observation()
	check(absf(obs[3] * 6 * 32.0 - 100.0) < 0.5, "front ray sees the moving wall (%.1f px, expected 100)" % (obs[3] * 192.0))
	core.reset(0)
	core.heading = 0.0
	var r := {}
	for i in 100:
		r = core.step(1.0, 0.0)
		if r.done:
			break
	check(r.event == "wall_hit" and r.hit == "moving_wall" and r.done, "driving into a moving wall = wall_hit (moving_wall)")
	# A moving wall that drives into a robot standing still also counts.
	core.load_level_text(";mover patrol size=1x1 from=4,4 to=4,1 speed=1.5\n" + TINY_ROOM)
	core.reset(0)
	core.pos = Vector2(4.5, 1.5) * 32.0    # stand in the moving wall's way
	for i in 200:
		r = core.step(0.0, 0.0)
		if r.done:
			break
	check(r.event == "wall_hit" and r.hit == "moving_wall", "a moving wall hitting a standing robot counts (%s)" % r.event)
	# Static levels: rays and observations exactly as before (no movers).
	var a := SimCore.new()
	a.load_level()
	a.reset(1)
	check(a.movers.count() == 0 and a.build_observation().size() == 11, "static level: no movers, 11 values")


func test_obs_version_2() -> void:
	var core := SimCore.new()
	core.load_level_text(";mover random size=1x1 zone=6,1,16,4 speed=1.5\n" + TINY_ROOM)
	var v1 := SimCore.new()
	v1.load_level_text(";mover random size=1x1 zone=6,1,16,4 speed=1.5\n" + TINY_ROOM)
	core.obs_version = 2
	var obs := core.reset(4)
	var obs1 := v1.reset(4)
	check(obs.size() == 18 and core.obs_size() == 18, "version 2: 18 values")
	check(obs.slice(0, 11) == obs1, "the first 11 values are version 1's")
	check(obs.slice(11) == [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0], "rates are 0 right after reset")
	var bad := 0
	var closing := false
	for i in 60:
		var r := core.step(1.0, 0.0)
		v1.step(1.0, 0.0)
		for v in r.obs:
			if is_nan(v) or v < -1.0001 or v > 1.0001:
				bad += 1
		if r.obs[14] < -0.05:    # front ray (index 3 + 11) shrinking: driving toward a wall
			closing = true
		if r.done or r.truncated:
			break
	check(bad == 0, "version 2 values all finite and within -1..1")
	check(closing, "front-ray rate is negative while driving toward a wall")


func test_moving_levels() -> void:
	var cat := LevelCatalog.new()
	var n := cat.discover(Config.MOVING_LEVELS_DIR, "moving")
	check(n >= 4, "at least 4 moving levels (got %d)" % n)
	for e in cat.entries:
		var core := SimCore.new()
		var err := core.load_level(e.path)
		check(err == "" and core.movers.count() > 0, "%s loads with moving walls: %s" % [e.path.get_file(), err])
		if err != "":
			continue
		var la_goals := 0
		var plain_goals := 0
		for seed in [1, 2, 3, 4, 5]:
			for la in [true, false]:
				core.reset(seed)
				core.max_steps = Config.MAX_EPISODE_STEPS
				while true:
					var a: Array = Lookahead.act(core) if la else Scripted.act(core.build_observation())
					var r: Dictionary = core.step(a[0], a[1])
					if r.done or r.truncated:
						if r.event == "goal":
							if la:
								la_goals += 1
							else:
								plain_goals += 1
						break
		print("  %s: look-ahead driver %d/5, plain scripted %d/5" % [e.path.get_file(), la_goals, plain_goals])
		check(la_goals >= 4, "%s is fair: the look-ahead driver solves >= 4/5" % e.path.get_file())
		check(plain_goals < 5, "%s: the moving walls matter (blind driving fails sometimes)" % e.path.get_file())


func test_moving_generator() -> void:
	check(MazeGenerator.difficulty_count("moving") == 3, "3 moving difficulties")
	check(not MazeGenerator.generate(1, 1, "flying").ok, "unknown family is refused")
	var a := MazeGenerator.generate(42, 2, "moving")
	var b := MazeGenerator.generate(42, 2, "moving")
	check(a.ok and b.ok and a.text == b.text, "same seed = same moving maze")
	for d in range(1, 4):
		var ok := 0
		for seed in range(200, 205):
			var r := MazeGenerator.generate(seed, d, "moving")
			var core := SimCore.new()
			if r.ok and core.load_level_text(r.text) == "" and core.movers.count() > 0 \
					and core.level.first_narrow_cell() == Vector2i(-1, -1):
				ok += 1
		check(ok == 5, "moving difficulty %d: 5/5 generated mazes valid, with moving walls" % d)


func test_protocol_moving() -> void:
	var core := SimCore.new()
	var lm := LevelManager.new(core)
	lm.load_selected()
	var p := AiProtocol.new(core, lm)
	var h := reply(p, '{"cmd":"hello"}')
	check(int(h.obs_size) == 11 and int(h.moving_difficulties) == 3 and int(h.moving_levels) >= 4, "hello: 11 values by default, moving info")
	h = reply(p, '{"cmd":"hello","obs_version":2}')
	check(int(h.obs_size) == 18 and int(h.obs_version) == 2, "hello with obs_version 2: 18 values")
	check(int(reply(p, '{"cmd":"hello"}').obs_size) == 18, "a plain hello (ping) keeps version 2")
	check(reply(p, '{"cmd":"hello","obs_version":6}').has("error"), "obs_version 6 is an error")
	var r := reply(p, '{"cmd":"reset","seed":1,"maze":{"seed":9,"difficulty":2,"family":"moving"}}')
	check(r.obs.size() == 18 and int(r.moving_walls) > 0 and r.family == "moving", "reset on a moving maze: %s walls" % r.get("moving_walls"))
	var hit := ""
	for i in 200:
		var st := reply(p, '{"cmd":"step","action":[1,0]}')
		if st.done or st.truncated:
			hit = st.get("hit", "")
			break
	check(hit == "wall" or hit == "moving_wall", "step reply says what was hit (%s)" % hit)
	var sl := reply(p, '{"cmd":"set_level","level":2,"set":"moving"}')
	check(sl.get("ok") == true and sl.set == "moving" and sl.name == "Pistons and Sweepers", "set_level in the moving set")
	r = reply(p, '{"cmd":"reset","seed":1}')
	check(r.set == "moving" and int(r.level) == 2 and int(r.moving_walls) == 5, "plain reset uses the moving level")
	core.episode_active = false
	var sm := reply(p, '{"cmd":"set_maze","family":"moving","difficulty":3,"seed":4}')
	check(sm.get("ok") == true and sm.family == "moving" and int(sm.difficulty) == 3, "set_maze to moving mazes")
	check(reply(p, '{"cmd":"set_maze","family":"flying"}').has("error"), "unknown family is an error")
	check(reply(p, '{"cmd":"set_level","level":9,"set":"moving"}').has("error"), "moving level 9 does not exist")



func test_obs_version_3() -> void:
	var core := SimCore.new()
	# One random wall far away (out of range at first), one predictable wall moving to the right.
	core.load_level_text(";mover patrol size=1x1 from=4,3 to=8,3 speed=1.5\n" + TINY_ROOM)
	core.obs_version = 3
	var obs := core.reset(1)
	check(obs.size() == 23 and core.obs_size() == 23, "version 3: 23 values")
	core.heading = 0.0             # facing +x (right)
	core.pos = Vector2(4.5, 1.5) * 32.0   # the wall's track is below the robot
	core.step(0.0, 0.0)
	obs = core.build_observation()
	check(obs[18] == 1.0, "a moving wall within range is seen")
	check(obs[20] > 0.0, "it is to the robot's right (below, when facing +x): %.2f" % obs[20])
	check(absf(obs[21] - 1.5 / 1.6) < 0.02 and absf(obs[22]) < 0.01,
		"its velocity in the robot frame: ahead %.2f (expected %.2f), right %.2f" % [obs[21], 1.5 / 1.6, obs[22]])
	var far := SimCore.new()
	far.load_level_text(";mover patrol size=1x1 from=17,3 to=18,3 speed=1.0\n" + TINY_ROOM)
	far.obs_version = 3
	var o2 := far.reset(1)
	check(o2.slice(18) == [0.0, 0.0, 0.0, 0.0, 0.0], "nothing within 4 cells: all five values 0")
	var v2 := SimCore.new()
	v2.load_level_text(";mover patrol size=1x1 from=4,3 to=8,3 speed=1.5\n" + TINY_ROOM)
	v2.obs_version = 2
	check(v2.reset(1).size() == 18, "version 2 is unchanged (18 values)")
