class_name AutoDriver
extends Node
## Automated checks: scripted driving, screenshots, and an end-of-run report.
## Not part of the game; enabled only by command-line options (see main.gd).

var main: Node
var drive := false
var scenario := ""   ## "ram": park a car ahead and push it, to measure collision jitter.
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
var _ram_car: TrafficCar
var _contact_frame := -1
var _p1 := Vector2.ZERO
var _p2 := Vector2.ZERO
var _jerk := 0.0
var _car_spin := 0.0
var _car_last_rot := 0.0
var _shake_sum := 0.0


func _ready() -> void:
	var amb: Ambulance = main.ambulance
	_last_pos = amb.global_position
	amb.crashed.connect(func(i: float, _a: Vector2) -> void:
		_crashes += 1
		if scenario != "":
			print("  crash frame %d impact %.0f" % [_frames, i]))
	for car: TrafficCar in main.traffic:
		_traffic_start.append(car.global_position)
	if scenario == "ram":
		_ram_car = main.traffic[0]
		_ram_car.parked = true
		_ram_car.setup(main.district, Vector2i(1, 3), Vector2i(2, 3), 0.0, 1)
		_ram_car.global_position = amb.global_position + Vector2(120, 0)
		_ram_car.reset_physics_interpolation()
		_car_last_rot = _ram_car.rotation


func _physics_process(delta: float) -> void:
	_frames += 1
	_t += delta
	var amb: Ambulance = main.ambulance
	if scenario == "ram":
		_ram_input()
		_measure_ram()
	elif drive:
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


## Ram scenario: full gas into the parked car for 3 s, then push while steering right.
func _ram_input() -> void:
	_press("gas", 1.0 if _t < 5.0 else 0.0)
	_press("steer_right", 1.0 if _t > 3.0 and _t < 3.6 else 0.0)


func _measure_ram() -> void:
	var amb: Ambulance = main.ambulance
	var p := amb.global_position
	if _contact_frame < 0 and amb.global_position.distance_to(_ram_car.global_position) < 26.0:
		_contact_frame = _frames
	if _contact_frame >= 0 and _frames > _contact_frame + 2:
		_jerk += (p - 2.0 * _p1 + _p2).length()
		_car_spin += absf(angle_difference(_car_last_rot, _ram_car.rotation))
		_shake_sum += (main.camera as ChaseCamera).offset.length()
	_p2 = _p1
	_p1 = p
	_car_last_rot = _ram_car.rotation
	if _frames == quit_after - 1:
		print("=== RAM REPORT (from first contact, frame %d) ===" % _contact_frame)
		print("crash events: %d  damage: %.1f" % [_crashes, amb.damage])
		print("ambulance jerk (sum |2nd diff pos|): %.1f px" % _jerk)
		print("rammed car total rotation: %.1f rad" % _car_spin)
		print("camera shake (sum |offset|): %.0f px" % _shake_sum)
