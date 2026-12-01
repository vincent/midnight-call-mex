class_name DistrictNet
extends RoadNet
## RoadNet over the blockout District (`--district`): a grid graph of intersections (Vector2i), A* routing in
## the right-hand lane, one hospital, call sites on every building side that faces a street.
## Lane keys: { a: Vector2i, b: Vector2i } (the street segment a -> b).

var district: District
var lane_offset_px := 9.0   ## Route lane offset for ambulances (autopilot).
var _astar := AStar2D.new()


func _init(d: District) -> void:
	district = d
	for x in District.BLOCKS_X + 1:
		for y in District.BLOCKS_Y + 1:
			var n := Vector2i(x, y)
			_astar.add_point(_id(n), d.node_pos(n))
	for x in District.BLOCKS_X + 1:
		for y in District.BLOCKS_Y + 1:
			var n := Vector2i(x, y)
			for m in d.neighbors_of(n):
				if not _astar.are_points_connected(_id(n), _id(m)):
					_astar.connect_points(_id(n), _id(m))
	hospitals = [{"name": District.HOSPITAL_NAME, "bay": d.hospital_bay, "rival_bay": d.hospital_bay + Vector2(34, 0)}]


func _id(n: Vector2i) -> int:
	return n.x + n.y * (District.BLOCKS_X + 1)


func _node(id: int) -> Vector2i:
	return Vector2i(id % (District.BLOCKS_X + 1), id / (District.BLOCKS_X + 1))


func bounds() -> Rect2:
	return Rect2(Vector2.ZERO, district.map_size)


func rival_base() -> Dictionary:
	# A street spot near the south-west corner, eastbound lane.
	var a := district.node_pos(Vector2i(0, 5))
	var b := district.node_pos(Vector2i(1, 5))
	return {"position": a.lerp(b, 0.5) + Vector2(0, 9), "rotation": 0.0}


func nearest_road_point(p: Vector2) -> Dictionary:
	return {"position": _astar.get_point_position(_astar.get_closest_point(p)), "rotation": 0.0}


func random_call_site(near: Vector2, min_d: float, max_d: float) -> Dictionary:
	var ok: Array[Dictionary] = []
	for s in district.call_sites:
		var d: float = s.street.distance_to(near)
		if d > min_d and d < max_d:
			ok.append(s)
	return ok.pick_random() if not ok.is_empty() else district.call_sites.pick_random()


# ---------------------------------------------------------------- routing

## The street segment (two intersection nodes) containing `p`, or just the nearest node.
func _segment_at(p: Vector2) -> Array[Vector2i]:
	var d := district
	for j in d.h_start.size():
		if p.y >= d.h_start[j] and p.y <= d.h_start[j] + d.h_width[j]:
			for i in d.v_start.size() - 1:
				if p.x >= d.v_start[i] and p.x <= d.v_start[i + 1] + d.v_width[i + 1]:
					return [Vector2i(i, j), Vector2i(i + 1, j)]
	for i in d.v_start.size():
		if p.x >= d.v_start[i] and p.x <= d.v_start[i] + d.v_width[i]:
			for j in d.h_start.size() - 1:
				if p.y >= d.h_start[j] and p.y <= d.h_start[j + 1] + d.h_width[j + 1]:
					return [Vector2i(i, j), Vector2i(i, j + 1)]
	return [_node(_astar.get_closest_point(p))]


func _find_route(from: Vector2, to: Vector2) -> PackedVector2Array:
	var starts := _segment_at(from)
	var ends := _segment_at(to)
	# Same street segment: drive straight there.
	if starts.size() == 2 and ends.size() == 2 and starts.has(ends[0]) and starts.has(ends[1]):
		return PackedVector2Array([to])
	var best: PackedInt64Array
	var best_len := INF
	for s in starts:
		for e in ends:
			var ids := _astar.get_id_path(_id(s), _id(e))
			if ids.is_empty():
				continue
			var length := from.distance_to(district.node_pos(s)) + district.node_pos(e).distance_to(to)
			for k in ids.size() - 1:
				length += _astar.get_point_position(ids[k]).distance_to(_astar.get_point_position(ids[k + 1]))
			if length < best_len:
				best_len = length
				best = ids
	var pts := PackedVector2Array()
	if best.is_empty():
		pts.append(to)
		return pts
	pts.append(district.node_pos(_node(best[0])))
	for k in best.size() - 1:
		var a := _node(best[k])
		var b := _node(best[k + 1])
		var dir := (district.node_pos(b) - district.node_pos(a)).normalized()
		var right := dir.rotated(PI / 2.0) * lane_offset_px
		var horizontal := a.y == b.y
		pts.append(district.node_pos(a) + right + dir * district.cross_half(a, horizontal))
		pts.append(district.node_pos(b) + right - dir * district.cross_half(b, horizontal))
	pts.append(to)
	return pts


# ---------------------------------------------------------------- traffic lanes

func random_lane(rng: RandomNumberGenerator, near: Vector2, min_d: float, max_d: float) -> Dictionary:
	var key := {}
	for i in 30:
		var a := district.random_node(rng)
		var ns := district.neighbors_of(a)
		var b := ns[rng.randi() % ns.size()]
		key = {"a": a, "b": b}
		var d := district.node_pos(a).lerp(district.node_pos(b), 0.5).distance_to(near)
		if d >= min_d and d <= max_d:
			break
	return key


func next_lane(key: Dictionary) -> Dictionary:
	var options := district.neighbors_of(key.b)
	options.erase(key.a)
	if options.is_empty():
		options = [key.a]
	return {"a": key.b, "b": options[randi() % options.size()]}


func lane_path(key: Dictionary, lane: int) -> Dictionary:
	var a: Vector2i = key.a
	var b: Vector2i = key.b
	var dir := (district.node_pos(b) - district.node_pos(a)).normalized()
	var offset := district.lane_offset(a, b, lane)
	var right := dir.rotated(PI / 2.0) * offset
	var horizontal := a.y == b.y
	var pts := PackedVector2Array()
	pts.append(district.node_pos(a) + right + dir * district.cross_half(a, horizontal))
	pts.append(district.node_pos(b) + right - dir * district.cross_half(b, horizontal))
	return {"points": pts, "offset": offset}


# ---------------------------------------------------------------- minimap

func draw_minimap(canvas: CanvasItem, size: Vector2, _focus: Vector2, _view_px := 0.0) -> Transform2D:
	var d := district
	var s := minf(size.x / d.map_size.x, size.y / d.map_size.y)
	var off := (size - d.map_size * s) * 0.5
	canvas.draw_rect(Rect2(off, d.map_size * s), Color("#3a3a46"))
	for r in d.block_rects:
		canvas.draw_rect(Rect2(off + r.position * s, r.size * s), Color("#16161c"))
	canvas.draw_rect(Rect2(off + d.hospital_rect.position * s, d.hospital_rect.size * s), Color("#1f4a5a"))
	var hc := off + d.hospital_rect.get_center() * s
	canvas.draw_rect(Rect2(hc - Vector2(1, 3), Vector2(2, 6)), Color("#e03a3a"))
	canvas.draw_rect(Rect2(hc - Vector2(3, 1), Vector2(6, 2)), Color("#e03a3a"))
	return Transform2D(0.0, Vector2(s, s), 0.0, off)
