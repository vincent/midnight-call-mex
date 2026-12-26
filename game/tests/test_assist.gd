extends SceneTree
## Headless checks for the player's steering assist (Assist), on the main scene.
##   cd game && godot --headless --script res://tests/test_assist.gd
## 1. Off: steering is the raw input. 2. On, no call: it routes to the furthest hospital and steers there with
## only the gas held. 3. Steering input takes over, then the route is re-planned. 4. Objective follows the call.
## Exit code 0 = all checks passed.

var _fails := 0
var _main: Node
var T: Node   ## the Tuning autoload (autoload names do not resolve when a --script compiles)

const TO_PATIENT := 1


func _initialize() -> void:
	T = root.get_node("Tuning")
	_main = (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(_main)
	await physics_frame
	await physics_frame
	if _main.assist == null:
		_check(false, "main scene built the assist")
		_finish()
		return
	await _run()
	_finish()


func _run() -> void:
	var a: Node = _main.assist
	var amb: Node2D = _main.ambulance
	var calls: Node = _main.calls
	calls._wait = 9999.0   # no call dispatched during the idle checks

	_check(not a.active, "assist is off by default")

	a.set_active(true)
	Input.action_press("gas")
	for i in 20:
		await physics_frame
	var far: Dictionary = _main.nav.furthest_hospital(amb.global_position)
	_check(not far.is_empty(), "there is a furthest hospital to go to")
	_check(a._pilot.has_route() and a._pilot.destination().is_equal_approx(a._idle_dest),
		"idle: routed to the idle destination")
	var d0: float = a._pilot.remaining_distance(amb.global_position)
	for i in 240:
		await physics_frame
	var d1: float = a._pilot.remaining_distance(amb.global_position)
	Input.action_release("gas")
	_check(d1 < d0 - 100.0, "gas only: the ambulance followed the route (%.0f -> %.0f px left)" % [d0, d1])

	# Manual steering wins, then the route is re-planned from the new position.
	var manual: float = a.steer(amb, 0.016, 1.0)
	_check(is_equal_approx(manual, 1.0), "steering input overrides the assist")
	var dest_before: Vector2 = a._pilot.destination()
	for i in 80:   # > OVERRIDE_TIME with no input
		await physics_frame
	_check(a._pilot.has_route() and a._pilot.destination().is_equal_approx(dest_before),
		"after letting go the assist is routing to the same destination again")

	# Objective follows the call: let a real one dispatch.
	calls._wait = 0.0
	for i in 600:
		if calls.state == TO_PATIENT:
			break
		await physics_frame
	_check(calls.state == TO_PATIENT, "a call was dispatched")
	for i in 5:
		await physics_frame
	var target: Vector2 = calls.target_position()
	_check(a._pilot.has_route() and a._pilot.destination().is_equal_approx(target),
		"on a call: routed to the patient (%s vs %s)" % [a._pilot.destination(), target])

	a.set_active(false)
	_check(not a._pilot.has_route(), "turning it off clears the route")


func _check(ok: bool, what: String) -> void:
	print(("  PASS  " if ok else "  FAIL  ") + what)
	if not ok:
		_fails += 1


func _finish() -> void:
	print("assist tests: %s (%d failed)" % ["OK" if _fails == 0 else "FAILED", _fails])
	quit(1 if _fails else 0)
