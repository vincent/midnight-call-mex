class_name Ambulance
extends CharacterBody2D
## Player ambulance with arcade top-down physics.
## Velocity is split into forward and lateral parts; "grip" kills lateral speed.
## Brake + steer at speed = drift (low grip, sharper turn) — no separate handbrake button.
## The sprite points to +X.

signal crashed(impact: float, at: Vector2)

const LENGTH := 24.0
const WIDTH := 12.0

var siren_on := false
var damage := 0.0            ## 0..100. Reduces engine power and top speed.
var drifting := false
var forward_speed := 0.0
var lateral_speed := 0.0
var input_enabled := true
var skid_layer: SkidMarks

var _throttle := 0.0
var _brake := 0.0
var _flash := 0.0
var _crash_cooldown := 0.0
var _last_wheels: Array = [null, null]
var _contacts := {}   ## "collider_id:shape" -> seconds left before a touch counts as a new hit
var _engine: AudioStreamPlayer
var _siren: AudioStreamPlayer
var _siren_glows: Array[Sprite2D] = []
var _brake_glows: Array[Sprite2D] = []


func _ready() -> void:
	motion_mode = CharacterBody2D.MOTION_MODE_FLOATING
	collision_layer = 2
	collision_mask = 1 | 4 | 8   # world, traffic, rivals (M3)
	z_index = 2

	var cs := CollisionShape2D.new()
	var shape := RectangleShape2D.new()
	shape.size = Vector2(LENGTH, WIDTH)
	cs.shape = shape
	add_child(cs)

	var cone := Fx.make_cone(LENGTH * 0.5, 85.0, 34.0, Color(1.0, 0.93, 0.7, 0.55))
	cone.z_index = -1
	add_child(cone)
	for y: float in [-2.5, 2.5]:
		var g := Fx.make_glow(Color(0, 0, 0, 0), 30.0, 2)
		g.position = Vector2(3, y)
		add_child(g)
		_siren_glows.append(g)
	for y: float in [-4.0, 4.0]:
		var g := Fx.make_glow(Color(1, 0.1, 0.1, 0.1), 9.0, 1)
		g.position = Vector2(-LENGTH * 0.5, y)
		add_child(g)
		_brake_glows.append(g)

	_engine = AudioStreamPlayer.new()
	_engine.stream = Sfx.stream("engine")
	_engine.volume_db = -18.0
	add_child(_engine)
	_engine.play()
	_siren = AudioStreamPlayer.new()
	_siren.stream = Sfx.stream("siren")
	_siren.volume_db = -12.0
	add_child(_siren)


func performance() -> float:
	return 1.0 - (damage / 100.0) * Tuning.max_damage_perf_loss


func set_siren(on: bool) -> void:
	siren_on = on
	if on:
		_siren.play()
	else:
		_siren.stop()


func reset_to(pos: Vector2, rot := 0.0) -> void:
	global_position = pos
	rotation = rot
	velocity = Vector2.ZERO
	_last_wheels = [null, null]
	reset_physics_interpolation()


func _unhandled_input(event: InputEvent) -> void:
	if input_enabled and event.is_action_pressed("action"):
		set_siren(not siren_on)


func _physics_process(delta: float) -> void:
	var t := Tuning
	var steer := 0.0
	_throttle = 0.0
	_brake = 0.0
	if input_enabled:
		_throttle = Input.get_action_strength("gas")
		_brake = Input.get_action_strength("brake")
		steer = Input.get_axis("steer_left", "steer_right")

	var perf := performance()
	var fwd := transform.x
	var right := transform.y
	var v_f := velocity.dot(fwd)
	var v_r := velocity.dot(right)

	# Drift: brake + steer above a speed. Once drifting, it holds down to a lower speed.
	var min_drift := t.drift_min_speed * (0.6 if drifting else 1.0)
	drifting = _brake > 0.3 and absf(steer) > 0.3 and v_f > min_drift

	# Longitudinal
	var accel := _throttle * t.engine_accel * perf
	if _brake > 0.0:
		if drifting:
			accel -= _brake * t.drift_brake_decel
		elif v_f > 5.0:
			accel -= _brake * t.brake_decel
		else:
			accel -= _brake * t.reverse_accel
	v_f += accel * delta
	v_f -= v_f * t.rolling_drag * delta
	if _throttle == 0.0 and _brake == 0.0:
		v_f = move_toward(v_f, 0.0, t.coast_decel * delta)
	v_f = clampf(v_f, -t.max_reverse_speed, t.max_speed * perf)

	# Steering: none when stopped, full at turn_full_speed, reduced at top speed.
	var speed_factor := clampf(absf(v_f) / t.turn_full_speed, 0.0, 1.0)
	var high := clampf(absf(v_f) / t.max_speed, 0.0, 1.0)
	var turn := steer * t.turn_rate * speed_factor * lerpf(1.0, t.high_speed_turn_mult, high)
	if v_f < 0.0:
		turn = -turn
	if drifting:
		turn *= t.drift_turn_mult

	# Rotate the body; velocity stays in world space, so a lateral component appears.
	velocity = fwd * v_f + right * v_r
	rotation += turn * delta
	fwd = transform.x
	right = transform.y
	v_f = velocity.dot(fwd)
	v_r = velocity.dot(right) * exp(-(t.drift_grip if drifting else t.grip) * delta)
	velocity = fwd * v_f + right * v_r
	forward_speed = v_f
	lateral_speed = v_r

	var pre := velocity
	move_and_slide()
	_handle_collisions(pre)
	_update_skids()
	_crash_cooldown -= delta
	_engine.pitch_scale = 0.7 + absf(forward_speed) / t.max_speed * 1.5 + _throttle * 0.1


## Effects (damage, sound, sparks, shake) fire only on a *new* contact, or a very hard hit.
## Staying pressed against something is a smooth push, not a stream of crashes.
func _handle_collisions(pre: Vector2) -> void:
	var worst := 0.0
	var at := global_position
	for key: String in _contacts.keys():
		_contacts[key] -= get_physics_process_delta_time()
		if _contacts[key] <= 0.0:
			_contacts.erase(key)
	for i in get_slide_collision_count():
		var c := get_slide_collision(i)
		var n := c.get_normal()
		var other := c.get_collider()
		var key := "%d:%d" % [c.get_collider_id(), c.get_collider_shape_index()]
		var recent := _contacts.has(key)
		_contacts[key] = Tuning.contact_memory
		var impact := maxf(0.0, -pre.dot(n))
		if other is TrafficCar:
			var car := other as TrafficCar
			var m1 := Tuning.ambulance_mass
			var m2 := car.mass
			var v1n := pre.dot(-n)                        # my speed into the car
			var v2n := car.current_velocity().dot(-n)     # its speed away from me
			impact = maxf(0.0, v1n - v2n)                 # closing speed
			if (not recent and impact > Tuning.min_hit_impact) or impact > Tuning.hard_hit_impact:
				# Hit: 1D collision along the normal, with masses and restitution.
				var dv := (1.0 + Tuning.car_restitution) * impact
				velocity = pre + n * dv * m2 / (m1 + m2)
				car.hit(-n * dv * m1 / (m1 + m2) * Tuning.ram_push, c.get_position())
			else:
				# Push: both move together at the shared (momentum-conserving) speed.
				var v_common := (m1 * v1n + m2 * v2n) / (m1 + m2)
				velocity = pre + n * (v1n - v_common)
				car.push(-n * v_common * 1.03)
				impact = 0.0
		else:
			# Godot doesn't cancel velocity on near head-on hits (no slide), so speed would
			# keep building against the wall and register a fresh crash every frame.
			var into := velocity.dot(n)
			if into < 0.0:
				velocity -= n * into
			if not recent or impact > Tuning.hard_hit_impact:
				if impact > Tuning.wall_bounce_min_impact:
					velocity += n * impact * Tuning.wall_restitution
			else:
				impact = 0.0
		if impact > worst:
			worst = impact
			at = c.get_position()
	if worst > Tuning.impact_damage_threshold:
		damage = minf(100.0, damage + (worst - Tuning.impact_damage_threshold) * Tuning.damage_per_impact)
	if worst > 25.0 and _crash_cooldown <= 0.0:
		_crash_cooldown = 0.15
		crashed.emit(worst, at)
		Sfx.play("bump", linear_to_db(clampf(worst / 200.0, 0.15, 1.0)), randf_range(0.85, 1.15))
		Fx.sparks(at, get_parent(), int(clampf(worst / 10.0, 4.0, 24.0)))


func _update_skids() -> void:
	if skid_layer == null:
		return
	var skidding := drifting or absf(lateral_speed) > 45.0 or (_brake > 0.5 and forward_speed > 90.0)
	for k in 2:
		var w := to_global(Vector2(-8.0, -4.5 if k == 0 else 4.5))
		if skidding and _last_wheels[k] != null:
			skid_layer.add(_last_wheels[k], w)
		_last_wheels[k] = w if skidding else null


func _process(delta: float) -> void:
	_flash += delta
	var red_on := fmod(_flash * 4.0, 1.0) < 0.5
	_siren_glows[0].modulate = Color(1.0, 0.1, 0.15, 0.55 if red_on else 0.08) if siren_on else Color(0, 0, 0, 0)
	_siren_glows[1].modulate = Color(0.15, 0.35, 1.0, 0.08 if red_on else 0.6) if siren_on else Color(0, 0, 0, 0)
	for g in _brake_glows:
		g.modulate.a = 0.12 + 0.45 * _brake
	queue_redraw()


func _draw() -> void:
	var h := Vector2(LENGTH, WIDTH) * 0.5
	draw_rect(Rect2(-h + Vector2(1.5, 1.5), Vector2(LENGTH, WIDTH)), Color(0, 0, 0, 0.4))   # shadow
	draw_rect(Rect2(-h, Vector2(LENGTH, WIDTH)), Color("#e9e6df"))                       # box body
	draw_rect(Rect2(7, -5, 5, 10), Color("#d3cfc6"))                                    # cab hood
	draw_rect(Rect2(5, -5, 2, 10), Color("#24334d"))                                    # windshield
	draw_rect(Rect2(-12, -6, 17, 1), Color("#c8323c"))                                  # side stripes
	draw_rect(Rect2(-12, 5, 17, 1), Color("#c8323c"))
	draw_rect(Rect2(-7, -1, 6, 2), Color("#c8323c"))                                    # roof cross
	draw_rect(Rect2(-5, -3, 2, 6), Color("#c8323c"))
	# Light bar
	var red_on := fmod(_flash * 4.0, 1.0) < 0.5
	var red := Color("#ff3040") if siren_on and red_on else Color("#6a1c22")
	var blue := Color("#4070ff") if siren_on and not red_on else Color("#1c2a6a")
	draw_rect(Rect2(2, -5, 2, 5), red)
	draw_rect(Rect2(2, 0, 2, 5), blue)
	# Lights
	draw_rect(Rect2(11, -5, 1, 2), Color("#fff3c0"))
	draw_rect(Rect2(11, 3, 1, 2), Color("#fff3c0"))
	var tail := Color("#ff4040") if _brake > 0.1 else Color("#8a1a1a")
	draw_rect(Rect2(-12, -5, 1, 2), tail)
	draw_rect(Rect2(-12, 3, 1, 2), tail)
	# Damage: dents and dirt appear as damage grows
	if damage > 25.0:
		draw_rect(Rect2(-9, -6, 3, 1), Color("#6b6b6b"))
	if damage > 50.0:
		draw_rect(Rect2(8, 4, 3, 2), Color("#55524c"))
		draw_rect(Rect2(-3, 4, 2, 2), Color("#55524c"))
	if damage > 75.0:
		draw_rect(Rect2(-11, -3, 2, 3), Color("#3d3b37"))
		draw_rect(Rect2(9, -5, 2, 2), Color("#3d3b37"))
