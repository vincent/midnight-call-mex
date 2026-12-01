class_name District
extends Node2D
## Blockout district for the prototype: a 6×6 grid of city blocks, one wide avenue,
## a plaza with a fountain, and a few narrow alleys (shortcuts).
## Generated in code so the layout is quick to tweak; the vertical slice replaces it
## with a real, recognizable CDMX neighborhood.
##
## Also provides the road graph used by traffic: nodes are intersections (Vector2i grid
## coordinates), edges are the street segments between them.

const BLOCK := 160.0
const STREET := 40.0
const AVENUE := 64.0
const SIDEWALK := 6.0
const ALLEY := 18.0
const BLOCKS_X := 6
const BLOCKS_Y := 6
const AVENUE_ROW := 3                 ## Index of the horizontal street that is an avenue.
const PLAZA_BLOCK := Vector2i(2, 1)
const HOSPITAL_BLOCK := Vector2i(4, 4)
const HOSPITAL_NAME := "Hospital General del Centro"
## Real Centro Histórico street names (the blockout layout is not geographically accurate).
const V_NAMES := ["Bolívar", "Isabel la Católica", "5 de Febrero", "Pino Suárez", "Correo Mayor", "Jesús María", "Santísima"]
const H_NAMES := ["Belisario Domínguez", "Donceles", "Tacuba", "Av. Izazaga", "Regina", "San Jerónimo", "Fray Servando"]
const ALLEY_CHANCE := 0.35
const SEED := 19850919

const ASPHALT := Color("#1b1c24")
const ALLEY_COLOR := Color("#202029")
const SIDEWALK_COLOR := Color("#33333e")
const CURB := Color("#464654")
const LANE_YELLOW := Color("#8f7a2e")
const LANE_WHITE := Color("#5e5e68")
const CROSSWALK := Color("#4f4f5a")
const PLAZA_A := Color("#3a3944")
const PLAZA_B := Color("#35343f")
const SODIUM := Color(1.0, 0.6, 0.25, 0.32)
const NEON := [Color(1.0, 0.25, 0.6, 0.35), Color(0.2, 0.9, 1.0, 0.3), Color(0.4, 1.0, 0.4, 0.28), Color(1.0, 0.85, 0.2, 0.3)]
## Muted versions of CDMX facade colors (terracotta, rosa mexicano, teal, mustard…), darkened for night.
const ROOF_COLORS := [
	Color("#6e3a31"), Color("#7a4d63"), Color("#3a6060"), Color("#7d6839"),
	Color("#51566e"), Color("#634335"), Color("#475f3f"), Color("#6f625b")]

var v_start: Array[float] = []   ## x where each vertical street starts.
var v_width: Array[float] = []
var h_start: Array[float] = []   ## y where each horizontal street starts.
var h_width: Array[float] = []
var map_size := Vector2.ZERO
var block_rects: Array[Rect2] = []
var buildings: Array[Dictionary] = []   ## { rect: Rect2, color: Color, tinacos: Array[Vector2] }
var alleys: Array[Rect2] = []
var trees: Array[Vector2] = []
var plaza_rect := Rect2()
var fountain := Vector2.ZERO
var hospital_rect := Rect2()
var hospital_bay := Vector2.ZERO     ## Where the ambulance stops to deliver (street, north of the hospital).
## Places a call can come from: { street: Vector2 (stop point), patient: Vector2 (sidewalk), address: String }
var call_sites: Array[Dictionary] = []

var _block := Vector2i.ZERO

var _rng := RandomNumberGenerator.new()
var _ground: Node2D
var _roofs: Node2D


func _ready() -> void:
	_rng.seed = SEED
	_layout()
	_ground = Node2D.new()
	_ground.z_index = 0
	add_child(_ground)
	_ground.draw.connect(_draw_ground)
	_roofs = Node2D.new()
	_roofs.z_index = 5   # Above cars, so building roofs hide headlight cones.
	add_child(_roofs)
	_roofs.draw.connect(_draw_roofs)
	_build_colliders()
	_place_lights()


# --- Road graph API ---------------------------------------------------------

func node_pos(n: Vector2i) -> Vector2:
	return Vector2(v_start[n.x] + v_width[n.x] * 0.5, h_start[n.y] + h_width[n.y] * 0.5)


func neighbors_of(n: Vector2i) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for d: Vector2i in [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]:
		var m := n + d
		if m.x >= 0 and m.y >= 0 and m.x <= BLOCKS_X and m.y <= BLOCKS_Y:
			out.append(m)
	return out


func random_node(rng: RandomNumberGenerator) -> Vector2i:
	return Vector2i(rng.randi_range(0, BLOCKS_X), rng.randi_range(0, BLOCKS_Y))


func street_width(a: Vector2i, b: Vector2i) -> float:
	return h_width[a.y] if a.y == b.y else v_width[a.x]


## Distance from the street center line to the center of a lane on the right-hand side.
## Normal streets have one lane per direction; the avenue has two (lane 0 = inner, 1 = outer).
func lane_offset(a: Vector2i, b: Vector2i, lane: int) -> float:
	var w := street_width(a, b)
	if w > STREET:
		return w * (0.375 if lane == 1 else 0.125)
	return w * 0.25


## Half the width of the street crossing at intersection `at`, when travelling horizontally or vertically.
func cross_half(at: Vector2i, horizontal: bool) -> float:
	return (v_width[at.x] if horizontal else h_width[at.y]) * 0.5


## Ambulance start: on the avenue, eastbound outer lane.
func player_start() -> Vector2:
	return Vector2(v_start[1] + v_width[1] + 30.0, h_start[AVENUE_ROW] + h_width[AVENUE_ROW] * 0.625)


# --- Layout -------------------------------------------------------------------

func _layout() -> void:
	var x := 0.0
	for i in BLOCKS_X + 1:
		v_start.append(x)
		v_width.append(STREET)
		x += STREET
		if i < BLOCKS_X:
			x += BLOCK
	var y := 0.0
	for j in BLOCKS_Y + 1:
		var w := AVENUE if j == AVENUE_ROW else STREET
		h_start.append(y)
		h_width.append(w)
		y += w
		if j < BLOCKS_Y:
			y += BLOCK
	map_size = Vector2(x, y)

	for bx in BLOCKS_X:
		for by in BLOCKS_Y:
			var r := Rect2(v_start[bx] + v_width[bx], h_start[by] + h_width[by], BLOCK, BLOCK)
			block_rects.append(r)
			_block = Vector2i(bx, by)
			if _block == PLAZA_BLOCK:
				_layout_plaza(r)
			elif _block == HOSPITAL_BLOCK:
				_layout_hospital(r)
			else:
				_layout_block(r.grow(-SIDEWALK))
	_compute_call_sites()


func _layout_block(inner: Rect2) -> void:
	var parts: Array[Rect2] = [inner]
	if _rng.randf() < ALLEY_CHANCE:
		var t := _rng.randf_range(0.35, 0.65)
		if _rng.randf() < 0.5:
			var split := inner.position.x + inner.size.x * t
			parts = [
				Rect2(inner.position.x, inner.position.y, split - ALLEY * 0.5 - inner.position.x, inner.size.y),
				Rect2(split + ALLEY * 0.5, inner.position.y, inner.end.x - split - ALLEY * 0.5, inner.size.y)]
			alleys.append(Rect2(split - ALLEY * 0.5, inner.position.y - SIDEWALK, ALLEY, inner.size.y + SIDEWALK * 2.0))
		else:
			var split := inner.position.y + inner.size.y * t
			parts = [
				Rect2(inner.position.x, inner.position.y, inner.size.x, split - ALLEY * 0.5 - inner.position.y),
				Rect2(inner.position.x, split + ALLEY * 0.5, inner.size.x, inner.end.y - split - ALLEY * 0.5)]
			alleys.append(Rect2(inner.position.x - SIDEWALK, split - ALLEY * 0.5, inner.size.x + SIDEWALK * 2.0, ALLEY))
	for p in parts:
		_subdivide(p, 2)


func _subdivide(r: Rect2, depth: int) -> void:
	if depth <= 0 or (r.size.x < 50.0 and r.size.y < 50.0) or _rng.randf() < 0.2:
		_add_building(r)
		return
	if r.size.x > r.size.y:
		var s := r.size.x * _rng.randf_range(0.35, 0.65)
		_subdivide(Rect2(r.position, Vector2(s, r.size.y)), depth - 1)
		_subdivide(Rect2(r.position + Vector2(s, 0), Vector2(r.size.x - s, r.size.y)), depth - 1)
	else:
		var s := r.size.y * _rng.randf_range(0.35, 0.65)
		_subdivide(Rect2(r.position, Vector2(r.size.x, s)), depth - 1)
		_subdivide(Rect2(r.position + Vector2(0, s), Vector2(r.size.x, r.size.y - s)), depth - 1)


func _add_building(r: Rect2) -> void:
	var color: Color = ROOF_COLORS[_rng.randi() % ROOF_COLORS.size()]
	color = color.darkened(_rng.randf_range(0.3, 0.45))
	# Tinacos (rooftop water tanks) — the CDMX skyline from above.
	var tinacos: Array[Vector2] = []
	var inner := r.grow(-6.0)
	if inner.size.x > 0 and inner.size.y > 0:
		for i in _rng.randi_range(0, 2):
			tinacos.append(inner.position + Vector2(_rng.randf() * inner.size.x, _rng.randf() * inner.size.y))
	buildings.append({"rect": r, "color": color, "tinacos": tinacos, "block": _block})


func _layout_hospital(r: Rect2) -> void:
	hospital_rect = r.grow(-SIDEWALK)
	hospital_bay = Vector2(r.get_center().x, r.position.y - 10.0)
	buildings.append({"rect": hospital_rect, "color": Color("#7d8f94"), "tinacos": [], "block": _block, "hospital": true})


## Every building side that faces a street becomes a possible call address.
func _compute_call_sites() -> void:
	for b in buildings:
		if b.get("hospital", false):
			continue
		var r: Rect2 = b.rect
		var blk: Vector2i = b.block
		var inner := Rect2(v_start[blk.x] + v_width[blk.x], h_start[blk.y] + h_width[blk.y], BLOCK, BLOCK).grow(-SIDEWALK)
		var c := r.get_center()
		var curb := SIDEWALK + 10.0
		if absf(r.position.y - inner.position.y) < 0.5:
			_add_site(Vector2(c.x, inner.position.y - curb), Vector2(c.x, inner.position.y - 3.0), H_NAMES[blk.y])
		if absf(r.end.y - inner.end.y) < 0.5:
			_add_site(Vector2(c.x, inner.end.y + curb), Vector2(c.x, inner.end.y + 3.0), H_NAMES[blk.y + 1])
		if absf(r.position.x - inner.position.x) < 0.5:
			_add_site(Vector2(inner.position.x - curb, c.y), Vector2(inner.position.x - 3.0, c.y), V_NAMES[blk.x])
		if absf(r.end.x - inner.end.x) < 0.5:
			_add_site(Vector2(inner.end.x + curb, c.y), Vector2(inner.end.x + 3.0, c.y), V_NAMES[blk.x + 1])


func _add_site(street: Vector2, patient: Vector2, street_name: String) -> void:
	call_sites.append({"street": street, "patient": patient, "street_name": street_name})


func _layout_plaza(r: Rect2) -> void:
	plaza_rect = r
	fountain = r.get_center()
	for c: Vector2 in [Vector2(34, 34), Vector2(BLOCK - 34, 34), Vector2(34, BLOCK - 34), Vector2(BLOCK - 34, BLOCK - 34)]:
		trees.append(r.position + c)


# --- Physics --------------------------------------------------------------------

func _build_colliders() -> void:
	var body := StaticBody2D.new()
	body.collision_layer = 1
	body.collision_mask = 0
	add_child(body)
	for b in buildings:
		_add_rect_shape(body, b.rect)
	var t := 32.0
	_add_rect_shape(body, Rect2(-t, -t, map_size.x + t * 2.0, t))
	_add_rect_shape(body, Rect2(-t, map_size.y, map_size.x + t * 2.0, t))
	_add_rect_shape(body, Rect2(-t, 0, t, map_size.y))
	_add_rect_shape(body, Rect2(map_size.x, 0, t, map_size.y))
	_add_circle_shape(body, fountain, 18.0)
	for p in trees:
		_add_circle_shape(body, p, 4.0)


func _add_rect_shape(body: StaticBody2D, r: Rect2) -> void:
	var cs := CollisionShape2D.new()
	var s := RectangleShape2D.new()
	s.size = r.size
	cs.shape = s
	cs.position = r.get_center()
	body.add_child(cs)


func _add_circle_shape(body: StaticBody2D, at: Vector2, radius: float) -> void:
	var cs := CollisionShape2D.new()
	var s := CircleShape2D.new()
	s.radius = radius
	cs.shape = s
	cs.position = at
	body.add_child(cs)


# --- Lights ---------------------------------------------------------------------

func _place_lights() -> void:
	# Sodium streetlights at every other intersection corner, plus some mid-block.
	for i in v_start.size():
		for j in h_start.size():
			if (i + j) % 2 == 0:
				_glow(Vector2(v_start[i] + v_width[i] + 3.0, h_start[j] - 3.0), SODIUM, 56.0)
	for j in h_start.size():
		for bx in BLOCKS_X:
			if _rng.randf() < 0.5:
				_glow(Vector2(v_start[bx] + v_width[bx] + BLOCK * 0.5, h_start[j] + h_width[j] + 3.0), SODIUM, 48.0)
	# Shop neons spilling onto sidewalks.
	for b in buildings:
		if _rng.randf() < 0.2:
			var r: Rect2 = b.rect
			var side := _rng.randi() % 4
			var p := r.get_center()
			match side:
				0: p = Vector2(r.get_center().x, r.position.y - 2.0)
				1: p = Vector2(r.get_center().x, r.end.y + 2.0)
				2: p = Vector2(r.position.x - 2.0, r.get_center().y)
				3: p = Vector2(r.end.x + 2.0, r.get_center().y)
			_glow(p, NEON[_rng.randi() % NEON.size()], 22.0)
	# Dim lights in alleys, fountain glow.
	for a in alleys:
		if _rng.randf() < 0.6:
			_glow(a.get_center(), Color(1.0, 0.75, 0.45, 0.18), 26.0)
	_glow(fountain, Color(0.3, 0.8, 1.0, 0.3), 40.0)
	# Hospital: red ER sign and bright bay light.
	_glow(Vector2(hospital_rect.get_center().x, hospital_rect.position.y - 2.0), Color(1.0, 0.15, 0.2, 0.5), 40.0)
	_glow(hospital_bay, Color(0.85, 0.95, 1.0, 0.3), 50.0)


func _glow(at: Vector2, color: Color, radius: float) -> void:
	var g := Fx.make_glow(color, radius, 3)
	g.position = at
	add_child(g)


# --- Drawing --------------------------------------------------------------------

func _draw_ground() -> void:
	var g := _ground
	g.draw_rect(Rect2(Vector2(-400, -400), map_size + Vector2(800, 800)), Color("#101015"))
	g.draw_rect(Rect2(Vector2.ZERO, map_size), ASPHALT)

	# Lane markings
	for j in h_start.size():
		var y0 := h_start[j]
		var w := h_width[j]
		if j == AVENUE_ROW:
			g.draw_rect(Rect2(0, y0 + w * 0.5 - 1.5, map_size.x, 1), LANE_YELLOW)
			g.draw_rect(Rect2(0, y0 + w * 0.5 + 0.5, map_size.x, 1), LANE_YELLOW)
			_dashes(g, Vector2(0, y0 + w * 0.25), true)
			_dashes(g, Vector2(0, y0 + w * 0.75), true)
		else:
			_dashes(g, Vector2(0, y0 + w * 0.5), true, LANE_YELLOW)
	for i in v_start.size():
		_dashes(g, Vector2(v_start[i] + v_width[i] * 0.5, 0), false, LANE_YELLOW)

	# Intersections: clear markings, add crosswalks
	for i in v_start.size():
		for j in h_start.size():
			var r := Rect2(v_start[i], h_start[j], v_width[i], h_width[j])
			g.draw_rect(r, ASPHALT)
			_crosswalks(g, r)

	# Building shadows (cast to the bottom-right), then sidewalks
	for r in block_rects:
		g.draw_rect(r, SIDEWALK_COLOR)
		g.draw_rect(r, CURB, false, 1.0)
	for b in buildings:
		var r: Rect2 = b.rect
		g.draw_rect(Rect2(r.position + Vector2(3, 3), r.size), Color(0, 0, 0, 0.35))
	for a in alleys:
		g.draw_rect(a, ALLEY_COLOR)

	# Plaza paving and fountain
	var p := plaza_rect.grow(-2.0)
	var tile := 16.0
	var ix := 0
	var x := p.position.x
	while x < p.end.x:
		var iy := 0
		var y := p.position.y
		while y < p.end.y:
			var c := PLAZA_A if (ix + iy) % 2 == 0 else PLAZA_B
			g.draw_rect(Rect2(x, y, minf(tile, p.end.x - x), minf(tile, p.end.y - y)), c)
			y += tile
			iy += 1
		x += tile
		ix += 1
	g.draw_circle(fountain + Vector2(2, 2), 19.0, Color(0, 0, 0, 0.35))
	g.draw_circle(fountain, 19.0, Color("#55545e"))
	g.draw_circle(fountain, 15.0, Color("#1d3d4a"))
	g.draw_circle(fountain, 4.0, Color("#6b8a96"))

	# Hospital ambulance bay
	var bay := Rect2(hospital_bay - Vector2(26, 9), Vector2(52, 18))
	g.draw_rect(bay, Color("#8f7a2e"), false, 1.0)
	var sx := bay.position.x + 3.0
	while sx < bay.end.x - 3.0:
		g.draw_line(Vector2(sx, bay.end.y - 1), Vector2(sx + 6, bay.position.y + 1), Color("#5f5222"), 1.0)
		sx += 6.0

	# Map border curb
	g.draw_rect(Rect2(Vector2.ZERO, map_size), CURB, false, 2.0)


func _dashes(g: Node2D, from: Vector2, horizontal: bool, color := LANE_WHITE) -> void:
	var length := map_size.x if horizontal else map_size.y
	var t := 0.0
	while t < length:
		if horizontal:
			g.draw_rect(Rect2(t, from.y - 0.5, 8, 1), color)
		else:
			g.draw_rect(Rect2(from.x - 0.5, t, 1, 8), color)
		t += 16.0


func _crosswalks(g: Node2D, r: Rect2) -> void:
	var y := r.position.y + 2.0
	while y < r.end.y - 3.0:
		g.draw_rect(Rect2(r.position.x - 8, y, 6, 2), CROSSWALK)
		g.draw_rect(Rect2(r.end.x + 2, y, 6, 2), CROSSWALK)
		y += 5.0
	var x := r.position.x + 2.0
	while x < r.end.x - 3.0:
		g.draw_rect(Rect2(x, r.position.y - 8, 2, 6), CROSSWALK)
		g.draw_rect(Rect2(x, r.end.y + 2, 2, 6), CROSSWALK)
		x += 5.0


func _draw_roofs() -> void:
	var g := _roofs
	for b in buildings:
		var r: Rect2 = b.rect
		var c: Color = b.color
		g.draw_rect(r, c.darkened(0.4))                                     # wall edge
		g.draw_rect(Rect2(r.position, r.size - Vector2(2, 2)), c)            # roof
		g.draw_rect(r.grow(-2.0), c.lightened(0.07), false, 1.0)            # parapet
		for t: Vector2 in b.tinacos:
			g.draw_circle(t + Vector2(1, 1), 3.0, Color(0, 0, 0, 0.4))
			g.draw_circle(t, 3.0, Color("#16161b"))
			g.draw_circle(t + Vector2(-0.8, -0.8), 1.2, Color("#2e2e38"))
	_draw_hospital_roof(g)
	for t in trees:
		g.draw_circle(t + Vector2(2, 2), 11.0, Color(0, 0, 0, 0.35))
		g.draw_circle(t, 11.0, Color("#1c3526"))
		g.draw_circle(t + Vector2(-2, -2), 7.0, Color("#25452e"))


func _draw_hospital_roof(g: Node2D) -> void:
	var r := hospital_rect
	g.draw_rect(r, Color("#4c5659"))
	g.draw_rect(Rect2(r.position, r.size - Vector2(2, 2)), Color("#7d8f94"))
	g.draw_rect(r.grow(-3.0), Color("#93a6ab"), false, 1.0)
	# Helipad
	var h := r.get_center() + Vector2(24, 18)
	g.draw_circle(h, 20.0, Color("#5d6b6f"))
	g.draw_arc(h, 18.0, 0.0, TAU, 32, Color("#d6d0b8"), 1.0)
	g.draw_rect(Rect2(h.x - 7, h.y - 8, 2, 16), Color("#d6d0b8"))
	g.draw_rect(Rect2(h.x + 5, h.y - 8, 2, 16), Color("#d6d0b8"))
	g.draw_rect(Rect2(h.x - 5, h.y - 1, 10, 2), Color("#d6d0b8"))
	# Red cross
	var c := r.get_center() + Vector2(-34, -20)
	g.draw_rect(Rect2(c.x - 12, c.y - 4, 24, 8), Color("#c8323c"))
	g.draw_rect(Rect2(c.x - 4, c.y - 12, 8, 24), Color("#c8323c"))
	var font := ThemeDB.fallback_font
	g.draw_string(font, Vector2(r.position.x, r.position.y + 12), "URGENCIAS", HORIZONTAL_ALIGNMENT_CENTER, r.size.x, 9, Color("#ffd9d9"))
