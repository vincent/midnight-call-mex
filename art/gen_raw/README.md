# Raw image-model output (kit v1)

Source images for `mapgen/kit/v1/`, generated with `google/gemini-3.1-flash-image` via OpenRouter
(about $0.067 per image, 1K). Sprites were asked for on a flat magenta/cyan key background, textures as
"seamless top-down texture on a coarse 64x64 grid".

Rebuild the kit from these: `tools/artgen_ai/build_kit.sh` (chroma-key, supersample, per-cell palette-mode downscale
to native size, snap to the 32 style-v1 colours in Lab, hard alpha, 1 px ink outline on vehicles, vertical symmetry for
vehicles, seam-checked random windows for tiles), then `kit_check.py` + `kit_sheet.py`.

Not generated (copied from `placeholder/`): sidewalk and "ground" tiles (generated joints misalign across variants; generated ground is too stripy at map scale), <=8 px clutter props, edges, markings.
`tools/artgen_ai/preview.py KIT OUT.png` composes a small street scene to compare kits.
