## Serves one driver practice world (driver_gym.gd) over TCP for felix_driver_ppo. One client, plain text lines:
##   -> reset SEED        <- 30 observation numbers
##   -> step F S T        <- 30 observation numbers, reward, event (0 none / 1 goal / 2 timeout), contact ticks,
##                           seconds on that goal, world done (1 / 0)
##   godot --headless --path frc_sim --script res://tests/driver_server.gd -- --port 9500
## Runs until the client sends "quit" or the process is stopped.
extends SceneTree

const DriverGym = preload("res://scripts/driver_gym.gd")
const AiServer = preload("res://scripts/ai_server.gd")


func _initialize() -> void:
	var a := OS.get_cmdline_user_args()
	var i := a.find("--port")
	var port := int(a[i + 1]) if i >= 0 and i + 1 < a.size() else 9500
	var server := AiServer.new()
	if server.start("127.0.0.1", port) != OK:
		printerr("cannot listen on port %d" % port)
		quit(1)
		return
	print("driver server on port %d" % port)
	var gym := DriverGym.new()
	var last_msg := 0
	var steps := 0
	var sim_us := 0
	var wall0 := Time.get_ticks_usec()
	while true:
		server.poll_connection()
		var line = server.read_line()
		if line == null:
			# Within 5 ms of a message, check again without sleeping: the next step comes within microseconds, and a Windows
			# sleep lasts ~1.8 ms (twice a step), which left the worlds idle 2/3 of the time. Idle longer: sleep.
			if Time.get_ticks_usec() - last_msg > 5000:
				OS.delay_usec(100)
			continue
		last_msg = Time.get_ticks_usec()
		var p: PackedStringArray = line.split(" ", false)
		if p.is_empty():
			continue
		if p[0] == "quit":
			break
		if p[0] == "reset" and p.size() == 2:
			server.send_line(_join(gym.rl_reset(int(p[1])), []))
		elif p[0] == "step" and p.size() == 4 and gym.core != null:
			var t0 := Time.get_ticks_usec()
			var r: Array = gym.rl_step(PackedFloat32Array([float(p[1]), float(p[2]), float(p[3])]))
			sim_us += Time.get_ticks_usec() - t0
			server.send_line(_join(r[0], r.slice(1)))
			steps += 1
			if steps % 20000 == 0:   # how the time splits: simulation vs everything else (network, waiting)
				var wall := Time.get_ticks_usec() - wall0
				print("%d steps: %.2f ms each, simulation %.2f ms" % [steps, wall / 1000.0 / 20000, sim_us / 1000.0 / 20000])
				wall0 = Time.get_ticks_usec()
				sim_us = 0
		else:
			server.send_line("error")
	server.stop()
	quit(0)


static func _join(obs: PackedFloat32Array, extra: Array) -> String:
	var s := PackedStringArray()
	for v in obs:
		s.append("%.5f" % v)
	for v in extra:
		s.append(str(v))
	return " ".join(s)
