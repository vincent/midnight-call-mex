extends Node2D
## Prototype — M1 driving sandbox + M2 call loop + M3 rival.
## Builds the world, the ambulance, traffic, the call manager, the rival, the camera and the HUD.
##
## World: the generated city map (res://scenes/map.tscn, child "Map") by default, or the blockout District.
## Gameplay only sees the world through `nav` (a RoadNet: MapNet on the map, DistrictNet on the District).
##
## Command-line options (after `--`), used for automated checks:
##   --autodrive           scripted driving instead of player input
##   --quit-after=N        quit after N physics frames and print a report
##   --screenshot=PATH     save a PNG of the viewport
##   --screenshot-frame=N  when to take it (default 180)
##   --scenario=NAME       ram, ram-rival, call, call-bad, idle, preview (see AutoDriver)
##   --follow-rival        camera follows the rival ambulance
##   --district            use the procedural blockout District instead of the map (implied by the ram scenarios)
##   --map                 open the full-screen map (screenshots)
##   --zoom=Z              start with camera zoom Z (screenshots)

var district: District          ## District mode only.
var map: MapStreamer            ## Map mode only.
var map_surface: MapSurface
var roads: RoadGraph            ## Map mode: road network (res://map/roads.json). F2 draws it.
var nav: RoadNet                ## Roads, lanes, call sites, hospitals, minimap of the current world.
var spawn := {}                 ## { position, rotation } of the player start.
var ambulance: Ambulance
var camera: ChaseCamera
var hud: Hud
var calls: CallManager
var marker: CallMarker
var rival: Rival
var assist: Assist
var traffic: Array[TrafficCar] = []
var cli := {}


func _ready() -> void:
	_parse_cli()
	map = get_node_or_null("Map") as MapStreamer
	if map and (cli.has("district") or String(cli.get("scenario", "")).begins_with("ram") or map.manifest.is_empty()):
		map.free()   # the ram scenarios are staged on the District's avenue
		map = null
	if map:
		map_surface = map.get_node("Surface") as MapSurface
		roads = map.get_node("Roads") as RoadGraph
		Tuning.px_per_m = map.px_per_m
		spawn = MapSurface.find_spawn(map, Vector2.INF, 4.0, roads)
		if not spawn.ok:
			push_warning("Map: no road cell with enough clearance found, spawning at the map center")
		var mn := MapNet.new()
		mn.setup(map, roads)
		nav = mn
	else:
		district = District.new()
		add_child(district)
		spawn = {"position": district.player_start(), "rotation": 0.0}
		nav = DistrictNet.new(district)
	add_child(nav)

	var skids := SkidMarks.new()
	skids.z_index = 1
	add_child(skids)

	ambulance = Ambulance.new()
	ambulance.skid_layer = skids
	ambulance.position = spawn.position
	ambulance.rotation = spawn.rotation
	add_child(ambulance)
	GameState.player = ambulance
	if map:
		map.target = ambulance
		map_surface.track(ambulance)
	_spawn_traffic()

	camera = ChaseCamera.new()
	camera.target = ambulance
	var bounds := nav.bounds()
	camera.limit_left = int(bounds.position.x)
	camera.limit_top = int(bounds.position.y)
	camera.limit_right = int(bounds.end.x)
	camera.limit_bottom = int(bounds.end.y)
	add_child(camera)
	camera.snap()
	ambulance.crashed.connect(func(impact: float, _at: Vector2) -> void:
		camera.add_shake(impact * Tuning.shake_per_impact))

	marker = CallMarker.new()
	add_child(marker)
	calls = CallManager.new()
	calls.nav = nav
	calls.ambulance = ambulance
	calls.marker = marker
	add_child(calls)
	if map:
		var zones := ServiceZones.new()
		zones.map = map
		zones.ambulance = ambulance
		zones.calls = calls
		map.add_child(zones)
	if Tuning.rival_enabled:
		rival = Rival.new()
		rival.nav = nav
		rival.calls = calls
		rival.skids = skids
		add_child(rival)
		calls.rival = rival
		if map:
			map_surface.track(rival.body)

	assist = Assist.new()
	assist.nav = nav
	assist.calls = calls
	assist.body = ambulance
	add_child(assist)

	if cli.has("follow-rival") and rival:
		camera.target = rival.body   # debug: watch the rival

	hud = Hud.new()
	hud.ambulance = ambulance
	hud.camera = camera
	hud.calls = calls
	hud.rival = rival
	hud.assist = assist
	hud.nav = nav
	hud.roads = roads
	hud.surface = map_surface
	hud.traffic = traffic
	add_child(hud)
	if cli.has("map"):
		hud.set_map_open(true)
	if cli.has("zoom"):
		camera.zoom_target = float(cli.zoom)
		camera.zoom = Vector2.ONE * camera.zoom_target

	var mobile := MobileControls.new()
	mobile.assist = assist
	assist.toggled.connect(func(_on: bool) -> void: mobile.refresh())
	add_child(mobile)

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
		ambulance.reset_to(spawn.position, spawn.rotation)
		camera.snap()
	elif event.is_action_pressed("quit"):
		get_tree().quit()


func _spawn_traffic() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 42
	var tries := 0
	var max_d := nav.traffic_radius * 0.9 if nav.traffic_radius < INF else INF
	while traffic.size() < Tuning.traffic_count and tries < 1000:
		tries += 1
		var key := nav.random_lane(rng, ambulance.position, 80.0, max_d)
		if key.is_empty():
			continue
		var car := TrafficCar.new()
		var r := rng.randf()
		car.kind = TrafficCar.Kind.MICROBUS if r < 0.15 else (TrafficCar.Kind.TAXI if r < 0.45 else TrafficCar.Kind.CAR)
		car.setup(nav, key, key.get("along", rng.randf_range(0.2, 0.8)), rng.randi() % 2)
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
