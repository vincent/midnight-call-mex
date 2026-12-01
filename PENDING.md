# Pending

Open items and known limits, not yet scheduled.

## City map (generated, `game/map/`)

- **Traffic-signal headings.** In the generated `furniture.json`, only `crossing` items carry a `heading`;
  `traffic_signal` items don't. Signal markers (`scripts/world/map_furniture.gd`) are therefore drawn at
  rotation 0. They will pick up `-heading` automatically if the generator starts emitting it for signals
  (or we could borrow the heading of the nearest crossing / road segment).
- **Road graph on the map.** Traffic, the call loop, the rival, the hospital and the HUD minimap still
  use the blockout District's grid graph, so they only run with `--district`. Plan to follow.
- **Diagonal walls.** Map collision is built from 0.5 m cells, so the car can catch slightly on the
  stair steps along diagonal building edges. Accepted for now.
- **Not checked on a real display.** Map rendering, the F1 POI overlay, the signal markers and frame
  time were only verified headless (no X libraries on the dev box).
