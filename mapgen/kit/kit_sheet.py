"""Contact sheet for an art kit: every asset on a labeled grid at 4x nearest-neighbour.

    python3 -I kit_sheet.py path/to/kit        # writes path/to/kit/kit_sheet.png

Labels show the asset name and its NATIVE size. Ground classes also get a 3x3 mixed-variant repeat
(seams show up there) and roof families a small roof patch with the parapet drawn around it.
The sheet itself is not an asset: it is excluded from palette checks and from the unreferenced-file check.
"""
from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

SCALE = 4
MAX_W = 1280
PAD = 10
BG = (255, 255, 255)
CHECK = ((236, 236, 236), (214, 214, 214))
INK = (20, 20, 20)
HEAD = (120, 30, 30)
FRAME = (150, 150, 150)


def _load_kit_module():
    here = Path(__file__).resolve().parent
    name = "mapgen_kit_core"
    if name in sys.modules:
        return sys.modules[name]
    spec = importlib.util.spec_from_file_location(name, here / "kit.py")
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


def _swatch(colors, w=8, h=8) -> Image.Image:
    im = Image.new("RGBA", (w * len(colors), h))
    for i, c in enumerate(colors):
        im.paste(tuple(c) + (255,), (i * w, 0, (i + 1) * w, h))
    return im


def _tiled(images, n=3) -> Image.Image:
    t = images[0].size[0]
    out = Image.new("RGB", (t * n, t * n))
    for y in range(n):
        for x in range(n):
            out.paste(images[(x * 7 + y * 3 + x * y) % len(images)], (x * t, y * t))
    return out


def _roof_patch(fam, size=24) -> Image.Image:
    t = fam.images[0].size[0]
    out = Image.new("RGB", (size, size))
    for y in range(0, size, t):
        for x in range(0, size, t):
            out.paste(fam.images[(x // t + y // t) % len(fam.images)], (x, y))
    d = ImageDraw.Draw(out)
    for i in range(fam.parapet_width_px):
        d.rectangle((i, i, size - 1 - i, size - 1 - i), outline=fam.parapet)
    return out


def _sections(kit):
    S = []
    items = []
    for g in kit.ground.values():
        items += [(f"{f.stem} {im.size[0]}x{im.size[1]}", im) for f, im in zip(g.files, g.images)]
        items.append((f"{g.name} 3x3 repeat", _tiled(g.images)))
    S.append(("ground (tile_px %d)" % kit.tile_px, items))
    items = []
    for r in kit.roofs:
        items += [(f"{f.stem} {im.size[0]}x{im.size[1]}", im) for f, im in zip(r.files, r.images)]
        items.append((f"{r.id} roof+parapet {r.parapet_width_px}px", _roof_patch(r)))
    S.append(("roofs", items))
    S.append(("edges (highlight | shadow)",
              [(f"{k} w{e.width_px}", _swatch([e.highlight, e.shadow])) for k, e in kit.edges.items()]))

    def sprites(lst):
        out = []
        for s in lst:
            for i, (f, im) in enumerate(zip(s.files, s.images)):
                suffix = f"_{i}" if len(s.files) > 1 else ""
                out.append((f"{s.id}{suffix} {s.size_px[0]}x{s.size_px[1]} @{s.anchor[0]},{s.anchor[1]}", im))
        return out

    c = kit.clothesline
    S.append(("props (label: name WxH @anchor)", sprites(kit.props) + [
        (f"clothesline pole {c.pole_size_px[0]}x{c.pole_size_px[1]}", c.pole_image),
        ("clothesline line+hang", _swatch([c.line_color, *c.hang_colors]))]))
    S.append(("vegetation", sprites(kit.vegetation)))
    items = []
    for v in kit.vehicles.values():
        for i, (f, im) in enumerate(zip(v.files, v.images)):
            suffix = f"_{i}" if len(v.files) > 1 else ""
            items.append((f"{v.id}{suffix} {v.size_px[0]}x{v.size_px[1]} (faces east)", im))
    S.append(("vehicles", items))
    S.append(("stalls", sprites(kit.stalls)))
    S.append(("markings", [(k, _swatch([c_])) for k, c_ in kit.markings.items()]))
    S.append((f"palette ({len(kit.palette)} colors)", [("palette", _swatch(kit.palette, 6, 6))]))
    return S


def render_sheet(kit) -> Image.Image:
    font = ImageFont.load_default()
    probe = ImageDraw.Draw(Image.new("RGB", (1, 1)))

    def tw(s):
        b = probe.textbbox((0, 0), s, font=font)
        return b[2] - b[0], b[3] - b[1]

    line_h = tw("Ag")[1] + 4
    # layout pass
    placed = []      # (x, y, label, image) and headers
    headers = []
    y = PAD
    title = f"{kit.path.name}  -  {SCALE}x nearest-neighbour, labels show native px"
    headers.append((PAD, y, title))
    y += line_h + 6
    width = 0
    for name, items in _sections(kit):
        headers.append((PAD, y, name))
        y += line_h + 2
        x, row_h = PAD, 0
        for label, im in items:
            w = max(im.size[0] * SCALE, tw(label)[0])
            h = im.size[1] * SCALE + line_h
            if x + w > MAX_W - PAD and x > PAD:
                x, y, row_h = PAD, y + row_h + PAD, 0
            placed.append((x, y, label, im))
            x += w + PAD * 2
            row_h = max(row_h, h)
            width = max(width, x)
        y += row_h + PAD * 2
    W, H = min(max(width, 400), MAX_W), y
    sheet = Image.new("RGB", (W, H), BG)
    d = ImageDraw.Draw(sheet)
    for x, y, text in headers:
        d.text((x, y), text, fill=HEAD, font=font)
    for x, y, label, im in placed:
        big = im.convert("RGBA").resize((im.size[0] * SCALE, im.size[1] * SCALE), Image.NEAREST)
        bw, bh = big.size
        cell = Image.new("RGB", (bw, bh))
        cd = ImageDraw.Draw(cell)
        for cy in range(0, bh, 8):
            for cx in range(0, bw, 8):
                cd.rectangle((cx, cy, cx + 7, cy + 7), fill=CHECK[((cx + cy) // 8) % 2])
        cell.paste(big, (0, 0), big)
        sheet.paste(cell, (x, y))
        d.rectangle((x - 1, y - 1, x + bw, y + bh), outline=FRAME)
        d.text((x, y + bh + 2), label, fill=INK, font=font)
    return sheet


def write_sheet(kit_dir: str | Path) -> Path:
    core = _load_kit_module()
    kit = core.load_kit(kit_dir)
    out = Path(kit.path) / core.SHEET_NAME
    render_sheet(kit).save(out, optimize=False)
    return out


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: python3 -I kit_sheet.py path/to/kit")
    print(write_sheet(sys.argv[1]))
