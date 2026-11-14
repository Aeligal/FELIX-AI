## Writes vision/tag_layout.json (the AprilTag layout) for the Python tools.
extends SceneTree

const Field = preload("res://scripts/field.gd")
const TagLayout = preload("res://scripts/vision/tag_layout.gd")


func _init() -> void:
	var out: Array = []
	for t in TagLayout.tags(Field.new()):
		out.append({"id": t.id, "corners": t.corners.map(func(c): return [c.x, c.y, c.z])})
	var f := FileAccess.open(ProjectSettings.globalize_path("res://../vision/tag_layout.json"), FileAccess.WRITE)
	f.store_string(JSON.stringify(out))
	quit(0)
