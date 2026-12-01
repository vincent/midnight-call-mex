extends SceneTree
## Headless checks for MapSurface's runtime collision toggles, on the real map and the main scene.
##   cd game && godot --headless --script res://tests/test_map_toggles.gd
## 1. medians_solid: a median cell is solid by default and stops being solid when toggled off; a small
##    physics probe driven from the road into the median is blocked only while it is on.
## 2. props_solid: same for a solid prop's collision box from props.json (pixel-renderer maps only; skipped
##    with a note when the map has no props).
## Exit code 0 = all checks passed.

var _fails := 0
var _main: Node
var _probe: CharacterBody2D


func _initialize() -> void:
	_main = (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(_main)
	await physics_frame
	await physics_frame
	var map: MapStreamer = _main.map
	var surface: MapSurface = _main.map_surface
	if map == null or surface == null:
		_check(false, "main scene is in map mode with a MapSurface")
		_finish()
		return
	_probe = CharacterBody2D.new()
	var cs := CollisionShape2D.new()
	var rect := RectangleShape2D.new()
	rect.size = Vector2(2, 2)
	cs.shape = rect
	_probe.add_child(cs)
	_probe.collision_layer = 0
	_probe.collision_mask = surface.collision_layer
	root.add_child(_probe)
	_probe.global_position = _main.spawn.position
	surface.track(_probe)
	await _median_test(map, surface)
	await _props_test(map, surface)
	_finish()


func _median_test(map: MapStreamer, surface: MapSurface) -> void:
	var classes: Dictionary = map.manifest["semantic_classes"]
	if not classes.has("median"):
		_check(false, "manifest has a median class")
		return
	var med := int(classes["median"])
	var road := int(classes["road"])
	var target := _find_patch(map, med, 3, _main.spawn.position)
	if target == Vector2.INF:
		_check(false, "found a median patch")
		return
	_check(surface.medians_solid and surface.is_solid(target), "median at %s is solid by default" % target)
	surface.medians_solid = false
	_check(not surface.is_solid(target), "medians_solid = false -> median not solid")
	# A straight approach from a road cell: everything before the median must be free (medians off now).
	var from := Vector2.INF
	for dir: Vector2 in [Vector2.RIGHT, Vector2.LEFT, Vector2.DOWN, Vector2.UP]:
		for k in range(8, 80, 2):
			var p := target - dir * k
			if map.class_at(p) == road and _path_free(surface, p, target, 3.0):
				from = p
				break
		if from != Vector2.INF:
			break
	if from == Vector2.INF:
		_check(false, "found a free road approach to the median")
		surface.medians_solid = true
		return
	var off := await _blocked(surface, from, target)
	surface.medians_solid = true
	var on := await _blocked(surface, from, target)
	print("  median probe: %s -> %s (%.0f px)" % [from, target, from.distance_to(target)])
	_check(on and not off, "physics probe into the median: blocked when on (%s), free when off (%s)" % [on, off])


func _props_test(map: MapStreamer, surface: MapSurface) -> void:
	var rects := surface.prop_rects()
	if rects.is_empty():
		print("  (no solid props: flat-renderer map, props test skipped)")
		return
	print("  %d solid prop boxes" % rects.size())
	# Nearest prop to the spawn with a free straight approach (props off while searching).
	var spawn: Vector2 = _main.spawn.position
	var order := range(rects.size())
	order.sort_custom(func(a: int, b: int) -> bool:
		return rects[a].get_center().distance_squared_to(spawn) < rects[b].get_center().distance_squared_to(spawn))
	surface.props_solid = false
	var pick := -1
	var from := Vector2.INF
	for i: int in order.slice(0, 200):
		var r: Rect2 = rects[i]
		var c := r.get_center()
		for dir: Vector2 in [Vector2.RIGHT, Vector2.LEFT, Vector2.DOWN, Vector2.UP]:
			var p := c - dir * (maxf(r.size.x, r.size.y) * 0.5 + 10.0)
			if _path_free(surface, p, c, 1.5):
				from = p
				break
		if from != Vector2.INF:
			pick = i
			break
	if pick < 0:
		_check(false, "found a prop with a free approach")
		surface.props_solid = true
		return
	var target := rects[pick].get_center()
	_check(not surface.is_solid(target), "props_solid = false -> prop box not solid")
	var off := await _blocked(surface, from, target)
	surface.props_solid = true
	_check(surface.is_solid(target), "props_solid = true -> prop box at %s (%s) is solid" % [target, rects[pick].size])
	var on := await _blocked(surface, from, target)
	print("  prop probe: %s -> %s" % [from, target])
	_check(on and not off, "physics probe into the prop: blocked when on (%s), free when off (%s)" % [on, off])


## Would the probe, placed at `from`, collide moving straight to `to`? Waits for the surface to rebuild.
func _blocked(surface: MapSurface, from: Vector2, to: Vector2) -> bool:
	_probe.global_position = from
	await physics_frame
	await physics_frame
	await physics_frame
	return _probe.test_move(_probe.global_transform, to - from)


## No solid point (under the current toggles) on the segment, nor `half` px to either side of it. Called with
## the target's own toggle off, so the target itself does not count.
func _path_free(surface: MapSurface, from: Vector2, to: Vector2, half: float) -> bool:
	var d := to - from
	var n := d.normalized().orthogonal() * half
	var steps := int(d.length())
	for s in steps:
		var p := from + d.normalized() * s
		if surface.is_solid(p) or surface.is_solid(p + n) or surface.is_solid(p - n):
			return false
	return true


## Cell centre nearest `near` (scanning chunks outward) whose (2r+1)^2 neighbourhood is all `id`.
func _find_patch(ms: MapStreamer, id: int, r: int, near: Vector2) -> Vector2:
	var step := float(ms.chunk_px) / ms.sem_px
	var center := ms.world_to_chunk(near)
	var chunks: Array = ms.manifest["chunks"].duplicate()
	chunks.sort_custom(func(a: Array, b: Array) -> bool:
		return Vector2i(a[0], a[1]).distance_squared_to(center) < Vector2i(b[0], b[1]).distance_squared_to(center))
	for c: Array in chunks:
		for y in range(r, ms.sem_px - r, 2):
			for x in range(r, ms.sem_px - r, 2):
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


func _finish() -> void:
	print("map toggle tests: %s (%d failed)" % ["OK" if _fails == 0 else "FAILED", _fails])
	quit(1 if _fails else 0)
