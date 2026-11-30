class_name ChaseCamera
extends Camera2D
## Follows the ambulance with look-ahead in the direction of travel, plus impact shake.

var target: CharacterBody2D
var _shake := 0.0


func _init() -> void:
	process_callback = Camera2D.CAMERA2D_PROCESS_PHYSICS


func snap() -> void:
	global_position = target.global_position
	reset_physics_interpolation()


func add_shake(amount: float) -> void:
	_shake = minf(Tuning.shake_max, _shake + amount)


func _physics_process(delta: float) -> void:
	if target == null:
		return
	var look := (target.velocity * Tuning.cam_lookahead_time).limit_length(Tuning.cam_lookahead_max)
	var desired := target.global_position + look
	global_position = global_position.lerp(desired, 1.0 - exp(-Tuning.cam_smoothing * delta))
	_shake = move_toward(_shake, 0.0, 20.0 * delta)
	offset = Vector2(randf_range(-1, 1), randf_range(-1, 1)) * _shake
