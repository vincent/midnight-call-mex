class_name ConeLight
extends Node2D
## Additive headlight cone pointing +X, fading both along its length and toward its sides.
## Built as a fan of triangles: origin → middle ring (bright in the center, dark at the edges)
## → far ring (fully dark).

const SEGMENTS := 12

var origin := 12.0
var length := 80.0
var half_width := 30.0
var color := Color(1, 1, 1, 0.3)
var mid_at := 0.45          ## Position of the middle ring along the cone (0..1).
var falloff := 2.0          ## Higher = narrower bright core.


func _ready() -> void:
	material = Fx.additive()


func _draw() -> void:
	var mid: Array[Vector2] = []
	var far: Array[Vector2] = []
	var mid_c: Array[Color] = []
	for k in SEGMENTS + 1:
		var u := lerpf(-1.0, 1.0, float(k) / SEGMENTS)
		mid.append(Vector2(origin + length * mid_at, half_width * mid_at * u))
		far.append(Vector2(origin + length, half_width * u))
		mid_c.append(Color(color, color.a * 0.6 * pow(1.0 - u * u, falloff)))
	var o := Vector2(origin, 0)
	var dark := Color(color, 0.0)
	for k in SEGMENTS:
		draw_polygon(PackedVector2Array([o, mid[k], mid[k + 1]]),
			PackedColorArray([color, mid_c[k], mid_c[k + 1]]))
		draw_polygon(PackedVector2Array([mid[k], far[k], far[k + 1]]),
			PackedColorArray([mid_c[k], dark, dark]))
		draw_polygon(PackedVector2Array([mid[k], far[k + 1], mid[k + 1]]),
			PackedColorArray([mid_c[k], dark, mid_c[k + 1]]))
