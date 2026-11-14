## The learned path predictor: where will a robot be `age` seconds after it was last seen? A small network
## (vision/predictor/train_predictor.py, felix-mlp format) trained on trajectories of F.E.L.I.X. matches.
## Input (alliance frame, so one network serves both colours): position, velocity, heading, age, match time, HUB states.
extends RefCounted

const Rules = preload("res://scripts/rules.gd")
const Mlp = preload("res://scripts/mlp.gd")

const SCALE := 8.0                 # m: the network's output (-1..1) times this
var mlp := Mlp.new()
var core = null


func load_file(path: String) -> bool:
	return mlp.load_file(path) == ""


func displacement(tr: Dictionary, age: float) -> Vector2:
	var red: bool = tr.team == "red"
	var pf: Vector2 = Rules.for_alliance(tr.pos, tr.team)
	var vf: Vector2 = -tr.vel if red else tr.vel
	var hf: float = tr.heading + (PI if red else 0.0)
	var other := "blue" if red else "red"
	var x := PackedFloat32Array([pf.x / Rules.FIELD_LENGTH * 2.0 - 1.0, pf.y / Rules.FIELD_WIDTH * 2.0 - 1.0, vf.x / 4.5, vf.y / 4.5, cos(hf), sin(hf),
		minf(age, 6.0) / 6.0, tr.seen_t / Rules.MATCH_END, 1.0 if core.hub_active(tr.team, tr.seen_t) else 0.0, 1.0 if core.hub_active(other, tr.seen_t) else 0.0])
	var o := mlp.forward(x)
	var d := Vector2(o[0], o[1]) * SCALE
	return -d if red else d
