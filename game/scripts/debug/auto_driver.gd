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
var _ram_car: Node2D
var _contact_frame := -1
var _p1 := Vector2.ZERO
var _p2 := Vector2.ZERO
var _jerk := 0.0
var _car_spin := 0.0
var _car_last_rot := 0.0
var _shake_sum := 0.0
var _pressed_note := -1.0
var _hospital_wait := 0.0
var _route_state := -1
var _cpr_offset := 0.0
var _planned_note := -1.0
var _phys_sum := 0.0   ## Physics process time (s), summed over frames, for the report.
var _phys_max := 0.0


func _ready() -> void:
	var amb: Ambulance = main.ambulance
	_last_pos = amb.global_position
	amb.crashed.connect(func(i: float, _a: Vector2) -> void:
		_crashes += 1
		if scenario != "":
			print("  crash frame %d impact %.0f %s at %s speed %.0f" % [_frames, i, _crash_kind(amb), amb.global_position.round(), amb.forward_speed]))
	for car: TrafficCar in main.traffic:
		_traffic_start.append(car.global_position)
	if scenario.begins_with("call") or scenario == "preview" or scenario == "idle":
		process_mode = Node.PROCESS_MODE_ALWAYS   # keep playing the mini-game while the world is paused
		var cm: CallManager = main.calls
		cm.radio.connect(func(es: String, _en: String) -> void: print("  [f%d] RADIO: %s" % [_frames, es]))
		cm.toast.connect(func(t: String, _c: Color) -> void: print("  [f%d] TOAST: %s" % [_frames, t]))
	if scenario == "ram-rival":
		scenario = "ram"
		_ram_car = main.rival.body
		main.rival.set_physics_process(false)   # parked, no AI
	elif scenario == "ram":
		_ram_car = main.traffic[0]
		_ram_car.parked = true
		_ram_car.setup(main.nav, {"a": Vector2i(1, 3), "b": Vector2i(2, 3)}, 0.0, 1)
	if _ram_car:
		_ram_car.global_position = amb.global_position + Vector2(120, 0)
		_ram_car.rotation = 0.0
		_ram_car.reset_physics_interpolation()
		_car_last_rot = _ram_car.rotation


## Debug: what the ambulance just hit (a vehicle touching it, or the world).
func _crash_kind(amb: Ambulance) -> String:
	for n in get_tree().get_nodes_in_group("ambulances"):
		if n != amb and (n as Node2D).global_position.distance_to(amb.global_position) < 26.0:
			return "ambulance"
	for car: TrafficCar in main.traffic:
		if car.global_position.distance_to(amb.global_position) < 24.0:
			return "car"
	return "wall"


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
	var phys := Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS)
	_phys_sum += phys
	if _frames > 60:
		_phys_max = maxf(_phys_max, phys)
		if phys > 0.03 and OS.has_environment("BOT_TRACE"):
			print("  [f%d] slow physics frame %.1f ms (call %s, rival %s)" % [_frames, phys * 1000.0,
				CallManager.State.keys()[main.calls.state], Rival.State.keys()[main.rival.state] if main.rival else "-"])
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
	if main.calls:
		print("money: %s  calls done: %d  lost: %d  last pay: %s" % [GameState.money_text(GameState.money), GameState.calls_done, GameState.calls_lost, main.calls.last_pay])
		print("call state at end: %s  paused: %s" % [CallManager.State.keys()[main.calls.state], get_tree().paused])
	if main.map:
		print("map: spawn %s  final surface %s (speed factor %.2f)" % [main.spawn.position, main.map.class_name_at(amb.global_position), main.map_surface.factor_of(amb)])
	print("clock: %s" % GameState.clock_text())
	if main.rival:
		print("rival: wins %d, losses %d, state %s, damage %.0f" % [main.rival.wins, main.rival.losses, Rival.State.keys()[main.rival.state], main.rival.body.damage])
	print("frames: %d (%.1f s)  physics time avg %.2f ms, max %.1f ms" % [_frames, _t, _phys_sum / maxi(1, _frames) * 1000.0, _phys_max * 1000.0])
	print("distance: %.0f px  max speed: %.0f px/s (%.0f km/h)" % [_distance, _max_speed, Tuning.kmh(_max_speed)])
	print("drift time: %.2f s  crashes: %d  damage: %.1f" % [_drift_time, _crashes, amb.damage])
	print("final pos: %s  siren: %s" % [amb.global_position, amb.siren_on])
	var late := 0
	for i in mini(traffic.size(), _traffic_late.size()):
		if traffic[i].global_position.distance_to(_traffic_late[i]) > 40.0:
			late += 1
	for i in mini(traffic.size(), _traffic_late.size()):
		if traffic[i].global_position.distance_to(_traffic_late[i]) <= 40.0:
			print("  stuck car %d at %s, %.0f px from player, %.0f px from rival, reaction %d" % [i, traffic[i].global_position, traffic[i].global_position.distance_to(amb.global_position), traffic[i].global_position.distance_to(main.rival.body.global_position) if main.rival else -1.0, traffic[i].reaction])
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
				amb.reset_to(cm.target_position())
				(main.camera as ChaseCamera).snap()


## Preview scenario: actually drives the ambulance (route on the road graph, right lane,
## slows for corners, reverses when stuck) and plays CPR like a decent human.
func _preview_bot(_delta: float) -> void:
	var cm: CallManager = main.calls
	var amb: Ambulance = main.ambulance
	if OS.has_environment("BOT_TRACE") and _frames % 150 == 0:
		print("  [f%d] bot pos %s speed %.0f state %s wp %d/%d perf %.2f surface %.2f %s" % [_frames, amb.global_position.round(), amb.forward_speed, CallManager.State.keys()[cm.state], amb.ai.wp if amb.ai else -1, amb.ai.route.size() if amb.ai else -1, amb.performance(), main.map_surface.factor_of(amb) if main.map else 1.0, main.map.class_name_at(amb.global_position) if main.map else ""])
	if amb.ai == null:
		amb.ai = Autopilot.new(main.nav)
		amb.ai.avoid_traffic = true   # a decent human slows down behind cars (the rival does not)
	if cm.state == CallManager.State.TREATING:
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
		amb.ai.clear()
		amb.set_siren(false)
		_route_state = -1
		return
	amb.set_siren(true)
	if cm.state != _route_state:
		_route_state = cm.state
		amb.ai.go_to(amb.global_position, cm.target_position())
