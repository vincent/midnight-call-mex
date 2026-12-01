"""Compose a small street scene from a kit, 4x nearest, to compare kits side by side. Usage: preview.py KIT OUT.png"""
import sys, random
from pathlib import Path
from PIL import Image
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "mapgen"))
from kit import load_kit
k = load_kit(sys.argv[1]); R = random.Random(4)
W, H = 160, 96
im = Image.new("RGBA", (W, H))
def fill(x0, y0, x1, y1, mat):
    for y in range(y0, y1, 16):
        for x in range(x0, x1, 16):
            t = R.choice(k.ground[mat].images); im.paste(t.crop((0, 0, min(16, x1 - x), min(16, y1 - y))), (x, y))
fill(0, 0, W, H, "grass"); fill(0, 0, W, 16, "sidewalk"); fill(0, 16, W, 64, "asphalt"); fill(0, 64, W, 80, "sidewalk"); fill(0, 80, W, H, "cobblestone")
for i, fam in enumerate(k.roofs[:6] if hasattr(k, "roofs") else []):
    pass
def spr(img, x, y):
    im.alpha_composite(img.convert("RGBA"), (x, y))
def pick(v): return v.images[0] if hasattr(v, "images") else v
veh = k.vehicles
for x, car in zip((6, 40, 74, 110), veh["car"].images): spr(car, x, 24)
spr(pick(veh["ambulance"]), 20, 44); spr(pick(veh["bus"]), 100, 44)
for x in (10, 60, 120):
    for s in k.vegetation:
        if s.id == "palm" and x == 10: spr(s.images[0], 4, 58)
        if s.id == "tree": spr(s.images[0], 60 if x == 60 else 130, 74)
for s in k.stalls: spr(s.images[0], 90, 66)
im.resize((W * 4, H * 4), Image.NEAREST).save(sys.argv[2])
