# Pending

Open items and known limits, not yet scheduled.

## City map (generated, `game/map/`)

- **Traffic-signal headings.** In the generated `furniture.json`, only `crossing` items carry a `heading`;
  `traffic_signal` items don't. Signal markers (`scripts/world/map_furniture.gd`) are therefore drawn at
  rotation 0. They will pick up `-heading` automatically if the generator starts emitting it for signals
  (or we could borrow the heading of the nearest crossing / road segment).
- **Pacing on the real map.** Trips are ~10x longer than in the District: with calls capped at 600 m straight,
  the drive to the patient is ~1 km, and the nearest hospital is often 1-2 km further (6 hospitals, mostly in the
  north-east and one in the west). Expect ~1 call per 2-3 minutes, and patients can die on the way (health drain was
  tuned for ~10 s District trips). Levers: `Tuning.call_max_distance`, `health_drain_*`, `par_speed`, or more
  destinations (clinics, `value == "clinic"`, filtered by name).
- **The rival wrecks itself on the map.** It knows nothing about traffic (by design) and the city's streets are
  ~7 m wide, so it often reaches 100 damage (half speed) during a race. It only repairs at its base. The preview
  bot uses `Autopilot.avoid_traffic` (slow down, then overtake); the rival could get a milder version.
- **Routing cost.** `RoadGraph.route()` averages ~5-10 ms (worst ~50 ms) on Tlalpan in GDScript. Routes are only
  planned on events (dispatch, pickup, unstick) and the last few are memoized; the worst physics frame seen in a
  scripted drive is ~30 ms (the rival choosing a hospital). Precomputed per-hospital distance fields would remove it.
- **Traffic ignores the map's walls.** Traffic cars are not tracked by `MapSurface` (cost), so a car knocked off its
  lane can slide through a building corner. They follow lanes that are 99.5 % on drivable cells.
- **Traffic signals are ignored** by traffic and the rival (`RoadGraph.signal_nodes` is available).
- **"health" POIs include vets and dentists** (style.yaml `poi_categories`): MapNet only uses `value == "hospital"`.
- **Graph vs drawn map.** 0.7 % of edge samples are not on drivable cells: service roads through building
  passages, and roads under bridges where the bridge's casing (sidewalk class) is drawn on top.
- **Diagonal walls.** Map collision is built from 0.5 m cells, so the car can catch slightly on the
  stair steps along diagonal building edges. Accepted for now.
- **Not checked on a real display.** Map rendering, the F1 POI overlay, the signal markers and frame
  time were only verified headless (no X libraries on the dev box).

## Ideas

- **Reaction lines when passing known points.** Trigger a short radio/crew line when the ambulance passes
  close to a known POI (name match on `pois.json`): taqueria, tacos, panaderia, periodicos, pizza, cafe
  (e.g. the crew getting hungry, "ese olor a pan recién hecho..."). Needs a per-category cooldown so lines don't
  repeat, and lines in `data/` next to `calls.json` (es/en like the radio). Could reuse `CallManager.radio`/`toast`.
