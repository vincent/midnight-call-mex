# Pending

Open items and known limits, not yet scheduled.

## City map (generated, `game/map/`)

- **Traffic-signal headings.** In the generated `furniture.json`, only `crossing` items carry a `heading`;
  `traffic_signal` items don't. Signal markers (`scripts/world/map_furniture.gd`) are therefore drawn at
  rotation 0. They will pick up `-heading` automatically if the generator starts emitting it for signals
  (or we could borrow the heading of the nearest crossing / road segment).
- **Port gameplay to the road graph.** `roads.json` / `RoadGraph` are in the game (F2 overlay, spawn), but
  traffic, the call loop, the rival, the hospital and the HUD minimap still use the blockout District's grid
  graph, so they only run with `--district`.
- **Routing cost.** `RoadGraph.route()` averages ~10 ms (worst ~50 ms) on Tlalpan in GDScript: fine for
  dispatch, too slow to re-plan every frame for many cars (cache routes, or move the cost into native code).
- **"health" POIs include vets and dentists** (style.yaml `poi_categories`): filter by `value`
  (hospital / clinic) before using them as ambulance destinations.
- **Graph vs drawn map.** 0.7 % of edge samples are not on drivable cells: service roads through building
  passages, and roads under bridges where the bridge's casing (sidewalk class) is drawn on top.
- **Diagonal walls.** Map collision is built from 0.5 m cells, so the car can catch slightly on the
  stair steps along diagonal building edges. Accepted for now.
- **Not checked on a real display.** Map rendering, the F1 POI overlay, the signal markers and frame
  time were only verified headless (no X libraries on the dev box).
