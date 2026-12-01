class_name MapNet
extends RoadNet
## RoadNet over the generated city map: RoadGraph (roads.json) for routing and lanes, MapStreamer for the
## semantic grid (curbs, sidewalks) and POIs (hospitals).
##
## - Lanes: lane keys are { e: edge id, fwd: bool (from -> to) }. Lane offsets come from the edge's width_m and
##   lanes; two-way edges split them in half. Traffic only uses TRAFFIC_CLASSES and turns at random at the end
##   of each edge (straight on more likely), never U-turns unless it is a dead end.
## - The map is far bigger than the screen, so traffic lives in a bubble around the player (traffic_radius).
## - Calls come from named streets (CALL_CLASSES): the stop point is the right-hand curb lane, the patient lies on
##   the sidewalk next to it.
## - Hospitals: "health" POIs whose value is "hospital" (no clinics, vets, dentists, psychiatric hospitals).
##   Each gets an ambulance bay on the nearest non-motorway road, on the hospital's side.
## Everything is restricted to the largest strongly connected part of the graph, so every route has an answer.

const TRAFFIC_CLASSES := ["motorway", "motorway_link", "trunk", "trunk_link", "primary", "primary_link",
	"secondary", "secondary_link", "tertiary", "tertiary_link", "unclassified", "residential"]
const CALL_CLASSES := ["primary", "secondary", "tertiary", "unclassified", "residential", "living_street"]
const NO_BAY_CLASSES := ["motorway", "motorway_link", "busway"]
const PASSABLE_CLASSES := ["road", "crosswalk", "parking", "sidewalk", "path", "grass", "ground"]
const MINIMAP_VIEW := 2400.0    ## World px shown across the minimap.
const MINIMAP_COLORS := {"major": Color("#8a8a9a"), "minor": Color("#4a4a58"), "service": Color("#33333e")}
const MAJOR := ["motorway", "motorway_link", "trunk", "trunk_link", "primary", "primary_link", "secondary",
	"secondary_link"]

var map: MapStreamer
var graph: RoadGraph
var ppm := 4.0
var call_curb_m := 1.25         ## Patient distance from the road edge (on the sidewalk).

var _main_part := {}            ## edge id -> true, for edges in the largest connected component
var _out := {}                  ## node id -> Array of [edge id, fwd] traffic can take from that node
var _call_edges := PackedInt32Array()
var _bbox: Array[Rect2] = []    ## per edge (minimap culling)
var _roof: Node2D


func setup(m: MapStreamer, g: RoadGraph) -> void:
	map = m
	graph = g
	ppm = m.px_per_m
	traffic_radius = 1100.0
	traffic_respawn_min = 380.0
	_find_main_part()
	for e in graph.edges.size():
		var ed: Dictionary = graph.edges[e]
		var pl: PackedVector2Array = ed.polyline
		var r := Rect2(pl[0], Vector2.ZERO)
		for p in pl:
			r = r.expand(p)
		_bbox.append(r)
		if not _main_part.has(e):
			continue
		if TRAFFIC_CLASSES.has(ed["class"]):
			_add_out(ed.from, e, true)
			if not ed.oneway:
				_add_out(ed.to, e, false)
		if CALL_CLASSES.has(ed["class"]) and ed.name != null and float(ed.length_m) >= 30.0 and ed.layer == 0:
			_call_edges.append(e)
	_find_hospitals()


func _ready() -> void:
	z_index = 1   # bay markings: above the map tiles, below cars
	_roof = Node2D.new()
	_roof.z_index = 3   # red crosses on hospital roofs: above cars, like the District's roofs
	add_child(_roof)
	_roof.draw.connect(_draw_roofs)
	for h in hospitals:
		var g := Fx.make_glow(Color(0.85, 0.95, 1.0, 0.3), 50.0, 0)
		g.position = h.bay
		add_child(g)
		var er := Fx.make_glow(Color(1.0, 0.15, 0.2, 0.45), 40.0, 3)
		er.position = h.sign
		add_child(er)


func _add_out(node: int, e: int, fwd: bool) -> void:
	if not _out.has(node):
		_out[node] = []
	_out[node].append([e, fwd])


## Edges inside the largest strongly connected part of the graph (oneway respected): from any of them you can
## drive to any other. Kosaraju, iterative.
func _find_main_part() -> void:
	var fwd := {}
	var rev := {}
	for ed: Dictionary in graph.edges:
		var arcs := [[ed.from, ed.to]] if ed.oneway else [[ed.from, ed.to], [ed.to, ed.from]]
		for arc: Array in arcs:
			if not fwd.has(arc[0]):
				fwd[arc[0]] = []
			fwd[arc[0]].append(arc[1])
			if not rev.has(arc[1]):
				rev[arc[1]] = []
			rev[arc[1]].append(arc[0])
	var seen := {}
	var order: Array[int] = []
	for nd: Dictionary in graph.nodes:
		var start: int = nd.id
		if seen.has(start):
			continue
		seen[start] = true
		var stack: Array = [[start, 0]]
		while not stack.is_empty():
			var top: Array = stack[-1]
			var outs: Array = fwd.get(top[0], [])
			if top[1] < outs.size():
				var v: int = outs[top[1]]
				top[1] += 1
				if not seen.has(v):
					seen[v] = true
					stack.append([v, 0])
			else:
				order.append(top[0])
				stack.pop_back()
	var comp := {}
	var best: Array = []
	for i in range(order.size() - 1, -1, -1):
		if comp.has(order[i]):
			continue
		var members: Array = [order[i]]
		comp[order[i]] = true
		var st: Array = [order[i]]
		while not st.is_empty():
			for v: int in rev.get(st.pop_back(), []):
				if not comp.has(v):
					comp[v] = true
					members.append(v)
					st.append(v)
		if members.size() > best.size():
			best = members
	var in_best := {}
	for n: int in best:
		in_best[n] = true
	_main_part.clear()
	for e in graph.edges.size():
		if in_best.has(graph.edges[e].from) and in_best.has(graph.edges[e].to):
			_main_part[e] = true


func bounds() -> Rect2:
	return MapSurface.map_rect(map)


# ---------------------------------------------------------------- geometry helpers

func _width(e: int) -> float:
	return float(graph.edges[e].width_m) * ppm


## Lane center offset from the center line (right of travel), for traffic lane `lane`.
func _lane_offset(e: int, lane: int) -> float:
	var ed: Dictionary = graph.edges[e]
	var w := _width(e)
	var lanes := maxi(1, int(ed.lanes))
	if ed.oneway:
		var i := posmod(lane, lanes)
		return w * 0.5 - (i + 0.5) * w / lanes   # 0 = rightmost
	var k := maxi(1, lanes / 2)
	return (posmod(lane, k) + 0.5) * w / (2.0 * k)


## Offset for an ambulance stopping at the curb (right-hand lane, close to the edge).
func _curb_offset(e: int) -> float:
	var w := _width(e)
	return w * 0.25 if not graph.edges[e].oneway else maxf(0.0, w * 0.5 - 1.5 * ppm)


## Ambulance driving offset (right-hand lane on two-way roads, middle of oneways).
func _drive_offset(e: int) -> float:
	return 0.0 if graph.edges[e].oneway else minf(_width(e) * 0.25, 2.0 * ppm)


func _heading(e: int, t: float, fwd: bool) -> float:
	return graph.edge_heading(e, t) + (0.0 if fwd else PI)


func _passable(p: Vector2) -> bool:
	return PASSABLE_CLASSES.has(map.class_name_at(p))


# ---------------------------------------------------------------- routing

func _find_route(from: Vector2, to: Vector2) -> PackedVector2Array:
	var center := graph.route(from, to)
	if center.size() < 2:
		return PackedVector2Array([to])
	# Lane offset per segment, from the edge under the segment's middle.
	var n := center.size()
	var seg_off := PackedFloat32Array()
	seg_off.resize(n - 1)
	for i in n - 1:
		var hit := graph.nearest_edge(center[i].lerp(center[i + 1], 0.5))
		seg_off[i] = _drive_offset(hit.edge_id) if not hit.is_empty() else 0.0
	var out := PackedVector2Array()
	for i in n:
		var d_in := (center[i] - center[i - 1]).normalized() if i > 0 else Vector2.ZERO
		var d_out := (center[i + 1] - center[i]).normalized() if i < n - 1 else Vector2.ZERO
		var d := (d_in + d_out).normalized()
		if d == Vector2.ZERO:
			d = d_in if d_in != Vector2.ZERO else d_out
		var off := seg_off[mini(i, n - 2)]
		if i > 0 and i < n - 1:
			off = minf(seg_off[i - 1], seg_off[i])
			off /= maxf(0.5, d.dot(d_out))
		out.append(center[i] + d.rotated(PI / 2.0) * off)
	if out[out.size() - 1].distance_to(to) > 2.0:
		out.append(to)
	else:
		out[out.size() - 1] = to
	return out


func nearest_road_point(p: Vector2) -> Dictionary:
	var hit := graph.nearest_edge(p)
	if hit.is_empty():
		return {"position": p, "rotation": 0.0, "oneway": false}
	return {"position": hit.point, "rotation": graph.edge_heading(hit.edge_id, hit.t),
		"oneway": graph.edges[hit.edge_id].oneway}


# ---------------------------------------------------------------- calls, base, hospitals

func random_call_site(near: Vector2, min_d: float, max_d: float) -> Dictionary:
	var pool := PackedInt32Array()
	for e in _call_edges:
		var d := graph.edge_point(e, 0.5).distance_to(near)
		if d >= min_d and d <= max_d:
			pool.append(e)
	if pool.is_empty():
		pool = _call_edges
	for attempt in 40:
		var e := pool[randi() % pool.size()]
		var ed: Dictionary = graph.edges[e]
		var fwd: bool = ed.oneway or randf() < 0.5
		var gap := minf(0.4, 12.0 / float(ed.length_m))
		var t := randf_range(gap, 1.0 - gap)
		var c := graph.edge_point(e, t)
		var right := Vector2.RIGHT.rotated(_heading(e, t, fwd) + PI / 2.0)
		var street := c + right * _curb_offset(e)
		var patient := c + right * (_width(e) * 0.5 + call_curb_m * ppm)
		if map.is_drivable(street) and _passable(patient):
			return {"street": street, "patient": patient, "street_name": ed.name, "heading": _heading(e, t, fwd)}
	return {}


func rival_base() -> Dictionary:
	# On a road ~450 m west-south-west of the player's spawn (the map center).
	var s := MapSurface.find_spawn(map, MapSurface.map_center(map) + Vector2(-1700, 600), 4.0, graph)
	return {"position": s.position, "rotation": s.rotation}


func _find_hospitals() -> void:
	hospitals.clear()
	for p: Dictionary in map.pois:
		if p.category != "health" or p.value != "hospital" or String(p.name).to_lower().contains("psiqui"):
			continue
		var at := Vector2(p.x, p.y)
		var best := INF
		var be := -1
		var bt := 0.0
		for e: int in _main_part:
			var ed: Dictionary = graph.edges[e]
			if NO_BAY_CLASSES.has(ed["class"]) or ed.layer != 0:
				continue
			if best < INF and not _bbox[e].grow(sqrt(best)).has_point(at):
				continue
			var pl: PackedVector2Array = ed.polyline
			var run := 0.0
			for i in pl.size() - 1:
				var q := Geometry2D.get_closest_point_to_segment(at, pl[i], pl[i + 1])
				var d := q.distance_squared_to(at)
				if d < best:
					best = d
					be = e
					bt = run + pl[i].distance_to(q)   # px along the edge, turned into t below
				run += pl[i].distance_to(pl[i + 1])
		if be < 0:
			continue
		bt /= _px_len(be)
		# Stop on the hospital's side of the road, in the direction the road allows.
		var c := graph.edge_point(be, bt)
		var fwd := true
		if not graph.edges[be].oneway:
			fwd = (at - c).dot(Vector2.RIGHT.rotated(_heading(be, bt, true) + PI / 2.0)) >= 0.0
		var bay := _curb_point(be, bt, fwd)
		var step := 10.0 * ppm / _px_len(be)
		var rival_t := clampf(bt + (step if fwd else -step), 0.0, 1.0)
		hospitals.append({"name": p.name, "bay": bay, "rival_bay": _curb_point(be, rival_t, fwd), "sign": at,
			"heading": _heading(be, bt, fwd)})
	if hospitals.is_empty():
		# A map without hospital POIs still needs somewhere to deliver: a stand-in near the map center.
		push_warning("MapNet: no hospital POIs in pois.json, using a stand-in hospital near the map center")
		var s := MapSurface.find_spawn(map, MapSurface.map_center(map) + Vector2(800, 0), 4.0, graph)
		hospitals.append({"name": "Hospital General", "bay": s.position, "rival_bay": s.position,
			"sign": s.position + Vector2.RIGHT.rotated(s.rotation + PI / 2.0) * 60.0, "heading": s.rotation})


func _curb_point(e: int, t: float, fwd: bool) -> Vector2:
	var c := graph.edge_point(e, t)
	var p := c + Vector2.RIGHT.rotated(_heading(e, t, fwd) + PI / 2.0) * _curb_offset(e)
	return p if map.is_drivable(p) else c


## Polyline length of an edge (px).
func _px_len(e: int) -> float:
	var pl: PackedVector2Array = graph.edges[e].polyline
	var d := 0.0
	for i in pl.size() - 1:
		d += pl[i].distance_to(pl[i + 1])
	return maxf(d, 1.0)


# ---------------------------------------------------------------- traffic lanes

func random_lane(rng: RandomNumberGenerator, near: Vector2, min_d: float, max_d: float) -> Dictionary:
	for attempt in 24:
		var p := near + Vector2.RIGHT.rotated(rng.randf() * TAU) * rng.randf_range(min_d, minf(max_d, 1e5))
		var hit := graph.nearest_edge(p)
		if hit.is_empty():
			continue
		var e: int = hit.edge_id
		var ed: Dictionary = graph.edges[e]
		var d: float = hit.point.distance_to(near)
		if d < min_d or d > max_d or not _main_part.has(e) or not TRAFFIC_CLASSES.has(ed["class"]):
			continue
		var fwd: bool = ed.oneway or rng.randf() < 0.5
		return {"e": e, "fwd": fwd, "along": hit.t if fwd else 1.0 - hit.t}
	return {}


func next_lane(key: Dictionary) -> Dictionary:
	var e: int = key.e
	var ed: Dictionary = graph.edges[e]
	var node: int = ed.to if key.fwd else ed.from
	var options: Array = _out.get(node, [])
	if options.is_empty():
		return {}
	var heading_in := _heading(e, 1.0 if key.fwd else 0.0, key.fwd)
	var picks: Array = []
	var weights := PackedFloat32Array()
	for o: Array in options:
		if o[0] == e and o[1] != key.fwd:
			continue   # U-turn
		var turn := angle_difference(heading_in, _heading(o[0], 0.0 if o[1] else 1.0, o[1]))
		picks.append(o)
		weights.append(1.0 + 2.0 * maxf(0.0, cos(turn)))   # straight on is more likely
	if picks.is_empty():
		for o: Array in options:
			if o[0] == e:
				return {"e": e, "fwd": o[1]}   # dead end: turn around
		return {}
	var total := 0.0
	for w in weights:
		total += w
	var r := randf() * total
	for i in picks.size():
		r -= weights[i]
		if r <= 0.0:
			return {"e": picks[i][0], "fwd": picks[i][1]}
	return {"e": picks[-1][0], "fwd": picks[-1][1]}


func lane_path(key: Dictionary, lane: int) -> Dictionary:
	var e: int = key.e
	var pl: PackedVector2Array = graph.edges[e].polyline.duplicate()
	if not key.fwd:
		pl.reverse()
	var off := _lane_offset(e, lane)
	return {"points": RoadNet.offset_polyline(pl, off), "offset": off}


# ---------------------------------------------------------------- drawing

func _draw() -> void:
	# Ambulance bays: hatched yellow box along the curb.
	for h in hospitals:
		draw_set_transform(h.bay, h.heading)
		var bay := Rect2(-26, -9, 52, 18)
		draw_rect(bay, Color("#8f7a2e"), false, 1.0)
		var sx := bay.position.x + 3.0
		while sx < bay.end.x - 3.0:
			draw_line(Vector2(sx, bay.end.y - 1), Vector2(sx + 6, bay.position.y + 1), Color("#5f5222"), 1.0)
			sx += 6.0
	draw_set_transform(Vector2.ZERO)


func _draw_roofs() -> void:
	var font := ThemeDB.fallback_font
	for h in hospitals:
		var c: Vector2 = h.sign
		_roof.draw_rect(Rect2(c.x - 13, c.y - 5, 26, 10), Color("#f0f0f0"))
		_roof.draw_rect(Rect2(c.x - 5, c.y - 13, 10, 26), Color("#f0f0f0"))
		_roof.draw_rect(Rect2(c.x - 12, c.y - 4, 24, 8), Color("#c8323c"))
		_roof.draw_rect(Rect2(c.x - 4, c.y - 12, 8, 24), Color("#c8323c"))
		_roof.draw_string(font, Vector2(c.x - 40, c.y + 24), "URGENCIAS", HORIZONTAL_ALIGNMENT_CENTER, 80, 9, Color("#ffd9d9"))


func draw_minimap(canvas: CanvasItem, size: Vector2, focus: Vector2, view_px := 0.0) -> Transform2D:
	var s := size.x / (view_px if view_px > 0.0 else MINIMAP_VIEW)
	var xf := Transform2D(0.0, Vector2(s, s), 0.0, size * 0.5 - focus * s)
	var view := Rect2(focus - size * 0.5 / s, size / s)
	canvas.draw_rect(Rect2(Vector2.ZERO, size), Color("#16161c"))
	for pass_i in 3:
		for e in graph.edges.size():
			if not _bbox[e].intersects(view):
				continue
			var cls: String = graph.edges[e]["class"]
			var kind := "major" if MAJOR.has(cls) else ("minor" if TRAFFIC_CLASSES.has(cls) else "service")
			if ["service", "minor", "major"][pass_i] != kind:
				continue
			canvas.draw_polyline(xf * (graph.edges[e].polyline as PackedVector2Array), MINIMAP_COLORS[kind],
				2.0 if kind == "major" else 1.0)
	for h in hospitals:
		var c: Vector2 = xf * (h.sign as Vector2)
		if Rect2(Vector2.ZERO, size).grow(4.0).has_point(c):
			canvas.draw_rect(Rect2(c - Vector2(1, 3), Vector2(2, 6)), Color("#e03a3a"))
			canvas.draw_rect(Rect2(c - Vector2(3, 1), Vector2(6, 2)), Color("#e03a3a"))
	return xf
