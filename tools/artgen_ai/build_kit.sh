#!/usr/bin/env bash
# Rebuild mapgen/kit/v1 from raw model output in art/gen_raw (see art/gen_raw/README.md).
# Everything not generated (small clutter, edges, markings) is copied from the placeholder kit.
set -euo pipefail
cd "$(dirname "$0")/../.."
PY="mapgen/.venv/bin/python -I"; P="$PY tools/artgen_ai/process.py"; R=art/gen_raw; K=mapgen/kit/v1
rm -rf $K; cp -r mapgen/kit/placeholder $K; rm -f $K/kit_sheet.png
sed -i '1,2d' $K/kit.yaml   # drop the GENERATED header so the generator never wipes this folder
mkdir -p $K/ground $K/roofs
# organic textures are cross-faded; cobble/parking are cut where they wrap cleanly; sidewalk and "ground" stay placeholder (generated joints misalign across tiles; generated ground is too stripy at map scale)
$P tiles $R/tex_cobblestone.png $K/ground/cobblestone 3 16 --noblend --win 20 --sat 0.75
$P tiles $R/tex_parking.png     $K/ground/parking     3 16 --noblend --win 32
$P tiles $R/tex_dirt.png $K/ground/dirt 3 16 --seed 3 --sat 1.0
for m in asphalt grass; do $P tiles $R/tex_$m.png $K/ground/$m 3 16 --seed 3 --sat 1.2; done
for m in slate concrete tar teal; do $P tiles $R/roof_$m.png $K/roofs/$m 2 16 --seed 5 --sat 1.3; done
for m in terracotta sand; do $P tiles $R/roof_$m.png $K/roofs/$m 2 16 --seed 5 --sat 0.85; done
# vehicles (face east, symmetric, ink outline)
V="--vehicle --stretch --sat 1.5"
$P sprite $R/ambulance.png $K/vehicles/ambulance.png 22 8 $V
$P sprite $R/bus.png       $K/vehicles/bus.png       48 10 $V --tol 90
for i in "0 taxi" "1 white" "2 blue" "3 pickup"; do set -- $i; $P sprite $R/car_$2.png $K/vehicles/car_$1.png 18 8 $V; done
# vegetation, stall, large props
$P sprite $R/palm.png   $K/vegetation/palm_0.png 20 20 --sat 1.3 --drop 30
$P sprite $R/tree_0.png $K/vegetation/tree_0.png 20 20 --sat 1.3 --drop 30
$PY - <<'PYE'
from PIL import Image
t = Image.open("mapgen/kit/v1/vegetation/tree_0.png")
t.transpose(Image.ROTATE_90).transpose(Image.FLIP_LEFT_RIGHT).save("mapgen/kit/v1/vegetation/tree_1.png")
PYE
$P sprite $R/tree_0.png $K/vegetation/shrub_0.png 6 6 --sat 1.3 --drop 30
$P sprite $R/food_stall.png $K/stalls/food_stall.png 12 10 --outline --sat 1.3 --tol 90
$P sprite $R/water_tank.png   $K/props/water_tank.png   8 8 --outline --sat 1.2 --tol 90
$P sprite $R/tinaco_white.png $K/props/tinaco_white.png 6 6 --outline --sat 1.2
$P sprite $R/tinaco_blue.png  $K/props/tinaco_blue.png  6 6 --outline --sat 1.2
$PY mapgen/kit/kit_check.py $K
$PY mapgen/kit/kit_sheet.py $K
# in-game vehicle sprites at the exact gameplay sizes (ambulance 24x12, car 18x10, microbus 28x12), facing east
G=game/assets/vehicles; mkdir -p $G
$P sprite $R/ambulance.png $G/ambulance_san_judas.png 24 12 $V
$P sprite $R/bus.png       $G/microbus.png            28 12 $V --tol 90
$P sprite $R/car_taxi.png  $G/taxi.png                18 10 $V
for c in white blue pickup; do $P sprite $R/car_$c.png $G/car_$c.png 18 10 $V; done
$PY - <<'PYE'  # rival ambulance: yellow body (palette 08/07 -> 26/25), blue cross (24 -> 31)
from PIL import Image
import numpy as np
im = np.array(Image.open("game/assets/vehicles/ambulance_san_judas.png"))
hx = lambda h: [int(h[i:i+2], 16) for i in (1, 3, 5)]
for src, dst in (("#ebe8e0", "#f2c14e"), ("#bfc4c9", "#e8803a"), ("#c8423b", "#4f7fc2")):
    im[(im[..., :3] == hx(src)).all(-1) & (im[..., 3] == 255), :3] = hx(dst)
Image.fromarray(im).save("game/assets/vehicles/ambulance_angel.png")
PYE
