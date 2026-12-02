extends SceneTree
## Headless checks for the player-facing controls and call pacing, on the main scene.
##   cd game && godot --headless --script res://tests/test_controls.gd
## 1. Camera zoom: PgUp / PgDn step through T.cam_zoom_levels; driving eases it back to 1.
## 2. Full-screen map (M): toggles behind the HUD, hides the minimap, takes over PgUp / PgDn.
## 3. Call gap: after a call ends, the next one waits until the ambulance has driven call_gap_distance
##    (standing still or teleporting does not count).
## Exit code 0 = all checks passed.

var _fails := 0
var _main: Node
var T: Node   ## the Tuning autoload (autoload names do not resolve when a --script compiles)

## CallManager.State values (class names that use autoloads cannot appear here: they compile before the autoloads).
const WAITING := 0
const TO_PATIENT := 1


func _initialize() -> void:
	T = root.get_node("Tuning")
	_main = (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(_main)
	await physics_frame
	await physics_frame
	if _main.camera == null or _main.hud == null or _main.calls == null:
		_check(false, "main scene built its camera, HUD and call manager")
		_finish()
		return
	await _zoom_test()
	await _map_test()
	await _call_gap_test()
	_finish()


func _zoom_test() -> void:
	var cam: Camera2D = _main.camera
	_press("zoom_out")
	_check(is_equal_approx(cam.zoom_target, 0.75), "PgDn -> zoom target 0.75 (%.2f)" % cam.zoom_target)
	for i in 5:
		_press("zoom_out")
	_check(is_equal_approx(cam.zoom_target, T.cam_zoom_levels[0]), "PgDn clamps at the widest level (%.2f)" % cam.zoom_target)
	for i in 10:
		await physics_frame
	_check(cam.zoom.x < 0.8, "camera zoom follows the target while parked (%.2f)" % cam.zoom.x)
	for i in 8:
		_press("zoom_in")
	_check(is_equal_approx(cam.zoom_target, T.cam_zoom_levels[-1]), "PgUp clamps at the closest level (%.2f)" % cam.zoom_target)
	# Soft reset: drive.
	Input.action_press("gas")
	for i in 180:
		await physics_frame
	Input.action_release("gas")
	_check(is_equal_approx(cam.zoom_target, 1.0) and absf(cam.zoom.x - 1.0) < 0.05,
		"driving eases the zoom back to 1 (target %.2f, zoom %.2f)" % [cam.zoom_target, cam.zoom.x])


func _map_test() -> void:
	var hud: Node = _main.hud
	var cam: Camera2D = _main.camera
	_press("toggle_map")
	await process_frame
	await process_frame
	_check(hud.show_map and hud._bigmap.visible and not hud._minimap.visible, "M opens the full-screen map and hides the minimap (show %s, map %s, minimap %s, state %d)" % [hud.show_map, hud._bigmap.visible, hud._minimap.visible, _main.calls.state])
	_check(hud.get_child(0) == hud._bigmap, "full-screen map is drawn behind the HUD panel")
	var view: float = hud.map_view
	var zt: float = cam.zoom_target
	_press("zoom_in")
	_check(hud.map_view < view and is_equal_approx(cam.zoom_target, zt), "PgUp zooms the map, not the camera, while it is open")
	_press("toggle_map")
	await process_frame
	await process_frame
	_check(not hud.show_map and not hud._bigmap.visible and hud._minimap.visible and not cam.zoom_locked, "M closes it again")


func _call_gap_test() -> void:
	var calls: Node = _main.calls
	var amb: Node2D = _main.ambulance
	amb.collision_mask = 0   # the test slides the car through whatever is there (a building on a dense map)
	amb.input_enabled = false
	amb.velocity = Vector2.ZERO
	calls.marker.clear()
	calls._end_call()
	calls._wait = 0.0
	for i in 30:
		await physics_frame
	_check(calls.state == WAITING, "no call while parked after a call ended (gap %.0f px left)" % calls.debug_gap())
	amb.global_position += Vector2(3000, 0)   # teleport: must not count
	await physics_frame
	_check(calls.state == WAITING and calls.debug_gap() > T.call_gap_distance * 0.9,
		"a teleport does not count as driving (gap %.0f px left)" % calls.debug_gap())
	# Drive (slide the ambulance along) until the gap is used up.
	var frames := 0
	while calls.state == WAITING and frames < 600:
		amb.global_position += Vector2(T.max_speed / Engine.physics_ticks_per_second, 0)
		await physics_frame
		frames += 1
	var driven: float = frames * T.max_speed / Engine.physics_ticks_per_second
	_check(calls.state == TO_PATIENT and driven >= T.call_gap_distance * 0.95,
		"next call after driving %.0f px (gap %.0f px)" % [driven, T.call_gap_distance])
	if calls.has_target():
		var d: float = amb.global_position.distance_to(calls.target_position())
		_check(d >= T.call_min_distance * 0.9 and d <= T.call_max_distance * 1.1,
			"new call %.0f m away (window %.0f-%.0f m)" % [T.meters(d), T.meters(T.call_min_distance), T.meters(T.call_max_distance)])


func _press(action: StringName) -> void:
	var e := InputEventAction.new()
	e.action = action
	e.pressed = true
	root.push_input(e)
	var up := InputEventAction.new()
	up.action = action
	up.pressed = false
	root.push_input(up)


func _check(ok: bool, what: String) -> void:
	print(("  PASS  " if ok else "  FAIL  ") + what)
	if not ok:
		_fails += 1


func _finish() -> void:
	print("control tests: %s (%d failed)" % ["OK" if _fails == 0 else "FAILED", _fails])
	quit(1 if _fails else 0)
