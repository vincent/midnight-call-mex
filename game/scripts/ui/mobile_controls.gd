class_name MobileControls
extends CanvasLayer
## On-screen virtual joystick (bottom-left) and QTA action button (bottom-right).
## Only activates when a touchscreen is detected; completely invisible on desktop.
## Drives the same InputMap actions as keyboard/gamepad so game logic is untouched:
##   joystick X  →  steer_left / steer_right
##   joystick Y  →  gas (up) / brake (down)
##   QTA button  →  action  (siren / CPR)

# --- Layout constants (viewport pixels, base res 480×270) ---
const JOY_HINT  := Vector2(50.0, 225.0)  ## Resting indicator position (not touching).
const JOY_R     := 32.0                  ## Ring radius.
const JOY_DEAD  := 5.0                   ## Deadzone radius before axis activates.
const KNOB_R    := 11.0                  ## Knob circle radius.

const QTA_POS   := Vector2(440.0, 232.0) ## Fixed position, bottom-right.
const QTA_R     := 20.0                  ## Button circle radius.
const QTA_TOUCH_R := QTA_R * 1.8        ## Generous touch target.

const AUTO_POS  := Vector2(440.0, 190.0) ## Steering-assist toggle, above the QTA button.
const AUTO_R    := 14.0
const AUTO_TOUCH_R := AUTO_R * 2.0

const STEER_T  := 0.28
const DRIVE_T  := 0.28

# --- Touch state ---
var _joy_idx    := -1       ## Active touch finger index for the joystick.
var _joy_start  := Vector2.ZERO
var _joy_cur    := Vector2.ZERO

var _qta_idx    := -1
var _auto_idx   := -1
var assist: Assist       ## Set by main: lights the AUTO button while the assist is on.

# --- Action state (avoid redundant action_press/release calls) ---
var _held: Dictionary = {}

var _canvas: Control


func _ready() -> void:
    layer = 15   # above Hud (layer 10)
    if not DisplayServer.is_touchscreen_available():
        return
    _canvas = Control.new()
    _canvas.set_anchors_preset(Control.PRESET_FULL_RECT)
    _canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
    add_child(_canvas)
    _canvas.draw.connect(_draw)


func _exit_tree() -> void:
    # Release any held actions so the ambulance doesn't get stuck.
    for a: StringName in _held:
        if _held[a]:
            Input.action_release(a)


func _input(event: InputEvent) -> void:
    if _canvas == null:
        return
    if event is InputEventScreenTouch:
        _on_touch(event as InputEventScreenTouch)
    elif event is InputEventScreenDrag:
        _on_drag(event as InputEventScreenDrag)


func _on_touch(e: InputEventScreenTouch) -> void:
    if e.pressed:
        var p := e.position
        if _joy_idx < 0 and _joy_zone(p):
            _joy_idx   = e.index
            _joy_start = p
            _joy_cur   = p
            get_viewport().set_input_as_handled()
        elif _qta_idx < 0 and p.distance_to(QTA_POS) <= QTA_TOUCH_R:
            _qta_idx = e.index
            _press("action", true)
            get_viewport().set_input_as_handled()
        elif _auto_idx < 0 and p.distance_to(AUTO_POS) <= AUTO_TOUCH_R:
            _auto_idx = e.index
            _press("assist_toggle", true)
            get_viewport().set_input_as_handled()
    else:
        if e.index == _auto_idx:
            _auto_idx = -1
            _press("assist_toggle", false)
        elif e.index == _joy_idx:
            _joy_idx = -1
            _apply_joy(Vector2.ZERO)
        elif e.index == _qta_idx:
            _qta_idx = -1
            _press("action", false)
    _canvas.queue_redraw()


func _on_drag(e: InputEventScreenDrag) -> void:
    if e.index != _joy_idx:
        return
    _joy_cur = e.position
    var raw := (_joy_cur - _joy_start).limit_length(JOY_R)
    var axis := raw / JOY_R if raw.length() > JOY_DEAD else Vector2.ZERO
    _apply_joy(axis)
    _canvas.queue_redraw()
    get_viewport().set_input_as_handled()


## Bottom-left region of the viewport: left ~40 %, bottom ~45 %.
func _joy_zone(p: Vector2) -> bool:
    var vp := get_viewport().get_visible_rect().size
    return p.x < vp.x * 0.40 and p.y > vp.y * 0.55


func _apply_joy(a: Vector2) -> void:
    _press("steer_left",  a.x < -STEER_T)
    _press("steer_right", a.x >  STEER_T)
    _press("gas",   a.y < -DRIVE_T)
    _press("brake", a.y >  DRIVE_T)


func _press(action: StringName, on: bool) -> void:
    if _held.get(action, false) == on:
        return
    _held[action] = on
    if on:
        Input.action_press(action)
    else:
        Input.action_release(action)


func _draw() -> void:
    # ---- Joystick ----
    var base := _joy_start if _joy_idx >= 0 else JOY_HINT
    # Outer ring (more visible while active)
    var ring_a := 0.40 if _joy_idx >= 0 else 0.18
    _canvas.draw_arc(base, JOY_R, 0.0, TAU, 40, Color(1.0, 1.0, 1.0, ring_a), 1.5)

    # Axis guide crosses when active
    if _joy_idx >= 0:
        var cr := Color(1.0, 1.0, 1.0, 0.12)
        _canvas.draw_line(base - Vector2(JOY_R, 0), base + Vector2(JOY_R, 0), cr, 1.0)
        _canvas.draw_line(base - Vector2(0, JOY_R), base + Vector2(0, JOY_R), cr, 1.0)

    # Knob
    var knob := base
    if _joy_idx >= 0:
        knob = _joy_start + (_joy_cur - _joy_start).limit_length(JOY_R)
    var knob_a := 0.60 if _joy_idx >= 0 else 0.22
    _canvas.draw_circle(knob, KNOB_R, Color(1.0, 1.0, 1.0, knob_a))

    # ---- AUTO (steering assist) button ----
    var auto_on := assist != null and assist.active
    _canvas.draw_circle(AUTO_POS, AUTO_R,
        Color(0.2, 0.65, 0.85, 0.75) if auto_on else Color(0.2, 0.2, 0.25, 0.45))
    _canvas.draw_arc(AUTO_POS, AUTO_R, 0.0, TAU, 28,
        Color(1.0, 1.0, 1.0, 0.7 if auto_on else 0.28), 1.0)
    _canvas.draw_string(ThemeDB.fallback_font, AUTO_POS + Vector2(-10.0, 3.0), "AUTO",
        HORIZONTAL_ALIGNMENT_LEFT, -1, 7, Color(1.0, 1.0, 1.0, 0.95 if auto_on else 0.7))

    # ---- QTA button ----
    var active := _qta_idx >= 0
    _canvas.draw_circle(QTA_POS, QTA_R,
        Color(0.95, 0.30, 0.20, 0.72 if active else 0.45))
    _canvas.draw_arc(QTA_POS, QTA_R, 0.0, TAU, 32,
        Color(1.0, 1.0, 1.0, 0.55 if active else 0.28), 1.0)
    var font := ThemeDB.fallback_font
    _canvas.draw_string(font, QTA_POS + Vector2(-11.0, 4.0), "QTA",
        HORIZONTAL_ALIGNMENT_LEFT, -1, 9,
        Color(1.0, 1.0, 1.0, 0.95 if active else 0.75))


## Redraws the buttons (the AUTO button follows the assist state).
func refresh() -> void:
    if _canvas:
        _canvas.queue_redraw()
