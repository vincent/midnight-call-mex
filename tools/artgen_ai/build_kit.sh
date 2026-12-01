#!/usr/bin/env bash
# Rebuild mapgen/kit/v1 from raw model output in art/gen_raw (see art/gen_raw/README.md).
# Everything not generated (small clutter, edges, markings) is copied from the placeholder kit.
set -euo pipefail
cd "$(dirname "$0")/../.."
PY="mapgen/.venv/bin/python -I"; P="$PY tools/artgen_ai/process.py"; R=art/gen_raw; K=mapgen/kit/v1
rm -rf $K; cp -r mapgen/kit/placeholder $K; rm -f $K/kit_sheet.png
sed -i '1,2d' $K/kit.yaml   # drop the GENERATED header so the generator never wipes this folder
mkdir -p $K/ground $K/roofs
# organic textures are cross-faded; cobble/parking are cut where they wrap cleanly; sidewalk stays placeholder (generated joints do not align across tiles)
$P tiles $R/tex_cobblestone.png $K/ground/cobblestone 3 16 --noblend --win 20 --sat 0.75
$P tiles $R/tex_parking.png     $K/ground/parking     3 16 --noblend --win 32
$P tiles $R/tex_dirt.png $K/ground/dirt 3 16 --seed 3 --sat 1.0
for m in asphalt grass ground; do $P tiles $R/tex_$m.png $K/ground/$m 3 16 --seed 3 --sat 1.2; done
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
