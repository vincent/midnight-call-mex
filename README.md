# Midnight Call MEX

Night-shift private ambulance survival in pixel-art Mexico City.

- `CONCEPT.md` — game concept and decisions
- `PROTOTYPE_PLAN.md` — prototype milestones
- `PENDING.md` — open items and known limits
- `game/` — Godot 4 project

## Run the prototype

1. Install **Godot 4.7** (standard build, not .NET): https://godotengine.org/download
2. Open Godot → **Import** → select `game/project.godot`.
3. Press **F5** to play.

## Controls

| Action | Keyboard | Gamepad |
|---|---|---|
| Gas | W / ↑ | RT or A |
| Brake / reverse | S / ↓ | LT or B |
| Steer | A D / ← → | Left stick / D-pad |
| Drift | Brake + steer at speed | LT + stick |
| Siren / CPR compression | Space | X |
| Full-screen map | M | Y |
| Zoom in / out (driving resets it; zooms the map when it is open) | PgUp / PgDn | |
| Reset car | R | Back |
| Debug overlay | F1 | |
| Road graph overlay (map) | F2 | |
| Quit | Esc | |

Keys use physical positions: on AZERTY, use ZQSD.

## City map

The game starts on a real city map generated from OpenStreetMap (Tlalpan, CDMX) by the external
`mapgen` pipeline. Map data © OpenStreetMap contributors (ODbL).

- `game/map/`: generated data (`manifest.json`, `tiles/`, `sem/`, `pois.json`, `furniture.json`, `roads.json`).
  **Read-only**: never edit it by hand, regenerate it instead (replacing the whole folder is fine).
- `game/scenes/map.tscn`: MapStreamer + surface, furniture, POI overlay and the road graph (`Roads`,
  a `RoadGraph`: `route()`, `nearest_edge()`, `edge_heading()`; see `mapgen/README.md`), instanced in
  `main.tscn` and exposed as `main.roads`.
- The pipeline lives in `mapgen/` (regenerate: see `mapgen/README.md`); copy its output folder over `game/map/`.
  `game/scripts/world/map_streamer.gd` and `road_graph.gd` are copies of `mapgen/godot/`: keep them in sync.
- Everything (sizes, chunk list, class ids) is read from `manifest.json`; regenerating needs no code change.
  New PNGs import with the project defaults (lossless, no mipmaps, no VRAM compression). The semantic
  grid must stay lossless: `tests/test_map.gd` checks every chunk byte for byte.
- Buildings, water, trees, steps and outside-the-map cells are solid. Sidewalks, paths, grass and bare
  ground slow you down (factors exported on `Map/Surface` in `scenes/map.tscn`).
- Scale: 4 px = 1 m (a 24 px ambulance is 6 m long).
- F1 also shows nearby POI names, the nearest health / fuel / food POI and the road under the ambulance.
  F2 draws the road graph (edges by class, oneway arrows, junctions, signals).
- Spawn: the road point nearest the map center that is mid-block on a graph edge, facing its travel direction.
- Gameplay (traffic, calls, the rival, hospitals, the HUD minimap) only talks to a `RoadNet`
  (`scripts/game/road_net.gd`): `MapNet` on the city map, `DistrictNet` on the blockout District
  (`godot -- --district`, still used by the `ram` / `ram-rival` scenarios).
  - **Calls** come from named streets 88-600 m (straight line) from the ambulance: stop at the right-hand curb,
    the patient lies on the sidewalk.
  - **Hospitals**: `health` POIs whose value is `hospital` (no clinics, vets, dentists or psychiatric
    hospitals), each with an ambulance bay on the nearest non-motorway road. A patient goes to the one with the
    shortest drive. Roof cross + "URGENCIAS" and a hatched bay mark them in the world, red crosses on the minimap.
  - **Traffic** follows the graph's lanes (from `width_m` / `lanes`, right-hand side, oneways respected), turns at
    random (straight on more likely), and lives in a ~275 m bubble around the player: cars left behind reappear
    out of view ahead of you.
  - **The rival** waits ~200 m from the spawn and races you on the graph.
  - Everything is restricted to the largest strongly connected part of the graph, so every route exists.
  - **Minimap**: the roads within ~300 m around the ambulance (north up); the objective and the rival are pinned
    to its border when off it.

```sh
cd game
godot --headless --script res://tests/test_map.gd         # map data, import settings, class ids, spawn, POIs
godot --headless --script res://tests/test_map_drive.gd   # ambulance vs buildings, surface slowdown
godot --headless --script res://tests/test_roads.gd       # road graph vs collision grid, spawn, routing
godot --headless --script res://tests/test_map_gameplay.gd  # hospitals, call sites, routes, traffic lanes, minimap
godot --headless --script res://tests/test_controls.gd      # camera zoom, full-screen map, distance gap between calls
godot --headless -- --autodrive --quit-after=1800         # scripted drive on the map
```

## Tuning

Every gameplay value (speed, grip, drift, damage, camera, traffic) is in
`game/scripts/autoload/tuning.gd`. Change a value, press F5, drive.

## Automated checks

```sh
cd game
# 2-minute scripted drive + report (speed, drift, crashes, traffic jams)
godot --headless -- --autodrive --quit-after=7200
# Every scenario runs on the city map except ram / ram-rival (District). Add --district for the District.
# Ramming test: push a parked car, report crash events, jitter, spin, camera shake
godot --headless -- --scenario=ram --quit-after=360
# Full gameplay: bot drives the ambulance for real (route-following) and races the rival.
# On the city map, trips are ~1-2 km each way: give it time (6 min here). BOT_TRACE=1 prints its progress.
godot --headless -- --scenario=preview --quit-after=21600
# Idle player: the rival should take every call
godot --headless -- --scenario=idle --quit-after=7200
# Ram the parked rival (ambulance-vs-ambulance collisions)
godot --headless -- --scenario=ram-rival --quit-after=360
# Call loop: teleports to each objective; "call" = perfect CPR, "call-bad" = random mashing
godot --headless -- --scenario=call --quit-after=3600
godot --headless -- --scenario=call-bad --quit-after=3000
# Screenshot (needs a display)
godot -- --autodrive --screenshot=/tmp/shot.png --screenshot-frame=170 --quit-after=175
```
