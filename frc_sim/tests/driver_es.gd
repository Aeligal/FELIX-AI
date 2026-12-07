## Driver plan stage 5: make the driver better than its teacher. Evolution strategies on driver_gym.gd's score
## (seconds to each goal, misses, 5x contact seconds), starting from the DAgger driver: antithetic noise pairs,
## centred ranks, the same episodes for every candidate of a generation, many threads. A small pull towards the
## start model keeps it near the teacher. Every --validate-every generations it runs the fixed eval (seeds 9000-9039,
## the same as driver_demos.gd eval) and saves the model only when that eval improves.
##   godot --headless --path frc_sim --script res://tests/driver_es.gd -- --init felix/models/driver/driver_dag2.txt
##        --out felix/models/driver/driver_es.txt [--minutes 600] [--gens N] [--pairs 12] [--sigma 0.02] [--lr 0.003]
##        [--pull 0.001] [--episodes 4] [--threads 7] [--validate-every 10] [--seed 1] [--log logs/driver_es.csv]
extends SceneTree

const DriverGym = preload("res://scripts/driver_gym.gd")
const Mlp = preload("res://scripts/mlp.gd")

const GOALS := 4
const VAL_EPISODES := 40
const VAL_SEED := 9000
const VAL_GOALS := 6

var sizes: Array[int] = []
var theta := PackedFloat32Array()
var noise: Array = []          # PackedFloat32Array per pair
var results: Array = []        # score per candidate, or per validation episode: [n_goals, n_reached, sum_time, contact]
var mutex := Mutex.new()
var gen_seed := 0
var episodes := 4
var sigma := 0.02


func _initialize() -> void:
	var a := OS.get_cmdline_user_args()
	var init := _opt(a, "--init", "")
	var out := _opt(a, "--out", "")
	var minutes := float(_opt(a, "--minutes", "60"))
	var max_gens := int(_opt(a, "--gens", "1000000"))
	var pairs := int(_opt(a, "--pairs", "12"))
	sigma = float(_opt(a, "--sigma", "0.02"))
	var lr := float(_opt(a, "--lr", "0.003"))
	var pull := float(_opt(a, "--pull", "0.001"))
	episodes = int(_opt(a, "--episodes", "4"))
	var threads := int(_opt(a, "--threads", str(maxi(1, OS.get_processor_count() - 1))))
	var every := int(_opt(a, "--validate-every", "10"))
	var seed := int(_opt(a, "--seed", "1"))
	var log_path := _opt(a, "--log", "")
	var start := Mlp.new()
	var err: String = start.load_file(init) if init != "" else "--init is required"
	if err != "" or out == "":
		printerr(err if err != "" else "--out is required")
		quit(2)
		return
	sizes = start.sizes
	theta = start.params.duplicate()
	var theta0 := start.params.duplicate()
	var rng := RandomNumberGenerator.new()
	rng.seed = seed
	var logf: FileAccess = null
	if log_path != "":
		var exists := FileAccess.file_exists(log_path)
		logf = FileAccess.open(log_path, FileAccess.READ_WRITE if exists else FileAccess.WRITE)
		logf.seek_end()
		if not exists:
			logf.store_line("gen,seconds,mean_score,best_score,val_score,val_reached,val_time,val_contact,saved")
	var t0 := Time.get_ticks_msec()
	var v := _validate(theta, threads)
	var best_val: float = v[0]
	_save(theta, out)
	print("start %s: validation score %.3f (reached %.1f%%, %.2f s/goal, contact %.2f s/goal). %d threads, %d pairs" % [
		init.get_file(), v[0], v[1], v[2], v[3], threads, pairs])
	var gen := 0
	while gen < max_gens and Time.get_ticks_msec() - t0 < minutes * 60000.0:
		gen += 1
		gen_seed = seed * 10000000 + 100000 + gen * 100
		noise = []
		for _k in pairs:
			var e := PackedFloat32Array()
			e.resize(theta.size())
			for j in e.size():
				e[j] = rng.randfn(0.0, 1.0)
			noise.append(e)
		results = []
		results.resize(2 * pairs)
		var tid := WorkerThreadPool.add_group_task(_candidate, 2 * pairs, threads, true)
		WorkerThreadPool.wait_for_group_task_completion(tid)
		# Centred ranks in -0.5..0.5 (robust to the score scale), then the antithetic gradient estimate.
		var order := range(2 * pairs)
		order.sort_custom(func(i, j): return results[i] < results[j])
		var rank := PackedFloat32Array()
		rank.resize(2 * pairs)
		for k in order.size():
			rank[order[k]] = float(k) / (2 * pairs - 1) - 0.5
		for j in theta.size():
			var g := 0.0
			for k in pairs:
				g += (rank[2 * k] - rank[2 * k + 1]) * noise[k][j]
			theta[j] += lr * g / (2.0 * pairs * sigma) - pull * (theta[j] - theta0[j])
		var mean := 0.0
		for s in results:
			mean += s
		mean /= results.size()
		var line := "%d,%.0f,%.4f,%.4f" % [gen, (Time.get_ticks_msec() - t0) / 1000.0, mean, results.max()]
		if gen % every == 0:
			v = _validate(theta, threads)
			var saved: bool = v[0] > best_val
			if saved:
				best_val = v[0]
				_save(theta, out)
			line += ",%.4f,%.2f,%.3f,%.3f,%d" % [v[0], v[1], v[2], v[3], 1 if saved else 0]
			print("gen %d  %.0f s  train mean %.3f  validation %.3f (reached %.1f%%, %.2f s/goal, contact %.2f s/goal)%s" % [
				gen, (Time.get_ticks_msec() - t0) / 1000.0, mean, v[0], v[1], v[2], v[3], "  SAVED" if saved else ""])
		else:
			line += ",,,,,"
		if logf != null:
			logf.store_line(line)
			logf.flush()
	print("done: %d generations, best validation %.3f -> %s" % [gen, best_val, out])
	quit(0)


static func _opt(a: PackedStringArray, key: String, def: String) -> String:
	var i := a.find(key)
	return a[i + 1] if i >= 0 and i + 1 < a.size() else def


func _net(p: PackedFloat32Array) -> Mlp:
	var m := Mlp.new()
	m.sizes = sizes
	m.params = p
	return m


## One candidate: theta +- sigma * noise[i / 2], driven over the generation's episodes.
func _candidate(i: int) -> void:
	var p := theta.duplicate()
	var e: PackedFloat32Array = noise[i / 2]
	var s := sigma if i % 2 == 0 else -sigma
	for j in p.size():
		p[j] += s * e[j]
	var g := DriverGym.new()
	var net := _net(p)
	for k in episodes:
		g.episode(gen_seed + k, GOALS, net, 1.0, null)
	var sc := g.score()
	mutex.lock()
	results[i] = sc
	mutex.unlock()


var _val_net: Mlp
func _val_episode(i: int) -> void:
	var g := DriverGym.new()
	g.episode(VAL_SEED + i, VAL_GOALS, _val_net, 1.0, null)
	mutex.lock()
	results[i] = [g.n_goals, g.n_reached, g.sum_time, g.contact_ticks]
	mutex.unlock()


## The fixed eval of driver_demos.gd (same seeds and goals), episodes in parallel.
## Returns [score, reached %, mean seconds per reached goal, contact seconds per goal].
func _validate(p: PackedFloat32Array, threads: int) -> Array:
	_val_net = _net(p)
	results = []
	results.resize(VAL_EPISODES)
	var tid := WorkerThreadPool.add_group_task(_val_episode, VAL_EPISODES, threads, true)
	WorkerThreadPool.wait_for_group_task_completion(tid)
	var g := DriverGym.new()
	for r in results:
		g.n_goals += r[0]
		g.n_reached += r[1]
		g.sum_time += r[2]
		g.contact_ticks += r[3]
	var dt := 1.0 / 50.0
	return [g.score(), 100.0 * g.n_reached / maxi(g.n_goals, 1), g.sum_time / maxi(g.n_reached, 1),
		g.contact_ticks * dt / maxi(g.n_goals, 1)]


func _save(p: PackedFloat32Array, path: String) -> void:
	var lines := PackedStringArray(["felix-mlp 1", "layers %d" % sizes.size(), " ".join(sizes.map(func(x): return str(x))),
		"activation tanh", "params %d" % p.size()])
	var row := PackedStringArray()
	for v in p:
		row.append(str(v))
		if row.size() == 8:
			lines.append(" ".join(row))
			row = PackedStringArray()
	if row.size() > 0:
		lines.append(" ".join(row))
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string("\n".join(lines) + "\n")
	f.close()
