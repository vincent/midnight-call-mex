extends SceneTree
## Headless checks for the road graph (res://map/roads.json) inside the game's map scene.
##   cd game && godot --headless --script res://tests/test_roads.gd
## The graph must agree with the semantic grid: edges run over drivable cells, the spawn is on an edge,
## and a route from the spawn to the nearest hospital/clinic stays on drivable cells.
## Exit code 0 = all checks passed.

var _fails := 0


func _initialize() -> void:
	var scene := (load("res://scenes/map.tscn") as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	var ms := scene as MapStreamer
	var roads := scene.get_node("Roads") as RoadGraph
	var counts: Dictionary = ms.manifest.get("counts", {})
	_check(roads.nodes.size() > 0 and roads.nodes.size() == int(counts.get("graph_nodes", -1))
			and roads.edges.size() == int(counts.get("graph_edges", -1)),
		"roads.json loaded: %d nodes, %d edges (manifest says %s / %s)" % [
			roads.nodes.size(), roads.edges.size(), counts.get("graph_nodes"), counts.get("graph_edges")])
	_check(ms.manifest.get("roads_path", "") == "roads.json", "manifest roads_path = %s" % ms.manifest.get("roads_path"))

	# 1. Edges run over drivable cells (sampled every 2 m). Points near the extract border are skipped:
	#    edges are clipped to the outline, the grid there is half void.
	var step := 2.0 * ms.px_per_m
	var void_id := int(ms.manifest["semantic_classes"]["void"])
	var n := 0
	var off := 0
	var off_by_class := {}
	for e: Dictionary in roads.edges:
		var pl: PackedVector2Array = e["polyline"]
		for i in pl.size() - 1:
			var seg := pl[i].distance_to(pl[i + 1])
			var k := 0.0
			while k < seg:
				var p := pl[i].lerp(pl[i + 1], k / seg)
				k += step
				if _void_near(ms, p, 4.0 * ms.px_per_m, void_id):
					continue
				n += 1
				if not ms.is_drivable(p):
					off += 1
					var key := "%s->%s" % [e["class"], ms.class_name_at(p)]
					off_by_class[key] = off_by_class.get(key, 0) + 1
	var share := 1.0 - float(off) / maxf(1.0, n)
	var top := off_by_class.keys()
	top.sort_custom(func(a: String, b: String) -> bool: return off_by_class[a] > off_by_class[b])
	var worst := []
	for key: String in top.slice(0, 5):
		worst.append("%s %d" % [key, off_by_class[key]])
	_check(share >= 0.98, "%.2f%% of %d edge samples are on drivable cells (off-road: %s)" % [share * 100.0, n, ", ".join(worst)])

	# 2. Spawn (as main.gd picks it) is on the graph, faces the edge's travel direction, and the road ahead
	#    is drivable for 15 m.
	var spawn := MapSurface.find_spawn(ms, Vector2.INF, 4.0, roads)
	var hit := roads.nearest_edge(spawn.position)
	var dist_m: float = hit.point.distance_to(spawn.position) / ms.px_per_m
	var dh := absf(wrapf(roads.edge_heading(hit.edge_id, hit.t) - spawn.rotation, -PI, PI))
	_check(dist_m < 6.0, "spawn %s is %.1f m from edge %d (%s %s)" % [
		spawn.position, dist_m, hit.edge_id, roads.edges[hit.edge_id]["class"], roads.edges[hit.edge_id]["name"]])
	var ahead := 0
	for k in range(1, 16):
		if ms.is_drivable(spawn.position + Vector2.RIGHT.rotated(spawn.rotation) * k * ms.px_per_m):
			ahead += 1
	_check(dh < 0.05 and ahead == 15, "spawn faces the edge direction (diff %.2f rad), road ahead drivable %d/15 m" % [dh, ahead])

	# 3. Route spawn -> nearest health POI, along drivable cells.
	var poi := MapPois.nearest_of(ms, spawn.position, "health")
	var t := Time.get_ticks_usec()
	var r := roads.route(spawn.position, poi.position)
	var ms_route := (Time.get_ticks_usec() - t) / 1000.0
	var length := 0.0
	var on := 0
	for i in r.size():
		if i > 0:
			length += r[i - 1].distance_to(r[i])
		if ms.is_drivable(r[i]):
			on += 1
	var straight: float = spawn.position.distance_to(poi.position)
	_check(r.size() >= 2 and length >= straight * 0.95,
		"route to %s: %d points, %.0f m along roads (straight line %.0f m), %.1f ms" % [
			poi.name, r.size(), length / ms.px_per_m, straight / ms.px_per_m, ms_route])
	_check(r.size() >= 2 and float(on) / r.size() >= 0.98, "route points on drivable cells: %d / %d" % [on, r.size()])

	# 4. F2 ("debug_roads", registered by the InputSetup autoload) toggles the overlay.
	var ev := InputEventAction.new()
	ev.action = &"debug_roads"
	ev.pressed = true
	var before := roads.debug_visible
	Input.parse_input_event(ev)
	await process_frame
	await process_frame
	_check(InputMap.has_action(&"debug_roads") and roads.debug_visible != before, "debug_roads action toggles the road overlay")

	print("road tests: %s (%d failed)" % ["OK" if _fails == 0 else "FAILED", _fails])
	scene.free()
	quit(1 if _fails else 0)


func _void_near(ms: MapStreamer, p: Vector2, r: float, void_id: int) -> bool:
	for d: Vector2 in [Vector2.ZERO, Vector2(r, 0), Vector2(-r, 0), Vector2(0, r), Vector2(0, -r)]:
		if ms.class_at(p + d) == void_id:
			return true
	return false


func _check(ok: bool, what: String) -> void:
	print(("  PASS  " if ok else "  FAIL  ") + what)
	if not ok:
		_fails += 1
