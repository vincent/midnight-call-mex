class_name ChaseCamera
extends Camera2D
## Follows the ambulance with look-ahead in the direction of travel, plus impact shake.

var target: CharacterBody2D
var zoom_target := 1.0           ## PgUp / PgDn; eases back to 1 once the ambulance drives.
var zoom_locked := false         ## Set by the HUD while the full-screen map uses PgUp / PgDn.
var _shake := 0.0


func _init() -> void:
	process_callback = Camera2D.CAMERA2D_PROCESS_PHYSICS


func snap() -> void:
	global_position = target.global_position
	reset_physics_interpolation()


func add_shake(amount: float) -> void:
	_shake = minf(Tuning.shake_max, _shake + amount)


func _unhandled_input(event: InputEvent) -> void:
	if zoom_locked:
		return
	if event.is_action_pressed("zoom_in"):
		step_zoom(1)
	elif event.is_action_pressed("zoom_out"):
		step_zoom(-1)


## Next zoom level up (+1) or down (-1) from the current target.
func step_zoom(dir: int) -> void:
	var levels := Tuning.cam_zoom_levels
	if dir > 0:
		for z in levels:
			if z > zoom_target + 0.01:
				zoom_target = z
				return
	else:
		for i in range(levels.size() - 1, -1, -1):
			if levels[i] < zoom_target - 0.01:
				zoom_target = levels[i]
				return


func _physics_process(delta: float) -> void:
	if target == null:
		return
	# Soft reset: driving eases the zoom back to normal.
	var speed := absf((target as Ambulance).forward_speed) if target is Ambulance else target.velocity.length()
	if speed > Tuning.cam_zoom_reset_speed:
		zoom_target = move_toward(zoom_target, 1.0, Tuning.cam_zoom_reset_rate * delta)
	zoom = zoom.lerp(Vector2.ONE * zoom_target, 1.0 - exp(-Tuning.cam_zoom_smoothing * delta))
	var look := (target.velocity * Tuning.cam_lookahead_time).limit_length(Tuning.cam_lookahead_max)
	var desired := target.global_position + look
	global_position = global_position.lerp(desired, 1.0 - exp(-Tuning.cam_smoothing * delta))
	_shake = move_toward(_shake, 0.0, 20.0 * delta)
	offset = Vector2(randf_range(-1, 1), randf_range(-1, 1)) * _shake
