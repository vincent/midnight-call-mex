## map_streamer.gd - streams the generated map chunks around a target (Godot 4.x).
##
## Setup:
##   1. Copy the pipeline output folder (manifest.json, tiles/, sem/, pois.json, furniture.json, and props.json
##      for a pixel-renderer build) to res://map/  (or user://map/ - see map_dir).
##   2. Add a Node2D with this script to your scene; set `target` to your car / camera.
##   3. In the tile PNG import settings use Filter = Nearest, Mipmaps = off, Compress = Lossless.
##
## World units: 1 world unit == 1 map pixel. With px_per_m = 4, one meter is 4 units.
## (Untested in this sandbox: no Godot here. API calls are Godot 4.2+.)
class_name MapStreamer
extends Node2D

@export var map_dir: String = "res://map"
@export var target: Node2D
@export_range(1, 8) var load_radius: int = 2     ## chunks kept loaded around the target
@export var unload_margin: int = 1               ## extra chunks before unloading

var manifest: Dictionary = {}
var pois: Array = []
var furniture: Array = []
var props: Array = []               ## props.json items (pixel-renderer builds only; empty otherwise)
var chunk_px: int
var sem_px: int
var px_per_m: float

var _existing: Dictionary = {}     ## "col_row" -> true
var _loaded: Dictionary = {}       ## "col_row" -> Sprite2D
var _sem_cache: Dictionary = {}    ## "col_row" -> Image
var _center := Vector2i(-99999, -99999)


func _ready() -> void:
	manifest = _read_json(map_dir.path_join("manifest.json"))
	if manifest.is_empty():
		push_error("MapStreamer: manifest.json not found in %s" % map_dir)
		return
	chunk_px = int(manifest["chunk_px"])
	sem_px = int(manifest["semantic_px"])
	px_per_m = float(manifest["px_per_m"])
	for c in manifest["chunks"]:
		_existing["%d_%d" % [c[0], c[1]]] = true
	pois = _read_json(map_dir.path_join("pois.json")).get("pois", [])
	furniture = _read_json(map_dir.path_join("furniture.json")).get("items", [])
	if manifest.has("props_path"):
		props = _read_json(map_dir.path_join(String(manifest["props_path"]))).get("items", [])


func _process(_dt: float) -> void:
	if target == null or manifest.is_empty():
		return
	var c := world_to_chunk(target.global_position)
	if c != _center:
		_center = c
		_refresh()


# ---------------------------------------------------------------- chunks

func world_to_chunk(p: Vector2) -> Vector2i:
	return Vector2i(floori(p.x / chunk_px), floori(p.y / chunk_px))


func _refresh() -> void:
	for dx in range(-load_radius, load_radius + 1):
		for dy in range(-load_radius, load_radius + 1):
			var key := "%d_%d" % [_center.x + dx, _center.y + dy]
			if _existing.has(key) and not _loaded.has(key):
				_load_chunk(_center.x + dx, _center.y + dy, key)
	var far := load_radius + unload_margin
	for key in _loaded.keys():
		var parts: PackedStringArray = key.split("_")
		if absi(int(parts[0]) - _center.x) > far or absi(int(parts[1]) - _center.y) > far:
			_loaded[key].queue_free()
			_loaded.erase(key)
			_sem_cache.erase(key)


func _load_chunk(col: int, row: int, key: String) -> void:
	var tex := _load_texture(map_dir.path_join("tiles/%s.png" % key))
	if tex == null:
		return
	var s := Sprite2D.new()
	s.texture = tex
	s.centered = false
	s.position = Vector2(col * chunk_px, row * chunk_px)
	s.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	s.z_index = -10
	add_child(s)
	_loaded[key] = s


func _load_texture(path: String) -> Texture2D:
	if ResourceLoader.exists(path):                    # imported (res://, editor and exported builds)
		return load(path) as Texture2D
	if FileAccess.file_exists(path):                   # raw file (user://, next to the executable)
		var img := Image.load_from_file(path)
		if img != null:
			return ImageTexture.create_from_image(img)
	return null


# ---------------------------------------------------------------- semantic grid (collision / surface)

## Class id at a world position (see manifest["semantic_classes"]); 0 = outside the map.
func class_at(world_pos: Vector2) -> int:
	if manifest.is_empty():
		return 0
	var col := floori(world_pos.x / chunk_px)
	var row := floori(world_pos.y / chunk_px)
	var key := "%d_%d" % [col, row]
	if not _existing.has(key):
		return 0
	var img := _sem_image(key)
	if img == null:
		return 0
	var lx := int((world_pos.x - col * chunk_px) / chunk_px * sem_px)
	var ly := int((world_pos.y - row * chunk_px) / chunk_px * sem_px)
	lx = clampi(lx, 0, sem_px - 1)
	ly = clampi(ly, 0, sem_px - 1)
	return int(round(img.get_pixel(lx, ly).r * 255.0))


func class_name_at(world_pos: Vector2) -> String:
	var id := class_at(world_pos)
	for k in manifest["semantic_classes"]:
		if int(manifest["semantic_classes"][k]) == id:
			return k
	return "void"


func is_drivable(world_pos: Vector2) -> bool:
	var id := class_at(world_pos)
	var c: Dictionary = manifest["semantic_classes"]
	return id == int(c["road"]) or id == int(c["crosswalk"]) or id == int(c["parking"])


func _sem_image(key: String) -> Image:
	if _sem_cache.has(key):
		return _sem_cache[key]
	var path := map_dir.path_join("sem/%s.png" % key)
	var img: Image = null
	if ResourceLoader.exists(path):
		var t := load(path) as Texture2D
		img = t.get_image() if t != null else null
	elif FileAccess.file_exists(path):
		img = Image.load_from_file(path)
	if img != null:
		_sem_cache[key] = img
		if _sem_cache.size() > 64:                         # simple cap
			_sem_cache.erase(_sem_cache.keys()[0])
	return img


# ---------------------------------------------------------------- coordinates / POIs

func meters_to_world(m: float) -> float:
	return m * px_per_m


## UTM easting/northing (the manifest's CRS) -> world position.
## The map may be built in a rotated frame (manifest["frame"]): (e, n) is first rotated by rotate_deg about
## (pivot_e, pivot_n) in the east/north plane, positive = counter-clockwise with north up (same as the
## pipeline / shapely.affinity.rotate), then offset by the origin. rotate_deg == 0 skips the rotation.
func utm_to_world(e: float, n: float) -> Vector2:
	var frame: Dictionary = manifest.get("frame", {})
	var rot := deg_to_rad(float(frame.get("rotate_deg", 0.0)))
	if rot != 0.0:
		var de := e - float(frame["pivot_e"])
		var dn := n - float(frame["pivot_n"])
		e = float(frame["pivot_e"]) + de * cos(rot) - dn * sin(rot)
		n = float(frame["pivot_n"]) + de * sin(rot) + dn * cos(rot)
	return Vector2((e - float(manifest["origin_e"])) * px_per_m,
			(float(manifest["origin_n"]) - n) * px_per_m)


func pois_near(world_pos: Vector2, radius_px: float, category: String = "") -> Array:
	var out: Array = []
	for p in pois:
		if category != "" and p["category"] != category:
			continue
		if Vector2(p["x"], p["y"]).distance_to(world_pos) <= radius_px:
			out.append(p)
	return out


func nearest_poi(world_pos: Vector2, category: String = "") -> Dictionary:
	var best: Dictionary = {}
	var bd := INF
	for p in pois:
		if category != "" and p["category"] != category:
			continue
		var d := Vector2(p["x"], p["y"]).distance_squared_to(world_pos)
		if d < bd:
			bd = d
			best = p
	return best


func _read_json(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	return parsed if parsed is Dictionary else {}
