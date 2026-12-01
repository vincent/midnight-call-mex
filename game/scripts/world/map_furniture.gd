class_name MapFurniture
extends Node2D
## Placeholder markers for street furniture from furniture.json (loaded by MapStreamer).
## One Node2D per item, drawn with draw calls. Items with a `heading` (crossings, in this generator)
## are rotated by -heading: the generator measures it with y pointing north, Godot's y points down.

@export var map: MapStreamer                       ## Defaults to the parent node.
@export var kinds: PackedStringArray = ["traffic_signal"]


func _ready() -> void:
	if map == null:
		map = get_parent() as MapStreamer
	if not map.is_node_ready():
		await map.ready
	z_index = 4          # overhead: above cars (2), below nothing else in map mode
	z_as_relative = false
	for item: Dictionary in map.furniture:
		if not kinds.has(item.get("kind", "")):
			continue
		var m := Marker.new()
		m.kind = item["kind"]
		m.position = Vector2(item["x"], item["y"])
		m.rotation = -float(item.get("heading", 0.0))
		add_child(m)


class Marker extends Node2D:
	var kind := ""

	func _draw() -> void:
		match kind:
			"traffic_signal":
				# Signal head pointing along +X (local): dark housing, red/amber/green lamps.
				draw_rect(Rect2(-1.5, -4.5, 3, 9), Color(0, 0, 0, 0.5))
				draw_rect(Rect2(-1, -4, 2, 8), Color("#202024"))
				draw_rect(Rect2(-0.5, -3.5, 1, 1.5), Color("#ff3030"))
				draw_rect(Rect2(-0.5, -0.75, 1, 1.5), Color("#ffb020"))
				draw_rect(Rect2(-0.5, 2, 1, 1.5), Color("#30ff60"))
				draw_line(Vector2(1, 0), Vector2(3, 0), Color("#808088"), 1.0)
			_:
				draw_circle(Vector2.ZERO, 2.0, Color("#c0c0ff"))
				draw_line(Vector2.ZERO, Vector2(4, 0), Color("#c0c0ff"), 1.0)
