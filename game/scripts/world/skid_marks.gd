class_name SkidMarks
extends Node2D
## Tire marks left on the asphalt while drifting or braking hard. Oldest marks disappear first.

const MAX_SEGMENTS := 2500

var _points := PackedVector2Array()


func add(a: Vector2, b: Vector2) -> void:
	_points.append(a)
	_points.append(b)
	if _points.size() > MAX_SEGMENTS * 2:
		_points = _points.slice(_points.size() - MAX_SEGMENTS * 2)
	queue_redraw()


func _draw() -> void:
	if _points.size() >= 2:
		draw_multiline(_points, Color(0, 0, 0, 0.45), 2.0)
