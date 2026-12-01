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
var _pressed_note := -1.0
var _hospital_wait := 0.0
var _nav: RoadNavigator
var _route := PackedVector2Array()
var _wp := 0
var _route_state := -1
var _stuck := 0.0
var _reverse := 0.0
var _cpr_offset := 0.0
var _planned_note := -1.0


func _ready() -> void:
	var amb: Ambulance = main.ambulance
	_last_pos = amb.global_position
	amb.crashed.connect(func(i: float, _a: Vector2) -> void:
		_crashes += 1
		if scenario != "":
			print("  crash frame %d impact %.0f" % [_frames, i]))
	for car: TrafficCar in main.traffic:
		_traffic_start.append(car.global_position)
	if scenario.begins_with("call") or scenario == "preview":
		process_mode = Node.PROCESS_MODE_ALWAYS   # keep playing the mini-game while the world is paused
		var cm: CallManager = main.calls
		cm.radio.connect(func(es: String, _en: String) -> void: print("  [f%d] RADIO: %s" % [_frames, es]))
		cm.toast.connect(func(t: String, _c: Color) -> void: print("  [f%d] TOAST: %s" % [_frames, t]))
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
	if scenario == "preview":
		_preview_bot(delta)
	elif scenario.begins_with("call"):
		_call_bot(delta)
	elif scenario == "ram":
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
	print("money: %s  calls done: %d  lost: %d  last pay: %s" % [GameState.money_text(GameState.money), GameState.calls_done, GameState.calls_lost, main.calls.last_pay])
	print("clock: %s" % GameState.clock_text())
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


## Call scenarios: teleport to each objective (tests the loop, not the driving).
## "call" plays CPR perfectly; "call-bad" mashes randomly.
func _call_bot(delta: float) -> void:
	var cm: CallManager = main.calls
	var amb: Ambulance = main.ambulance
	match cm.state:
		CallManager.State.TO_PATIENT:
			if amb.global_position.distance_to(cm.target_position()) > 5.0:
				amb.reset_to(cm.target_position())
				(main.camera as ChaseCamera).snap()
		CallManager.State.TREATING:
			var mg := cm.minigame
			if mg == null or mg.is_done():
				return
			if scenario == "call":
				var nt := mg.next_note_time()
				if nt != _pressed_note and mg.time() >= nt - 0.01:
					mg.press()
					_pressed_note = nt
			elif randf() < 0.03:
				mg.press()
		CallManager.State.TO_HOSPITAL:
			_hospital_wait += delta
			if _hospital_wait > 1.0:
				_hospital_wait = 0.0
				amb.reset_to(main.district.hospital_bay)
				(main.camera as ChaseCamera).snap()


## Preview scenario: actually drives the ambulance (route on the road graph, right lane,
## slows for corners, reverses when stuck) and plays CPR like a decent human.
func _preview_bot(delta: float) -> void:
	var cm: CallManager = main.calls
	var amb: Ambulance = main.ambulance
	if _nav == null:
		_nav = RoadNavigator.new(main.district)
	if cm.state == CallManager.State.TREATING:
		_drive_inputs(0.0, 0.0, 0.0)
		var mg := cm.minigame
		if mg and not mg.is_done():
			var nt := mg.next_note_time()
			if nt != _planned_note:
				# Human-ish timing: mostly tight, sometimes loose, rarely a skipped beat.
				_planned_note = nt
				var r := randf()
				_cpr_offset = randf_range(-0.04, 0.04) if r < 0.75 else (randf_range(-0.11, 0.11) if r < 0.95 else INF)
			if nt != _pressed_note and mg.time() >= nt + _cpr_offset:
				_pressed_note = nt
				mg.press()
		return
	if not cm.has_target():
		_drive_inputs(0.0, 0.6 if amb.forward_speed > 5.0 else 0.0, 0.0)
		if amb.siren_on:
			amb.set_siren(false)
		return
	if not amb.siren_on:
		amb.set_siren(true)
	if cm.state != _route_state:
		_route_state = cm.state
		_replan()
	_follow_route(delta)


func _replan() -> void:
	var cm: CallManager = main.calls
	_route = _nav.route((main.ambulance as Ambulance).global_position, cm.target_position())
	_wp = 0


func _follow_route(delta: float) -> void:
	var amb: Ambulance = main.ambulance
	var pos := amb.global_position
	var last := _wp >= _route.size() - 1
	var wp := _route[mini(_wp, _route.size() - 1)]
	if not last:
		var nxt := _route[_wp + 1]
		var d := pos.distance_to(wp)
		if d < 16.0 or (d < 60.0 and (pos - wp).dot((nxt - wp).normalized()) > 0.0):
			_wp += 1
			last = _wp >= _route.size() - 1
			wp = _route[_wp]
	var to := wp - pos
	var dist := to.length()
	var err := angle_difference(amb.rotation, to.angle())
	var steer := clampf(err * 2.2, -1.0, 1.0)
	var speed := amb.forward_speed
	var target := 200.0
	if last:
		target = clampf(dist * 1.1, 0.0, 200.0)
	else:
		var turn := absf(angle_difference(to.angle(), (_route[_wp + 1] - wp).angle()))
		if turn > 0.4:
			target = lerpf(75.0, 200.0, clampf((dist - 30.0) / 150.0, 0.0, 1.0))
	if absf(err) > 1.0:
		target = minf(target, 60.0)
	var gas := 1.0 if speed < target - 5.0 else (0.3 if speed < target else 0.0)
	var brake := 1.0 if speed > target + 25.0 else 0.0
	if brake > 0.0 and absf(steer) > 0.25:
		brake = 0.25   # brake without drifting
	# Unstick: reverse briefly, steering the other way.
	if _reverse > 0.0:
		_reverse -= delta
		_drive_inputs(0.0, 1.0, -signf(err))
		if _reverse <= 0.0:
			_replan()
		return
	if gas > 0.5 and absf(speed) < 8.0:
		_stuck += delta
		if _stuck > 1.0:
			_stuck = 0.0
			_reverse = 0.8
	else:
		_stuck = 0.0
	_drive_inputs(gas, brake, steer)


func _drive_inputs(gas: float, brake: float, steer: float) -> void:
	_press("gas", gas)
	_press("brake", brake)
	_press("steer_right", maxf(steer, 0.0))
	_press("steer_left", maxf(-steer, 0.0))
