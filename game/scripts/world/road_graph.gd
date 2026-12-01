## road_graph.gd - drivable road network from the map pipeline's roads.json (Godot 4.x).
##
## Setup: add a Node2D with this script (it loads `roads_path` in _ready), or call load_graph(path).
## World units are map pixels (x right, y down), the same as MapStreamer.
##
## API
##   nearest_node(world_pos) -> int                node id, -1 if the graph is empty
##   nearest_edge(world_pos) -> Dictionary         {edge_id, t, point}; t in [0, 1] along the edge from -> to
##                                                 ({} if the graph is empty)
##   route(from_pos, to_pos) -> PackedVector2Array  fastest drivable path between the closest road points,
##                                                 following edge polylines, respecting oneway; empty if none
##   edge_heading(edge_id, t) -> float             direction of travel (from -> to) at t, radians, y-down
##                                                 (use directly as a Node2D rotation)
##   edge_point(edge_id, t) -> Vector2             position at t
##   nodes / edges / signal_nodes                  raw data (see the mapgen README for the schema);
##                                                 edges[i]["polyline"] is the PackedVector2Array of points
##   debug_visible                                 draws edges by class, oneway arrows, nodes, signals
##
## Routing cost = edge length_m / speed, speed = maxspeed_kph or class_speed_kph[class] (travel time).
## Oneway edges are connected one way only; two-way edges both ways. Edge costs are per edge (not AStar2D's
## per-point weights), so parallel edges and curved roads are costed by their real length.
class_name RoadGraph
extends Node2D

## Fallback speeds when an edge has no maxspeed (km/h).
const DEFAULT_CLASS_SPEED_KPH := {
	"motorway": 90.0, "motorway_link": 60.0, "trunk": 80.0, "trunk_link": 50.0,
	"primary": 60.0, "primary_link": 40.0, "secondary": 50.0, "secondary_link": 40.0,
	"tertiary": 40.0, "tertiary_link": 30.0, "unclassified": 30.0, "residential": 30.0,
	"living_street": 10.0, "service": 15.0, "busway": 50.0,
}
const CLASS_COLORS := {
	"motorway": Color("#e65050"), "motorway_link": Color("#e67878"), "trunk": Color("#f0823c"),
	"trunk_link": Color("#f0a06e"), "primary": Color("#fac83c"), "primary_link": Color("#fadc78"),
	"secondary": Color("#c8e650"), "secondary_link": Color("#d2eb8c"), "tertiary": Color("#5adc8c"),
	"tertiary_link": Color("#8ce6aa"), "unclassified": Color("#6ec8e6"), "residential": Color("#96aaff"),
	"living_street": Color("#c8a0ff"), "service": Color("#9696a0"), "busway": Color("#ff78dc"),
}
const CELL := 128.0   ## spatial index cell (world px)

@export var roads_path := "res://map/roads.json"
@export var class_speed_kph: Dictionary = DEFAULT_CLASS_SPEED_KPH
@export var debug_visible := false:
	set(v):
		debug_visible = v
		queue_redraw()
@export var debug_toggle_action: StringName = &""   ## e.g. &"debug_toggle"; empty = no key

var nodes: Array = []
var edges: Array = []
var signal_nodes := {}          ## node id -> true

var _astar := _Astar.new()
var _cum: Array[PackedFloat32Array] = []   ## per edge: cumulative px length at each point
var _best := {}                 ## from * n + to -> edge id (cheapest edge allowed in that direction)
var _grid := {}                 ## Vector2i cell -> PackedInt32Array of (edge id, segment index) pairs
var _px_per_m := 1.0
var _cells_lo := Vector2i.ZERO
var _cells_hi := Vector2i.ZERO


func _ready() -> void:
	z_index = 30
	z_as_relative = false
	if roads_path != "" and nodes.is_empty():
		load_graph(roads_path)


func _unhandled_input(event: InputEvent) -> void:
	if debug_toggle_action != &"" and InputMap.has_action(debug_toggle_action) \
			and event.is_action_pressed(debug_toggle_action):
		debug_visible = not debug_visible


func load_graph(path: String) -> bool:
	if not FileAccess.file_exists(path):
		push_error("RoadGraph: %s not found" % path)
		return false
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not data is Dictionary:
		push_error("RoadGraph: %s is not valid JSON" % path)
		return false
	nodes = data.get("nodes", [])
	edges = data.get("edges", [])
	signal_nodes.clear()
	for s: Dictionary in data.get("traffic_signals", []):
		signal_nodes[int(s["node"])] = true
	_build()
	queue_redraw()
	return true


# ---------------------------------------------------------------- queries

func nearest_node(world_pos: Vector2) -> int:
	return _astar.get_closest_point(world_pos) if not nodes.is_empty() else -1


func nearest_edge(world_pos: Vector2) -> Dictionary:
	if edges.is_empty():
		return {}
	var c := Vector2i((world_pos / CELL).floor())
	var best_d := INF
	var best := {}
	var r := 0
	var max_r := 1 + maxi(maxi(absi(c.x - _cells_lo.x), absi(c.x - _cells_hi.x)),
			maxi(absi(c.y - _cells_lo.y), absi(c.y - _cells_hi.y)))
	while r <= max_r:
		for cy in range(c.y - r, c.y + r + 1):
			for cx in range(c.x - r, c.x + r + 1):
				if maxi(absi(cx - c.x), absi(cy - c.y)) != r:
					continue   # ring only
				var items: PackedInt32Array = _grid.get(Vector2i(cx, cy), PackedInt32Array())
				for k in range(0, items.size(), 2):
					var e := items[k]
					var i := items[k + 1]
					var pl: PackedVector2Array = edges[e]["polyline"]
					var q := Geometry2D.get_closest_point_to_segment(world_pos, pl[i], pl[i + 1])
					var d := q.distance_squared_to(world_pos)
					if d < best_d:
						best_d = d
						var s := _cum[e][i] + pl[i].distance_to(q)
						var total := _cum[e][_cum[e].size() - 1]
						best = {"edge_id": e, "t": s / total if total > 0.0 else 0.0, "point": q}
		# Anything in ring r+1 is at least r * CELL away.
		if not best.is_empty() and sqrt(best_d) <= r * CELL:
			break
		r += 1
	return best


func edge_point(edge_id: int, t: float) -> Vector2:
	var pl: PackedVector2Array = edges[edge_id]["polyline"]
	var i := _segment_at(edge_id, t)
	var cum := _cum[edge_id]
	var s := clampf(t, 0.0, 1.0) * cum[cum.size() - 1]
	var seg := cum[i + 1] - cum[i]
	return pl[i].lerp(pl[i + 1], (s - cum[i]) / seg if seg > 0.0 else 0.0)


func edge_heading(edge_id: int, t: float) -> float:
	var pl: PackedVector2Array = edges[edge_id]["polyline"]
	var i := _segment_at(edge_id, t)
	return (pl[i + 1] - pl[i]).angle()


func route(from_pos: Vector2, to_pos: Vector2) -> PackedVector2Array:
	var a := nearest_edge(from_pos)
	var b := nearest_edge(to_pos)
	if a.is_empty() or b.is_empty():
		return PackedVector2Array()
	var ea: int = a.edge_id
	var eb: int = b.edge_id
	var best_cost := INF
	var best_pts := PackedVector2Array()
	# Same edge, no node in between.
	if ea == eb and (b.t >= a.t or not edges[ea]["oneway"]):
		best_cost = absf(b.t - a.t) * _edge_cost(ea)
		best_pts = _sub(ea, a.t, b.t)
	# Leave the start edge through one of its nodes, enter the goal edge through one of its nodes.
	var starts := [[edges[ea]["to"], (1.0 - a.t) * _edge_cost(ea), _sub(ea, a.t, 1.0)]]
	if not edges[ea]["oneway"]:
		starts.append([edges[ea]["from"], a.t * _edge_cost(ea), _sub(ea, a.t, 0.0)])
	var goals := [[edges[eb]["from"], b.t * _edge_cost(eb), _sub(eb, 0.0, b.t)]]
	if not edges[eb]["oneway"]:
		goals.append([edges[eb]["to"], (1.0 - b.t) * _edge_cost(eb), _sub(eb, 1.0, b.t)])
	for s: Array in starts:
		for g: Array in goals:
			var ids := PackedInt64Array([s[0]]) if s[0] == g[0] else _astar.get_id_path(s[0], g[0])
			if ids.is_empty():
				continue
			var cost: float = s[1] + g[1]
			for k in ids.size() - 1:
				cost += _edge_cost(_best[ids[k] * nodes.size() + ids[k + 1]])
			if cost < best_cost:
				best_cost = cost
				var pts: PackedVector2Array = s[2].duplicate()
				for k in ids.size() - 1:
					var e: int = _best[ids[k] * nodes.size() + ids[k + 1]]
					pts.append_array(_sub(e, 0.0, 1.0) if edges[e]["from"] == ids[k] else _sub(e, 1.0, 0.0))
				pts.append_array(g[2])
				best_pts = pts
	return _dedupe(best_pts)


## Travel time of a whole edge (seconds).
func _edge_cost(e: int) -> float:
	var ed: Dictionary = edges[e]
	var kph: float = ed["maxspeed_kph"] if ed["maxspeed_kph"] != null else class_speed_kph.get(ed["class"], 30.0)
	return float(ed["length_m"]) / maxf(kph / 3.6, 0.5)


# ---------------------------------------------------------------- build

class _Astar extends AStar2D:
	var graph: RoadGraph
	var max_mps := 25.0

	func _compute_cost(from_id: int, to_id: int) -> float:
		return graph._edge_cost(graph._best[from_id * graph.nodes.size() + to_id])

	func _estimate_cost(from_id: int, to_id: int) -> float:   # straight line at top speed: admissible
		return get_point_position(from_id).distance_to(get_point_position(to_id)) / graph._px_per_m / max_mps


func _build() -> void:
	_astar = _Astar.new()
	_astar.graph = self
	_cum.clear()
	_best.clear()
	_grid.clear()
	var n := nodes.size()
	_astar.reserve_space(n)
	for nd: Dictionary in nodes:
		nd["id"] = int(nd["id"])          # JSON numbers are floats
		nd["layer"] = int(nd["layer"])
		_astar.add_point(nd["id"], Vector2(nd["x"], nd["y"]))
	var px_total := 0.0
	var m_total := 0.0
	var max_kph := 0.0
	for e in edges.size():
		var ed: Dictionary = edges[e]
		for k in ["id", "from", "to", "lanes", "layer"]:
			ed[k] = int(ed[k])
		var pl := PackedVector2Array()
		for p: Array in ed["points"]:
			pl.append(Vector2(p[0], p[1]))
		ed["polyline"] = pl
		var cum := PackedFloat32Array([0.0])
		for i in pl.size() - 1:
			cum.append(cum[i] + pl[i].distance_to(pl[i + 1]))
			_index_segment(e, i, pl[i], pl[i + 1])
		_cum.append(cum)
		px_total += cum[cum.size() - 1]
		m_total += float(ed["length_m"])
		max_kph = maxf(max_kph, ed["maxspeed_kph"] if ed["maxspeed_kph"] != null else class_speed_kph.get(ed["class"], 30.0))
		var a := int(ed["from"])
		var b := int(ed["to"])
		if a == b:
			continue                     # closed loops are reachable through their node, not routable as a hop
		for dir: Array in ([[a, b]] if ed["oneway"] else [[a, b], [b, a]]):
			var key: int = dir[0] * n + dir[1]
			if not _best.has(key) or _edge_cost(e) < _edge_cost(_best[key]):
				_best[key] = e
		_astar.connect_points(a, b, not ed["oneway"])
	_px_per_m = px_total / m_total if m_total > 0.0 else 1.0
	_cells_lo = Vector2i(1 << 30, 1 << 30)
	_cells_hi = -_cells_lo
	for k: Vector2i in _grid:
		_cells_lo = _cells_lo.min(k)
		_cells_hi = _cells_hi.max(k)
	_astar.max_mps = maxf(max_kph, 1.0) / 3.6


func _index_segment(e: int, i: int, p: Vector2, q: Vector2) -> void:
	var lo := Vector2i((p.min(q) / CELL).floor())
	var hi := Vector2i((p.max(q) / CELL).floor())
	for cy in range(lo.y, hi.y + 1):
		for cx in range(lo.x, hi.x + 1):
			var k := Vector2i(cx, cy)
			var arr: PackedInt32Array = _grid.get(k, PackedInt32Array())
			arr.append(e)
			arr.append(i)
			_grid[k] = arr


func _segment_at(e: int, t: float) -> int:
	var cum := _cum[e]
	var s := clampf(t, 0.0, 1.0) * cum[cum.size() - 1]
	var i := cum.bsearch(s, false) - 1
	return clampi(i, 0, cum.size() - 2)


## Points of edge e between t0 and t1 (t1 < t0 = walking it backwards), both ends included.
func _sub(e: int, t0: float, t1: float) -> PackedVector2Array:
	var pl: PackedVector2Array = edges[e]["polyline"]
	var cum := _cum[e]
	var total := cum[cum.size() - 1]
	var lo := minf(t0, t1) * total
	var hi := maxf(t0, t1) * total
	var out := PackedVector2Array([edge_point(e, minf(t0, t1))])
	for i in pl.size():
		if cum[i] > lo and cum[i] < hi:
			out.append(pl[i])
	out.append(edge_point(e, maxf(t0, t1)))
	if t1 < t0:
		out.reverse()
	return out


func _dedupe(pts: PackedVector2Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	for p in pts:
		if out.is_empty() or not out[out.size() - 1].is_equal_approx(p):
			out.append(p)
	return out


# ---------------------------------------------------------------- debug draw

func _draw() -> void:
	if not debug_visible:
		return
	var step := 120.0 * _px_per_m   # oneway arrow spacing (~120 m)
	for ed: Dictionary in edges:
		var pl: PackedVector2Array = ed["polyline"]
		var col: Color = CLASS_COLORS.get(ed["class"], Color.WHITE)
		draw_polyline(pl, col, 3.0 if int(ed["layer"]) >= 1 else 2.0)
		if ed["oneway"]:
			var e: int = ed["id"]
			var total := _cum[e][_cum[e].size() - 1]
			var count := maxi(1, int(total / step))
			for k in count:
				var t := (k + 0.5) / count
				var p := edge_point(e, t)
				var d := Vector2.RIGHT.rotated(edge_heading(e, t))
				draw_colored_polygon(PackedVector2Array([p + d * 6.0, p - d * 3.0 + d.orthogonal() * 4.0,
					p - d * 3.0 - d.orthogonal() * 4.0]), Color.WHITE)
	for nd: Dictionary in nodes:
		var p := Vector2(nd["x"], nd["y"])
		var c := Color("#ffffff") if nd["kind"] == "junction" else (Color("#ff9040") if nd["kind"] == "end" else Color("#808080"))
		draw_circle(p, 2.5, c)
		if signal_nodes.has(int(nd["id"])):
			draw_arc(p, 6.0, 0.0, TAU, 12, Color("#ff3030"), 1.5)
