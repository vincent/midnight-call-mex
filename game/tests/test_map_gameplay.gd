extends SceneTree
## Headless checks for the gameplay layer on the city map (MapNet over RoadGraph + MapStreamer):
## hospitals, call sites, ambulance routes, traffic lanes, the rival base.
##   cd game && godot --headless --script res://tests/test_map_gameplay.gd
## Exit code 0 = all checks passed.

var _fails := 0


func _initialize() -> void:
	var scene := (load("res://scenes/map.tscn") as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	var ms := scene as MapStreamer
	var roads := scene.get_node("Roads") as RoadGraph
	var net := MapNet.new()
	net.setup(ms, roads)
	scene.add_child(net)
	seed(7)
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var spawn := MapSurface.find_spawn(ms, Vector2.INF, 4.0, roads)
	var tuning: Node = load("res://scripts/autoload/tuning.gd").new()   # autoloads do not run in --script mode
	tuning.px_per_m = ms.px_per_m

	# 1. Hospitals: real hospitals only, bays on drivable cells near the building (campuses are big: < 300 m from
	#    the POI point), reachable from the spawn.
	var names := []
	var bad := []
	for h in net.hospitals:
		names.append(h.name)
		var r := net.route(spawn.position, h.bay)
		if not ms.is_drivable(h.bay) or not ms.is_drivable(h.rival_bay) or h.bay.distance_to(h.sign) > 300.0 * ms.px_per_m \
				or r.size() < 3 or r[r.size() - 1] != h.bay:
			bad.append("%s (bay %s, %.0f m from building, route %d pts)" % [h.name, h.bay, h.bay.distance_to(h.sign) / ms.px_per_m, r.size()])
	_check(net.hospitals.size() >= 3 and bad.is_empty(), "%d hospitals, bays drivable and reachable: %s%s" % [
		net.hospitals.size(), ", ".join(names), ("  BAD: " + "; ".join(bad)) if bad else ""])
	var odd := names.filter(func(n: String) -> bool: return n.to_lower().contains("psiqui") or n.to_lower().contains("vet"))
	_check(odd.is_empty(), "no psychiatric / veterinary hospitals as destinations (%s)" % [odd])

	# 2. Call sites: stop point drivable, patient on a passable cell next to it, named street, distance window.
	var n_sites := 200
	var ok := 0
	var in_window := 0
	for i in n_sites:
		var near: Vector2 = spawn.position + Vector2(rng.randf_range(-3000, 3000), rng.randf_range(-3000, 3000))
		var s := net.random_call_site(near, tuning.call_min_distance, tuning.call_max_distance)
		if s.is_empty():
			continue
		var d: float = s.street.distance_to(near)
		if d >= tuning.call_min_distance and d <= tuning.call_max_distance:
			in_window += 1
		if ms.is_drivable(s.street) and net._passable(s.patient) and String(s.street_name) != "" \
				and s.patient.distance_to(s.street) < 8.0 * ms.px_per_m:
			ok += 1
	_check(ok == n_sites, "call sites valid: %d / %d (stop on road, patient on the curb, named street)" % [ok, n_sites])
	_check(in_window >= n_sites * 0.95, "call sites within %.0f-%.0f m of the player: %d / %d" % [
		tuning.meters(tuning.call_min_distance), tuning.meters(tuning.call_max_distance), in_window, n_sites])

	# 3. Ambulance routes (lane-offset): call site -> nearest hospital. Points sampled every 2 m.
	var samples := 0
	var on := 0
	var off_by := {}
	var t_total := 0.0
	var routes := 15
	for i in routes:
		var s := net.random_call_site(spawn.position, 0.0, 1e9)
		var h := net.nearest_hospital(s.street)
		var t0 := Time.get_ticks_usec()
		var r := net.route(s.street, h.bay)
		t_total += (Time.get_ticks_usec() - t0) / 1000.0
		for k in r.size() - 1:
			var seg := r[k].distance_to(r[k + 1])
			var x := 0.0
			while x < seg:
				var p := r[k].lerp(r[k + 1], x / seg)
				x += 2.0 * ms.px_per_m
				samples += 1
				if ms.is_drivable(p):
					on += 1
				else:
					var c := ms.class_name_at(p)
					off_by[c] = off_by.get(c, 0) + 1
	_check(float(on) / samples >= 0.97, "ambulance routes on drivable cells: %.1f%% of %d samples (off: %s), %.1f ms / route" % [
		100.0 * on / samples, samples, off_by, t_total / routes])

	# 4. Traffic lanes: 40 cars x 60 edges each. Lanes on drivable cells, consecutive lanes join up, few dead ends.
	samples = 0
	on = 0
	off_by = {}
	var joins := 0
	var gaps := 0
	var dead := 0
	var worst_gap := 0.0
	for c in 40:
		var key := net.random_lane(rng, spawn.position, 0.0, 6000.0)
		var lane := rng.randi() % 2
		var last := Vector2.INF
		for step in 60:
			var path := net.lane_path(key, lane)
			var pts: PackedVector2Array = path.points
			if last != Vector2.INF:
				joins += 1
				var gap := last.distance_to(pts[0])
				worst_gap = maxf(worst_gap, gap)
				if gap > 6.0 * ms.px_per_m:
					gaps += 1
			for k in pts.size() - 1:
				var seg := pts[k].distance_to(pts[k + 1])
				var x := 0.0
				while x < seg:
					var p := pts[k].lerp(pts[k + 1], x / seg)
					x += 2.0 * ms.px_per_m
					samples += 1
					if ms.is_drivable(p):
						on += 1
					else:
						var cl := ms.class_name_at(p)
						off_by[cl] = off_by.get(cl, 0) + 1
			last = pts[pts.size() - 1]
			var nk := net.next_lane(key)
			if nk.is_empty():
				dead += 1
				key = net.random_lane(rng, spawn.position, 0.0, 6000.0)
				last = Vector2.INF
			else:
				key = nk
	_check(float(on) / samples >= 0.95, "traffic lanes on drivable cells: %.1f%% of %d samples (off: %s)" % [
		100.0 * on / samples, samples, off_by])
	_check(gaps <= joins * 0.02, "traffic lane joins: %d / %d wider than 6 m (worst %.1f m), %d dead ends" % [
		gaps, joins, worst_gap / ms.px_per_m, dead])

	# 5. Traffic bubble: random_lane respects the ring around the player.
	var ring_ok := 0
	for i in 100:
		var k := net.random_lane(rng, spawn.position, net.traffic_respawn_min, net.traffic_radius * 0.9)
		if k.is_empty():
			continue
		var p: Vector2 = roads.edge_point(k.e, k.along if k.fwd else 1.0 - k.along)
		var d := p.distance_to(spawn.position)
		if d >= net.traffic_respawn_min - 1.0 and d <= net.traffic_radius * 0.9 + 1.0:
			ring_ok += 1
	_check(ring_ok >= 90, "traffic respawn lanes inside the bubble ring: %d / 100" % ring_ok)

	# 6. Rival base: on the road, mid-block, reachable.
	var base := net.rival_base()
	_check(ms.is_drivable(base.position) and net.route(base.position, spawn.position).size() >= 3,
		"rival base %s on the road, %.0f m from the player spawn" % [base.position, base.position.distance_to(spawn.position) / ms.px_per_m])

	# 7. Minimap: MapNet draws the roads around the player and maps the player to the minimap center.
	var mm := Control.new()
	mm.size = Vector2(82, 82)
	var drawn := {}
	mm.draw.connect(func() -> void:
		var xf := net.draw_minimap(mm, mm.size, spawn.position)
		drawn["center"] = xf * spawn.position)
	root.add_child(mm)
	mm.queue_redraw()
	await process_frame
	await process_frame
	_check(drawn.has("center") and drawn.center.distance_to(mm.size * 0.5) < 0.5,
		"minimap drew, player at %s (minimap center %s)" % [drawn.get("center"), mm.size * 0.5])
	mm.free()

	print("map gameplay tests: %s (%d failed)" % ["OK" if _fails == 0 else "FAILED", _fails])
	tuning.free()
	scene.free()
	quit(1 if _fails else 0)


func _check(ok: bool, what: String) -> void:
	print(("  PASS  " if ok else "  FAIL  ") + what)
	if not ok:
		_fails += 1
