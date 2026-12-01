class_name ServiceZones
extends Node2D
## Visible service zones on the map. Stay still inside one for `stay_time` seconds:
##   fuel points                       -> repair half the ambulance's damage, costs `repair_cost`
##   farmacia / clinica / veterinari   -> restore half the patient's health (patient on board), costs `heal_cost`
## Zones come from pois.json (MapStreamer.pois). Each 2 s tick repeats while the need remains and the cash lasts.

const HEAL_WORDS := ["farmacia", "clinica", "veterinari"]

@export var map: MapStreamer
@export var radius_m := 30.0
@export var stay_time := 2.0
@export var still_speed := 24.0        ## px/s: slower than this counts as "staying".
@export var repair_cost := 1000
@export var repair_amount := 50.0      ## Damage points removed (half of 100).
@export var heal_cost := 200
@export var heal_amount := 50.0        ## Patient health points restored (half of 100).
@export var draw_distance_m := 160.0

var ambulance: Ambulance
var calls: CallManager

var _zones: Array[Dictionary] = []     ## { pos, kind: "fuel"|"heal", name }
var _timer := 0.0
var _zone := -1
var _font: Font


func _ready() -> void:
	if map == null:
		map = get_parent() as MapStreamer
	z_index = 1
	_font = ThemeDB.fallback_font
	for p: Dictionary in map.pois:
		var kind := ""
		if p["category"] == "fuel":
			kind = "fuel"
		else:
			var n := _plain(String(p["name"]) if p["name"] else "")
			for w: String in HEAL_WORDS:
				if n.contains(w):
					kind = "heal"
		if kind != "":
			_zones.append({"pos": Vector2(p["x"], p["y"]), "kind": kind, "name": p["name"] if p["name"] else p["value"]})


static func _plain(s: String) -> String:
	return s.to_lower().replace("á", "a").replace("é", "e").replace("í", "i").replace("ó", "o").replace("ú", "u")


func _physics_process(delta: float) -> void:
	if ambulance == null:
		return
	var r_px := radius_m * map.px_per_m
	var inside := -1
	for i in _zones.size():
		if (_zones[i].pos as Vector2).distance_to(ambulance.global_position) <= r_px:
			inside = i
			break
	var need := inside >= 0 and _needs(_zones[inside].kind)
	if not need or ambulance.current_velocity().length() > still_speed:
		_timer = 0.0
		_zone = inside
	else:
		_timer += delta
		_zone = inside
		if _timer >= stay_time:
			_timer = 0.0
			_apply(_zones[inside])
	queue_redraw()


func _needs(kind: String) -> bool:
	if kind == "fuel":
		return ambulance.damage > 0.0
	return calls != null and calls.state == CallManager.State.TO_HOSPITAL and calls.patient_health < 100.0


func _apply(z: Dictionary) -> void:
	var cost := repair_cost if z.kind == "fuel" else heal_cost
	if GameState.money < cost:
		_say("Sin fondos · Not enough cash (%s)" % GameState.money_text(cost), Color("#e0a050"))
		return
	GameState.money -= cost
	Sfx.play("cash")
	if z.kind == "fuel":
		ambulance.damage = maxf(0.0, ambulance.damage - repair_amount)
		_say("Reparación · Repaired  -%s" % GameState.money_text(cost), Color("#ffe060"))
	else:
		calls.patient_health = minf(100.0, calls.patient_health + heal_amount)
		_say("Paciente atendido · Patient treated  -%s" % GameState.money_text(cost), Color("#ff8090"))


func _say(text: String, color: Color) -> void:
	if calls:
		calls.toast.emit(text, color)


func _draw() -> void:
	if ambulance == null or map == null:
		return
	var r_px := radius_m * map.px_per_m
	var max_d := draw_distance_m * map.px_per_m
	for i in _zones.size():
		var z: Dictionary = _zones[i]
		var pos: Vector2 = z.pos
		if pos.distance_to(ambulance.global_position) > max_d:
			continue
		var c := Color("#ffe060") if z.kind == "fuel" else Color("#ff6070")
		var active := i == _zone and _needs(z.kind)
		draw_circle(pos, r_px, Color(c, 0.14 if active else 0.08))
		draw_arc(pos, r_px, 0.0, TAU, 64, Color(c, 0.7), 1.5)
		var cost := repair_cost if z.kind == "fuel" else heal_cost
		var what := "REPAIR" if z.kind == "fuel" else "HEAL"
		draw_string(_font, pos + Vector2(-60, -r_px - 4), "%s %s" % [what, GameState.money_text(cost)],
			HORIZONTAL_ALIGNMENT_CENTER, 120, 8, c)
		if active and _timer > 0.0:
			draw_arc(pos, r_px - 6.0, -PI / 2.0, -PI / 2.0 + TAU * (_timer / stay_time), 48, Color.WHITE, 3.0)
