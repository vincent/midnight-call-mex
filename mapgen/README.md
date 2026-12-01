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
  same grid lines (`grid_anchor` in the manifest). When the map is rotated (see below), the anchor is in the
  rotated frame: same area + same frame = same grid lines.

## Map frame (rotation)

Pixel art looks much cleaner with horizontal/vertical streets, so the whole map can be rotated to make the
dominant street grid axis-aligned. Config in the `map_frame:` section of `style.yaml`:

```yaml
map_frame:
  rotate_deg: 0              # number (degrees), or "auto"
  rotate_pivot: auto         # "auto" or [easting, northing] in UTM meters
  auto:
    classes: [motorway, trunk, primary, secondary, tertiary, residential, unclassified, living_street, service]
    tolerance_deg: 5         # a segment counts as aligned if within this of an axis
    round_to_deg: 0.5        # search step
```

```bash
python3 build_map.py in.zip --out map_out --rotate-deg auto             # or e.g. --rotate-deg 20.5
python3 build_map.py in.zip --out map_out --rotate-deg 20 --rotate-pivot 481927,2132262
```

CLI flags override `style.yaml`; `--rotate-deg` / `--rotate-pivot` also override `--frame-from`.
With the default `rotate_deg: 0` the output is byte-identical to a build without this feature (the manifest
only gains the `frame` key).

**When rotated, north no longer points up** in the tiles, the semantic grid or world coordinates. Use
`manifest.frame` if you need a compass (north is at `rotate_deg` CCW from screen-up).

Conventions:

- The rotation is about the pivot, in the UTM east/north plane. **Positive = counter-clockwise** as seen on
  screen with north up (the `shapely.affinity.rotate` convention). A street with bearing `+a` (degrees CCW
  from east) becomes horizontal when rotated by `-a`; `auto` does this for you.
- It is applied **once, early**: right after the data is projected to UTM and made valid, before the mask,
  bounds, grid or any classification. Lines, polygons, points and the BBBike outline all rotate together.
  Everything downstream (tiles, semantic grid, POIs, furniture, `roads.json`) simply lives in the rotated frame.
- **Auto pivot**: centre of the extract outline bounds (data bounds when there is no outline), computed before
  rotation and rounded to whole meters. It is written to the manifest so the frame is reproducible.
- **Auto angle**: every segment of the `auto.classes` roads, length-weighted; bearings folded mod 90°.
  The angle (searched over 0..90 in `round_to_deg` steps, reported in (-45, 45]) maximizes the share of length
  within `tolerance_deg` of an axis; ties go to the smallest absolute rotation. The aligned share before/after
  is logged and stored. Example: a Tlalpan extract has its dominant bearing at ~69.5° (mod 90) and gets
  `+20.5`, aligned share 8.7% -> 33.0%.
- **Back to the real world**: `pois.json` `lon`/`lat` are the original, unrotated coordinates (area POIs are
  anchored in the unrotated frame, so `lon`/`lat` match an unrotated build exactly). World `x`/`y` are rotated-
  frame pixels. To convert world -> lon/lat yourself: `e = origin_e + x/px_per_m`, `n = origin_n - y/px_per_m`,
  rotate `(e, n)` by `-rotate_deg` about the pivot, then inverse-UTM (`crs`).
- **Directions** (crossing `heading` in `furniture.json`, `roads.json` geometry, `RoadGraph.edge_heading`) are
  computed from the rotated geometry, so they are already in the map frame. Do not add the angle again.
- Chunk file names and the world convention (x right, y down, 1 unit = 1 px) are unchanged.

### Adjacent extracts in the same frame: `--frame-from`

A later extract of a neighbouring area must use the **same** angle and pivot, or the two maps will not line
up (an automatic run would pick its own pivot, and maybe a different angle). Copy the frame from the first
build's manifest:

```bash
python3 build_map.py north.zip --out out/north --rotate-deg auto
python3 build_map.py south.zip --out out/south --frame-from out/north/manifest.json
```

`--frame-from` copies `frame.rotate_deg`, `frame.pivot_e` and `frame.pivot_n` (stored as a fixed angle, so
`frame.auto` is false). Both maps then share one rotated frame, and because the chunk grid is anchored to
multiples of the chunk size in that frame, their chunks fall on the same grid lines. Both extracts must
also share the UTM zone (`crs`).

## Output

| File | What |
|---|---|
| `manifest.json` | CRS, scale, grid origin, map `frame`, chunk list, semantic class ids. The game reads this first. |
| `tiles/COL_ROW.png` | Visual chunk, RGBA, 512x512 px = 128 m at the default 4 px/m. Transparent outside the extract. |
| `sem/COL_ROW.png` | Class grid, 8-bit, 2 cells/m (256x256 per chunk). Value = class id. 0 = outside the map. |
| `pois.json` | POIs: name, category, OSM key/value, address, lon/lat, world px `x`,`y`. |
| `furniture.json` | Traffic signals, crossings (with road `heading`), bus stops, toll gantries, cameras. |
| `roads.json` | Drivable road network graph: nodes, directed polyline edges, signalized nodes (see below). |
| `preview.png` | Overview, 1/16 scale. |
| `style_used.yaml` | The config that produced this output. |

World coordinates: x right, y down, 1 unit = 1 pixel. Chunk `COL_ROW` covers
`[COL*512, (COL+1)*512) x [ROW*512, (ROW+1)*512)`. With a map rotation these are rotated-frame pixels
(north is not up).

`manifest.frame` (always present):

```jsonc
"frame": { "rotate_deg": 20.5, "pivot_e": 481927.0, "pivot_n": 2132262.0,   // UTM meters
           "auto": true, "aligned_share_before": 0.0873, "aligned_share_after": 0.3295 }  // shares null if no roads
```

`origin_e`/`origin_n` and `grid_anchor` are in the rotated frame. UTM -> world: rotate `(e, n)` by
`rotate_deg` about the pivot, then `x = (e - origin_e) * px_per_m`, `y = (origin_n - n) * px_per_m`
(`MapStreamer.utm_to_world` does this).

### Semantic classes (ids are stable; change them only in `style.yaml`)

`0 void, 1 ground, 2 grass, 3 water, 4 sidewalk, 5 road, 6 building, 7 path, 8 parking, 9 crosswalk, 10 tree, 11 steps, 12 median`

Typical use: `road/crosswalk/parking` = drivable, `building/water/tree` = solid, `sidewalk/grass/ground` = slow or off-road,
`median` = solid or slow, decided by the game (see "Collision toggles" below).

## Extra buildings (Overture, optional)

OSM lacks many building footprints in parts of the map. An [Overture Maps](https://overturemaps.org) buildings
file fills the gaps; OSM stays primary and Overture only **adds**. Off unless a file is given (output is then
byte-identical to a build without the feature).

```bash
# download (W,S,E,N of the extract); if the AWS config on the machine gets in the way:
AWS_CONFIG_FILE=/dev/null AWS_SHARED_CREDENTIALS_FILE=/dev/null \
  overturemaps download --bbox=-99.19,19.27,-99.154,19.298 -f geoparquet --type=building -o data/overture/buildings.parquet

python3 build_map.py data/tlalpan/in.zip --out map_out --extra-buildings data/overture/buildings.parquet
```

`--extra-buildings` overrides `extra_buildings.path` in `style.yaml` (CLI path: relative to the cwd; yaml path:
relative to the yaml file). All thresholds live in the `extra_buildings:` section. Pipeline, in order:
load (reproject, `make_valid`, same map-frame rotation as every layer, clip to the extract outline) ->
`skip_datasets` (default: Overture's own copy of OSM) -> `min_area_m2` -> overlap with OSM buildings (union of the
OSM footprints a candidate touches) -> overlap among added footprints (larger first) -> regularize (simplify,
snap near-rectangles to their minimum rotated rectangle) -> road handling (drop if mostly on asphalt, else cut the
asphalt out; pieces under `min_piece_m2` are discarded, footprints that become too small count as `on_road`).

Added buildings join the same layer as OSM ones (OSM first, extras appended in deterministic order), so roof
colors, the pixel renderer, `building` in `sem/`, tree/prop filtering and collisions treat them identically.
Their `oid` is `ov:<Overture id>` (the seed for roof color/family and props); the building type comes from
`type_map` (Overture class, then subtype, else `yes`); `num_floors` brightens the roof like OSM levels.
If the file's bounding box does not contain the extract bounds a warning with both boxes is printed (not an error).

`manifest.json` gains `buildings` (`osm`, `extra`, `extra_source`, `extra_file_sha256`, `extra_by_dataset`,
`dropped` counts) and `attribution`. `counts.buildings` stays the total drawn. `source_color_tint` is reserved and
currently has no effect.

**Attribution is required** when you ship a map built with this data: credit
"(c) OpenStreetMap contributors (ODbL)" and "Overture Maps Foundation building data (includes Microsoft ML
Buildings and Google Open Buildings; credit per their licenses)". `manifest.attribution` carries both lines.
Tlalpan check: 22,565 buildings drawn (5,994 OSM + 16,571 added); share of block area with < 2% building coverage
44.7% -> 4.1%. Sample: `mapgen/_samples/extra_buildings_before_after.png`.

## Medians

A divided road is mapped in OSM as two oneway ways side by side, running in opposite directions. The strip between them
becomes class `median` (12) in `sem/` and is drawn in `colors.median` (flat) or the kit's grass with a curb edge (pixel).
Config: `medians:` in `style.yaml`.

- Candidates: drivable, oneway, layer 0, class in `medians.classes` (motorway .. tertiary).
- Each candidate is sampled every `step_m`; each sample is projected onto every nearby candidate. A sample pairs up
  when the other way runs within `angle_tol_deg` of the opposite direction, the link is roughly perpendicular, and the
  asphalt gap is in `(0, max_gap_m]`. Consecutive paired samples give quads; **quads touching a building are dropped**
  (two oneway streets a block apart are not a divided road).
- The union of the quads minus all layer-0 asphalt, opened by `min_width_m`, minus pieces under `min_area_m2`, is
  the median. Cross streets and U-turn links cut it, because they are asphalt.
- Drawn after the sidewalk casings and before the asphalt, so it replaces the casings between the carriageways;
  crosswalks stay on top. `sem/` is still identical for both renderers.
- Tlalpan: 104 pieces, ~10 ha, along the divided arterials (Periferico, Insurgentes, Tlalpan, ...).
- Not detected: medians of roads mapped as a single two-way way (no geometry to find them from).

## Collision toggles (game)

`game/scripts/world/map_surface.gd` (`MapSurface`) decides what blocks a vehicle. Two runtime toggles, also on F3 / F4
(`debug_medians`, `debug_props`):

- `medians_solid` (default on): the `median` class is solid. When off, medians slow the car like grass
  (`median_factor`).
- `props_solid` (default on): solid street props block. Their boxes come from `props.json` (`hit`), not from `sem/`:
  props exist only in pixel builds and depend on the kit, and `sem/` must stay identical for both renderers. Flat
  builds have no props, so nothing extra blocks. Roof props never block.

Changing a toggle rebuilds the collision windows on the next physics frame. `is_solid()` follows both toggles.
`tests/test_map_toggles.gd` checks both with a physics probe.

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
`utm_to_world(e, n)` applies `manifest.frame` (rotation about the pivot) before the origin offset.
`props` holds the `props.json` items when the manifest has `props_path` (pixel builds), else it is empty.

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

## Pixel-art renderer (`renderer: pixel`)

`build_map.py` can paint the visual chunks with an art kit (`mapgen/kit/`, see its README) instead of flat colors.
Code: `pixel_render.py`; checks: `check_pixel.py`.

```bash
python3 build_map.py in.zip --out out/px --renderer pixel                      # kit from style.yaml (pixel.kit)
python3 build_map.py in.zip --out out/px --renderer pixel --kit mapgen/kit/debug --check-props
```

- `renderer: flat` (default) is unchanged: tiles, sem, pois, furniture and roads are byte-identical to before; the
  manifest only gains `renderer`.
- `pixel.kit` is resolved relative to `style.yaml`; `--kit` is relative to the cwd. Everything tunable is in the
  `pixel:` section of `style.yaml` (roof family per building type, OSM surface -> ground, prop densities, halo).
- **sem/ is identical for both renderers.** Collision never depends on the art. Procedural tree discs are still in
  sem/ (as `tree`) even though pixel mode draws kit vegetation instead.
- Extra outputs in pixel mode: `props.json` (every placed sprite), street lamps appended to `furniture.json`
  (`street_lamp`), manifest keys `kit` (path + sha256 of kit.yaml), `halo_px`, `counts.props`, `props_path`.
- `props.json` items: `id, kind, surface, x, y, rect [x, y, w, h], solid, sprite, variant, bbox_m`, plus `hit [x, y, w, h]`
  on solid items (the kit's `footprint_px` centred on the anchor, else the whole rect), `road_class` on lamps, `poles`
  on clotheslines, `poi_id` on stalls. World px.
- Placement rules: every sprite lies fully inside the extract outline; a solid sprite's footprint stays
  `pixel.props.solid_clearance_px` (2 px = one sem cell) away from any asphalt, so a blocking box never pokes into a
  lane. Lamps are anchored at the pole base on the sidewalk centre line (the head overhangs). Medians get the
  `where: median` sprites (`median_per_100m2`).
- `--check-props` re-verifies the placement list geometrically and writes `props_check.json` (incl. lamps per km,
  `outside_map`, `solid_near_road`).
- `check_pixel.py props OUT` checks `props.json` against `sem/` (nothing outside the map, no solid box on a drivable
  cell; 0.1 % tolerance for the PIL-rasterized grid). `check_pixel.py semdiff A B` lists sem changes not explained
  by a class (default `median`).

### The chunk-independence rule

**A pixel depends only on its absolute position in the map frame, never on the chunk it is rendered in.** With
`ux = floor(E_m * px_per_m)` and `uy = floor(N_m * px_per_m)` (image row = `-uy-1`):

- ground/roof textures are sampled at `(ux % 16, uy % 16)`, variants chosen by `crc32(seed:ground:ux//16:uy//16)`;
- polygons are rasterized by our own scanline from absolute coordinates (pixel-centre rule). PIL's polygon fill is
  not used because it truncates vertices and so can differ by a pixel between chunk origins;
- props are placed **once, globally** (parent process, before the pool forks) and each chunk draws the ones its
  window overlaps, clipped (negative offsets for sprites crossing the border);
- each chunk is rendered with `halo_px` extra pixels so edge/parapet neighbour lookups see what the neighbour sees.

Why: tiles are streamed and may be re-rendered or re-sized independently; a rule that varies by chunk would show seams
and make adding a chunk change its neighbours. Verified by rendering chunk_px 512 vs 256 and comparing (`check_pixel.py seams`).

### Known limits

- Water has no kit ground: water, rail (and steps -> sidewalk) use flat colors from `style.yaml` (`fallback_ground`).
- Clotheslines are axis-aligned only (rotating the map frame with `map_frame` makes more roofs fit).
- Tree discs outside parks (and the sem tree discs) are not drawn in pixel mode; only `trees: true` areas get kit vegetation.
- Solid props are not in sem/ (by design, see "Collision toggles"); anything reading only sem/ (e.g. traffic, which
  `MapSurface` does not track) ignores them.
- The clearance rule thins out solid props on 2 m sidewalks (Tlalpan: planters 194, benches 88). Raise
  `sidewalk_per_100m_of_road` or shrink kit footprints to compensate.
