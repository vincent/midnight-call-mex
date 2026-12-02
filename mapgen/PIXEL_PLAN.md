# Pixel-art map: status and continuing plan

Status as of 2026-12-01 (commits `b201885`..`c9a616d`).

## Done

| Step | State | Evidence |
|---|---|---|
| 1. Kit check | **Automated part passes.** The visual part (1x next to a car) still needs a human look in-game. | `kit_check.py placeholder debug --determinism`: PASS (seamless, variants distinct, sizes, byte-identical regeneration). Contact sheets in `kit/*/kit_sheet.png`. |
| 2. `renderer: pixel` switch | Done | `style.yaml` `renderer: flat` (default), `pixel.kit`, CLI `--renderer` / `--kit`. Flat output is byte-identical to before. |
| 3. Ground + edges | Done | Absolute-coordinate sampling, `crc32` variants per 16-px cell, own scanline rasterizer, `halo_px`. `check_pixel.py seams` (512 vs 256 chunks) and `mapping`/`variants`. |
| 4. Roofs | Done | Family per building type (`roof_family_by_building`), else seeded hash, plus parapets. |
| 5. Prop scatter + clotheslines | Done | Global placement, then per-chunk draw. Tlalpan: 18,346 placements, 0 outside their surface, 0 overlaps, 846 clotheslines (all axis-aligned). |
| 6. Markings, crosswalks, lamps | Done | `markings_to_kit`; lamps every 30 m on primary/secondary/tertiary/residential (2,040 on Tlalpan), appended to `furniture.json` as `street_lamp`. Benches and bollards come from sidewalk scatter. |
| Map rotation (open item) | **Decided: stays 0 for Tlalpan** | Implemented (`map_frame.rotate_deg`, `auto`, `--frame-from`), but Tlalpan would not gain much, so it stays off. Available for later extracts. |
| Road graph (open item) | Done | `roads.json`, `RoadGraph`, traffic/rival ported (`088888f`, `5b87d0a`). |

Step 7 is half done: pixel runs on Tlalpan with both kits are done. Seams and determinism pass, and sem/ is identical to flat (logs in `/tmp/pxr/real_runs.log`, not in the repo). The Godot side has **not** been started: `game/map/` is still the flat build, and `map_furniture.gd` only draws `traffic_signal`.

## Continuing plan

### A. Rotation: dropped
Decision: Tlalpan keeps `rotate_deg: 0`.

### Done after this plan was written
- **Medians** (C1): sem class `median: 12`, detected from opposite oneway pairs, drawn in both renderers, kit
  `where: median` vegetation placed. Blocking is a runtime toggle (`MapSurface.medians_solid`, F3).
- **Solid props** (C3): kit `footprint_px`, `props.json` `hit` boxes, lamps solid (pole base only).
  `MapSurface` loads them and blocks with them, toggle `props_solid` (F4). They are not in sem/.
- **Placement bug fixed**: props were placed outside the extract outline (~16 % of sidewalk props) and
  solid ones could touch road cells. They are now clipped to the outline and kept 2 px from asphalt.
- **B1/B2**: the pixel build (placeholder kit) is in `game/map/`; the map, road, drive, gameplay and new toggle
  tests pass headless.

### B. Godot integration (rest of step 7)
1. ~~Copy the pixel build into `game/map/`~~ (done; tiles are 37 MB vs 9 MB flat).
2. ~~Run the map tests headless~~ (done, plus `test_map_toggles.gd`).
3. Check visually: tile edges and road/lane alignment against `RoadGraph` (F2 overlay), plus car scale against props. This also finishes the visual part of step 1. Note: displays are not available on the dev box (see PENDING.md), so this needs a machine with a display or screenshot capture.
4. Draw `street_lamp` in `map_furniture.gd` (add it to `kinds`) and attach a `PointLight2D`/`cone_light` per lamp, streamed with the chunks. Budget: about 2,000 lamps map-wide, so only create lights near the camera.
5. ~~Load `props.json`~~ (done: `MapStreamer.props`, used by `MapSurface`).

### C. Fill the known gaps (after B, in any order)
1. ~~**Medians.**~~ Done (own sem class, toggleable blocking).
2. **Trees outside parks.** sem/ has `tree` discs that pixel mode doesn't draw. Either draw a kit tree on each sem tree disc, or stop writing those discs to sem/ in pixel mode (but sem must be identical for both renderers, so the first option is better).
3. ~~**Solid props.**~~ Done (props.json boxes, toggleable). Traffic still ignores them (not tracked by MapSurface).
4. **Water/rail ground** in the kit instead of the flat fallback colors.
5. **Signal headings** (PENDING.md): emit `heading` for `traffic_signal` while touching `furniture.json`.

### D. Real art (step 8)
**Status: done (first pass).** `mapgen/kit/v1/` (AI-generated vehicles, vegetation, stall, large tanks, most ground/roof textures; sidewalk, ground and small props stay placeholder) is built into `game/map/` with Overture extra buildings (`build_map.py ... --renderer pixel --kit mapgen/kit/v1 --extra-buildings overture_buildings.parquet`; buildings 5,994 -> 22,565). In-game cars use generated sprites (`game/assets/vehicles/`, rebuilt by `tools/artgen_ai/build_kit.sh`). Kit rebuild: see `art/gen_raw/README.md`. Still visual-only verified headless: no display on the dev box.

1. Produce the real sprites with the image-model workflow, following `art/style_v1/STYLE_SPEC.md` and the sizes and anchors in `kit/placeholder/kit.yaml`.
2. Make a new kit folder (`mapgen/kit/v1/`) instead of overwriting `placeholder/`, so the placeholder stays as a regression baseline.
3. Run `kit_check.py` until it passes, then `kit_sheet.py`, then `check_pixel.py palette/variants/seams` on a Tlalpan build.
4. Record any schema change the real art needs (animation frames, multi-tile roofs, edge corner pieces) in `kit/README.md` and `kit.py`. This is the cheap moment to change the schema.

## Open decisions for you
- Commit the pixel tiles into `game/map/` (37 MB per regeneration in git history) or keep the flat ones until the real art?
