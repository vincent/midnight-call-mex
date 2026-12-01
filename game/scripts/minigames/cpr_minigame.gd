class_name CprMinigame
extends CanvasLayer
## CPR rhythm mini-game. The world is paused while it runs.
## Notes scroll toward a hit line at `Tuning.cpr_bpm`; press ACTION (Space / X / click / tap) on the beat.
## Accuracy → patient health: below `cpr_fail_below` the patient is lost.

signal finished(health: float)

const LEAD_IN := 2.0        ## Seconds before the first compression (count-in).
const TRAVEL := 1.4         ## Seconds for a note to cross the lane.
const PERFECT := 0.07
const GOOD := 0.14
const WINDOW := 0.22
const RESULT_TIME := 2.2

const LANE := Rect2(196, 98, 226, 26)
const HIT_X := 220.0
const ECG_BOX := Rect2(196, 138, 226, 40)
const ECG_LEN := 160

var situation_es := ""
var situation_en := ""

var _t := 0.0
var _interval := 0.5
var _notes: Array[Dictionary] = []   ## { time, judged, score }
var _score := 0.0
var _judged := 0
var _next_tick := 0
var _feedback := ""
var _feedback_color := Color.WHITE
var _feedback_t := 0.0
var _press_anim := 0.0
var _ecg := PackedFloat32Array()
var _ecg_queue: Array[float] = []
var _ecg_t := 0.0
var _misses_in_row := 0
var _done := false
var _result_t := 0.0
var _health := 0.0
var _panel: Control
var _font: Font


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	layer = 20
	_interval = 60.0 / Tuning.cpr_bpm
	for i in Tuning.cpr_beats:
		_notes.append({"time": LEAD_IN + i * _interval, "judged": false, "score": 0.0})
	_ecg.resize(ECG_LEN)
	_font = ThemeDB.fallback_font
	_panel = Control.new()
	_panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_panel)
	_panel.draw.connect(_draw_game)


## Seconds since the mini-game started (used by the test bot).
func time() -> float:
	return _t


## Time of the next note not yet judged, or INF.
func next_note_time() -> float:
	for n in _notes:
		if not n.judged:
			return n.time
	return INF


func is_done() -> bool:
	return _done


func _input(event: InputEvent) -> void:
	var pressed: bool = event.is_action_pressed("action") \
		or (event is InputEventMouseButton and event.pressed) \
		or (event is InputEventScreenTouch and event.pressed)
	if pressed:
		press()
		get_viewport().set_input_as_handled()


func press() -> void:
	if _done:
		return
	_press_anim = 0.12
	var best := -1
	var best_dt := INF
	for i in _notes.size():
		if not _notes[i].judged:
			var dt := absf(_t - _notes[i].time)
			if dt < best_dt:
				best_dt = dt
				best = i
	if best >= 0 and best_dt <= WINDOW:
		var n := _notes[best]
		n.judged = true
		_judged += 1
		_misses_in_row = 0
		if best_dt <= PERFECT:
			n.score = 1.0
			_say("¡PERFECTO!", Color("#ffd040"))
		elif best_dt <= GOOD:
			n.score = 0.7
			_say("BIEN", Color("#70e070"))
		else:
			n.score = 0.3
			_say("A DESTIEMPO", Color("#ff9a40"))
		_score += n.score
		for v: float in [0.1, 0.15, -0.1, 1.0, -0.45, 0.1, 0.2, 0.1]:
			_ecg_queue.append(v)
		Sfx.play("beep", -6.0)
	else:
		# Pressing off-beat (mashing) costs points.
		_score -= 0.3
		_say("¡FUERA DE RITMO!", Color("#ff5050"))
		Sfx.play("miss", -8.0)


func _say(text: String, color: Color) -> void:
	_feedback = text
	_feedback_color = color
	_feedback_t = 0.6


func _process(delta: float) -> void:
	_t += delta
	_press_anim = maxf(0.0, _press_anim - delta)
	_feedback_t = maxf(0.0, _feedback_t - delta)

	# Metronome: count-in ticks, then a tick on every beat.
	var tick_time := LEAD_IN + (_next_tick - 3) * _interval
	if _next_tick < Tuning.cpr_beats + 3 and _t >= tick_time:
		Sfx.play("tick", -4.0 if _next_tick < 3 else -12.0)
		_next_tick += 1

	# Notes that passed the window without a press.
	for n in _notes:
		if not n.judged and _t - n.time > WINDOW:
			n.judged = true
			_judged += 1
			_misses_in_row += 1
			_say("¡FALTÓ!", Color("#ff5050"))

	# ECG: 60 samples per second, spikes queued by good compressions.
	_ecg_t += delta
	while _ecg_t >= 1.0 / 60.0:
		_ecg_t -= 1.0 / 60.0
		var v := 0.0
		if not _ecg_queue.is_empty():
			v = _ecg_queue.pop_front()
		elif _misses_in_row < 3:
			v = randf_range(-0.03, 0.03)
		_ecg = _ecg.slice(1)
		_ecg.append(v)

	if not _done and _judged >= _notes.size():
		_finish()
	if _done:
		_result_t += delta
		if _result_t >= RESULT_TIME:
			finished.emit(_health)
			queue_free()
	_panel.queue_redraw()


func accuracy() -> float:
	return clampf(_score / float(_notes.size()), 0.0, 1.0)


func _finish() -> void:
	_done = true
	var acc := accuracy()
	if acc < Tuning.cpr_fail_below:
		_health = 0.0
		Sfx.play("flatline", -8.0)
	else:
		_health = 25.0 + acc * 75.0
		Sfx.play("beep", -4.0)


# --- Drawing --------------------------------------------------------------------

func _text(at: Vector2, s: String, size: int, color: Color, width := -1.0, align := HORIZONTAL_ALIGNMENT_LEFT) -> void:
	_panel.draw_string(_font, at + Vector2(1, 1), s, align, width, size, Color(0, 0, 0, 0.8))
	_panel.draw_string(_font, at, s, align, width, size, color)


func _draw_game() -> void:
	var p := _panel
	p.draw_rect(Rect2(0, 0, 480, 270), Color(0, 0, 0, 0.7))
	var box := Rect2(40, 26, 400, 214)
	p.draw_rect(box, Color("#14141c"))
	p.draw_rect(box, Color("#c8323c"), false, 1.0)
	_text(Vector2(52, 42), "RCP — compresiones al ritmo", 11, Color.WHITE)
	_text(Vector2(52, 54), "CPR: press SPACE on the beat", 8, Color("#9a9aa6"))
	_text(Vector2(52, 68), situation_es, 8, Color("#ffb0b0"))
	_text(Vector2(52, 78), situation_en, 8, Color("#8a8a96"))

	_draw_patient(Vector2(118, 150))

	# Rhythm lane
	p.draw_rect(LANE, Color("#22222c"))
	p.draw_rect(LANE, Color("#3a3a48"), false, 1.0)
	var lane_len := LANE.end.x - HIT_X
	for n in _notes:
		if n.judged:
			continue
		var x: float = HIT_X + (n.time - _t) / TRAVEL * lane_len
		if x > LANE.position.x - 6 and x < LANE.end.x + 6:
			p.draw_circle(Vector2(x, LANE.get_center().y), 6.0, Color("#ff5a6a"))
			p.draw_circle(Vector2(x - 1.5, LANE.get_center().y - 1.5), 2.0, Color("#ffc0c8"))
	var ring := Color("#ffffff") if _press_anim > 0.0 else Color("#8a8a96")
	p.draw_arc(Vector2(HIT_X, LANE.get_center().y), 8.0, 0.0, TAU, 24, ring, 2.0)

	# Feedback / count-in
	if _t < LEAD_IN:
		var count := 3 - int(_t / (LEAD_IN / 3.0))
		_text(Vector2(LANE.position.x, 92), "Listos... %d" % maxi(count, 1), 10, Color.WHITE, LANE.size.x, HORIZONTAL_ALIGNMENT_CENTER)
	elif _feedback_t > 0.0:
		_text(Vector2(LANE.position.x, 92), _feedback, 10, Color(_feedback_color, minf(1.0, _feedback_t * 3.0)), LANE.size.x, HORIZONTAL_ALIGNMENT_CENTER)

	# ECG monitor
	p.draw_rect(ECG_BOX, Color("#0b140e"))
	p.draw_rect(ECG_BOX, Color("#1f3a26"), false, 1.0)
	var pts := PackedVector2Array()
	var mid := ECG_BOX.get_center().y + 6.0
	for i in ECG_LEN:
		pts.append(Vector2(ECG_BOX.position.x + 2 + i * (ECG_BOX.size.x - 4) / (ECG_LEN - 1), mid - _ecg[i] * 16.0))
	p.draw_polyline(pts, Color("#50ff80"), 1.0)

	# Progress and accuracy
	var shown := mini(_judged, _notes.size())
	_text(Vector2(196, 194), "Compresiones %d/%d" % [shown, _notes.size()], 8, Color("#bbbbbb"))
	_text(Vector2(330, 194), "Ritmo", 8, Color("#bbbbbb"))
	var acc := clampf(_score / maxf(1.0, float(_judged)), 0.0, 1.0)
	p.draw_rect(Rect2(360, 188, 62, 5), Color("#222228"))
	p.draw_rect(Rect2(360, 188, 62 * acc, 5), Color("#e03a3a").lerp(Color("#3fbf5f"), acc))

	if _done:
		p.draw_rect(box, Color(0, 0, 0, 0.55))
		var card := Rect2(box.position.x + 70, 108, box.size.x - 140, 60)
		p.draw_rect(card, Color("#101018"))
		p.draw_rect(card, Color("#3a3a48"), false, 1.0)
		var title := ""
		var sub := ""
		var color := Color.WHITE
		if _health <= 0.0:
			title = "No lo logró…"
			sub = "Didn't make it. Descanse en paz."
			color = Color("#a0a0a8")
		elif _health < Tuning.critical_below:
			title = "CRÍTICO — ¡al hospital, rápido!"
			sub = "Critical: get to the hospital fast"
			color = Color("#ff9a40")
		else:
			title = "ESTABLE — vámonos"
			sub = "Stable: let's go"
			color = Color("#70e070")
		_text(Vector2(box.position.x, 126), title, 13, color, box.size.x, HORIZONTAL_ALIGNMENT_CENTER)
		_text(Vector2(box.position.x, 142), sub, 8, Color("#bbbbbb"), box.size.x, HORIZONTAL_ALIGNMENT_CENTER)
		_text(Vector2(box.position.x, 158), "Ritmo %d%%" % int(accuracy() * 100.0), 8, Color("#bbbbbb"), box.size.x, HORIZONTAL_ALIGNMENT_CENTER)


## Top-down patient on the ground with the paramedic's hands on the chest.
func _draw_patient(c: Vector2) -> void:
	var p := _panel
	var squash := 3.0 if _press_anim > 0.0 else 0.0
	p.draw_rect(Rect2(c.x - 40, c.y - 62, 80, 124), Color("#24242e"))          # floor
	p.draw_rect(Rect2(c.x - 13, c.y + 18, 10, 40), Color("#2a2a36"))           # legs
	p.draw_rect(Rect2(c.x + 3, c.y + 18, 10, 40), Color("#2a2a36"))
	p.draw_rect(Rect2(c.x - 18, c.y - 26 + squash * 0.5, 36, 46 - squash), Color("#3b5c8c"))   # torso
	p.draw_rect(Rect2(c.x - 27, c.y - 22, 9, 34), Color("#3b5c8c"))            # arms
	p.draw_rect(Rect2(c.x + 18, c.y - 22, 9, 34), Color("#3b5c8c"))
	p.draw_circle(Vector2(c.x, c.y - 38), 11.0, Color("#c99a72"))              # head
	p.draw_circle(Vector2(c.x, c.y - 46), 7.0, Color("#3a2418"))               # hair (face up)
	p.draw_rect(Rect2(c.x - 5, c.y - 39, 3, 2), Color("#3a2418"))                # closed eyes
	p.draw_rect(Rect2(c.x + 2, c.y - 39, 3, 2), Color("#3a2418"))
	# Paramedic hands, interlocked, pushing down on the press
	var hy := c.y - 8 + squash
	p.draw_rect(Rect2(c.x - 7, hy - 5, 14, 10), Color("#e0b48a"))
	p.draw_rect(Rect2(c.x - 9, hy - 3, 18, 6), Color("#d8a77c"))
	p.draw_rect(Rect2(c.x - 12, hy - 14, 24, 7), Color("#e9e6df"))             # sleeves (white uniform)
