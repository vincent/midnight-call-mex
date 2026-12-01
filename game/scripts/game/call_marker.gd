class_name CallMarker
extends Node2D
## World marker for the current objective: a pulsing stop zone on the street and,
## for a patient pickup, the patient lying on the sidewalk with a relative waving.

enum Kind { NONE, PATIENT, HOSPITAL }

var kind := Kind.NONE
var stop_point := Vector2.ZERO
var patient_point := Vector2.ZERO
var _t := 0.0
var _glow: Sprite2D


func _ready() -> void:
	z_index = 4
	_glow = Fx.make_glow(Color(1, 0.2, 0.2, 0.0), 40.0, 0)
	add_child(_glow)


func show_patient(stop: Vector2, patient: Vector2) -> void:
	kind = Kind.PATIENT
	stop_point = stop
	patient_point = patient
	_glow.position = patient
	_glow.modulate = Color(1.0, 0.25, 0.25, 0.35)


func show_hospital(stop: Vector2) -> void:
	kind = Kind.HOSPITAL
	stop_point = stop
	_glow.position = stop
	_glow.modulate = Color(0.3, 0.8, 1.0, 0.3)


func clear() -> void:
	kind = Kind.NONE
	_glow.modulate.a = 0.0


func _process(delta: float) -> void:
	_t += delta
	queue_redraw()


func _draw() -> void:
	if kind == Kind.NONE:
		return
	var color := Color("#ff4a5a") if kind == Kind.PATIENT else Color("#5ad0ff")
	var pulse := fmod(_t * 1.2, 1.0)
	var r := Tuning.arrival_radius
	draw_arc(stop_point, r, 0.0, TAU, 32, Color(color, 0.9), 1.0)
	draw_arc(stop_point, r * (0.4 + pulse * 0.8), 0.0, TAU, 32, Color(color, 0.6 * (1.0 - pulse)), 1.0)
	# Chevrons pointing down at the stop point
	var bob := sin(_t * 5.0) * 2.0
	var top := stop_point + Vector2(0, -r - 10 + bob)
	draw_colored_polygon(PackedVector2Array([top + Vector2(-4, -3), top + Vector2(4, -3), top + Vector2(0, 2)]), color)
	if kind == Kind.PATIENT:
		_draw_patient()


func _draw_patient() -> void:
	var p := patient_point
	# Patient lying down (head, body, legs)
	draw_rect(Rect2(p.x - 6, p.y - 2, 9, 4), Color("#3b5c8c"))   # shirt
	draw_rect(Rect2(p.x + 3, p.y - 2, 5, 4), Color("#2a2a30"))   # trousers
	draw_circle(Vector2(p.x - 8, p.y), 2.0, Color("#c99a72"))   # head
	# Relative standing next to them, waving
	var q := p + Vector2(2, -7)
	draw_circle(q, 2.5, Color("#8a3a5a"))                        # body (top view)
	draw_circle(q, 1.4, Color("#3a2418"))                        # hair
	var wave := sin(_t * 10.0) * 3.0
	draw_line(q + Vector2(2, 0), q + Vector2(5, -3 + wave), Color("#c99a72"), 1.0)
