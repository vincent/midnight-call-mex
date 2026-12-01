class_name RoadNavigator
extends RefCounted
## Route planning on the district road graph (A* over intersections).
## Returns world waypoints in the right-hand lane, ending at the exact target point.
## Used by the preview bot now, and by rival ambulances in M3.

var district: District
var lane_offset := 9.0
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


func _id(n: Vector2i) -> int:
	return n.x + n.y * (District.BLOCKS_X + 1)


func _node(id: int) -> Vector2i:
	return Vector2i(id % (District.BLOCKS_X + 1), id / (District.BLOCKS_X + 1))


## The street segment (two intersection nodes) containing `p`, or just the nearest node.
func segment_at(p: Vector2) -> Array[Vector2i]:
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


func nearest_node_pos(p: Vector2) -> Vector2:
	return _astar.get_point_position(_astar.get_closest_point(p))


func route(from: Vector2, to: Vector2) -> PackedVector2Array:
	var starts := segment_at(from)
	var ends := segment_at(to)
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
	var first := _node(best[0])
	pts.append(district.node_pos(first))
	for k in best.size() - 1:
		var a := _node(best[k])
		var b := _node(best[k + 1])
		var dir := (district.node_pos(b) - district.node_pos(a)).normalized()
		var right := dir.rotated(PI / 2.0) * lane_offset
		var horizontal := a.y == b.y
		pts.append(district.node_pos(a) + right + dir * district.cross_half(a, horizontal))
		pts.append(district.node_pos(b) + right - dir * district.cross_half(b, horizontal))
	pts.append(to)
	return pts
