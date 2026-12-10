extends Node
## Input map defined in code (easier to read and diff than project.godot).
## Gameplay uses only 4 inputs — steer, gas, brake, action — so a mobile port stays possible.
## Keys use physical positions, so WASD also works on AZERTY (ZQSD).

func _ready() -> void:
	_add("gas", [_key(KEY_W), _key(KEY_UP), _axis(JOY_AXIS_TRIGGER_RIGHT, 1.0), _button(JOY_BUTTON_A)])
	_add("brake", [_key(KEY_S), _key(KEY_DOWN), _axis(JOY_AXIS_TRIGGER_LEFT, 1.0), _button(JOY_BUTTON_B)])
	_add("steer_left", [_key(KEY_A), _key(KEY_LEFT), _axis(JOY_AXIS_LEFT_X, -1.0), _button(JOY_BUTTON_DPAD_LEFT)])
	_add("steer_right", [_key(KEY_D), _key(KEY_RIGHT), _axis(JOY_AXIS_LEFT_X, 1.0), _button(JOY_BUTTON_DPAD_RIGHT)])
	_add("action", [_key(KEY_SPACE), _button(JOY_BUTTON_X)])
	_add("assist_toggle", [_key(KEY_T), _button(JOY_BUTTON_RIGHT_SHOULDER)])   # steering assist (semi-auto)
	_add("toggle_map", [_letter(KEY_M), _button(JOY_BUTTON_Y)])   # the letter M, whatever the layout
	_add("zoom_in", [_key(KEY_PAGEUP)])
	_add("zoom_out", [_key(KEY_PAGEDOWN)])
	# Debug / prototype only
	_add("debug_toggle", [_key(KEY_F1)])
	_add("debug_roads", [_key(KEY_F2)])
	_add("debug_medians", [_key(KEY_F3)])   # MapSurface.medians_solid
	_add("debug_props", [_key(KEY_F4)])     # MapSurface.props_solid
	_add("reset_car", [_key(KEY_R), _button(JOY_BUTTON_BACK)])
	_add("quit", [_key(KEY_ESCAPE)])


func _add(action: StringName, events: Array) -> void:
	if not InputMap.has_action(action):
		InputMap.add_action(action, 0.2)
	for e: InputEvent in events:
		InputMap.action_add_event(action, e)


func _key(k: Key) -> InputEventKey:
	var e := InputEventKey.new()
	e.physical_keycode = k
	return e


## Key by its label (layout dependent), for mnemonic keys like M = map.
func _letter(k: Key) -> InputEventKey:
	var e := InputEventKey.new()
	e.keycode = k
	return e


func _axis(axis: JoyAxis, value: float) -> InputEventJoypadMotion:
	var e := InputEventJoypadMotion.new()
	e.axis = axis
	e.axis_value = value
	return e


func _button(b: JoyButton) -> InputEventJoypadButton:
	var e := InputEventJoypadButton.new()
	e.button_index = b
	return e
