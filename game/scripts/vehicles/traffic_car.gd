class_name TrafficCar
extends CharacterBody2D
## Lane-following traffic on the world's RoadNet (District grid or city RoadGraph).
## Drives on the right, picks a random turn at each intersection, stops when something is ahead,
## honks and nudges forward when blocked too long, and reacts (badly) to the siren.
## On a big map (RoadNet.traffic_radius), cars that fall too far behind the player reappear around them.

enum Kind { CAR, TAXI, MICROBUS }
enum Reaction { NONE, YIELD, FREEZE, IGNORE }

const JUNCTION_LOOKAHEAD := 44.0   ## Start checking this close (px) to the end of the lane.
const JUNCTION_RADIUS := 32.0      ## Cars within this of the junction point count as inside.
const JUNCTION_MAX_INSIDE := 2     ## At this many, wait outside.
const JUNCTION_PATIENCE := 5.0

const CAR_COLORS := [Color("#7a2b35"), Color("#2c4a72"), Color("#bdb7a6"), Color("#3a3a43"), Color("#5f7035"), Color("#8a6a2a")]

var kind := Kind.CAR
var nav: RoadNet
var cruise_speed := 70.0
var mass := 1.0
var speed := 0.0
var reaction := Reaction.NONE
var parked := false   ## Test helper: stays put (still reacts to being hit).

var _key := {}          ## Current lane key (see RoadNet).
var _lane := 0
var _dir := Vector2.RIGHT   ## Direction of the current waypoint segment.
var _prev := Vector2.ZERO   ## Previous waypoint (start of the current segment).
var _offset := 10.0
var _waypoints: Array[Vector2] = []
var _respawn_wait := 0.0
var _rng := RandomNumberGenerator.new()
var _pull := 0.0
var _siren_timer := 0.0
var _blocked_time := 0.0
var _ignore_block := 0.0
var _stuck_time := 0.0
var _bump_vel := Vector2.ZERO
var _bump_spin := 0.0
var _bump_time := 0.0
var _honk_cooldown := 0.0
var _overtake := 0.0
var _ghost := 0.0      ## Seconds left passing through other traffic (breaks gridlock).
var _jams := 0         ## Consecutive honk-and-nudge attempts that did not clear the block.
var _color := Color.WHITE
var _size := Vector2(18, 10)
var _ahead: ShapeCast2D
var _junction_wait := 0.0   ## Seconds held back from a crowded junction.
var _junction_free := 0.0   ## Seconds left of going in regardless.


## Place the car on lane key `key` (see RoadNet), `along` = 0..1 of the way, before adding it to the tree.
func setup(n: RoadNet, key: Dictionary, along: float, lane: int) -> void:
	nav = n
	_lane = lane
	_key = key
	var path := nav.lane_path(key, lane)
	_offset = path.offset
	var pts: PackedVector2Array = path.points
	var total := 0.0
	for i in pts.size() - 1:
		total += pts[i].distance_to(pts[i + 1])
	var left := clampf(along, 0.0, 1.0) * total
	var i := 0
	while i < pts.size() - 2 and left > pts[i].distance_to(pts[i + 1]):
		left -= pts[i].distance_to(pts[i + 1])
		i += 1
	_dir = (pts[i + 1] - pts[i]).normalized() if pts.size() > 1 else Vector2.RIGHT
	position = pts[i] + _dir * left
	_prev = position
	_waypoints.clear()
	for k in range(i + 1, pts.size()):
		_waypoints.append(pts[k])
	rotation = _dir.angle()


func _ready() -> void:
	_rng.randomize()
	motion_mode = CharacterBody2D.MOTION_MODE_FLOATING
	add_to_group("traffic_cars")
	collision_layer = 4
	collision_mask = 1 | 2 | 4 | 8
	z_index = 2
	match kind:
		Kind.MICROBUS:
			_size = Vector2(28, 12)
			_color = Color("#3f8a57")
			cruise_speed = Tuning.traffic_speed * 0.85
			mass = Tuning.microbus_mass
		Kind.TAXI:
			_color = Color("#e6e1d8")
			cruise_speed = Tuning.traffic_speed * 1.15
			mass = Tuning.car_mass
		_:
			_color = CAR_COLORS[randi() % CAR_COLORS.size()]
			cruise_speed = Tuning.traffic_speed
			mass = Tuning.car_mass
	cruise_speed += randf_range(-Tuning.traffic_speed_variance, Tuning.traffic_speed_variance)

	var cs := CollisionShape2D.new()
	var shape := RectangleShape2D.new()
	shape.size = _size
	cs.shape = shape
	add_child(cs)

	_ahead = ShapeCast2D.new()
	var probe := RectangleShape2D.new()
	probe.size = Vector2(10, 8)
	_ahead.shape = probe
	_ahead.position = Vector2(_size.x * 0.5 + 6.0, 0)
	_ahead.target_position = Vector2(14, 0)
	_ahead.collision_mask = 2 | 4 | 8
	add_child(_ahead)

	var cone := Fx.make_cone(_size.x * 0.5, 55.0, 22.0, Color(1.0, 0.92, 0.7, 0.3))
	cone.z_index = -1
	add_child(cone)


## A real hit: `velocity_change` is added to the car, `at` is the world contact point.
## Off-center hits spin the car (torque = contact offset × impulse).
func hit(velocity_change: Vector2, at: Vector2) -> void:
	_bump_vel = (_bump_vel + velocity_change).limit_length(260.0)
	var r := at - global_position
	_bump_spin = clampf(_bump_spin + r.cross(velocity_change) * Tuning.spin_per_hit, -4.0, 4.0)
	_bump_time = 0.7
	speed = 0.0
	_honk(0.5)


## Being pushed by the ambulance in sustained contact: carried along, no spin, no effects.
func push(carry_velocity: Vector2) -> void:
	_bump_vel = carry_velocity
	_bump_time = maxf(_bump_time, 0.25)
	speed = 0.0


func current_velocity() -> Vector2:
	return _bump_vel if (_bump_time > 0.0 or _bump_vel.length() > 12.0) else velocity


func _physics_process(delta: float) -> void:
	_honk_cooldown -= delta
	# Knocked: slide until friction stops it (no snapping to a dead stop).
	if _bump_time > 0.0 or _bump_vel.length() > 12.0:
		_bump_time -= delta
		var col := move_and_collide(_bump_vel * delta)
		if col:
			if col.get_collider() is Ambulance:
				_bump_vel = _bump_vel.slide(col.get_normal())   # no ping-pong with the ambulance
			else:
				_bump_vel = _bump_vel.bounce(col.get_normal()) * 0.3
		_bump_vel = _bump_vel.move_toward(Vector2.ZERO, Tuning.traffic_slide_friction * delta)
		rotation += _bump_spin * delta
		_bump_spin = move_toward(_bump_spin, 0.0, 8.0 * delta)
		if _bump_time <= 0.0 and _bump_vel.length() <= 12.0:
			_bump_vel = Vector2.ZERO
			_bump_spin = 0.0
		return

	if _respawn_wait > 0.0:   # a respawn failed: retry a bit later
		_respawn_wait -= delta
		if _respawn_wait <= 0.0:
			_respawn()
		return
	if GameState.player and nav.traffic_radius < INF and _far_from_player(nav.traffic_radius):
		_respawn()
		return
	_update_siren(delta)
	if _waypoints.is_empty() and not _next_segment():
		return
	var target := _waypoints[0] + _dir.rotated(PI / 2.0) * _pull
	var to_t := target - position
	# Reached, or already past it (e.g. after being shoved)?
	if to_t.length() < maxf(speed * delta, 1.0) + 1.5 or to_t.dot(_dir) < -2.0:
		_prev = _waypoints.pop_front()
		if _waypoints.is_empty():
			_next_segment()
		_update_dir()
		return

	var target_speed := cruise_speed
	if parked:
		target_speed = 0.0
	if reaction == Reaction.YIELD:
		target_speed *= 0.3
	elif reaction == Reaction.FREEZE:
		target_speed = 0.0
	var blocked := _ahead.is_colliding() and _ignore_block <= 0.0
	_ignore_block = maxf(0.0, _ignore_block - delta)
	_overtake = maxf(0.0, _overtake - delta)
	if _ghost > 0.0:
		_ghost -= delta
		if _ghost <= 0.0:
			collision_mask = 1 | 2 | 4 | 8
	if not blocked and _junction_crowded(delta):
		target_speed = 0.0
	if blocked:
		target_speed = 0.0
		_blocked_time += delta
		if _blocked_time > Tuning.honk_after_blocked:
			_blocked_time = 0.0
			_honk(1.0)
			if _blocked_by_player():
				_overtake = 2.5        # go around through the opposite lane
				_ignore_block = 2.5
			else:
				_ignore_block = 0.7    # CDMX rules: honk, then go anyway
				_jams += 1
				if _jams >= 2:
					# Gridlock with other cars: drive through them for a moment.
					_jams = 0
					_ghost = 1.2
					_ignore_block = 1.2
					collision_mask = 1 | 2 | 8
	else:
		_blocked_time = 0.0
		if speed > 20.0:
			_jams = 0

	speed = move_toward(speed, target_speed, 140.0 * delta)
	var dir := to_t.normalized()
	rotation = rotate_toward(rotation, dir.angle(), 8.0 * delta)
	velocity = dir * speed
	move_and_slide()   # slide along obstacles instead of stopping dead
	var hit := get_slide_collision_count() > 0
	if hit or (speed < 5.0 and reaction != Reaction.FREEZE):
		_stuck_time += delta
	else:
		_stuck_time = 0.0
	if _stuck_time > 8.0 and _far_from_player(nav.traffic_respawn_min):
		_respawn()


## Append the next lane's waypoints (random turn). False at a dead end (the car is moved elsewhere).
func _next_segment() -> bool:
	var key := nav.next_lane(_key)
	if key.is_empty():
		_respawn()
		return false
	_key = key
	var path := nav.lane_path(key, _lane)
	_offset = path.offset
	for p: Vector2 in path.points:
		var last := _waypoints[-1] if not _waypoints.is_empty() else _prev
		if p.distance_to(last) > 1.5:
			_waypoints.append(p)
	if _waypoints.is_empty():
		_respawn()
		return false
	return true


func _update_dir() -> void:
	if not _waypoints.is_empty() and _waypoints[0].distance_to(_prev) > 0.01:
		_dir = (_waypoints[0] - _prev).normalized()


func _update_siren(delta: float) -> void:
	var in_range := false
	for a: Ambulance in get_tree().get_nodes_in_group("ambulances"):
		if a.siren_on and position.distance_to(a.global_position) < Tuning.siren_radius:
			in_range = true
			break
	if in_range:
		_siren_timer = 2.0
		if reaction == Reaction.NONE:
			var r := randf()
			var yield_chance := Tuning.siren_yield_chance * (0.5 if kind == Kind.MICROBUS else 1.0)
			if r < yield_chance:
				reaction = Reaction.YIELD
			elif r < yield_chance + Tuning.siren_freeze_chance:
				reaction = Reaction.FREEZE
			else:
				reaction = Reaction.IGNORE
	else:
		_siren_timer -= delta
		if _siren_timer <= 0.0:
			reaction = Reaction.NONE
	var pull_target := 0.0
	if _overtake > 0.0:
		pull_target = -_offset * 2.0
	elif reaction == Reaction.YIELD:
		pull_target = 9.0
	_pull = move_toward(_pull, pull_target, 40.0 * delta)


func _blocked_by_player() -> bool:
	for i in _ahead.get_collision_count():
		if _ahead.get_collider(i) is Ambulance:   # player or rival
			return true
	return false


func _far_from_player(dist: float) -> bool:
	return GameState.player == null or position.distance_to(GameState.player.global_position) > dist


## Move to a random lane out of the player's sight (and, on a big map, within the traffic bubble).
func _respawn() -> void:
	var near: Vector2 = GameState.player.global_position if GameState.player else position
	var max_d := nav.traffic_radius * 0.9 if nav.traffic_radius < INF else INF
	var key := nav.random_lane(_rng, near, nav.traffic_respawn_min, max_d)
	if key.is_empty():
		_respawn_wait = 0.5   # try again soon
		return
	setup(nav, key, key.get("along", 0.5), _lane)
	_respawn_wait = 0.0
	speed = 0.0
	_stuck_time = 0.0
	_ghost = 0.0
	collision_mask = 1 | 2 | 4 | 8
	reaction = Reaction.NONE
	reset_physics_interpolation()


func _honk(chance: float) -> void:
	if _honk_cooldown > 0.0 or randf() > chance or GameState.player == null:
		return
	var d := position.distance_to(GameState.player.global_position)
	if d < 260.0:
		_honk_cooldown = 3.0
		Sfx.play("horn", linear_to_db(clampf(1.0 - d / 260.0, 0.05, 1.0)) - 6.0, randf_range(0.9, 1.1))


func _draw() -> void:
	var h := _size * 0.5
	draw_rect(Rect2(-h + Vector2(1.5, 1.5), _size), Color(0, 0, 0, 0.4))
	draw_rect(Rect2(-h, _size), _color)
	match kind:
		Kind.TAXI:   # CDMX pink-and-white taxi
			draw_rect(Rect2(h.x - 5, -h.y, 5, _size.y), Color("#d6407a"))
			draw_rect(Rect2(-h.x, -h.y, 3, _size.y), Color("#d6407a"))
			draw_rect(Rect2(-1, -2, 2, 4), Color("#f2e9a0"))
		Kind.MICROBUS:
			draw_rect(Rect2(-h.x + 1, -h.y + 1, _size.x - 6, _size.y - 2), Color("#d8d4c8"))
			for i in 4:
				draw_rect(Rect2(-h.x + 3 + i * 5, -h.y, 3, 1), Color("#1d2433"))
				draw_rect(Rect2(-h.x + 3 + i * 5, h.y - 1, 3, 1), Color("#1d2433"))
	draw_rect(Rect2(h.x - 7, -h.y + 1, 2, _size.y - 2), Color("#1d2433"))   # windshield
	draw_rect(Rect2(-h.x + 3, -h.y + 1, 2, _size.y - 2), Color("#1d2433"))  # rear window
	draw_rect(Rect2(h.x - 1, -h.y + 1, 1, 2), Color("#fff3c0"))
	draw_rect(Rect2(h.x - 1, h.y - 3, 1, 2), Color("#fff3c0"))
	draw_rect(Rect2(-h.x, -h.y + 1, 1, 2), Color("#a01c1c"))
	draw_rect(Rect2(-h.x, h.y - 3, 1, 2), Color("#a01c1c"))


## True when the car is about to enter a junction that other cars already fill: wait outside instead of
## adding to the cluster. Gives up after `JUNCTION_PATIENCE` s (then enters anyway, so nothing deadlocks).
func _junction_crowded(delta: float) -> bool:
	if _waypoints.size() != 1 or _junction_free > 0.0:
		_junction_free = maxf(0.0, _junction_free - delta)
		_junction_wait = 0.0
		return false
	var j := _waypoints[0]
	var d := position.distance_to(j)
	if d > JUNCTION_LOOKAHEAD or d < 12.0:
		_junction_wait = 0.0
		return false
	var n := 0
	for o: Node2D in get_tree().get_nodes_in_group("traffic_cars"):
		if o != self and o.position.distance_to(j) < JUNCTION_RADIUS:
			n += 1
	if n < JUNCTION_MAX_INSIDE:
		_junction_wait = 0.0
		return false
	_junction_wait += delta
	if _junction_wait > JUNCTION_PATIENCE:
		_junction_wait = 0.0
		_junction_free = 4.0
		return false
	return true
