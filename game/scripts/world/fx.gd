class_name Fx
extends RefCounted
## Cheap night-lighting helpers: additive radial glows and spark bursts.
## Fake lights (additive sprites) instead of Light2D keep it fast on old laptops and phones.

static var _glow_tex: GradientTexture2D
static var _additive: CanvasItemMaterial


static func glow_texture() -> Texture2D:
	if _glow_tex == null:
		var g := Gradient.new()
		g.offsets = PackedFloat32Array([0.0, 0.35, 1.0])
		g.colors = PackedColorArray([Color(1, 1, 1, 1), Color(1, 1, 1, 0.45), Color(1, 1, 1, 0)])
		_glow_tex = GradientTexture2D.new()
		_glow_tex.gradient = g
		_glow_tex.width = 64
		_glow_tex.height = 64
		_glow_tex.fill = GradientTexture2D.FILL_RADIAL
		_glow_tex.fill_from = Vector2(0.5, 0.5)
		_glow_tex.fill_to = Vector2(1.0, 0.5)
	return _glow_tex


static func additive() -> CanvasItemMaterial:
	if _additive == null:
		_additive = CanvasItemMaterial.new()
		_additive.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	return _additive


## Additive glow sprite. `color.a` controls intensity.
static func make_glow(color: Color, radius: float, z: int = 3) -> Sprite2D:
	var s := Sprite2D.new()
	s.texture = glow_texture()
	s.material = additive()
	s.modulate = color
	s.scale = Vector2.ONE * radius / 32.0
	s.z_index = z
	return s


## Additive light cone, pointing +X from `origin`.
static func make_cone(origin: float, length: float, half_width: float, color: Color) -> Polygon2D:
	var cone := Polygon2D.new()
	cone.polygon = PackedVector2Array([
		Vector2(origin, -3), Vector2(origin + length, -half_width),
		Vector2(origin + length, half_width), Vector2(origin, 3)])
	var c0 := Color(color, 0.0)
	cone.vertex_colors = PackedColorArray([color, c0, c0, color])
	cone.material = additive()
	return cone


static func sparks(at: Vector2, parent: Node, amount: int = 12) -> void:
	var p := CPUParticles2D.new()
	p.one_shot = true
	p.amount = amount
	p.lifetime = 0.35
	p.explosiveness = 1.0
	p.spread = 180.0
	p.gravity = Vector2.ZERO
	p.initial_velocity_min = 40.0
	p.initial_velocity_max = 150.0
	p.damping_min = 150.0
	p.damping_max = 250.0
	p.scale_amount_min = 1.0
	p.scale_amount_max = 2.0
	p.color = Color(1.0, 0.8, 0.35)
	p.material = additive()
	p.z_index = 5
	parent.add_child(p)
	p.global_position = at
	p.emitting = true
	p.finished.connect(p.queue_free)
