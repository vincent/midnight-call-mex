# Art kits for the pixel-art map renderer

An **art kit** is a folder with a `kit.yaml` and the PNGs it references. The renderer reads it via
`load_kit()` and draws the map from it. Swapping the art means swapping the kit folder or its PNGs. The code
stays the same.

| Folder / file | What |
|---|---|
| `placeholder/` | Procedural stand-in art on the style v1 palette (`art/style_v1/STYLE_SPEC.md`): flat, muted, 2-3 tones per material |
| `v1/` | First real-art pass: AI-generated (see `art/gen_raw/README.md`), same schema, placeholder fallbacks for the rest |
| `debug/` | Same schema, names and sizes, but LOUD (see below). Use it to integration-test the renderer |
| `kit.py` | `load_kit(path) -> Kit` (dataclasses) plus validation. **This is what the renderer imports** |
| `kit_check.py` | Standalone validator with a readable report. Exits non-zero on any failure |
| `kit_sheet.py` | Writes `kit_sheet.png` (contact sheet) for any kit |
| `make_placeholder_kit.py` | Generates `placeholder/` and `debug/` (seeded, byte-identical on re-run) |

Scale is fixed at **4 px per meter** (1 art pixel = 25 cm). All art uses nearest-neighbour scaling only.

## Commands

From the repo root, with the mapgen venv (Pillow, numpy and PyYAML; see `mapgen/README.md`):

```bash
python3 -I mapgen/kit/make_placeholder_kit.py --out mapgen/kit         # regenerate both kits + sheets
python3 -I mapgen/kit/kit_check.py mapgen/kit/placeholder mapgen/kit/debug --determinism
python3 -I mapgen/kit/kit_check.py path/to/real_kit                    # check a hand-made kit
python3 -I mapgen/kit/kit_sheet.py path/to/real_kit                    # (re)write its kit_sheet.png
```

Use from the renderer (with `mapgen/` on `sys.path`; `kit/` is a package):

```python
from kit import load_kit, KitError
k = load_kit("mapgen/kit/placeholder")        # raises KitError listing EVERY problem
k.ground["asphalt"].images                     # tuple of 16x16 RGB PIL images (variants)
k.edge("sidewalk", "road")                     # EdgeStyle, order-insensitive, "any" = wildcard
k.sprites_for("median")                        # props + vegetation + stalls allowed on that surface
```

## kit.yaml schema (version 1)

All paths are relative to the kit folder and must stay inside it. All colors are `"#rrggbb"` and must be
in `palette`. Unknown keys are errors, so typos are caught.

```yaml
version: 1
px_per_m: 4                    # fixed
tile_px: 16                    # fixed: ground and roof tiles are 16x16 (4 m), opaque, seamlessly tileable
palette: ["#rrggbb", ...]      # <= 32 unique colors; every opaque pixel of every asset uses one of them
ground:                        # material -> >= 3 variant tiles (RGB PNG; RGBA allowed if fully opaque)
  asphalt / cobblestone / sidewalk / dirt / grass / ground / parking: [ground/<name>_0.png, ...]
edges:                         # "classA|classB" -> 1 px highlight/shadow where they meet (light from top-left)
  road|sidewalk:   {highlight: "#..", shadow: "#.."}
  sidewalk|ground: {highlight: "#..", shadow: "#.."}
  building|any:    {highlight: "#..", shadow: "#..", width_px: 2}    # width_px optional, default 1
roofs:                         # families picked per building by seeded hash
  - {id: terracotta, fill: [roofs/terracotta_0.png, ...], parapet: "#..", parapet_width_px: 2}   # 1 or 2
    # required ids: terracotta, slate, concrete, tar, teal, sand
props:                         # RGBA sprites, alpha strictly 0 or 255
  - id: water_tank
    file: props/water_tank.png     # or `files: [a.png, b.png]` for variants (same size)
    size_px: [8, 8]                # [w, h]; must equal the PNG size
    anchor: [4, 4]                 # [x, y] pixel INSIDE the sprite (0..w-1, 0..h-1) placed on the point
    where: [roof]                  # roof | sidewalk | park | median | ground | road_edge
    weight: 3                      # relative pick frequency within a surface (> 0)
    min_spacing_px: 14             # to any other prop on the same surface; must be >= max(size_px)/2
    solid: false                   # blocks movement (in the game, via props.json; toggle MapSurface.props_solid)
    # footprint_px: [2, 2]         # optional, solid sprites only: collision box (w, h) centred on the anchor, e.g.
                                   # a lamp's pole base or a planter's pot. Default: the whole sprite rectangle.
                                   # Kept `pixel.props.solid_clearance_px` away from asphalt when placed.
clothesline: {pole: props/pole.png, line_color: "#..", hang_colors: ["#..", ...], span_m: [4, 10]}
  # optional pole_size_px, default [2, 2]
vegetation:                    # same fields as props; `solid` optional (default false)
  - {id: palm, file: vegetation/palm_0.png, size_px: [20, 20], anchor: [10, 10], where: [median, park, sidewalk],
     weight: 3, min_spacing_px: 16}
vehicles:                      # facing EAST (+x); anchor is the sprite center; the game rotates them
  car: {files: [vehicles/car_0.png, ...], size_px: [18, 8]}
  ambulance: {file: vehicles/ambulance.png, size_px: [22, 8]}
  bus: {file: vehicles/bus.png, size_px: [48, 10]}
stalls:                        # like props + poi_categories (style.yaml categories); weight/spacing/solid optional
  - {id: food_stall, file: stalls/food_stall.png, size_px: [12, 10], anchor: [6, 9], where: [sidewalk],
     poi_categories: [food, shop]}
markings: {dash_white: "#..", solid_yellow: "#..", crosswalk: "#.."}    # colors only; the renderer draws them
```

Required entries: the 7 ground materials, the 3 edges, the 6 roof families, the props `water_tank dish ac_unit
crate_stack skylight planter bench bollard trash_bin lamp`, vegetation `palm tree shrub`, vehicles `car
ambulance bus`, stall `food_stall` and the 3 markings. You can add extra entries of any kind; the renderer
picks them up through `where` and `weight`. Edge keys use style.yaml's semantic classes, the ground material
names, or `any`.

## Checks

`load_kit()` does schema and consistency checks. It fails on any of these:

- YAML structure, unknown keys, and required entries.
- Missing files.
- PNGs that are not referenced. `kit_sheet.png` is the only exception.
- Image size different from `size_px`/`tile_px`.
- Wrong mode: tiles must be RGB (or RGBA that is fully opaque), sprites RGBA.
- More than 32 palette colors, or any opaque pixel off the palette.
- Alpha other than 0 or 255.
- Anchor outside the sprite.
- `min_spacing_px < max(size_px)/2`.

`kit_check.py` adds art-quality checks:

- **Seamless tiles.** Applies to every ground and roof tile. On a 3x3 repeat, and on the last-vs-first row
  and column, the seam's mean absolute difference must be no more than 1.15x the mean of the interior
  adjacent rows and columns. Keep strong lines such as slab joints and mortar away from the tile edge
  (the placeholder puts them at 3/11 and 1/5/9/13). Otherwise a joint row on the edge makes the seam
  look like an outlier.
- **Distinct variants.** Variants in the same category must differ in at least 10% of pixels.
- **Spec sizes.** Sizes and variant counts must match the spec (`SPEC_SIZES` in `kit.py`). Change that
  table if a size changes on purpose.
- **Determinism** (`--determinism`, generated kits only). Generates twice into temp dirs, compares the
  SHA-256 hashes, and compares both runs with the kits on disk.

## Swapping in real art

1. Copy `placeholder/` to a new folder (for example `style_v1/`), or edit it in place.
2. Delete the first `# GENERATED by make_placeholder_kit.py` line of its `kit.yaml`. The generator only
   wipes folders that still carry that header, so this protects your art from a regeneration.
3. Replace PNGs one for one: same names, same sizes. Sprites must have hard alpha (0 or 255) and no
   anti-aliasing. Export as RGB/RGBA PNG; indexed (P mode) files are rejected.
4. Update `palette` to the real art's colors (at most 32). Also update every color field (edges, parapets,
   markings, clothesline) so each one is a palette color.
5. Optional: add variants with `files: [...]`, or add props with new ids.
6. Run `kit_check.py` on the folder until it reports PASS, then run `kit_sheet.py` to look at the result.

## Debug kit

This kit is for spotting renderer bugs in a rendered tile:

- **One flat saturated hue per category.** Each ground material and each roof family has its own hue. All
  props share one hue, and so do all vegetation and all stalls. Each car color, the ambulance and the bus
  each have their own hue. A wrong mapping shows as the wrong color.
- **1 px black border** on every tile and sprite. Seams, tiling offsets and clipping show as broken or
  doubled lines. Sprites smaller than 4 px in either dimension are flat hue with no border (`ac_unit`,
  `bench`, `bollard`, `trash_bin`, the pole), because a border would leave no hue.
- **Variant index.** Variant *k* has *k+1* white dots near the top-left corner. Variants k >= 1 of tiles
  also get a white band at a different height, so a 3x3 area mixes visibly.
- **Black anchor pixel** on sprites with room for it (9 or more interior pixels).
- **White front column on vehicles.** Shows the east-facing nose, so rotation errors stand out.
- **Edge colors.** Each edge pair has its own pair of colors: `road|sidewalk` yellow/magenta,
  `sidewalk|ground` light green/pink, `building|any` pale yellow/dark purple. Parapets are white.
