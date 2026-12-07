## Times driver_gym.rl_step alone (no network, constant action: a lower bound; real steps cost ~2 ms) and OS.delay_usec(100)
## (~0.13 ms on macOS, ~1.8 ms on Windows: why driver_server.gd no longer sleeps between steps).
##   godot --headless --path frc_sim --script res://tests/driver_step_bench.gd
extends SceneTree

const DriverGym = preload("res://scripts/driver_gym.gd")


func _initialize() -> void:
	var gym := DriverGym.new()
	gym.rl_reset(1)
	var n := 3000
	var t0 := Time.get_ticks_usec()
	for k in n:
		var r: Array = gym.rl_step(PackedFloat32Array([0.6, 0.0, 0.1]))
		if r[5] == 1:
			gym.rl_reset(k + 2)
	var t1 := Time.get_ticks_usec()
	var w0 := Time.get_ticks_usec()
	for k in 1000:
		OS.delay_usec(100)
	var w1 := Time.get_ticks_usec()
	print("rl_step: %.3f ms each; OS.delay_usec(100): %.3f ms each" % [(t1 - t0) / 1000.0 / n, (w1 - w0) / 1000.0 / 1000])
	quit(0)
