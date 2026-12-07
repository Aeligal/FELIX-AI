## Volunteer-computing prototype: the worker. Asks tools/volunteer/coordinator.py for a job, scores it with the
## same driver_gym.gd episodes as driver_es.gd, sends the scores back, repeats until the window is closed.
## Each job takes seconds, so closing it loses at most the job in hand (the coordinator hands it out again).
##   godot --headless --path frc_sim --script res://tests/volunteer_worker.gd -- --server http://HOST:8770 [--threads N]
## Normally started by tools/volunteer/run_worker.sh, which also prints the volunteer instructions.
extends SceneTree

const DriverGym = preload("res://scripts/driver_gym.gd")
const Mlp = preload("res://scripts/mlp.gd")

const GOALS := 4               # same as driver_es.gd
const VAL_EPISODES := 40
const VAL_SEED := 9000
const VAL_GOALS := 6

var server := ""
var threads := 1
var worker_id := ""
var http: HTTPRequest
var job: Dictionary
var net_sizes: Array[int] = []
var theta := PackedFloat32Array()
var noises: Array = []
var results: Array = []
var mutex := Mutex.new()


func _initialize() -> void:
	var a := OS.get_cmdline_user_args()
	server = _opt(a, "--server", "").trim_suffix("/")
	threads = int(_opt(a, "--threads", str(maxi(1, OS.get_processor_count() - 1))))
	if server == "":
		printerr("--server http://HOST:PORT is required")
		quit(2)
		return
	worker_id = "%s-%08x" % [OS.get_name(), randi()]
	http = HTTPRequest.new()
	# No timeout: scoring blocks the main thread for minutes, and that frame's huge delta fires any timeout at once.
	# shortcut: a server that accepts but never answers hangs the worker; add a thread-based watchdog if seen.
	http.timeout = 0.0
	root.add_child.call_deferred(http)
	print("F.E.L.I.X. volunteer worker %s: %d threads, server %s" % [worker_id, threads, server])
	_loop()


func _loop() -> void:
	await process_frame         # the HTTPRequest joins the tree on the first frame
	var done := 0
	while true:
		if http.request("%s/job?worker=%s&slots=%d" % [server, worker_id, maxi(1, threads / 2)]) != OK:
			print("cannot start a request, retrying in 10 s")
			await _pause(10)
			continue
		var r: Array = await http.request_completed
		if r[0] != HTTPRequest.RESULT_SUCCESS or r[1] != 200:
			print("server not reachable, retrying in 10 s")
			await _pause(10)
			continue
		job = JSON.parse_string((r[3] as PackedByteArray).get_string_from_utf8())
		if job.kind == "wait":
			await _pause(job.seconds)
			continue
		net_sizes.assign(job.sizes.map(func(x): return int(x)))
		theta = PackedFloat32Array(job.theta)
		var out := {"worker": worker_id, "kind": job.kind, "gen": int(job.gen)}
		if job.kind == "val":
			out.val = _validate()
		else:
			out.scores = _score_pairs()
		var body := JSON.stringify(out)
		var err := http.request(server + "/result", ["Content-Type: application/json"], HTTPClient.METHOD_POST, body)
		var sent: Array = (await http.request_completed) if err == OK else [err, 0]
		done += 1
		print("job %d done (generation %d, %s)%s" % [done, int(job.gen), job.kind,
			"" if sent[0] == HTTPRequest.RESULT_SUCCESS and sent[1] == 200 else "  NOT SENT (%d, %d)" % [sent[0], sent[1]]])


func _pause(s: float) -> void:
	await create_timer(s).timeout


static func _opt(a: PackedStringArray, key: String, def: String) -> String:
	var i := a.find(key)
	return a[i + 1] if i >= 0 and i + 1 < a.size() else def


func _net(p: PackedFloat32Array) -> Mlp:
	var m := Mlp.new()
	m.sizes = net_sizes
	m.params = p
	return m


## Returns {pair k: [score of theta + sigma*noise, score of theta - sigma*noise]}.
func _score_pairs() -> Dictionary:
	noises = job.pairs.map(func(p): return PackedFloat32Array(p.noise))
	results = []
	results.resize(2 * noises.size())
	var tid := WorkerThreadPool.add_group_task(_candidate, results.size(), threads, true)
	WorkerThreadPool.wait_for_group_task_completion(tid)
	var out := {}
	for n in noises.size():
		out[str(int(job.pairs[n].k))] = [results[2 * n], results[2 * n + 1]]
	return out


## Same as driver_es.gd _candidate.
func _candidate(i: int) -> void:
	var p := theta.duplicate()
	var e: PackedFloat32Array = noises[i / 2]
	var s: float = job.sigma if i % 2 == 0 else -job.sigma
	for j in p.size():
		p[j] += s * e[j]
	var g := DriverGym.new()
	var net := _net(p)
	for k in int(job.episodes):
		g.episode(int(job.gen_seed) + k, GOALS, net, 1.0, null)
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


## Same as driver_es.gd _validate: [score, reached %, seconds per reached goal, contact seconds per goal].
func _validate() -> Array:
	_val_net = _net(theta)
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
