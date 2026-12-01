class_name Autopilot
extends RefCounted
## Drives an Ambulance along a RoadNavigator route: right lane, slows for corners,
## stops at the end, reverses when stuck. Knows nothing about traffic (by design:
## rivals are "fast but dumb in traffic" and rely on the siren and ramming).
## Used by the rival ambulance and by the preview test bot.

var nav: RoadNavigator
var cruise_speed := 200.0
var corner_speed := 75.0
var steer_gain := 2.2

var route := PackedVector2Array()
var wp := 0
var stuck_time := 0.0          ## Total time without progress (for respawn decisions).

var _stuck := 0.0
var _reverse := 0.0


func _init(navigator: RoadNavigator) -> void:
	nav = navigator


func go_to(from: Vector2, to: Vector2) -> void:
	route = nav.route(from, to)
	wp = 0


func clear() -> void:
	route = PackedVector2Array()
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


## Returns Vector3(gas, brake, steer) for this frame.
func update(body: Ambulance, delta: float) -> Vector3:
	if not has_route():
		return Vector3(0.0, 1.0 if body.forward_speed > 5.0 else 0.0, 0.0)
	var pos := body.global_position
	var last := wp >= route.size() - 1
	var target_point := route[mini(wp, route.size() - 1)]
	if not last:
		var nxt := route[wp + 1]
		var d := pos.distance_to(target_point)
		if d < 16.0 or (d < 60.0 and (pos - target_point).dot((nxt - target_point).normalized()) > 0.0):
			wp += 1
			last = wp >= route.size() - 1
			target_point = route[wp]
	var to := target_point - pos
	var dist := to.length()
	var err := angle_difference(body.rotation, to.angle())
	var steer := clampf(err * steer_gain, -1.0, 1.0)
	var speed := body.forward_speed
	var target := cruise_speed
	if last:
		target = clampf(dist * 1.1, 0.0, cruise_speed)
	else:
		var turn := absf(angle_difference(to.angle(), (route[wp + 1] - target_point).angle()))
		if turn > 0.4:
			target = lerpf(corner_speed, cruise_speed, clampf((dist - 30.0) / 150.0, 0.0, 1.0))
	if absf(err) > 1.0:
		target = minf(target, 60.0)
	var gas := 1.0 if speed < target - 5.0 else (0.3 if speed < target else 0.0)
	var brake := 1.0 if speed > target + 25.0 else 0.0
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


func arrived(body: Ambulance, radius: float) -> bool:
	return has_route() and body.global_position.distance_to(destination()) < radius \
		and absf(body.forward_speed) < Tuning.arrival_max_speed
