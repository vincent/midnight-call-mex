extends SceneTree
## Headless checks for the imported city map (res://map/).
##   cd game && godot --headless --script res://tests/test_map.gd
## Reads every size and class id from manifest.json, so it keeps working after the map is regenerated.
## Exit code 0 = all checks passed.

var _fails := 0


func _initialize() -> void:
	var ms := MapStreamer.new()
	root.add_child(ms)
	await process_frame   # _ready() (manifest, POIs, furniture) runs on the first frame
	if ms.manifest.is_empty():
		_check(false, "manifest.json loaded")
		_finish(ms)
		return
	var classes: Dictionary = ms.manifest["semantic_classes"]
	var valid_ids := {}
	for k: String in classes:
		valid_ids[int(classes[k])] = k
	var chunks: Array = ms.manifest["chunks"]
	print("manifest: %d chunks, chunk_px %d, semantic_px %d, px_per_m %.1f, %d classes, %d POIs, %d furniture" % [
		chunks.size(), ms.chunk_px, ms.sem_px, ms.px_per_m, classes.size(), ms.pois.size(), ms.furniture.size()])

	# 1. Three chunks (first, middle, last of the list): sizes, import settings, ids.
	for c: Array in [chunks[0], chunks[chunks.size() / 2], chunks[chunks.size() - 1]]:
		_check_chunk(ms, int(c[0]), int(c[1]), valid_ids)

	# 1b. Every sem chunk: imported texture bytes == raw PNG bytes, and no unknown id anywhere.
	var mismatched: Array[String] = []
	var unknown := {}
	for c: Array in chunks:
		var path := ms.map_dir.path_join("sem/%d_%d.png" % [c[0], c[1]])
		var tex := load(path) as Texture2D
		var imported := tex.get_image() if tex else null
		var raw := Image.load_from_file(ProjectSettings.globalize_path(path))
		if imported == null or raw == null or imported.get_format() != raw.get_format() \
				or imported.get_data() != raw.get_data():
			mismatched.append(path.get_file())
			continue
		var data := raw.get_data()
		var seen := {}
		for b in data:
			seen[b] = true
		for id: int in seen:
			if not valid_ids.has(id):
				unknown[id] = true
	_check(mismatched.is_empty(), "all %d sem chunks: imported == raw PNG byte for byte %s" % [chunks.size(), mismatched.slice(0, 5)])
	_check(unknown.is_empty(), "all sem chunks: only manifest class ids %s" % [unknown.keys()])

	# 2. A road point and a building point, found by scanning chunks near the map center.
	var road := _find_solid_patch(ms, int(classes["road"]), 3)
	var bld := _find_solid_patch(ms, int(classes["building"]), 3)
	_check(road != Vector2.INF and ms.class_at(road) == int(classes["road"]),
		"road point %s -> class_at = %d (%s)" % [road, ms.class_at(road), ms.class_name_at(road)])
	_check(bld != Vector2.INF and ms.class_at(bld) == int(classes["building"]),
		"building point %s -> class_at = %d (%s)" % [bld, ms.class_at(bld), ms.class_name_at(bld)])
	_check(ms.is_drivable(road) and not ms.is_drivable(bld), "is_drivable(road)=true, is_drivable(building)=false")
	_check(ms.class_at(Vector2(-10, -10)) == int(classes["void"]), "outside the grid -> void")

	# 3. Spawn picker and POI helper.
	var spawn := MapSurface.find_spawn(ms)
	_check(spawn.ok and ms.class_at(spawn.position) == int(classes["road"]),
		"spawn %s on road, heading %.2f rad" % [spawn.position, spawn.rotation])
	for cat: String in ["food", "health", "fuel"]:
		var p := MapPois.nearest_of(ms, spawn.position, cat)
		_check(not p.is_empty() and p["category"] == cat, "nearest %s: %s (%.0f m)" % [
			cat, p.get("name", "-"), Vector2(p.get("x", 0), p.get("y", 0)).distance_to(spawn.position) / ms.px_per_m])
	_finish(ms)


func _check_chunk(ms: MapStreamer, col: int, row: int, valid_ids: Dictionary) -> void:
	var key := "%d_%d" % [col, row]
	var tile_path := ms.map_dir.path_join("tiles/%s.png" % key)
	var sem_path := ms.map_dir.path_join("sem/%s.png" % key)
	var tile := load(tile_path) as Texture2D
	_check(tile != null and tile.get_width() == ms.chunk_px and tile.get_height() == ms.chunk_px,
		"%s tile is %dx%d" % [key, tile.get_width() if tile else -1, tile.get_height() if tile else -1])
	var sem := load(sem_path) as Texture2D
	_check(sem != null and sem.get_width() == ms.sem_px and sem.get_height() == ms.sem_px,
		"%s sem is %dx%d" % [key, sem.get_width() if sem else -1, sem.get_height() if sem else -1])
	for path in [tile_path, sem_path]:
		var cfg := ConfigFile.new()
		cfg.load(path + ".import")
		_check(int(cfg.get_value("params", "compress/mode", -1)) == 0
				and not cfg.get_value("params", "mipmaps/generate", true)
				and int(cfg.get_value("params", "detect_3d/compress_to", -1)) == 0
				and not cfg.get_value("remap", "metadata", {}).get("vram_texture", true),
			"%s import: lossless, no mipmaps, no VRAM" % path.get_file())

	# Imported sem texture vs the raw PNG decoded from disk: must be identical, pixel for pixel.
	var imported := sem.get_image() if sem else null
	var raw := Image.load_from_file(ProjectSettings.globalize_path(sem_path))
	var diff := 0
	var hist := {}
	if imported and raw:
		for y in ms.sem_px:
			for x in ms.sem_px:
				var a := int(round(imported.get_pixel(x, y).r * 255.0))
				var b := int(round(raw.get_pixel(x, y).r * 255.0))
				if a != b:
					diff += 1
				hist[a] = hist.get(a, 0) + 1
	_check(imported != null and raw != null and diff == 0,
		"%s sem import matches raw PNG (%d differing cells, format %s)" % [key, diff, imported.get_format() if imported else -1])

	# class_at() over the whole chunk returns only manifest ids.
	var bad := {}
	var seen := {}
	var step := float(ms.chunk_px) / ms.sem_px
	for y in ms.sem_px:
		for x in ms.sem_px:
			var id := ms.class_at(Vector2(col * ms.chunk_px + (x + 0.5) * step, row * ms.chunk_px + (y + 0.5) * step))
			seen[id] = seen.get(id, 0) + 1
			if not valid_ids.has(id):
				bad[id] = true
	var names := []
	for id: int in seen:
		names.append("%s=%d" % [valid_ids.get(id, "?%d" % id), seen[id]])
	_check(bad.is_empty(), "%s class_at ids all in manifest: %s" % [key, ", ".join(names)])


## First cell (scanning chunks outward from the map center) whose (2r+1)^2 neighborhood is all `id`.
func _find_solid_patch(ms: MapStreamer, id: int, r: int) -> Vector2:
	var step := float(ms.chunk_px) / ms.sem_px
	var center := ms.world_to_chunk(MapSurface.map_center(ms))
	var chunks: Array = ms.manifest["chunks"].duplicate()
	chunks.sort_custom(func(a: Array, b: Array) -> bool:
		return Vector2i(a[0], a[1]).distance_squared_to(center) < Vector2i(b[0], b[1]).distance_squared_to(center))
	for c: Array in chunks:
		for y in range(r, ms.sem_px - r, 4):
			for x in range(r, ms.sem_px - r, 4):
				var p := Vector2(int(c[0]) * ms.chunk_px + (x + 0.5) * step, int(c[1]) * ms.chunk_px + (y + 0.5) * step)
				var ok := true
				for dy in range(-r, r + 1):
					for dx in range(-r, r + 1):
						if ms.class_at(p + Vector2(dx, dy) * step) != id:
							ok = false
							break
					if not ok:
						break
				if ok:
					return p
	return Vector2.INF


func _check(ok: bool, what: String) -> void:
	print(("  PASS  " if ok else "  FAIL  ") + what)
	if not ok:
		_fails += 1


func _finish(ms: MapStreamer) -> void:
	print("map tests: %s (%d failed)" % ["OK" if _fails == 0 else "FAILED", _fails])
	ms.free()
	quit(1 if _fails else 0)
