# Midnight Call MEX — Pixel Art Style Spec v1

Scale: **4 px = 1 m. 1 art pixel = 1 map pixel = 25 cm.** All art is authored at native size and presented only at exact integer upscales (nearest neighbour).

## Visual identity

The city as a dense quilt of flat rooftops seen from directly above: sun-faded terracotta, slate-teal and bare concrete slabs, each one framed by a thin parapet and covered in the clutter of everyday life. That clutter means black *tinacos*, white dishes, stationary LP tanks, potted plants, and clotheslines strung with bright laundry. Between the roofs run dark, cool asphalt avenues, pale slab sidewalks, a palm median, and warm cobblestone side streets where a striped food stall sets up at the corner. Shapes are simple and chunky, with two or three tones per material. Colour carries the story: warm earth and terracotta against cool slate and asphalt, plus small saturated accents (laundry, awnings, *rosa mexicano* taxis, the ambulance's red) that stay readable when the engine turns everything to night. The assets are drawn in flat, neutral daylight. The mood comes entirely from runtime lighting: a deep blue night tint broken by pools of sodium-orange lamplight.

## 1. Palette — 32 colours, 8 ramps

| Ramp | Idx | Hex | Main use |
|---|---|---|---|
| **INK + ASPHALT** | 00 | `#14161c` | outline ink, darkest shadow |
| | 01 | `#23262e` | asphalt shadow, cracks, curb cast-shadow |
| | 02 | `#2f333c` | asphalt base |
| | 03 | `#3d424c` | asphalt light speckle, cobble joints |
| | 04 | `#555b66` | metal dark, concrete shadow, lamp arm |
| **CONCRETE + METAL** | 05 | `#737a85` | concrete roof, slab joints, curb face (shaded) |
| | 06 | `#959ca6` | sidewalk base, metal mid |
| | 07 | `#bfc4c9` | curb lip (lit), worn paint, lamp head |
| | 08 | `#ebe8e0` | fresh paint (zebra), white car, highlights |
| **TERRACOTTA** | 09 | `#4a2522` | darkest warm shadow |
| | 10 | `#6e3a2e` | |
| | 11 | `#924f3a` | |
| | 12 | `#b56c4b` | |
| | 13 | `#d4946a` | lit parapet |
| **SLATE TEAL** | 14 | `#1e3a42` | glass, darkest cool |
| | 15 | `#2c5459` | |
| | 16 | `#3f7470` | |
| | 17 | `#66998c` | |
| **VEGETATION** | 18 | `#1b3324` | |
| | 19 | `#2a4d2e` | grass base, shaded fronds |
| | 20 | `#3f6e37` | |
| | 21 | `#6a9442` | lit fronds |
| | 22 | `#a3b956` | midrib / brightest leaf |
| **WARM ACCENT** | 23 | `#7a2430` | stall valance, shaded red |
| | 24 | `#c8423b` | ambulance red, tail lights |
| | 25 | `#e8803a` | awning orange |
| | 26 | `#f2c14e` | awning yellow, amber lenses |
| **EARTH + COBBLE** | 27 | `#5a4a3c` | cobble shadow, dirt |
| | 28 | `#7d6a54` | cobble body, ochre roofs |
| | 29 | `#a38c6c` | cobble highlight |
| **POP ACCENT** | 30 | `#d65b8f` | CDMX taxi pink, laundry |
| | 31 | `#4f7fc2` | ambulance blue, laundry, shirts |

**Shade mapping.** Every colour has exactly one "one step darker" and one "one step lighter" neighbour, defined in `tools/artgen/lib.mjs` (`DARK` / `LIGHT`). All shadows and highlights use this mapping, so a shadow falling on grass, roof or asphalt automatically uses that surface's own ramp. There is no translucent black.

## 2. Light

- **Direction: top-left.** Lit edges are top and left; shaded edges are bottom and right.
- **Contact shadow** = the receiving surface shifted one ramp step darker, offset toward the bottom-right:
  - 1 px: small props, people, vehicles, lamps, curbs.
  - 2 px: palms and trees, awnings, buildings of level 2 or higher.
  - Never wider than 2 px. No soft or long shadows.
- **Height cue.** Buildings are drawn low to high, so a taller roof's 2 px shadow falls across a lower neighbour.

## 3. Outlines

| What | Outline |
|---|---|
| Vehicles | full 1 px ink outline (`00`), corners clipped |
| Rooftop props ≥ 8 px (tank, LP tank) | 1 px ink outline |
| Props < 8 px (dish, AC, plant, bollard) | none; the shape is a 2–4 px cluster |
| Buildings | no ink; the parapet ring *is* the edge |
| Vegetation | no ink; silhouette plus tone shift |
| Ground textures | none |

## 4. Shading rules (tones per material)

- **Roofs: 4 tones from one family.** Parapet top/left uses the lightest tone; parapet bottom/right uses the "hi" tone; a 1 px inner shadow runs along the top/left inside the parapet. The fill gets about 1.5 % sparse darker grain. Families in v1:
  - terra (10/11/12/13), terraL (11/12/13/08), terraD (09/10/11/12)
  - teal (14/15/16/17), tealL (15/16/17/07)
  - conc (04/05/06/07), concL (05/06/07/08)
  - ochre (27/28/29/13)
- **Props: 3 tones plus optional ink.** Highlight on the top-left arc, mid, and shadow on the bottom-right arc.
- **Vehicles: 3 body tones, glass `14`, lenses.** Vehicles rotate at runtime, so their shading is **symmetric about the long axis**. Sides use the shade tone, the roof the light tone, with no top-left bake. Their 1 px contact shadow is applied by the engine (offset +1,+1 in world space). Vehicles are authored facing right (+X).
- **Vegetation: 3 tones by facing.** Fronds pointing NW are lit (21), NE/SW use mid (20), and E/SE/S are shaded (19). Midribs are one step lighter.
- **Accents** (laundry, awnings, stools): 2 tones, base plus one step darker on the bottom row or right column.

## 5. Texture rules (ground tiles 16×16 = 4 m, seamless, 3 variants)

All ground textures tile in both directions; any feature that crosses an edge wraps. Variants mix **60 / 20 / 20** (A / B / C), chosen per 16 px cell by a hash.

| Surface | Base | Texture | Variants |
|---|---|---|---|
| Asphalt | 02 | 3.5 % speckle of 03, 3 % of 01 | B oil stain (01), C hairline crack (wraps) |
| Sidewalk | 06 | 8×8 slabs (2×2 m), 1 px joints in 05, sparse 07/05 grain | B cracked slab, C patched slab (05 fill, 04 joints) |
| Cobblestone | joints 03 | stones 2–4 × 3 px in a running bond; top row 29, body 28, bottom row 27 | B worn dark stones, C sunken stone plus one new pale stone |
| Grass | 19 | 14 % of 20, 5 % of 18, rare 21 | B small flowers, C bare earth patch |
| Courtyard / lot | sidewalk shifted one step darker | — | — |

- **Dithering:** none in v1. The optional 2×2 checker was not needed.
- **Markings:**
  - Lane dashes are 1 px wide in `07` (worn): 12 px on, 20 px off.
  - Zebra bars are `08` with about 12 % worn `07` pixels: 2 px wide × 12 px long (along traffic), on a 5 px period.
- **Curbs.** Where a raised surface meets the road:
  - Faces looking up/left get a 1 px lip in `07`.
  - Faces looking down/right get a 1 px `05` lip plus a 1 px cast shadow on the road.

## 6. Size reference (as built)

| Asset | Native px | Real |
|---|---|---|
| Car | 18×8 | 4.5 × 1.9 m |
| Ambulance | 22×8 | 5.5 × 2.1 m |
| Water tank (tinaco) | 8×8 | 2 m Ø |
| Tank on base | 10×10 | 2.5 m |
| Satellite dish | 4×4 | 1 m |
| AC unit | 4×3 | 1 × 0.7 m |
| Stationary LP tank | 10×5 | 2.5 × 1.25 m |
| Potted plant | 3×3 | 0.75 m |
| Roof hatch | 4×4 | 1 m |
| Clothesline | N×3 | — |
| Palm | 20×20 | 5 m canopy |
| Street lamp (unlit) | 8×2 | base 1 px, arm 5 px, head 2 px |
| Bollard | 1×1 | — |
| Drain | 2×4 | — |
| Manhole | 4×4 | — |
| Person | 3×2 | 0.75 m shoulders |
| Plastic stool | 2×2 | 0.5 m |
| Stall awning | 12×10 | 3 × 2.5 m |
| Lane | 13 | 3.3 m |
| Parking strip | 9 | 2.2 m |
| Sidewalk | 8 | 2 m |
| Median | 12 | 3 m |
| Cobble side street | 20 | 5 m |

## 7. Night and day at runtime (engine contract)

1. The assets are de-lit daylight albedo. Nothing emissive is baked in: lamp heads, headlights and the light bar are plain palette colours.
2. **Night = multiply.** Multiply the whole scene by a cool tint, about `rgb(0.22, 0.27, 0.45)`. In Godot, a `CanvasModulate` does this.
3. **Point lights are additive, with 4 hard steps.** Quantize light falloff to 4 bands so pools of light stay pixel-crisp instead of smooth gradients. Light sizes:
   - street lamps: warm sodium `(1.0, 0.72, 0.42)`, radius about 30 px
   - food stall: hotter orange, radius about 34 px
   - headlights: neutral white cones
   - siren: red/blue, alternating
4. **Render pipeline.** Render the world at native resolution, apply lighting at native resolution, then integer-upscale. Lighting computed at screen resolution would create sub-pixel gradients.
5. `04_night_preview_4x.png` simulates this on the mockup to show the de-lit art holds up. Its colours are off-palette by design.

## 8. Rules for future sheets

- Use only the 32 indices; shade only via `DARK`/`LIGHT`.
- Ground tiles: 16×16, seamless, three variants.
- Leave 2 px of padding between assets on sheets, and label each with its name and native size.
- Anything smaller than 1 m is a 2–4 px cluster.
- Anything over 2 m needs a clear silhouette before any detail is added.

## Deviations and notes (no silent approximations)

- **Mockup street.** I read "two-lane street with a median" as **one 13 px lane per direction plus a 9 px parking strip** on each side for the parked cars. That makes the carriageway 8 + 9 + 13 + 12 + 13 + 9 + 8 = 72 px including sidewalks. Dashes separate the lanes from the parking strips.
- **Median.** It is 12 px (3 m); palm canopies (20 px) overhang the lanes. At the zebra crossing, the median is cut and paved through.
- **Person.** Drawn 3×2 (shoulders plus head) rather than 3×3, to stay readable next to an 8 px car.
- **Mockup colour count.** The mockup uses all 32 colours; the 128×96 sample scene uses 26.
- **Generation method.** Everything was produced procedurally by `tools/artgen/` (Node, no dependencies), writing palette indices directly. Sizes and palette are therefore exact, and the script checks palette compliance on every run. No image-generation model was used: such models cannot hold an exact grid or palette.
- **Known weaknesses:**
  - The sidewalk tile has a light two-pixel speck that visibly repeats every 16 px.
  - The palm reads more as a clean 8-point star than a feathery crown.
  - The 12×10 stall is small next to the mood references.

- **Update (kit v1):** image models were used after all, as a source only: output is supersampled, palette-snapped and checked (`tools/artgen_ai/`), so size and palette stay exact. Tiny or joint-based assets (sidewalk, <=8 px props) stay procedural.
