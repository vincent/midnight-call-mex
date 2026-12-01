class_name CallManager
extends Node
## The call loop (M2): dispatch → drive to patient → CPR → drive to hospital → get paid.
## Also runs the shift clock. With a rival (M3), losing the race to the patient loses the call.

signal radio(es: String, en: String)
signal toast(text: String, color: Color)
signal dispatched()                       ## A new call is on the radio (the rival hears it too).
signal resolved(player_won: bool)         ## The race to the patient is over.

enum State { WAITING, TO_PATIENT, TREATING, TO_HOSPITAL }

var nav: RoadNet
var ambulance: Ambulance
var marker: CallMarker

var state := State.WAITING
var site := {}                  ## Current call site (see RoadNet.random_call_site).
var hospital := {}              ## Where the current patient goes (see RoadNet.hospitals).
var situation := {}             ## { es, en }
var address := ""
var call_time_left := 0.0       ## Before another ambulance takes the call.
var patient_health := 0.0       ## 0..100 while on board.
var transport_time := 0.0
var par_time := 0.0
var last_pay := {}              ## Breakdown of the last payout, for the HUD/tests.
var minigame: CprMinigame
var rival: Rival                ## Optional (M3). While it races, there is no timeout: the race decides.
var call_id := 0                ## Increments with every dispatch.

var _wait := 0.0
var _gap_left := 0.0            ## px still to drive before the next call (breathing room).
var _last_pos := Vector2.ZERO
var _unit := "San Judas 1"
var _situations: Array = []
var _hurt_toast_cooldown := 0.0


func _ready() -> void:
	var raw := FileAccess.get_file_as_string("res://data/calls.json")
	var data = JSON.parse_string(raw)
	if not data is Dictionary or not data.has("situations"):
		push_error("CallManager: could not load res://data/calls.json (%s). No calls will be dispatched." % error_string(FileAccess.get_open_error()))
		set_physics_process(false)
		return
	_situations = data.situations
	_unit = data.unit
	print("[calls] %d situations loaded, first call in %.0f s" % [_situations.size(), Tuning.first_call_delay])
	_wait = Tuning.first_call_delay
	ambulance.crashed.connect(_on_crash)


func has_target() -> bool:
	return state == State.TO_PATIENT or state == State.TO_HOSPITAL


func target_position() -> Vector2:
	return site.street if state == State.TO_PATIENT else hospital.bay


func is_critical() -> bool:
	return patient_health < Tuning.critical_below


func _physics_process(delta: float) -> void:
	GameState.shift_time += delta
	_hurt_toast_cooldown -= delta
	match state:
		State.WAITING:
			_wait -= delta
			# Distance actually driven; the cap ignores teleports (reset_car).
			var step := ambulance.global_position.distance_to(_last_pos)
			_gap_left -= minf(step, Tuning.max_speed * delta * 2.0)
			_last_pos = ambulance.global_position
			if _wait <= 0.0 and _gap_left <= 0.0:
				_new_call()
		State.TO_PATIENT:
			call_time_left -= delta
			if call_time_left <= 0.0 and not (rival and rival.is_racing()):
				_lose_call()
			elif _arrived(site.street):
				_start_treatment()
		State.TO_HOSPITAL:
			transport_time += delta
			var drain := Tuning.health_drain_critical if is_critical() else Tuning.health_drain_stable
			patient_health -= drain * delta
			if patient_health <= 0.0:
				_patient_died()
			elif _arrived(hospital.bay):
				_deliver()


func _arrived(p: Vector2) -> bool:
	return ambulance.global_position.distance_to(p) < Tuning.arrival_radius \
		and absf(ambulance.forward_speed) < Tuning.arrival_max_speed


func _new_call() -> void:
	site = nav.random_call_site(ambulance.global_position, Tuning.call_min_distance, Tuning.call_max_distance)
	if site.is_empty():
		push_warning("CallManager: no call site found, retrying")
		_wait = 1.0
		return
	situation = _situations.pick_random()
	address = "%s %d" % [site.street_name, randi_range(3, 180)]
	var dist := ambulance.global_position.distance_to(site.street)
	call_time_left = Tuning.call_time_base + dist * Tuning.call_time_per_px
	marker.show_patient(site.street, site.patient)
	call_id += 1
	state = State.TO_PATIENT
	print("[calls] dispatch: %s, %s" % [situation.en, address])
	Sfx.play("radio", -4.0)
	radio.emit("Central a %s: %s %s." % [_unit, situation.es, address],
		"Dispatch to %s: %s %s." % [_unit, situation.en, address])
	dispatched.emit()


func _start_treatment() -> void:
	state = State.TREATING
	resolved.emit(true)
	ambulance.velocity = Vector2.ZERO
	ambulance.input_enabled = false
	minigame = CprMinigame.new()
	minigame.situation_es = situation.es
	minigame.situation_en = situation.en
	minigame.finished.connect(_on_treatment_done)
	get_parent().add_child(minigame)
	get_tree().paused = true


func _on_treatment_done(health: float) -> void:
	get_tree().paused = false
	ambulance.input_enabled = true
	minigame = null
	if health <= 0.0:
		marker.clear()
		GameState.calls_lost += 1
		toast.emit("No lo logró… · Didn't make it", Color("#a0a0a8"))
		_end_call()
		return
	patient_health = health
	transport_time = 0.0
	hospital = nav.nearest_hospital(site.street)
	par_time = nav.route_length(site.street, hospital.bay) / Tuning.par_speed + Tuning.par_slack
	marker.show_hospital(hospital.bay)
	state = State.TO_HOSPITAL
	Sfx.play("radio", -6.0)
	if is_critical():
		radio.emit("¡Paciente crítico! Vamos al %s, ¡pícale!" % hospital.name,
			"Critical patient! To %s, step on it!" % hospital.name)
	else:
		radio.emit("Paciente estable a bordo. Rumbo al %s." % hospital.name,
			"Stable patient on board. Heading to %s." % hospital.name)


func _deliver() -> void:
	var base := Tuning.base_pay
	var care := int(patient_health * Tuning.pay_per_health)
	var bonus := Tuning.max_time_bonus
	if transport_time > par_time:
		bonus = int(Tuning.max_time_bonus * clampf(1.0 - (transport_time - par_time) / par_time, 0.0, 1.0))
	var total := base + care + bonus
	last_pay = {"base": base, "care": care, "bonus": bonus, "total": total, "health": patient_health, "time": transport_time, "par": par_time}
	GameState.money += total
	GameState.calls_done += 1
	marker.clear()
	Sfx.play("cash")
	toast.emit("Entregado · Delivered  +%s" % GameState.money_text(total), Color("#70e070"))
	toast.emit("tarifa %s · paciente %s · rapidez %s" % [GameState.money_text(base), GameState.money_text(care), GameState.money_text(bonus)], Color("#a0a0a8"))
	_end_call()


func _patient_died() -> void:
	marker.clear()
	GameState.calls_lost += 1
	Sfx.play("flatline", -8.0)
	toast.emit("El paciente falleció en el camino…", Color("#a0a0a8"))
	toast.emit("The patient died on the way.", Color("#7a7a84"))
	_end_call()


func _lose_call() -> void:
	marker.clear()
	GameState.calls_lost += 1
	Sfx.play("radio", -6.0)
	radio.emit("Central a %s: cancelado, otra unidad ya llegó." % _unit,
		"Dispatch to %s: cancelled, another unit got there first." % _unit)
	_end_call()


func _end_call() -> void:
	state = State.WAITING
	site = {}
	_wait = randf_range(Tuning.call_gap_min, Tuning.call_gap_max)
	_gap_left = Tuning.call_gap_distance
	_last_pos = ambulance.global_position


func _on_crash(impact: float, _at: Vector2) -> void:
	if state != State.TO_HOSPITAL or impact <= Tuning.patient_impact_threshold:
		return
	patient_health -= (impact - Tuning.patient_impact_threshold) * Tuning.patient_impact_damage
	if _hurt_toast_cooldown <= 0.0:
		_hurt_toast_cooldown = 3.0
		toast.emit("¡Cuidado con el paciente! · Careful with the patient!", Color("#ff9a40"))


## Seconds until the next call (debug overlay).
func debug_wait() -> float:
	return maxf(_wait, 0.0) if state == State.WAITING else 0.0


## px still to drive before the next call (debug overlay).
func debug_gap() -> float:
	return maxf(_gap_left, 0.0) if state == State.WAITING else 0.0


const RIVAL_LINES := [
	["Se lo llevaron los de Ambulancias Ángel…", "Ambulancias Ángel took the patient…"],
	["Ángel llegó primero. Otra vez.", "Ángel got there first. Again."],
	["Los de Ángel te mandan saludos con el claxon.", "The Ángel crew honks hello."],
	["Ni modo. El paciente ya va con Ángel.", "Oh well. The patient is riding with Ángel."],
]


## Called by the rival when it reaches the patient first.
func rival_took_call() -> void:
	if state != State.TO_PATIENT:
		return
	marker.clear()
	GameState.calls_lost += 1
	var line: Array = RIVAL_LINES.pick_random()
	toast.emit(line[0], Color("#8ab4ff"))
	toast.emit(line[1], Color("#7a7a84"))
	Sfx.play("radio", -6.0)
	radio.emit("Central a %s: cancelado, Ambulancias Ángel ya tiene al paciente." % _unit,
		"Dispatch to %s: cancelled, Ambulancias Ángel already has the patient." % _unit)
	resolved.emit(false)
	_end_call()
