## Compares two self-play models on the same fixed matches (no training):
##   head to head (A drives all 3 blue robots and B all 3 red, then sides swapped), and each against 3 scripted
##   drivers as blue and as red on the progress-check seeds (7000000 + k, like felix_agent --mode frc).
##   godot --headless --path frc_sim --script res://tests/compare_models.gd -- A.txt B.txt [--matches 10]
extends SceneTree

const AiMatch = preload("res://scripts/ai_match.gd")
const Mlp = preload("res://scripts/mlp.gd")


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	var a := Mlp.new()
	var b := Mlp.new()
	for pair in [[a, args[0]], [b, args[1]]]:
		var err: String = pair[0].load_file(pair[1])
		if err != "":
			printerr(err)
			quit(1)
			return
	var n := int(args[args.find("--matches") + 1]) if args.has("--matches") else 10
	# Head to head.
	var wa := 0.0
	var pa := 0.0
	var pb := 0.0
	for k in n:
		for swap in [false, true]:
			var s := _match(7100000 + k, a if not swap else b, b if not swap else a)
			var sa: float = s[1] if swap else s[0]
			var sb: float = s[0] if swap else s[1]
			pa += sa
			pb += sb
			wa += 1.0 if sa > sb else (0.5 if sa == sb else 0.0)
	print("HEAD TO HEAD (%d matches): A %.1f - B %.1f points per match, A wins %.0f%%" % [2 * n, pa / (2 * n), pb / (2 * n), 100.0 * wa / (2 * n)])
	for m in [[a, "A " + args[0].get_file()], [b, "B " + args[1].get_file()]]:
		var f := 0.0
		var o := 0.0
		var w := 0.0
		for k in n:
			for side in [0, 1]:
				var s := _match(7000000 + k, m[0] if side == 0 else null, m[0] if side == 1 else null)
				var mine: float = s[side]
				var theirs: float = s[1 - side]
				f += mine
				o += theirs
				w += 1.0 if mine > theirs else (0.5 if mine == theirs else 0.0)
		print("VS SCRIPTED %s (%d matches): F.E.L.I.X. %.1f - scripted %.1f, margin %+.1f, wins %.0f%%" % [m[1], 2 * n, f / (2 * n), o / (2 * n), (f - o) / (2 * n), 100.0 * w / (2 * n)])
	quit(0)


## blue / red: the model driving that alliance's 3 robots, or null = scripted drivers. Returns [blue, red] points.
func _match(seed: int, blue, red) -> Array:
	var felix: Array = []
	var nets: Array = []
	for i in 6:
		var m = blue if i < 3 else red
		if m != null:
			felix.append(i)
			nets.append(m)
	var am := AiMatch.new()
	var r = JSON.parse_string(am.handle(JSON.stringify({"cmd": "reset", "seed": seed, "felix": felix})))
	while true:
		var acts: Array = []
		for k in nets.size():
			acts.append(Array(nets[k].forward(PackedFloat32Array(r.obs[k]))))
		r = JSON.parse_string(am.handle(JSON.stringify({"cmd": "step", "actions": acts})))
		if r.done:
			return [r.result.score.blue, r.result.score.red]
	return [0, 0]
