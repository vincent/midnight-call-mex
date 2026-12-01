class_name MapSurface
extends Node
## Collision and surface behavior for vehicles on the generated map, from MapStreamer.class_at().
##
## Solid cells (buildings, water, trees, steps, outside the map) block vehicles. Nothing is generated up
## front: for every tracked vehicle, a small static body holds rectangles for the solid cells within
## `window_radius` of it, rebuilt as it moves. The vehicle's own move_and_slide() and crash handling
## (bounce, damage, sparks) then treat them like any other wall.
##
## Two runtime toggles (F3 / F4 in debug builds, or set the properties):
##   medians_solid - the `median` class (strip between divided carriageways) blocks, like solid_classes.
##   props_solid   - solid street props from props.json (bollards, lamps, benches, bins, planters; pixel-renderer
##                   builds only) block. Their collision box is the item's `hit` rect, kept out of sem/ on purpose.
##
## Off-road cells (sidewalk, path, grass, ground) scale the vehicle's `speed_mult` (top speed + engine),
## sampled at the four corners every physics frame and smoothed so entering grass slows you, not stops you.
##
## Classes are referenced by name and resolved through manifest["semantic_classes"]: regenerating the map
## with different ids or sizes needs no code change.

@export var map: MapStreamer   ## Defaults to the parent node.

@export_group("Collision")
## Class names that block vehicles. "void" (outside the map) included on purpose.
@export var solid_classes: PackedStringArray = ["void", "building", "water", "tree", "steps"]
@export_flags_2d_physics var collision_layer := 1   ## Same layer as the district's walls.
@export var window_radius := 32.0     ## Solid cells kept around each vehicle (world px).
@export var rebuild_distance := 6.0   ## Rebuild the window after the vehicle moved this far (world px).
## The "median" class blocks vehicles (added to / removed from solid_classes at runtime).
@export var medians_solid := true:
	set(v):
		medians_solid = v
		if is_node_ready():
			_rebuild_solid_set()
## Solid props from props.json block vehicles (off by default: F4 turns them on).
@export var props_solid := false:
	set(v):
		props_solid = v
		if is_node_ready():
			_rebuild_solid_set()
## Debug keys (InputMap actions; empty = none). Set up by input_setup.gd.
@export var toggle_medians_action: StringName = &"debug_medians"
@export var toggle_props_action: StringName = &"debug_props"

@export_group("Surface speed factors")
## Multipliers on top speed and engine force. Drivable classes (road, crosswalk, parking: see
## MapStreamer.is_drivable) use 1.0; classes not listed here also use 1.0.
@export_range(0.1, 1.0) var sidewalk_factor := 0.75
@export_range(0.1, 1.0) var path_factor := 0.7
@export_range(0.1, 1.0) var ground_factor := 0.65
@export_range(0.1, 1.0) var grass_factor := 0.55
@export_range(0.1, 1.0) var median_factor := 0.55   ## Only felt when medians_solid is off.
@export var surface_response := 5.0   ## How fast the factor follows the surface (1/s).

var _solid_ids := {}       ## class id -> true
var _factors := {}         ## class id -> speed factor
var _cell_px := 2.0
var _solid_cache := {}     ## Vector2i cell -> bool
var _tracked: Array[Dictionary] = []   ## { body, rid, center, extents, factor }
var _shape_pool: Array[RID] = []
const PROP_BUCKET := 64.0
var _prop_buckets := {}    ## Vector2i bucket -> Array[int] (indices into _prop_rects)
var _prop_rects: Array[Rect2] = []


func _ready() -> void:
	process_physics_priority = -10   # walls are up to date before vehicles move
	if map == null:
		map = get_parent() as MapStreamer
	if map and not map.is_node_ready():
		await map.ready
	if map == null or map.manifest.is_empty():
		push_error("MapSurface: no MapStreamer with a loaded manifest")
		return
	_cell_px = float(map.chunk_px) / map.sem_px
	var classes: Dictionary = map.manifest["semantic_classes"]
	_load_props()
	_rebuild_solid_set()
	var slow := {"sidewalk": sidewalk_factor, "path": path_factor, "ground": ground_factor, "grass": grass_factor,
		"median": median_factor}
	for n: String in slow:
		if classes.has(n):
			_factors[int(classes[n])] = slow[n]


## Start colliding/slowing a vehicle. It needs a CollisionShape2D child; `speed_mult` is used if present.
func track(body: CharacterBody2D) -> void:
	var rid := PhysicsServer2D.body_create()
	PhysicsServer2D.body_set_mode(rid, PhysicsServer2D.BODY_MODE_STATIC)
	PhysicsServer2D.body_set_collision_layer(rid, collision_layer)
	PhysicsServer2D.body_set_collision_mask(rid, 0)
	PhysicsServer2D.body_attach_object_instance_id(rid, get_instance_id())   # get_collider() -> this node
	PhysicsServer2D.body_set_space(rid, body.get_world_2d().space)
	var t := {"body": body, "rid": rid, "center": Vector2.INF, "extents": _half_extents(body), "factor": 1.0}
	_tracked.append(t)
	_rebuild(t)


func untrack(body: CharacterBody2D) -> void:
	for i in range(_tracked.size() - 1, -1, -1):
		if _tracked[i].body == body:
			PhysicsServer2D.free_rid(_tracked[i].rid)
			_tracked.remove_at(i)


func is_solid(world_pos: Vector2) -> bool:
	return _solid_ids.has(map.class_at(world_pos)) or prop_at(world_pos)


## True if a solid prop's collision box contains the point (and props_solid is on).
func prop_at(world_pos: Vector2) -> bool:
	if not props_solid:
		return false
	for i: int in _prop_buckets.get(Vector2i((world_pos / PROP_BUCKET).floor()), []):
		if _prop_rects[i].has_point(world_pos):
			return true
	return false


## Collision boxes of the solid props (world px). Empty for flat-renderer maps.
func prop_rects() -> Array[Rect2]:
	return _prop_rects


func _unhandled_input(event: InputEvent) -> void:
	if toggle_medians_action != &"" and InputMap.has_action(toggle_medians_action) \
			and event.is_action_pressed(toggle_medians_action):
		medians_solid = not medians_solid
		print("MapSurface: medians_solid = %s" % medians_solid)
	elif toggle_props_action != &"" and InputMap.has_action(toggle_props_action) \
			and event.is_action_pressed(toggle_props_action):
		props_solid = not props_solid
		print("MapSurface: props_solid = %s (%d props)" % [props_solid, _prop_rects.size()])


## Recompute the solid class ids (solid_classes +/- "median") and force every tracked window to rebuild.
func _rebuild_solid_set() -> void:
	if map == null or map.manifest.is_empty():
		return
	var classes: Dictionary = map.manifest["semantic_classes"]
	_solid_ids.clear()
	for n in solid_classes:
		if n == "median":
			continue                       # owned by medians_solid
		if classes.has(n):
			_solid_ids[int(classes[n])] = true
		else:
			push_warning("MapSurface: solid class '%s' not in manifest" % n)
	if medians_solid and classes.has("median"):   # older maps have no median class
		_solid_ids[int(classes["median"])] = true
	_solid_cache.clear()
	for t in _tracked:
		t.center = Vector2.INF


func _load_props() -> void:
	_prop_rects.clear()
	_prop_buckets.clear()
	for it: Dictionary in map.props:
		if not it.get("solid", false) or it.get("surface", "") == "roof":
			continue
		var h: Array = it.get("hit", it.get("rect", []))
		if h.size() != 4:
			continue
		var r := Rect2(float(h[0]), float(h[1]), float(h[2]), float(h[3]))
		var i := _prop_rects.size()
		_prop_rects.append(r)
		var b0 := Vector2i((r.position / PROP_BUCKET).floor())
		var b1 := Vector2i((r.end / PROP_BUCKET).floor())
		for by in range(b0.y, b1.y + 1):
			for bx in range(b0.x, b1.x + 1):
				var k := Vector2i(bx, by)
				if not _prop_buckets.has(k):
					_prop_buckets[k] = []
				_prop_buckets[k].append(i)


## Speed factor of the surface at a point (1.0 on drivable cells).
func speed_factor_at(world_pos: Vector2) -> float:
	if map.is_drivable(world_pos):
		return 1.0
	return _factors.get(map.class_at(world_pos), 1.0)


## Current smoothed surface factor of a tracked vehicle (for HUD / debug).
func factor_of(body: Node) -> float:
	for t in _tracked:
		if t.body == body:
			return t.factor
	return 1.0


func _physics_process(delta: float) -> void:
	for i in range(_tracked.size() - 1, -1, -1):
		var t := _tracked[i]
		if not is_instance_valid(t.body):
			PhysicsServer2D.free_rid(t.rid)
			_tracked.remove_at(i)
			continue
		var body: CharacterBody2D = t.body
		if body.global_position.distance_to(t.center) > rebuild_distance:
			_rebuild(t)
		if "speed_mult" in body:
			var target := 0.0
			var e: Vector2 = t.extents * 0.8
			for corner: Vector2 in [Vector2(e.x, e.y), Vector2(e.x, -e.y), Vector2(-e.x, e.y), Vector2(-e.x, -e.y)]:
				target += speed_factor_at(body.to_global(corner)) * 0.25
			var f := lerpf(t.factor, target, 1.0 - exp(-surface_response * delta))
			body.speed_mult = body.speed_mult / t.factor * f   # keep any other multiplier (e.g. rival handicap)
			t.factor = f


func _exit_tree() -> void:
	for t in _tracked:
		PhysicsServer2D.free_rid(t.rid)
	_tracked.clear()
	for s in _shape_pool:
		PhysicsServer2D.free_rid(s)
	_shape_pool.clear()


## Rebuild the static rectangles around a vehicle. Solid runs on each cell row are merged, and identical
## runs on consecutive rows are merged into one taller rectangle, so a building is a handful of shapes.
func _rebuild(t: Dictionary) -> void:
	var c: Vector2 = t.body.global_position
	t.center = c
	var rid: RID = t.rid
	PhysicsServer2D.body_clear_shapes(rid)
	var x0 := floori((c.x - window_radius) / _cell_px)
	var x1 := floori((c.x + window_radius) / _cell_px)
	var y0 := floori((c.y - window_radius) / _cell_px)
	var y1 := floori((c.y + window_radius) / _cell_px)
	if _solid_cache.size() > 200000:
		_solid_cache.clear()
	var open := {}   ## Vector2i(run start, run end) -> first row
	var used := 0
	for y in range(y0, y1 + 2):
		var runs := {}
		if y <= y1:
			var start := -1
			for x in range(x0, x1 + 2):
				var solid := x <= x1 and _cell_solid(Vector2i(x, y))
				if solid and start < 0:
					start = x
				elif not solid and start >= 0:
					runs[Vector2i(start, x)] = true
					start = -1
		for run: Vector2i in open.keys():
			if not runs.has(run):
				_add_rect(rid, used, run.x, open[run], run.y, y)
				used += 1
				open.erase(run)
		for run: Vector2i in runs:
			if not open.has(run):
				open[run] = y
	if props_solid and not _prop_rects.is_empty():
		var win := Rect2(c - Vector2.ONE * window_radius, Vector2.ONE * window_radius * 2.0)
		var b0 := Vector2i((win.position / PROP_BUCKET).floor())
		var b1 := Vector2i((win.end / PROP_BUCKET).floor())
		var seen := {}
		for by in range(b0.y, b1.y + 1):
			for bx in range(b0.x, b1.x + 1):
				for i: int in _prop_buckets.get(Vector2i(bx, by), []):
					if not seen.has(i) and _prop_rects[i].intersects(win):
						seen[i] = true
						_add_rect_px(rid, used, _prop_rects[i])
						used += 1


func _add_rect(rid: RID, index: int, cx0: int, cy0: int, cx1: int, cy1: int) -> void:
	_add_rect_px(rid, index, Rect2(Vector2(cx0, cy0) * _cell_px, Vector2(cx1 - cx0, cy1 - cy0) * _cell_px))


func _add_rect_px(rid: RID, index: int, r: Rect2) -> void:
	if index >= _shape_pool.size():
		_shape_pool.append(PhysicsServer2D.rectangle_shape_create())
	var shape := _shape_pool[index]
	PhysicsServer2D.shape_set_data(shape, r.size * 0.5)
	PhysicsServer2D.body_add_shape(rid, shape, Transform2D(0.0, r.get_center()))


func _cell_solid(cell: Vector2i) -> bool:
	var v: Variant = _solid_cache.get(cell)
	if v == null:
		v = _solid_ids.has(map.class_at((Vector2(cell) + Vector2(0.5, 0.5)) * _cell_px))
		_solid_cache[cell] = v
	return v


func _half_extents(body: Node) -> Vector2:
	for child in body.get_children():
		if child is CollisionShape2D and child.shape is RectangleShape2D:
			return (child.shape as RectangleShape2D).size * 0.5
	return Vector2(8, 4)


# ---------------------------------------------------------------- map-wide helpers (static)

## World rect covered by the chunk list (from the manifest, so it follows regeneration).
static func map_rect(m: MapStreamer) -> Rect2:
	var lo := Vector2i(1 << 30, 1 << 30)
	var hi := -lo
	for c: Array in m.manifest["chunks"]:
		lo = Vector2i(mini(lo.x, int(c[0])), mini(lo.y, int(c[1])))
		hi = Vector2i(maxi(hi.x, int(c[0])), maxi(hi.y, int(c[1])))
	return Rect2(Vector2(lo) * m.chunk_px, Vector2(hi - lo + Vector2i.ONE) * m.chunk_px)


static func map_center(m: MapStreamer) -> Vector2:
	return map_rect(m).get_center()


## Player spawn: the road cell closest to `near` (default: map center) with `clearance_m` of drivable
## surface all around, facing along the road. Found by sampling class_at() on growing rings.
## With a loaded RoadGraph, the point must also be on an edge, at least `junction_gap_m` from both of its
## ends (mid-block, not inside a junction), and the heading is the edge's travel direction (follows oneway).
## Without one, the heading is the longest straight drivable run through the point.
## Returns { ok: bool, position: Vector2, rotation: float }.
static func find_spawn(m: MapStreamer, near := Vector2.INF, clearance_m := 4.0, roads: RoadGraph = null,
		junction_gap_m := 15.0) -> Dictionary:
	var use_graph := roads != null and not roads.edges.is_empty()
	if near == Vector2.INF:
		near = map_center(m)
	var road := int(m.manifest["semantic_classes"]["road"])
	var step := float(m.chunk_px) / m.sem_px * 2.0           # every other semantic cell
	var clearance := clearance_m * m.px_per_m
	var max_ring := int(map_rect(m).size.length() / step)
	for ring in max_ring:
		for i in maxi(1, ring * 8):
			# Walk the square ring of radius `ring` (in steps) around `near`.
			var side := i / maxi(1, ring * 2)
			var k := i % maxi(1, ring * 2) - ring
			var off: Vector2i = [Vector2i(k, -ring), Vector2i(ring, k), Vector2i(-k, ring), Vector2i(-ring, -k)][side]
			var p := near + Vector2(off) * step
			if m.class_at(p) != road or not _clear_around(m, p, clearance):
				continue
			if not use_graph:
				return {"ok": true, "position": p, "rotation": _road_heading(m, p)}
			var hit := roads.nearest_edge(p)
			var length_m := float(roads.edges[hit.edge_id]["length_m"])
			var t: float = hit.t
			if hit.point.distance_to(p) > clearance or minf(t, 1.0 - t) * length_m < junction_gap_m:
				continue
			return {"ok": true, "position": p, "rotation": roads.edge_heading(hit.edge_id, t)}
	return {"ok": false, "position": near, "rotation": 0.0}


static func _clear_around(m: MapStreamer, p: Vector2, r: float) -> bool:
	for i in 16:
		var d := Vector2.RIGHT.rotated(TAU * i / 16.0)
		if not m.is_drivable(p + d * r) or not m.is_drivable(p + d * r * 0.5):
			return false
	return true


## Direction (radians, Godot y-down) with the longest straight drivable run through `p`.
static func _road_heading(m: MapStreamer, p: Vector2) -> float:
	var best := 0.0
	var best_len := -1.0
	var step := float(m.chunk_px) / m.sem_px
	var max_len := 60.0 * m.px_per_m
	for i in 16:
		var a := PI * i / 16.0
		var d := Vector2.RIGHT.rotated(a)
		var total := 0.0
		for sgn: float in [1.0, -1.0]:
			var s := step
			while s < max_len and m.is_drivable(p + d * s * sgn):
				s += step
			total += s
		if total > best_len:
			best_len = total
			best = a
	return best
