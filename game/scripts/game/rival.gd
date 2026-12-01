class_name Rival
extends Node
## "Ambulancias Ángel": the rival crew. Hears every dispatch, races the player to the patient,
## and takes the call if it gets there first. Same physics as the player (rammable, takes
## damage, gets slower when damaged); fast but dumb in traffic; never uses alleys.

enum State { AT_BASE, REACTING, RACING, LOADING, TO_HOSPITAL, RETURNING }

const NAME := "Ambulancias Ángel"
const SHORT := "Ángel"

var nav: RoadNet
var calls: CallManager
var skids: SkidMarks
var body: Ambulance
var pilot: Autopilot
var state := State.AT_BASE
var base_point := Vector2.ZERO
var wins := 0
var losses := 0
var _race_id := -1      ## call_id of the last call raced.

var _timer := 0.0


func _ready() -> void:
	pilot = Autopilot.new(nav)
	pilot.cruise_speed = Tuning.rival_cruise_speed
	pilot.corner_speed = Tuning.rival_corner_speed
	var base := nav.rival_base()
	base_point = base.position

	body = Ambulance.new()
	body.is_player = false
	body.livery = Ambulance.Livery.ANGEL
	body.speed_mult = Tuning.rival_speed_mult
	body.skid_layer = skids
	body.ai = pilot
	body.position = base_point
	body.rotation = base.rotation
	add_child(body)

	calls.dispatched.connect(_on_dispatched)
	calls.resolved.connect(_on_resolved)


func is_racing() -> bool:
	return state == State.REACTING or state == State.RACING


## Short status for the HUD objective panel.
func status_text() -> String:
	match state:
		State.REACTING:
			return "%s escuchó la llamada" % SHORT
		State.RACING:
			return "%s a %d m" % [SHORT, int(Tuning.meters(body.global_position.distance_to(pilot.destination())))]
		State.LOADING, State.TO_HOSPITAL:
			return "%s ocupado" % SHORT
		_:
			return "%s en su base" % SHORT


func remaining_distance() -> float:
	return body.global_position.distance_to(pilot.destination()) if state == State.RACING else INF


func _on_dispatched() -> void:
	# Busy with its own patient: this call is a free run for the player.
	if state == State.LOADING or state == State.TO_HOSPITAL:
		return
	_race_id = calls.call_id
	state = State.REACTING
	_timer = randf_range(Tuning.rival_reaction_min, Tuning.rival_reaction_max)


func _on_resolved(player_won: bool) -> void:
	if not is_racing():
		return
	if player_won:
		losses += 1
		calls.toast.emit("¡Le ganaste a los de %s! · You beat %s to it!" % [SHORT, SHORT], Color("#8ad8ff"))
	_go_home()


func _physics_process(delta: float) -> void:
	match state:
		State.AT_BASE:
			body.damage = move_toward(body.damage, 0.0, Tuning.rival_repair_rate * delta)
		State.REACTING:
			_timer -= delta
			if _timer <= 0.0 and calls.state == CallManager.State.TO_PATIENT:
				state = State.RACING
				pilot.go_to(body.global_position, calls.site.street)
				body.set_siren(true)
		State.RACING:
			if pilot.arrived(body, Tuning.arrival_radius):
				wins += 1
				state = State.LOADING
				_timer = Tuning.rival_load_time
				body.set_siren(false)
				pilot.clear()
				calls.rival_took_call()
		State.LOADING:
			_timer -= delta
			if _timer <= 0.0:
				state = State.TO_HOSPITAL
				pilot.go_to(body.global_position, nav.nearest_hospital(body.global_position, "rival_bay").rival_bay)
				body.set_siren(true)
		State.TO_HOSPITAL:
			if pilot.arrived(body, Tuning.arrival_radius):
				_go_home()
				# A call is still open that it skipped while busy: join the race late.
				if calls.state == CallManager.State.TO_PATIENT and calls.call_id != _race_id:
					_on_dispatched()
		State.RETURNING:
			if pilot.arrived(body, Tuning.arrival_radius):
				state = State.AT_BASE
				pilot.clear()
	_unstick()


func _go_home() -> void:
	state = State.RETURNING
	body.set_siren(false)
	pilot.go_to(body.global_position, base_point)


## Badly stuck and out of the player's sight: put it back on the nearest road, facing its destination.
func _unstick() -> void:
	if pilot.stuck_time < Tuning.rival_respawn_after or not pilot.has_route():
		return
	var p := GameState.player
	if p and p.global_position.distance_to(body.global_position) < 400.0:
		return
	var dest := pilot.destination()
	var road := nav.nearest_road_point(body.global_position)
	var rot: float = road.rotation
	if not road.get("oneway", false) and Vector2.RIGHT.rotated(rot).dot(dest - road.position) < 0.0:
		rot += PI
	body.reset_to(road.position, rot)
	pilot.go_to(road.position, dest)
	pilot.stuck_time = 0.0
