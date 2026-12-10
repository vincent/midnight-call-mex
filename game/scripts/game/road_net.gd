class_name RoadNet
extends Node2D
## What gameplay needs from the world's road network, whatever the world is.
## Two implementations: DistrictNet (the blockout District, `--district`) and MapNet (the generated city map's
## RoadGraph). Calls, the rival, traffic, hospitals and the HUD minimap only talk to this interface.
##
## Lanes: traffic drives on "lane keys", opaque Dictionaries from random_lane() / next_lane(), turned into
## world waypoints by lane_path(). Vehicles drive on the right.

## Hospitals: Array of { name: String, bay: Vector2 (stop point for the player), rival_bay: Vector2 }.
var hospitals: Array[Dictionary] = []
## Traffic farther than this from the player is recycled closer to them (INF = never).
const ROUTE_CACHE := 8
var traffic_radius := INF
## Recycled traffic reappears at least this far from the player (out of view).
var traffic_respawn_min := 320.0

var _cache: Array = []   ## Last routes: [from, to, PackedVector2Array], newest last.


## Lane-following waypoints from `from` to `to`, ending exactly at `to`. The last few results are memoized
## (choosing a hospital and then driving there asks for the same route twice). Don't modify the result.
func route(from: Vector2, to: Vector2) -> PackedVector2Array:
	for c: Array in _cache:
		if c[0] == from and c[1] == to:
			return c[2]
	var r := _find_route(from, to)
	_cache.append([from, to, r])
	if _cache.size() > ROUTE_CACHE:
		_cache.pop_front()
	return r


## Implementations: the actual route search behind route().
func _find_route(_from: Vector2, _to: Vector2) -> PackedVector2Array:
	return PackedVector2Array()


## Closest point on the road network: { position: Vector2, rotation: float (direction of travel) }.
func nearest_road_point(_p: Vector2) -> Dictionary:
	return {}


## A random place a call can come from, `min_d`..`max_d` (straight line, px) from `near` when possible:
## { street: Vector2 (stop point), patient: Vector2 (sidewalk), street_name: String }.
func random_call_site(_near: Vector2, _min_d: float, _max_d: float) -> Dictionary:
	return {}


## Where the rival ambulance waits between calls: { position, rotation }.
func rival_base() -> Dictionary:
	return {}


## World rect of the playable area (camera limits).
func bounds() -> Rect2:
	return Rect2()


## A random traffic lane key, preferably `min_d`..`max_d` from `near`. {} if none was found.
## May carry "along" (0..1, where on the lane the point was found).
func random_lane(_rng: RandomNumberGenerator, _near: Vector2, _min_d: float, _max_d: float) -> Dictionary:
	return {}


## The lane key that follows `key` (a random turn at its end). {} = dead end, the car should respawn.
func next_lane(_key: Dictionary) -> Dictionary:
	return {}


## World waypoints of lane `lane` (any int, wrapped to the road's lane count) along `key`, from the junction
## it leaves to the junction it reaches: { points: PackedVector2Array, offset: float }.
## `offset` = distance from the road center line to the lane (used for overtaking).
func lane_path(_key: Dictionary, _lane: int) -> Dictionary:
	return {}


## Draws the minimap background into `canvas` (local coords, size `size`), centered on `focus` when the
## network is larger than the minimap. `view_px` = world px across (0 = the network default; the full-screen
## map passes a wider one). Returns the world -> minimap transform for markers.
func draw_minimap(_canvas: CanvasItem, _size: Vector2, _focus: Vector2, _view_px := 0.0) -> Transform2D:
	return Transform2D.IDENTITY


# ---------------------------------------------------------------- shared helpers

## Hospital with the shortest drive from `p` to its `stop` point ("bay", or "rival_bay" for the rival).
## Real roads detour a lot, so candidates are routed, closest first in a straight line; a candidate farther
## in a straight line than the best drive so far cannot win and ends the search.
func nearest_hospital(p: Vector2, stop := "bay") -> Dictionary:
	var by_air := hospitals.duplicate()
	by_air.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return p.distance_squared_to(a[stop]) < p.distance_squared_to(b[stop]))
	if by_air.size() <= 1:
		return by_air[0] if not by_air.is_empty() else {}
	var best := {}
	var bd := INF
	for h: Dictionary in by_air:
		if p.distance_to(h[stop]) >= bd:
			break
		var d := route_length(p, h[stop])
		if d < bd:
			bd = d
			best = h
	return best


## Hospital with the longest drive from `p` to its `stop` point, ignoring the ones `p` is already at.
func furthest_hospital(p: Vector2, stop := "bay") -> Dictionary:
	var best := {}
	var bd := 0.0
	for h: Dictionary in hospitals:
		if p.distance_to(h[stop]) < Tuning.arrival_radius * 2.0:
			continue
		var d := route_length(p, h[stop])
		if d > bd:
			bd = d
			best = h
	return best


## Length (px) of route(from, to).
func route_length(from: Vector2, to: Vector2) -> float:
	var r := route(from, to)
	var d := from.distance_to(r[0]) if not r.is_empty() else from.distance_to(to)
	for i in r.size() - 1:
		d += r[i].distance_to(r[i + 1])
	return d


## `points` shifted `offset` px to the right of their direction of travel (mitered at the joints).
static func offset_polyline(points: PackedVector2Array, offset: float) -> PackedVector2Array:
	var n := points.size()
	if n < 2 or offset == 0.0:
		return points.duplicate()
	var out := PackedVector2Array()
	out.resize(n)
	for i in n:
		var d_in := (points[i] - points[i - 1]).normalized() if i > 0 else Vector2.ZERO
		var d_out := (points[i + 1] - points[i]).normalized() if i < n - 1 else Vector2.ZERO
		var d := (d_in + d_out).normalized()
		if d == Vector2.ZERO:
			d = d_in if d_in != Vector2.ZERO else d_out
		var right := d.rotated(PI / 2.0)   # right of travel (y-down)
		var miter := 1.0
		if d_in != Vector2.ZERO and d_out != Vector2.ZERO:
			miter = 1.0 / maxf(0.5, d.dot(d_out))
		out[i] = points[i] + right * offset * miter
	return out
