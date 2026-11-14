## A felix-mlp model file (the C++ trainer's format: tanh layers) loaded and run in GDScript, for the demo.
extends RefCounted

var sizes: Array[int] = []
var params := PackedFloat32Array()
var path := ""
var modified := 0


func load_file(p: String) -> String:
	var text := FileAccess.get_file_as_string(p)
	if text == "":
		return "cannot read %s" % p
	var lines := text.split("\n")
	if not lines[0].begins_with("felix-mlp"):
		return "%s is not a felix-mlp model" % p
	sizes.assign(Array(lines[2].split(" ", false)).map(func(x): return int(x)))
	params = PackedFloat32Array(Array(" ".join(lines.slice(5)).split(" ", false)).map(func(x): return float(x)))
	path = p
	modified = FileAccess.get_modified_time(p)
	return ""


func forward(x: PackedFloat32Array) -> PackedFloat32Array:
	var o := 0
	for l in sizes.size() - 1:
		var n_in: int = sizes[l]
		var n_out: int = sizes[l + 1]
		var y := PackedFloat32Array()
		y.resize(n_out)
		for j in n_out:
			var s := params[o + n_in * n_out + j]
			var row := o + j * n_in
			for i in n_in:
				s += params[row + i] * x[i]
			y[j] = tanh(s)
		o += n_in * n_out + n_out
		x = y
	return x
