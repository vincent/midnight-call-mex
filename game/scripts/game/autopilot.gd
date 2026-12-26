class_name Autopilot
extends RefCounted
## Drives an Ambulance along a RoadNet route: right lane, slows for corners,
## stops at the end, reverses when stuck. Knows nothing about traffic (by design:
## rivals are "fast but dumb in traffic" and rely on the siren and ramming).
## Used by the rival ambulance and by the preview test bot.
##
## Corners: each waypoint gets a speed limit from how much the route turns within CORNER_WINDOW px of it
## (real streets are dense polylines, so a 90° corner is several small bends). The pilot brakes in time to
## meet every upcoming limit, and steers at a point a little ahead on the route (pure pursuit).
## With avoid_traffic (the preview bot, not the rival), it also slows for vehicles ahead in its path and, after
## waiting a moment behind one, overtakes through the opposite lane (nudging at low speed if that is blocked too).

const CORNER_WINDOW := 24.0    ## px of route on each side of a waypoint summed into its corner angle.
const GENTLE_TURN := 0.3       ## rad: no slowdown below this.
const SHARP_TURN := 1.4        ## rad: corner_speed at and above this.

var nav: RoadNet
var cruise_speed := 200.0
var corner_speed := 75.0
var steer_gain := 2.2
var brake_decel := 220.0       ## Deceleration the pilot plans with (px/s², well under the real brakes).
var carrot_max := 40.0         ## Max steering look-ahead along the route (px).
var avoid_traffic := false
var follow_gap := 34.0         ## px kept to the vehicle ahead (center to center) when avoiding traffic.
var patience := 1.5            ## Seconds held up behind a vehicle before overtaking.
var overtake_shift := 14.0     ## px to the left while overtaking (about one lane).
var overtake_speed := 90.0
var nudge_speed := 40.0        ## Speed kept while overtaking with something still ahead (below crash damage).

var route := PackedVector2Array()
var wp := 0
var stuck_time := 0.0          ## Total time without progress (for respawn decisions).

var _stuck := 0.0
var _reverse := 0.0
var _limit := PackedFloat32Array()   ## Speed limit at each waypoint.
var _held := 0.0                     ## Time held up by traffic (avoid_traffic).
var _overtake := 0.0                 ## Time left overtaking.
var _probe := RectangleShape2D.new()


func _init(navigator: RoadNet) -> void:
	nav = navigator


func go_to(from: Vector2, to: Vector2) -> void:
	route = nav.route(from, to)
	wp = 0
	_compute_limits(from)


func clear() -> void:
	route = PackedVector2Array()
	_limit = PackedFloat32Array()
	wp = 0


func has_route() -> bool:
	return not route.is_empty()


func destination() -> Vector2:
	return route[route.size() - 1] if has_route() else Vector2.INF


## Remaining distance along the route (for the HUD race indicator).
func remaining_distance(pos: Vector2) -> float:
	if not has_route():
		return 0.0
	var d := pos.distance_to(route[mini(wp, route.size() - 1)])
	for k in range(wp, route.size() - 1):
		d += route[k].distance_to(route[k + 1])
	return d


func _compute_limits(from: Vector2) -> void:
	var n := route.size()
	_limit.resize(n)
	var pts := PackedVector2Array([from])
	pts.append_array(route)
	var s := PackedFloat32Array([0.0])   ## Arc length at each point of pts.
	for i in range(1, pts.size()):
		s.append(s[i - 1] + pts[i - 1].distance_to(pts[i]))
	var turn := PackedFloat32Array()     ## Heading change at each point of pts.
	turn.resize(pts.size())
	for i in range(1, pts.size() - 1):
		var a := pts[i] - pts[i - 1]
		var b := pts[i + 1] - pts[i]
		turn[i] = absf(a.angle_to(b)) if a.length() > 0.01 and b.length() > 0.01 else 0.0
	for k in n:
		var i := k + 1
		var total := turn[i]
		var j := i - 1
		while j > 0 and s[i] - s[j] < CORNER_WINDOW:
			total += turn[j]
			j -= 1
		j = i + 1
		while j < pts.size() - 1 and s[j] - s[i] < CORNER_WINDOW:
			total += turn[j]
			j += 1
		_limit[k] = lerpf(cruise_speed, corner_speed, clampf((total - GENTLE_TURN) / (SHARP_TURN - GENTLE_TURN), 0.0, 1.0))
	if n > 0:
		_limit[n - 1] = 0.0   # stop at the end


## Fastest speed now that still lets us brake down to every upcoming waypoint's limit.
func _target_speed(pos: Vector2, speed: float) -> float:
	var target := cruise_speed
	var horizon := speed * speed / (2.0 * brake_decel) + 60.0
	var d := pos.distance_to(route[wp])
	for k in range(wp, route.size()):
		if k > wp:
			d += route[k - 1].distance_to(route[k])
		if d > horizon:
			break
		target = minf(target, sqrt(_limit[k] * _limit[k] + 2.0 * brake_decel * maxf(0.0, d - 8.0)))
	return target


## Point `ahead` px along the route, starting from `pos` through the current waypoint.
func _carrot(pos: Vector2, ahead: float) -> Vector2:
	var p := pos
	var left := ahead
	for k in range(wp, route.size()):
		var seg := p.distance_to(route[k])
		if seg >= left:
			return p.move_toward(route[k], left)
		left -= seg
		p = route[k]
	return route[route.size() - 1]


## Moves `wp` past waypoints already reached and returns the waypoint being driven to.
func _advance(pos: Vector2) -> Vector2:
	var target_point := route[mini(wp, route.size() - 1)]
	if wp < route.size() - 1:
		var nxt := route[wp + 1]
		var d := pos.distance_to(target_point)
		if d < 16.0 or (d < 60.0 and (pos - target_point).dot((nxt - target_point).normalized()) > 0.0):
			wp += 1
			target_point = route[wp]
	return target_point


## Steering only (-1..1), for the player's assist: speed stays with the player, so no speed targeting,
## no braking and no unstick logic. Returns 0 without a route.
func steer_only(body: Ambulance) -> float:
	if not has_route():
		return 0.0
	var pos := body.global_position
	var target_point := _advance(pos)
	var last := wp >= route.size() - 1
	var aim := target_point if last else _carrot(pos, clampf(absf(body.forward_speed) * 0.2, 16.0, carrot_max))
	return clampf(angle_difference(body.rotation, (aim - pos).angle()) * steer_gain, -1.0, 1.0)


## Returns Vector3(gas, brake, steer) for this frame.
func update(body: Ambulance, delta: float) -> Vector3:
	if not has_route():
		return Vector3(0.0, 1.0 if body.forward_speed > 5.0 else 0.0, 0.0)
	var pos := body.global_position
	var target_point := _advance(pos)
	var last := wp >= route.size() - 1
	var dist := pos.distance_to(target_point)
	var speed := body.forward_speed
	var aim := target_point if last else _carrot(pos, clampf(absf(speed) * 0.2, 16.0, carrot_max))
	if _overtake > 0.0 and not last:
		aim += (aim - pos).normalized().rotated(-PI / 2.0) * overtake_shift
	var err := angle_difference(body.rotation, (aim - pos).angle())
	var steer := clampf(err * steer_gain, -1.0, 1.0)
	var target := _target_speed(pos, speed)
	if last:
		target = minf(target, clampf(dist * 1.1, 0.0, cruise_speed))
	if absf(err) > 1.0:
		target = minf(target, 60.0)
	if avoid_traffic:
		target = _traffic_limit(body, target, speed, delta)
	var gas := 1.0 if speed < target - 5.0 else (0.3 if speed < target else 0.0)
	var brake := 1.0 if speed > target + 12.0 else 0.0
	if brake > 0.0 and absf(steer) > 0.25:
		brake = 0.25   # brake without drifting

	# Unstick: reverse briefly, steering the other way, then re-plan.
	if _reverse > 0.0:
		_reverse -= delta
		if _reverse <= 0.0:
			go_to(pos, destination())
		return Vector3(0.0, 1.0, -signf(err))
	if gas > 0.5 and absf(speed) < 8.0:
		_stuck += delta
		stuck_time += delta
		if _stuck > 1.0:
			_stuck = 0.0
			_reverse = 0.8
	else:
		_stuck = 0.0
		if absf(speed) > 30.0:
			stuck_time = 0.0
	return Vector3(gas, brake, steer)


## Vehicles (traffic, other ambulances) in a box ahead of the body: brake to stop follow_gap behind the nearest.
func _traffic_limit(body: Ambulance, target: float, speed: float, delta: float) -> float:
	var lateral := 0.0
	if _overtake > 0.0:
		_overtake -= delta
		lateral = -overtake_shift
		target = minf(target, overtake_speed)
	var reach := clampf(speed * speed / (2.0 * brake_decel) + follow_gap + 10.0, 40.0, 160.0)
	var fwd := Vector2.RIGHT.rotated(body.rotation)
	_probe.size = Vector2(reach, 8.0)   # narrow: cars pulled over for the siren are not "ahead"
	var q := PhysicsShapeQueryParameters2D.new()
	q.shape = _probe
	q.transform = Transform2D(body.rotation, body.global_position + fwd * (reach * 0.5 + 8.0) + fwd.rotated(PI / 2.0) * lateral)
	q.collision_mask = 4 | 8 | 2
	q.exclude = [body.get_rid()]
	var nearest := INF
	for hit: Dictionary in body.get_world_2d().direct_space_state.intersect_shape(q, 8):
		var other := hit.collider as Node2D
		if other:
			nearest = minf(nearest, (other.global_position - body.global_position).dot(fwd))
	if nearest == INF:
		_held = 0.0
		return target
	var allowed := sqrt(2.0 * brake_decel * maxf(0.0, nearest - follow_gap))
	if _overtake > 0.0:
		return minf(target, maxf(allowed, nudge_speed))
	if allowed < minf(target, 60.0):
		_held += delta   # stuck behind something slow
		if _held > patience:
			_held = 0.0
			_overtake = 2.0
	return minf(target, allowed)


func arrived(body: Ambulance, radius: float) -> bool:
	return has_route() and body.global_position.distance_to(destination()) < radius \
		and absf(body.forward_speed) < Tuning.arrival_max_speed
