extends Node2D
## Prototype — M1 driving sandbox + M2 call loop.
## Builds the world, the ambulance, traffic, the call manager, the camera and the HUD.
##
## World: the generated city map (res://scenes/map.tscn, child "Map") by default. Traffic, the call loop
## and the rival still need the blockout District road graph, so they only run in district mode.
##
## Command-line options (after `--`), used for automated checks:
##   --autodrive           scripted driving instead of player input
##   --quit-after=N        quit after N physics frames and print a report
##   --screenshot=PATH     save a PNG of the viewport
##   --screenshot-frame=N  when to take it (default 180)
##   --scenario=NAME       ram, ram-rival, call, call-bad, idle, preview (see AutoDriver)
##   --follow-rival        camera follows the rival ambulance
##   --district            use the procedural blockout District instead of the map (implied by --scenario)

var district: District          ## District mode only.
var map: MapStreamer            ## Map mode only.
var map_surface: MapSurface
var roads: RoadGraph            ## Map mode: road network (res://map/roads.json). F2 draws it.
var spawn := {}                 ## Map mode: { position, rotation } from MapSurface.find_spawn().
var ambulance: Ambulance
var camera: ChaseCamera
var hud: Hud
var calls: CallManager
var marker: CallMarker
var rival: Rival
var traffic: Array[TrafficCar] = []
var cli := {}


func _ready() -> void:
	_parse_cli()
	map = get_node_or_null("Map") as MapStreamer
	if map and (cli.has("district") or cli.has("scenario") or map.manifest.is_empty()):
		map.free()   # every --scenario relies on the District road graph
		map = null
	if map:
		map_surface = map.get_node("Surface") as MapSurface
		roads = map.get_node("Roads") as RoadGraph
		Tuning.px_per_m = map.px_per_m
		spawn = MapSurface.find_spawn(map, Vector2.INF, 4.0, roads)
		if not spawn.ok:
			push_warning("Map: no road cell with enough clearance found, spawning at the map center")
	else:
		district = District.new()
		add_child(district)

	var skids := SkidMarks.new()
	skids.z_index = 1
	add_child(skids)

	ambulance = Ambulance.new()
	ambulance.skid_layer = skids
	ambulance.position = _player_start()
	ambulance.rotation = spawn.get("rotation", 0.0)
	add_child(ambulance)
	GameState.player = ambulance
	if map:
		map.target = ambulance
		map_surface.track(ambulance)
	else:
		_spawn_traffic()

	camera = ChaseCamera.new()
	camera.target = ambulance
	var bounds := MapSurface.map_rect(map) if map else Rect2(Vector2.ZERO, district.map_size)
	camera.limit_left = int(bounds.position.x)
	camera.limit_top = int(bounds.position.y)
	camera.limit_right = int(bounds.end.x)
	camera.limit_bottom = int(bounds.end.y)
	add_child(camera)
	camera.snap()
	ambulance.crashed.connect(func(impact: float, _at: Vector2) -> void:
		camera.add_shake(impact * Tuning.shake_per_impact))

	if district:
		marker = CallMarker.new()
		add_child(marker)
		calls = CallManager.new()
		calls.district = district
		calls.ambulance = ambulance
		calls.marker = marker
		add_child(calls)
	if district and Tuning.rival_enabled:
		rival = Rival.new()
		rival.district = district
		rival.calls = calls
		rival.skids = skids
		add_child(rival)
		calls.rival = rival

	if cli.has("follow-rival") and rival:
		camera.target = rival.body   # debug: watch the rival

	hud = Hud.new()
	hud.ambulance = ambulance
	hud.calls = calls
	hud.rival = rival
	hud.district = district
	hud.roads = roads
	hud.traffic = traffic
	add_child(hud)

	if cli.has("autodrive") or cli.has("scenario") or cli.has("quit-after") or cli.has("screenshot"):
		var bot := AutoDriver.new()
		bot.main = self
		bot.drive = cli.has("autodrive")
		bot.scenario = cli.get("scenario", "")
		bot.quit_after = int(cli.get("quit-after", "0"))
		bot.screenshot_path = cli.get("screenshot", "")
		bot.screenshot_frame = int(cli.get("screenshot-frame", "180"))
		add_child(bot)


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("reset_car"):
		ambulance.reset_to(_player_start(), spawn.get("rotation", 0.0))
		camera.snap()
	elif event.is_action_pressed("quit"):
		get_tree().quit()


func _player_start() -> Vector2:
	return spawn.position if map else district.player_start()


func _spawn_traffic() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 42
	var tries := 0
	while traffic.size() < Tuning.traffic_count and tries < 1000:
		tries += 1
		var a := district.random_node(rng)
		var ns := district.neighbors_of(a)
		var b := ns[rng.randi() % ns.size()]
		var car := TrafficCar.new()
		var r := rng.randf()
		car.kind = TrafficCar.Kind.MICROBUS if r < 0.15 else (TrafficCar.Kind.TAXI if r < 0.45 else TrafficCar.Kind.CAR)
		car.setup(district, a, b, rng.randf_range(0.2, 0.8), rng.randi() % 2)
		var ok := car.position.distance_to(ambulance.position) > 80.0
		for other in traffic:
			if other.position.distance_to(car.position) < 36.0:
				ok = false
				break
		if ok:
			add_child(car)
			traffic.append(car)
		else:
			car.free()


func _parse_cli() -> void:
	for arg in OS.get_cmdline_user_args():
		var a := arg.trim_prefix("--")
		var eq := a.find("=")
		if eq >= 0:
			cli[a.substr(0, eq)] = a.substr(eq + 1)
		else:
			cli[a] = "true"
