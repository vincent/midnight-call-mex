class_name Assist
extends Node2D
## Player steering assist ("semi-auto"): an Autopilot steers along the route to the current objective while the
## player keeps the pedals (gas / brake). Meant for mobile, where steering with a thumb is the hard part.
## Objective: the patient on the way to the call, the hospital on the way to it, and the furthest hospital
## when there is no call (so there is always a route to follow). Steering input takes over for a moment; when
## the player lets go, the route is re-planned from wherever the ambulance ended up.
## Toggled with the "assist_toggle" action (T, or the AUTO button on touchscreens).

signal toggled(on: bool)

const OVERRIDE_INPUT := 0.3   ## Steering input above this takes over.
const OVERRIDE_TIME := 1.0    ## s of manual steering kept after the last input, before re-planning.

var nav: RoadNet
var calls: CallManager
var body: Ambulance
var active := false

var _pilot: Autopilot
var _override := 0.0
var _dest := Vector2.INF
var _idle_dest := Vector2.INF   ## Furthest hospital chosen while no call is running.


func _ready() -> void:
	_pilot = Autopilot.new(nav)
	z_index = 1
	top_level = true   # draw in world space, whatever the parent does
	body.assist = self


func set_active(on: bool) -> void:
	if on == active:
		return
	active = on
	_pilot.clear()
	_dest = Vector2.INF
	_idle_dest = Vector2.INF
	_override = 0.0
	toggled.emit(active)
	queue_redraw()


func _process(_delta: float) -> void:
	if Input.is_action_just_pressed("assist_toggle"):
		set_active(not active)
	if active:
		queue_redraw()


## Steering for this frame; `manual` is the player's own steering input.
func steer(_body: Ambulance, delta: float, manual: float) -> float:
	var dest := _objective()
	if absf(manual) > OVERRIDE_INPUT:
		_override = OVERRIDE_TIME
		return manual
	if _override > 0.0:
		_override -= delta
		if _override <= 0.0:
			_dest = Vector2.INF   # re-plan from here
		return manual
	if dest == Vector2.INF:
		_pilot.clear()
		_dest = Vector2.INF
		return manual
	if dest != _dest or not _pilot.has_route():
		_dest = dest
		_pilot.go_to(body.global_position, dest)
	return _pilot.steer_only(body)


## Where the route should lead now; Vector2.INF while there is nowhere to go (treating the patient).
func _objective() -> Vector2:
	match calls.state:
		CallManager.State.TO_PATIENT, CallManager.State.TO_HOSPITAL:
			_idle_dest = Vector2.INF
			return calls.target_position()
		CallManager.State.TREATING:
			return Vector2.INF
	# No call: keep heading for the furthest hospital; on arrival take the next one.
	if _idle_dest != Vector2.INF and body.global_position.distance_to(_idle_dest) < Tuning.arrival_radius:
		_idle_dest = Vector2.INF
	if _idle_dest == Vector2.INF:
		var h := nav.furthest_hospital(body.global_position)
		if not h.is_empty():
			_idle_dest = h.bay
	return _idle_dest


func _draw() -> void:
	if not active or not _pilot.has_route():
		return
	var pts := PackedVector2Array([body.global_position])
	pts.append_array(_pilot.route.slice(_pilot.wp))
	if pts.size() >= 2:
		draw_polyline(pts, Color(0.4, 0.9, 1.0, 0.55), 2.0)
