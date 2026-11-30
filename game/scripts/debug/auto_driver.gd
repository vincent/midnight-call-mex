class_name AutoDriver
extends Node
## Automated checks: scripted driving, screenshots, and an end-of-run report.
## Not part of the game; enabled only by command-line options (see main.gd).

var main: Node
var drive := false
var quit_after := 0
var screenshot_path := ""
var screenshot_frame := 180

var _frames := 0
var _t := 0.0
var _distance := 0.0
var _max_speed := 0.0
var _drift_time := 0.0
var _crashes := 0
var _last_pos := Vector2.ZERO
var _traffic_start: Array[Vector2] = []
var _traffic_late: Array[Vector2] = []   ## Snapshot 10 s before the end, to detect jams.


func _ready() -> void:
	var amb: Ambulance = main.ambulance
	_last_pos = amb.global_position
	amb.crashed.connect(func(_i: float, _a: Vector2) -> void: _crashes += 1)
	for car: TrafficCar in main.traffic:
		_traffic_start.append(car.global_position)


func _physics_process(delta: float) -> void:
	_frames += 1
	_t += delta
	var amb: Ambulance = main.ambulance
	if drive:
		_scripted_input()
	_distance += amb.global_position.distance_to(_last_pos)
	_last_pos = amb.global_position
	_max_speed = maxf(_max_speed, amb.forward_speed)
	if amb.drifting:
		_drift_time += delta
	if quit_after > 0 and _frames == maxi(1, quit_after - 600):
		_traffic_late.clear()
		for car: TrafficCar in main.traffic:
			_traffic_late.append(car.global_position)
	if screenshot_path != "" and _frames == screenshot_frame:
		_screenshot()
	if quit_after > 0 and _frames >= quit_after:
		_report()
		get_tree().quit()


## 8-second loop: full speed east on the avenue, drift left (gas + brake + steer),
## accelerate again, brake to a stop. Siren on at 1 s.
func _scripted_input() -> void:
	var p := fmod(_t, 8.0)
	_press("gas", 1.0 if p < 5.0 else 0.0)
	_press("brake", 1.0 if (p > 2.0 and p < 2.6) or p > 5.0 else 0.0)
	var steer := 0.0
	if p > 2.0 and p < 2.6:
		steer = -1.0
	_press("steer_right", maxf(steer, 0.0))
	_press("steer_left", maxf(-steer, 0.0))
	if _frames == 60:
		(main.ambulance as Ambulance).set_siren(true)


func _press(action: StringName, strength: float) -> void:
	if strength > 0.0:
		Input.action_press(action, strength)
	else:
		Input.action_release(action)


func _screenshot() -> void:
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	img.save_png(screenshot_path)
	print("screenshot saved: ", screenshot_path)


func _report() -> void:
	var amb: Ambulance = main.ambulance
	var moved := 0
	var traffic: Array = main.traffic
	for i in traffic.size():
		if traffic[i].global_position.distance_to(_traffic_start[i]) > 40.0:
			moved += 1
	print("=== AUTODRIVE REPORT ===")
	print("frames: %d (%.1f s)" % [_frames, _t])
	print("distance: %.0f px  max speed: %.0f px/s (%.0f km/h)" % [_distance, _max_speed, _max_speed * 0.5])
	print("drift time: %.2f s  crashes: %d  damage: %.1f" % [_drift_time, _crashes, amb.damage])
	print("final pos: %s  siren: %s" % [amb.global_position, amb.siren_on])
	var late := 0
	for i in mini(traffic.size(), _traffic_late.size()):
		if traffic[i].global_position.distance_to(_traffic_late[i]) > 40.0:
			late += 1
	for i in mini(traffic.size(), _traffic_late.size()):
		if traffic[i].global_position.distance_to(_traffic_late[i]) <= 40.0:
			print("  stuck car %d at %s, %.0f px from player, reaction %d" % [i, traffic[i].global_position, traffic[i].global_position.distance_to(amb.global_position), traffic[i].reaction])
	print("traffic: %d cars, %d moved > 40 px overall, %d moving in the last 10 s" % [traffic.size(), moved, late])
