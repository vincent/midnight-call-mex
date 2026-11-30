class_name Hud
extends CanvasLayer
## Minimal driving HUD: speed, damage, siren, controls hint. F1 toggles a tuning/debug overlay.

var ambulance: Ambulance
var traffic: Array[TrafficCar] = []
var show_debug := false

var _panel: Control
var _font: Font


func _ready() -> void:
	layer = 10
	_font = ThemeDB.fallback_font
	if _font is FontFile:
		_font = (_font as FontFile).duplicate()
		(_font as FontFile).antialiasing = TextServer.FONT_ANTIALIASING_NONE
	_panel = Control.new()
	_panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_panel)
	_panel.draw.connect(_draw_hud)


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("debug_toggle"):
		show_debug = not show_debug


func _process(_delta: float) -> void:
	_panel.queue_redraw()


func _text(at: Vector2, s: String, size := 10, color := Color.WHITE) -> void:
	_panel.draw_string(_font, at + Vector2(1, 1), s, HORIZONTAL_ALIGNMENT_LEFT, -1, size, Color(0, 0, 0, 0.8))
	_panel.draw_string(_font, at, s, HORIZONTAL_ALIGNMENT_LEFT, -1, size, color)


func _draw_hud() -> void:
	if ambulance == null:
		return
	var p := _panel
	p.draw_rect(Rect2(4, 4, 96, 40), Color(0, 0, 0, 0.55))
	_text(Vector2(9, 16), "%3d km/h" % int(absf(ambulance.forward_speed) * 0.5), 11)
	# Damage bar
	_text(Vector2(9, 29), "DAMAGE", 8, Color("#bbbbbb"))
	var frac := ambulance.damage / 100.0
	p.draw_rect(Rect2(46, 23, 48, 5), Color("#222228"))
	p.draw_rect(Rect2(46, 23, 48 * frac, 5), Color("#3fbf5f").lerp(Color("#e03a3a"), frac))
	# Siren
	var flash := fmod(Time.get_ticks_msec() / 250.0, 2.0) < 1.0
	var siren_color := (Color("#ff4050") if flash else Color("#5080ff")) if ambulance.siren_on else Color("#666670")
	_text(Vector2(9, 40), "SIRENA " + ("ON" if ambulance.siren_on else "off"), 8, siren_color)
	if ambulance.drifting:
		_text(Vector2(64, 40), "DRIFT", 8, Color("#ffd040"))

	_text(Vector2(6, 265), "WASD/arrows drive · brake+steer at speed = drift · SPACE siren · R reset · F1 debug", 8, Color("#9a9aa6"))

	if show_debug:
		var lines := [
			"FPS %d" % Engine.get_frames_per_second(),
			"fwd %.0f  lat %.0f" % [ambulance.forward_speed, ambulance.lateral_speed],
			"perf %.2f  dmg %.1f" % [ambulance.performance(), ambulance.damage],
			"pos %.0f, %.0f  rot %.0f°" % [ambulance.global_position.x, ambulance.global_position.y, rad_to_deg(ambulance.rotation)],
			"traffic %d" % traffic.size(),
		]
		p.draw_rect(Rect2(330, 4, 146, 12 + lines.size() * 10), Color(0, 0, 0, 0.6))
		for i in lines.size():
			_text(Vector2(334, 15 + i * 10), lines[i], 8, Color("#a0ffa0"))
