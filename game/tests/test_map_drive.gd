extends SceneTree
## Headless driving checks on the real map, using the actual main scene and ambulance controller.
##   cd game && godot --headless --script res://tests/test_map_drive.gd
## 1. Full throttle into a building: the ambulance must stop at the wall (never enter a solid cell)
##    and register a crash.
## 2. Surface: parked on each surface class, speed_mult settles to that class's factor.
## Exit code 0 = all checks passed.

var _fails := 0
var _main: Node


func _initialize() -> void:
	_main = (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(_main)
	await physics_frame
	await physics_frame
	var map: MapStreamer = _main.map
	if map == null:
		_check(false, "main scene is in map mode")
		_finish()
		return
	await _wall_test(map)
	await _surface_test(map)
	_finish()


func _wall_test(map: MapStreamer) -> void:
	var amb = _main.ambulance   # untyped: game scripts must compile after autoloads
	var surface: MapSurface = _main.map_surface
	var start: Vector2 = _main.spawn.position
	# Nearest building (from the spawn) that can be reached by a straight, car-wide run of 120+ px.
	var target := _find_wall_run(map, surface, start)
	if target.is_empty():
		_check(false, "found a straight run into a building")
		return
	amb.reset_to(target.from, target.angle)
	var crashes := [0]
	amb.crashed.connect(func(_i: float, _a: Vector2) -> void: crashes[0] += 1)
	Input.action_press("gas", 1.0)
	var max_speed := 0.0
	var deepest := 0
	for f in 240:
		await physics_frame
		max_speed = maxf(max_speed, float(amb.forward_speed))
		var inside := 0
		var h: Vector2 = (amb.get_child(0).shape.size as Vector2) * 0.5 - Vector2(1, 1)   # 1 px tolerance
		for k: Vector2 in [Vector2.ZERO, Vector2(h.x, h.y), Vector2(h.x, -h.y), Vector2(-h.x, h.y), Vector2(-h.x, -h.y)]:
			if surface.is_solid(amb.to_global(k)):
				inside += 1
		deepest = maxi(deepest, inside)
	Input.action_release("gas")
	var stop_dist: float = amb.global_position.distance_to(target.hit)
	print("  wall run: from %s heading %.2f, wall at %.0f px, top speed %.0f px/s, ended %.0f px from the wall point, damage %.1f" % [
		target.from, target.angle, target.from.distance_to(target.hit), max_speed, stop_dist, amb.damage])
	_check(deepest == 0, "ambulance never overlaps a solid cell (max corners inside: %d)" % deepest)
	_check(crashes[0] > 0, "hitting the building registers a crash (%d)" % crashes[0])
	_check(stop_dist < 40.0, "ambulance stopped at the wall, not beyond or far before it")


func _surface_test(map: MapStreamer) -> void:
	var amb = _main.ambulance   # untyped: game scripts must compile after autoloads
	var surface: MapSurface = _main.map_surface
	var classes: Dictionary = map.manifest["semantic_classes"]
	var expected := {"road": 1.0, "sidewalk": surface.sidewalk_factor, "grass": surface.grass_factor, "ground": surface.ground_factor}
	for cname: String in expected:
		var p := _find_patch(map, int(classes[cname]), _main.spawn.position, 2 if cname == "sidewalk" else 8)
		if p == Vector2.INF:
			print("  (no %s patch big enough near the spawn, skipped)" % cname)
			continue
		amb.reset_to(p, 0.0)
		for f in 90:
			await physics_frame
		# The car samples its 4 corners; on a narrow strip (sidewalk) some corners may be on the road.
		var e: Vector2 = (amb.get_child(0).shape.size as Vector2) * 0.5 * 0.8
		var corners := 0.0
		for c: Vector2 in [Vector2(e.x, e.y), Vector2(e.x, -e.y), Vector2(-e.x, e.y), Vector2(-e.x, -e.y)]:
			corners += surface.speed_factor_at(amb.to_global(c)) * 0.25
		_check(absf(amb.speed_mult - corners) < 0.02 and (cname == "road") == (amb.speed_mult > 0.99),
			"parked on %s at %s: speed_mult %.2f (%s factor %.2f, 4-corner average %.2f)" % [
				cname, p, amb.speed_mult, cname, expected[cname], corners])


func _find_wall_run(map: MapStreamer, surface: MapSurface, near: Vector2) -> Dictionary:
	var building := int(map.manifest["semantic_classes"]["building"])
	var cell := float(map.chunk_px) / map.sem_px
	for ring in range(0, 600, 4):
		for i in maxi(1, ring * 8):
			var sd := i / maxi(1, ring * 2)
			var k := i % maxi(1, ring * 2) - ring
			var off: Vector2i = [Vector2i(k, -ring), Vector2i(ring, k), Vector2i(-k, ring), Vector2i(-ring, -k)][sd]
			var b := near + Vector2(off) * cell * 4.0
			if map.class_at(b) != building:
				continue
			for j in 32:
				var d := Vector2.RIGHT.rotated(TAU * j / 32.0)
				var from := b - d * 240.0
				if not map.is_drivable(from):
					continue
				var side := d.orthogonal() * 8.0   # half ambulance width + 2 px
				var s := 0.0
				while s < 240.0:
					s += 2.0
					var p := from + d * s
					if surface.is_solid(p) or surface.is_solid(p + side) or surface.is_solid(p - side):
						break
				if s >= 120.0 and map.class_at(from + d * (s + 2.0)) == building:
					return {"from": from, "angle": d.angle(), "hit": from + d * s}
	return {}


## Center of a (2r+1)^2-cell patch of one class, scanning outward from `near`.
func _find_patch(map: MapStreamer, id: int, near: Vector2, r: int) -> Vector2:
	var cell := float(map.chunk_px) / map.sem_px
	for ring in range(0, 400, 2):
		for i in maxi(1, ring * 8):
			var side := i / maxi(1, ring * 2)
			var k := i % maxi(1, ring * 2) - ring
			var off: Vector2i = [Vector2i(k, -ring), Vector2i(ring, k), Vector2i(-k, ring), Vector2i(-ring, -k)][side]
			var p := near + Vector2(off) * cell * 4.0
			if map.class_at(p) != id:
				continue
			var ok := true
			for dy in range(-r, r + 1, 2):
				for dx in range(-r, r + 1, 2):
					if map.class_at(p + Vector2(dx, dy) * cell) != id:
						ok = false
			if ok:
				return p
	return Vector2.INF


func _check(ok: bool, what: String) -> void:
	print(("  PASS  " if ok else "  FAIL  ") + what)
	if not ok:
		_fails += 1


func _finish() -> void:
	print("map drive tests: %s (%d failed)" % ["OK" if _fails == 0 else "FAILED", _fails])
	quit(1 if _fails else 0)
