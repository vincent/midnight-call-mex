class_name Hud
extends CanvasLayer
## Driving HUD: speed/damage/siren, money + shift clock, current objective, radio messages,
## toasts, off-screen target arrow and minimap. F1 toggles a debug overlay.

const RADIO_TIME := 7.0
const TOAST_TIME := 3.5
const MINIMAP := Rect2(394, 4, 82, 82)

var ambulance: Ambulance
var calls: CallManager
var rival: Rival
var assist: Assist        ## Optional: shows "AUTO" while the steering assist is on.
var nav: RoadNet
var roads: RoadGraph   ## Map mode only (road name above the speed; debug panel: road under the ambulance).
var surface: MapSurface   ## Map mode only (median / furniture blocking toggles in the footer).
var traffic: Array[TrafficCar] = []
var camera: ChaseCamera   ## Optional: its zoom keys are locked while the full-screen map is open.
var show_debug := false
var show_map := false     ## M: full-screen map behind the HUD.
var map_view := 6000.0    ## World px across the full-screen map (PgUp / PgDn while it is open).

const MAP_VIEW_MIN := 2000.0
const MAP_VIEW_MAX := 16000.0

var _bigmap: Control       ## Full-screen map, drawn under everything else.
var _panel: Control
var _minimap: Control  ## Clips the minimap.
var _font: Font
var _radio_es := ""
var _radio_en := ""
var _radio_t := 99.0
var _toasts: Array[Dictionary] = []   ## { text, color, t }
var _shown_money := 0.0
var _road_name := ""
var _road_t := 99.0   ## Time since _road_name was refreshed (nearest_edge is throttled).


func _ready() -> void:
	layer = 10
	process_mode = Node.PROCESS_MODE_ALWAYS
	_font = ThemeDB.fallback_font
	if _font is FontFile:
		_font = (_font as FontFile).duplicate()
		(_font as FontFile).antialiasing = TextServer.FONT_ANTIALIASING_NONE
	_bigmap = Control.new()
	_bigmap.set_anchors_preset(Control.PRESET_FULL_RECT)
	_bigmap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_bigmap.visible = false
	add_child(_bigmap)   # first child = drawn first, behind the HUD
	_bigmap.draw.connect(_draw_bigmap)
	_panel = Control.new()
	_panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_panel)
	_panel.draw.connect(_draw_hud)
	_minimap = Control.new()
	_minimap.position = MINIMAP.position
	_minimap.size = MINIMAP.size
	_minimap.clip_contents = true
	_minimap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_minimap)
	_minimap.draw.connect(_draw_minimap)
	if calls:
		calls.radio.connect(_on_radio)
		calls.toast.connect(_on_toast)


func _on_radio(es: String, en: String) -> void:
	_radio_es = es
	_radio_en = en
	_radio_t = 0.0


func _on_toast(text: String, color: Color) -> void:
	_toasts.append({"text": text, "color": color, "t": 0.0})
	if _toasts.size() > 4:
		_toasts.pop_front()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("debug_toggle"):
		show_debug = not show_debug
	elif event.is_action_pressed("toggle_map") and nav:
		set_map_open(not show_map)
	elif show_map and event.is_action_pressed("zoom_in"):
		map_view = clampf(map_view / 1.5, MAP_VIEW_MIN, MAP_VIEW_MAX)
		get_viewport().set_input_as_handled()
	elif show_map and event.is_action_pressed("zoom_out"):
		map_view = clampf(map_view * 1.5, MAP_VIEW_MIN, MAP_VIEW_MAX)
		get_viewport().set_input_as_handled()


func set_map_open(open: bool) -> void:
	show_map = open
	if camera:
		camera.zoom_locked = open


func _process(delta: float) -> void:
	_radio_t += delta
	_road_t += delta
	if roads and ambulance and _road_t >= 0.25:
		_road_t = 0.0
		_road_name = _current_road_name()
	for t in _toasts:
		t.t += delta
	while not _toasts.is_empty() and _toasts[0].t >= TOAST_TIME:
		_toasts.pop_front()
	_shown_money = move_toward(_shown_money, GameState.money, maxf(400.0, absf(GameState.money - _shown_money) * 3.0) * delta)
	_panel.queue_redraw()
	var can_map := nav != null and ambulance != null and not (calls and calls.state == CallManager.State.TREATING)
	_bigmap.visible = can_map and show_map
	if _bigmap.visible:
		_bigmap.queue_redraw()
	_minimap.visible = can_map and not show_map
	if _minimap.visible:
		_minimap.queue_redraw()


func _text(at: Vector2, s: String, size := 10, color := Color.WHITE, width := -1.0, align := HORIZONTAL_ALIGNMENT_LEFT) -> void:
	_panel.draw_string(_font, at + Vector2(1, 1), s, align, width, size, Color(0, 0, 0, 0.8))
	_panel.draw_string(_font, at, s, align, width, size, color)


func _draw_hud() -> void:
	if ambulance == null:
		return
	if calls and calls.state == CallManager.State.TREATING:
		return   # the mini-game owns the screen
	_draw_vehicle_box()
	_draw_money_clock()
	if calls:
		_draw_objective()
		_draw_radio()
		_draw_toasts()
		if not show_map:
			_draw_target_arrow()   # last, so the radio box never hides it
	if nav and not show_map:
		_panel.draw_rect(MINIMAP.grow(2.0), Color(0, 0, 0, 0.7))
	_text(Vector2(6, 266), "WASD drive · SPACE siren/CPR · T auto-steer · M map · PgUp/Dn zoom · R reset · F1 debug", 7, Color("#7a7a86"))
	if surface:
		_text(Vector2(300, 266), "F3 medians %s · F4 furniture %s" % [_on_off(surface.medians_solid),
			_on_off(surface.props_solid)], 7, Color("#7a7a86"), 174, HORIZONTAL_ALIGNMENT_RIGHT)
	if show_debug:
		_draw_debug()


func _draw_vehicle_box() -> void:
	var p := _panel
	var y := _road_row()
	if y > 0.0:
		# Road name row on top; it may be wider than the box (street names are long), up to the money/clock.
		var label := _road_name if _road_name != "" else "—"
		var w := clampf(_font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x + 10.0, 96.0, 178.0)
		p.draw_rect(Rect2(4, 4, w, y), Color(0, 0, 0, 0.55))
		_text(Vector2(9, 14), label, 8, Color("#e8dcb0"), w - 8.0)
	p.draw_rect(Rect2(4, 4 + y, 96, 40), Color(0, 0, 0, 0.55))
	_text(Vector2(9, 16 + y), "%3d km/h" % int(Tuning.kmh(absf(ambulance.forward_speed))), 11)
	_text(Vector2(9, 29 + y), "DAMAGE", 8, Color("#bbbbbb"))
	var frac := ambulance.damage / 100.0
	p.draw_rect(Rect2(46, 23 + y, 48, 5), Color("#222228"))
	p.draw_rect(Rect2(46, 23 + y, 48 * frac, 5), Color("#3fbf5f").lerp(Color("#e03a3a"), frac))
	var flash := fmod(Time.get_ticks_msec() / 250.0, 2.0) < 1.0
	var siren_color := (Color("#ff4050") if flash else Color("#5080ff")) if ambulance.siren_on else Color("#666670")
	_text(Vector2(9, 40 + y), "SIRENA " + ("ON" if ambulance.siren_on else "off"), 8, siren_color)
	if ambulance.drifting:
		_text(Vector2(64, 40 + y), "DRIFT", 8, Color("#ffd040"))


## Height of the road name row above the vehicle box (map mode only, so the layout never jumps).
func _road_row() -> float:
	return 12.0 if roads else 0.0


func _draw_money_clock() -> void:
	var p := _panel
	p.draw_rect(Rect2(186, 4, 108, 16), Color(0, 0, 0, 0.55))
	_text(Vector2(191, 16), GameState.money_text(int(_shown_money)), 10, Color("#90f090"))
	_text(Vector2(254, 16), GameState.clock_text(), 10, Color("#ffd27a"))
	if assist and assist.active:
		p.draw_rect(Rect2(186, 22, 34, 12), Color(0.1, 0.35, 0.45, 0.85))
		_text(Vector2(190, 31), "AUTO", 8, Color("#8ae8ff"))


func _draw_objective() -> void:
	var p := _panel
	var lines: Array = []
	match calls.state:
		CallManager.State.WAITING:
			lines = [["Esperando llamada… · Waiting for a call", Color("#9a9aa6")]]
		CallManager.State.TO_PATIENT:
			var second: Array
			if rival and rival.is_racing():
				# Race indicator: red when the rival is closer to the patient than you.
				var behind := rival.remaining_distance() < ambulance.global_position.distance_to(calls.target_position())
				second = ["%d m  ·  %s" % [_meters(calls.target_position()), rival.status_text()],
					Color("#ff5050") if behind else Color("#bbbbbb")]
			else:
				var urgent := calls.call_time_left < 15.0
				var who := (rival.status_text() + " · ") if rival else ""
				second = ["%d m  ·  %s%ds" % [_meters(calls.target_position()), who, int(calls.call_time_left)],
					Color("#ff5050") if urgent else Color("#bbbbbb")]
			lines = [["→ Paciente: " + calls.address, Color("#ff8a96")], second]
		CallManager.State.TO_HOSPITAL:
			lines = [
				["→ " + _short(calls.hospital.name, 34), Color("#8ad8ff")],
				["%d m  ·  %s" % [_meters(calls.target_position()), "CRÍTICO" if calls.is_critical() else "estable"],
					Color("#ff9a40") if calls.is_critical() else Color("#bbbbbb")]]
	var h := 6.0 + lines.size() * 10.0
	var w := 186.0
	var y := _road_row()
	p.draw_rect(Rect2(4, 48 + y, w, h + (10.0 if calls.state == CallManager.State.TO_HOSPITAL else 0.0)), Color(0, 0, 0, 0.55))
	for i in lines.size():
		_text(Vector2(8, 58 + y + i * 10), lines[i][0], 8, lines[i][1])
	if calls.state == CallManager.State.TO_HOSPITAL:
		var hp := clampf(calls.patient_health / 100.0, 0.0, 1.0)
		_text(Vector2(8, 78 + y), "Paciente", 8, Color("#bbbbbb"))
		p.draw_rect(Rect2(50, 72 + y, 130, 5), Color("#222228"))
		var pulse := 0.75 + 0.25 * sin(Time.get_ticks_msec() / 120.0) if calls.is_critical() else 1.0
		p.draw_rect(Rect2(50, 72 + y, 130 * hp, 5), Color(Color("#e03a3a").lerp(Color("#3fbf5f"), hp), pulse))


func _meters(world: Vector2) -> int:
	return int(Tuning.meters(ambulance.global_position.distance_to(world)))


## Arrow on the screen edge pointing to an off-screen target.
func _draw_target_arrow() -> void:
	if rival and rival.state == Rival.State.RACING:
		_draw_edge_marker(rival.body.global_position, Color("#5a8aff"), "")
	if not calls.has_target():
		return
	var color := Color("#ff4a5a") if calls.state == CallManager.State.TO_PATIENT else Color("#5ad0ff")
	_draw_edge_marker(calls.target_position(), color, "%d m" % _meters(calls.target_position()))


## Arrow on the screen edge pointing to an off-screen world position.
func _draw_edge_marker(world: Vector2, color: Color, label: String) -> void:
	var screen := get_viewport().get_canvas_transform() * world
	var inner := Rect2(14, 14, 452, 242)
	if inner.has_point(screen):
		return
	var center := Vector2(240, 135)
	var dir := (screen - center).normalized()
	# Intersect the ray from the center with the inner rect.
	var tx := (inner.end.x - center.x) / dir.x if dir.x > 0.0 else ((inner.position.x - center.x) / dir.x if dir.x < 0.0 else INF)
	var ty := (inner.end.y - center.y) / dir.y if dir.y > 0.0 else ((inner.position.y - center.y) / dir.y if dir.y < 0.0 else INF)
	var pos := center + dir * minf(tx, ty)
	var side := dir.orthogonal()
	var pulse := 1.0 + 0.15 * sin(Time.get_ticks_msec() / 150.0)
	var tip := pos + dir * 7.0 * pulse
	_panel.draw_colored_polygon(PackedVector2Array([tip, pos - dir * 4.0 + side * 6.0, pos - dir * 4.0 - side * 6.0]), color)
	if label == "":
		return
	var lp := (pos - dir * 18.0).clamp(Vector2(4, 14), Vector2(440, 262))
	_text(lp - Vector2(12, -3), label, 8, color)


func _draw_radio() -> void:
	if _radio_t > RADIO_TIME:
		return
	var p := _panel
	var alpha := clampf((RADIO_TIME - _radio_t) * 2.0, 0.0, 1.0)
	var box := Rect2(4, 222, 472, 34)
	p.draw_rect(box, Color(0.05, 0.06, 0.08, 0.8 * alpha))
	p.draw_rect(box, Color(0.9, 0.7, 0.3, 0.6 * alpha), false, 1.0)
	_text(Vector2(9, 233), "RADIO", 8, Color(1.0, 0.8, 0.35, alpha))
	var chars := int(_radio_t * 45.0)
	_text(Vector2(42, 233), _radio_es.substr(0, chars), 8, Color(1, 1, 1, alpha), 430)
	if chars >= _radio_es.length():
		_text(Vector2(42, 247), _radio_en, 8, Color(0.6, 0.6, 0.65, alpha), 430)


func _draw_toasts() -> void:
	for i in _toasts.size():
		var t: Dictionary = _toasts[i]
		var alpha := clampf((TOAST_TIME - t.t) * 2.0, 0.0, 1.0)
		var y := 34.0 + i * 12.0 - minf(t.t, 0.2) * 10.0
		_text(Vector2(104, y), t.text, 9, Color(t.color, alpha), 290, HORIZONTAL_ALIGNMENT_CENTER)


## Minimap: background from the RoadNet (whole District, or the city around the player), then the objective,
## the rival and the player. Markers outside it are pinned to its border.
func _draw_minimap() -> void:
	var xf := nav.draw_minimap(_minimap, MINIMAP.size, ambulance.global_position)
	_draw_map_markers(_minimap, xf, Rect2(Vector2(3, 3), MINIMAP.size - Vector2(6, 6)))


## Full-screen map (M), same content as the minimap over a wider area. The HUD draws on top.
func _draw_bigmap() -> void:
	var size := _bigmap.size
	var xf := nav.draw_minimap(_bigmap, size, ambulance.global_position, map_view)
	_draw_map_markers(_bigmap, xf, Rect2(Vector2(8, 8), size - Vector2(16, 16)))
	var label := "MAPA · %.1f km  ·  PgUp/PgDn zoom · M close" % (Tuning.meters(map_view) / 1000.0)
	_bigmap.draw_string(_font, Vector2(MINIMAP.end.x - 150, 14), label, HORIZONTAL_ALIGNMENT_RIGHT, 150, 7, Color("#9a9aa6"))


## Objective, rival and player on a map canvas; markers outside `inner` are pinned to its border.
func _draw_map_markers(m: CanvasItem, xf: Transform2D, inner: Rect2) -> void:
	if calls and calls.has_target() and fmod(Time.get_ticks_msec() / 300.0, 2.0) < 1.4:
		var c := Color("#ff4a5a") if calls.state == CallManager.State.TO_PATIENT else Color("#5ad0ff")
		m.draw_circle(_pin(xf * calls.target_position(), inner), 3.0, c)
	if rival:
		_arrow(m, _pin(xf * rival.body.global_position, inner), rival.body.rotation, Color("#5a8aff"))
	_arrow(m, xf * ambulance.global_position, ambulance.rotation, Color.WHITE)


func _pin(p: Vector2, r: Rect2) -> Vector2:
	return p.clamp(r.position, r.end)


func _arrow(c: CanvasItem, at: Vector2, rot: float, color: Color) -> void:
	var f := Vector2.RIGHT.rotated(rot)
	c.draw_colored_polygon(PackedVector2Array([at + f * 4.0, at - f * 3.0 + f.orthogonal() * 3.0, at - f * 3.0 - f.orthogonal() * 3.0]), color)


func _short(s: String, n: int) -> String:
	return s if s.length() <= n else s.substr(0, n - 1) + "…"


func _on_off(v: bool) -> String:
	return "ON" if v else "off"


## Name of the road under the ambulance; "" when off-road or the road is unnamed.
func _current_road_name() -> String:
	var hit := roads.nearest_edge(ambulance.global_position)
	if hit.is_empty() or Tuning.meters(hit.point.distance_to(ambulance.global_position)) > 12.0:
		return ""
	var n = roads.edges[hit.edge_id].name
	return String(n) if n != null else ""


## Road under the ambulance (debug panel): name, class, speed limit, oneway.
func _road_text() -> String:
	var hit := roads.nearest_edge(ambulance.global_position)
	if hit.is_empty() or Tuning.meters(hit.point.distance_to(ambulance.global_position)) > 12.0:
		return "road: none"
	var e: Dictionary = roads.edges[hit.edge_id]
	var label: String = e.name if e.name != null else e["class"]
	if label.length() > 18:
		label = label.substr(0, 17) + "…"
	return "%s %s%s" % [label, ("%dkm/h " % int(e.maxspeed_kph)) if e.maxspeed_kph != null else "", "oneway" if e.oneway else "2-way"]


func _draw_debug() -> void:
	var lines := [
		"FPS %d" % Engine.get_frames_per_second(),
		"fwd %.0f  lat %.0f" % [ambulance.forward_speed, ambulance.lateral_speed],
		"perf %.2f  dmg %.1f" % [ambulance.performance(), ambulance.damage],
		"pos %.0f, %.0f" % [ambulance.global_position.x, ambulance.global_position.y],
		"traffic %d" % traffic.size(),
		"calls %d done / %d lost" % [GameState.calls_done, GameState.calls_lost],
		"call %s  next %.1fs / %dm" % [CallManager.State.keys()[calls.state], calls.debug_wait(), int(Tuning.meters(calls.debug_gap()))] if calls else "no call manager",
	]
	if roads:
		lines.append(_road_text())
	_panel.draw_rect(Rect2(330, 92, 146, 12 + lines.size() * 10), Color(0, 0, 0, 0.6))
	for i in lines.size():
		_text(Vector2(334, 103 + i * 10), lines[i], 8, Color("#a0ffa0"))
