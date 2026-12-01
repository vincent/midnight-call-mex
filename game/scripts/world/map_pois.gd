class_name MapPois
extends Node2D
## Labels for the map's POIs (pois.json, loaded by MapStreamer): names of the POIs near the
## streamer's target, drawn in the world. Always shown. F1 (the "debug_toggle" action, same key as the HUD
## debug panel) also toggles guide lines to the nearest POI of a few categories.
##
## Example helper: MapPois.nearest_of(map, from, "health") -> the closest hospital/clinic/pharmacy...

const CATEGORY_COLORS := {
	"food": Color("#ffb060"), "shop": Color("#d0a0ff"), "health": Color("#ff6070"),
	"education": Color("#80c0ff"), "fuel": Color("#ffe060"), "money": Color("#80ffa0"),
	"religion": Color("#e0e0e0"), "leisure": Color("#70e090"), "tourism": Color("#60e0e0"),
	"civic": Color("#a0b0ff"), "parking": Color("#9090a0"),
}

@export var map: MapStreamer                 ## Defaults to the parent node.
@export var radius_m := 60.0                 ## POIs closer than this to the target are labeled.
@export var nearest_categories: PackedStringArray = ["health", "fuel", "food"]
@export var show_nearest_on_start := false   ## F1 toggles the "nearest of category" guide lines.

var _font: Font
var _show_nearest := false


func _ready() -> void:
	if map == null:
		map = get_parent() as MapStreamer
	_show_nearest = show_nearest_on_start
	z_index = 50
	z_as_relative = false
	_font = ThemeDB.fallback_font


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("debug_toggle"):
		_show_nearest = not _show_nearest


func _process(_dt: float) -> void:
	queue_redraw()


## Nearest POI of `category` ("food", "shop", "health", "education", "fuel", ...; "" = any) to `from`.
## Returns the pois.json entry plus "position" (Vector2, world px) and "distance_m", or {} if none.
static func nearest_of(m: MapStreamer, from: Vector2, category: String) -> Dictionary:
	var p := m.nearest_poi(from, category)
	if p.is_empty():
		return {}
	var out := p.duplicate()
	out["position"] = Vector2(p["x"], p["y"])
	out["distance_m"] = from.distance_to(out["position"]) / m.px_per_m
	return out


func _draw() -> void:
	if map == null or map.target == null:
		return
	var at := map.target.global_position
	for p: Dictionary in map.pois_near(at, radius_m * map.px_per_m):
		var pos := Vector2(p["x"], p["y"])
		var c: Color = CATEGORY_COLORS.get(p["category"], Color("#c0c0c0"))
		draw_circle(pos, 2.0, Color(0, 0, 0, 0.7))
		draw_circle(pos, 1.5, c)
		var label: String = p["name"] if p["name"] else p["value"]
		if label.length() > 28:
			label = label.substr(0, 27) + "…"
		draw_string(_font, pos + Vector2(4, 4), label, HORIZONTAL_ALIGNMENT_LEFT, -1, 7, Color(0, 0, 0, 0.8))
		draw_string(_font, pos + Vector2(3, 3), label, HORIZONTAL_ALIGNMENT_LEFT, -1, 7, c)
	if not _show_nearest:
		return
	# Nearest POI per category: a line from the player and a distance tag.
	for cat in nearest_categories:
		var n := nearest_of(map, at, cat)
		if n.is_empty():
			continue
		var c: Color = CATEGORY_COLORS.get(cat, Color.WHITE)
		var dir: Vector2 = (n.position - at).normalized()
		draw_line(at + dir * 16.0, at + dir * 34.0, Color(c, 0.8), 1.0)
		draw_string(_font, at + dir * 36.0, "%s %dm" % [cat, int(n.distance_m)], HORIZONTAL_ALIGNMENT_LEFT, -1, 7, c)
