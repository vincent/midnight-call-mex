# OSM GeoPackage -> top-down game map

Turns a BBBike / OSM GeoPackage into a chunked top-down map for a game (built for Godot 4):
flat-drawn visual tiles, a collision/surface grid, POIs and street furniture.

## Regenerate from a new GeoPackage

```bash
pip install -r requirements.txt
python3 build_map.py path/to/new_extract.zip --out map_out     # the BBBike .zip, or a .gpkg
python3 check_roads.py map_out                                  # validate roads.json, write roads_debug.png
```

In this repo (from the repo root; `data/` and `out/` are gitignored, the venv lives in `mapgen/.venv`):

```bash
uv venv --python 3.12 mapgen/.venv && uv pip install --python mapgen/.venv/bin/python -r mapgen/requirements.txt
mapgen/.venv/bin/python -I mapgen/build_map.py data/tlalpan/in.zip --out out/test
mapgen/.venv/bin/python -I mapgen/check_roads.py out/test
```

- Pass the **BBBike .zip** directly when you can: its README carries the extract outline, which is used
  to clip the map cleanly (OSM ways stick out past the extract box otherwise).
- A bare `.gpkg` also works; the map is then bounded by the data extent.
- Style and rules live in `style.yaml`. Edit it and re-run; nothing is hardcoded in the script.
- Output is deterministic (same input + same config = byte-identical tiles).
- The chunk grid is anchored to UTM multiples of the chunk size, so the same area always lands on the
  same grid lines (`grid_anchor` in the manifest).

## Output

| File | What |
|---|---|
| `manifest.json` | CRS, scale, grid origin, chunk list, semantic class ids. The game reads this first. |
| `tiles/COL_ROW.png` | Visual chunk, RGBA, 512x512 px = 128 m at the default 4 px/m. Transparent outside the extract. |
| `sem/COL_ROW.png` | Class grid, 8-bit, 2 cells/m (256x256 per chunk). Value = class id. 0 = outside the map. |
| `pois.json` | POIs: name, category, OSM key/value, address, lon/lat, world px `x`,`y`. |
| `furniture.json` | Traffic signals, crossings (with road `heading`), bus stops, toll gantries, cameras. |
| `roads.json` | Drivable road network graph: nodes, directed polyline edges, signalized nodes (see below). |
| `preview.png` | Overview, 1/16 scale. |
| `style_used.yaml` | The config that produced this output. |

World coordinates: x right, y down, 1 unit = 1 pixel. Chunk `COL_ROW` covers
`[COL*512, (COL+1)*512) x [ROW*512, (ROW+1)*512)`.

### Semantic classes (ids are stable; change them only in `style.yaml`)

`0 void, 1 ground, 2 grass, 3 water, 4 sidewalk, 5 road, 6 building, 7 path, 8 parking, 9 crosswalk, 10 tree, 11 steps`

Typical use: `road/crosswalk/parking` = drivable, `building/water/tree` = solid, `sidewalk/grass/ground` = slow or off-road.

## What gets drawn

Ground, parks/grass/wood/sand/water/pools/parking lots, waterways, rail, footpaths and steps, then per layer
sidewalk strip + asphalt (width from `lanes`/`width` tags or class defaults, min `min_road_width`),
lane dividers (cut open at junctions), zebra crosswalks at `highway=crossing` nodes, buildings with seeded
roof colors, and procedurally scattered trees inside parks/woods (kept off roads and buildings).
Bridges (`layer>=1`) draw above buildings; tunnels are skipped.

## Mapping to sprites later

Every visual element comes from one class/color in `style.yaml` and one entry in the semantic grid, so a sprite
version can replace a color by reading the same grid: e.g. autotile `road` cells, scatter tree sprites from
`tree` cells, stamp POI icons from `pois.json`. Keep the semantic ids and the visual tiles in sync by always
regenerating both from the same run.

## Road graph (`roads.json`)

For traffic and pathfinding. World pixels like everything else (rounded to 0.1); lengths and widths in meters.

```jsonc
{
  "version": 1,
  "nodes": [ {"id": 0, "x": 1234.5, "y": 678.9, "layer": 0, "kind": "junction"} ],   // junction | end | bend
  "edges": [ {
      "id": 0, "from": 3, "to": 17,
      "points": [[x, y], ...],      // full OSM geometry, from -> to, first/last point == the nodes
      "length_m": 84.2, "class": "secondary", "width_m": 13.2, "lanes": 4,
      "oneway": true,               // travel only from -> to; false = one edge usable both ways
      "layer": 0,                   // >= 1 for bridges
      "name": "Calzada de Tlalpan", // or null
      "maxspeed_kph": 50,           // or null (non-numeric tags like "MX:urban"); mph converted
      "osm_id": "123456" } ],
  "traffic_signals": [ {"node": 3} ]  // nodes within graph.signal_snap_distance of a highway=traffic_signals point
}
```

Rules (config in the `graph:` section of `style.yaml`; `d` = `node_merge_distance`, 0.6 m):

- **Edges**: one per stretch of a drivable way (`kind: road`, class in `include_classes`) between two nodes.
  Paths, footways, steps and tunnels (when `skip_tunnels`) are not in the graph. Ways are clipped to the
  extract outline, so roads leaving the map end in an `end` node at the border.
- **Nodes** sit where the network branches or stops:
  - way ends closer than `d` (same layer) are merged into one node;
  - a way end within `d` of the *middle* of a same-layer way splits that way there (T-junction);
  - a vertex shared by two same-layer ways (an OSM shared node) splits both (X-junction);
  - `kind` follows the degree: 1 = `end`, 2 = `bend`, 3+ = `junction`. A `bend` is where two different OSM
    ways meet end to end (kept so every edge maps to one OSM way and keeps its own attributes). Inside a single
    way, degree-2 points are dissolved (e.g. the start vertex of a closed roundabout), so a free-standing
    roundabout is one self-loop edge.
- **Layers**: ways of different `layer` never connect, except way END to way END within `d` (the ends of a
  bridge or ramp meeting the road before it; this applies between any two layers, not only 0 and 1). A bridge
  does not connect to the road it passes over. Ways that cross on the same layer without a shared node are
  not connected either (that is how OSM marks a non-junction); a node `layer` is the lowest of its edges.
- **Direction**: oneway edges point in the travel direction. `oneway=-1` ways are reversed (the drawing code
  keeps OSM order; only the graph reverses). Roundabouts and motorways without an `oneway` tag are oneway,
  as in the drawn map. Two-way roads are a single edge; the game derives both directions.
- **Geometry** is kept as is (no simplification); only the end points are snapped onto their node (<= `d`).
- **Deterministic**: edges sorted by OSM id then geometry, nodes by position; reruns are byte-identical.

`check_roads.py OUT` checks it: counts, connected components (warns if the largest holds < 80 % of edges)
and the strongly connected core, endpoint/node consistency, `oneway=-1` reversal against the source data,
and draws `roads_debug.png` (edges by class over the preview, arrowheads on oneway edges, signals circled).

## Godot

`godot/map_streamer.gd`: streams chunks around a target node, answers `class_at(world_pos)` /
`is_drivable(world_pos)` from the semantic grid, and exposes `pois_near()` / `nearest_poi()`.

`godot/road_graph.gd` (`RoadGraph`, a Node2D) loads `res://map/roads.json`:

```gdscript
var roads := RoadGraph.new()            # roads_path defaults to res://map/roads.json
add_child(roads)
var path := roads.route(car.global_position, target)   # PackedVector2Array along the roads, oneway-aware
var hit := roads.nearest_edge(car.global_position)     # {edge_id, t, point}
car.rotation = roads.edge_heading(hit.edge_id, hit.t)   # travel direction, y-down radians
roads.debug_visible = true                              # or debug_toggle_action = &"debug_toggle"
```

Routing is A* (AStar2D) over the nodes; cost = travel time = `length_m / (maxspeed_kph or class_speed_kph)`.
Put the output folder at `res://map/` (tile import: Filter Nearest, Mipmaps off, Lossless). Not tested in
a running Godot yet.

## Known limits

- OSM coverage varies: sparse areas (e.g. southern Tlalpan) have roads but few buildings.
- No building heights or shadows; roofs only. Trees are procedural, not mapped.
- Junction markings are cleared with a distance rule, so very irregular junctions can show small gaps or stubs.
- OSM data is (c) OpenStreetMap contributors (ODbL). Credit it in the game.
