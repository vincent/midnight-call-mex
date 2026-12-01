#!/usr/bin/env python3
"""check_pixel.py - checks for the pixel-art renderer (renderer: pixel). Works on build_map.py output folders.

    check_pixel.py same     A B [--only tiles,sem,...]  byte-identical files (regression / sem / determinism)
    check_pixel.py seams    OUT_512 OUT_256 --window CX,CY,N   stitched window identical across chunk sizes
    check_pixel.py palette  OUT --kit KIT                 every opaque pixel is a kit palette (or fallback) color
    check_pixel.py mapping  OUT --kit KIT                 sem class vs kit ground/roof colors (debug kit)
    check_pixel.py variants OUT --kit KIT                 every ground variant / roof family is used
    check_pixel.py samples  OUT_DIRS... --names N... --dest DIR   3x3-chunk crops (dense + green) at 2x
    check_pixel.py props    OUT                          props.json / street lamps vs sem/: none outside the map,
                                                         no solid footprint on a drivable cell
    check_pixel.py semdiff  A B [--allow median]         sem/ differs only where B's class is in --allow
Absolute pixel coordinates: tile (cx, cy) starts at ux = (gx_min + cx) * chunk_px, vy = (cy - gy_max - 1) * chunk_px.
"""
import argparse
import hashlib
import json
import sys
from pathlib import Path

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent))
from kit import load_kit  # noqa: E402


def manifest(out):
    return json.loads((Path(out) / "manifest.json").read_text())


def files(out, subs):
    out = Path(out)
    res = {}
    for s in subs:
        p = out / s
        for f in sorted(p.rglob("*")) if p.is_dir() else [p]:
            if f.is_file():
                res[f.relative_to(out).as_posix()] = hashlib.sha256(f.read_bytes()).hexdigest()
    return res


def cmd_same(a):
    subs = a.only.split(",")
    x, y = files(a.A, subs), files(a.B, subs)
    diff = sorted(k for k in set(x) | set(y) if x.get(k) != y.get(k))
    print(f"same: {len(x)} vs {len(y)} files in {subs}: {len(diff)} differ" + (f" {diff[:20]}" if diff else ""))
    return 1 if diff else 0


def stitch(out, ux0, vy0, size):
    """RGBA array of the absolute window [ux0, ux0+size) x [vy0, vy0+size) + bool 'covered' array."""
    m = manifest(out)
    cp, gx, gy = m["chunk_px"], m["grid_anchor"]["gx_min"], m["grid_anchor"]["gy_max"]
    img = np.zeros((size, size, 4), np.uint8)
    cov = np.zeros((size, size), bool)
    for cx, cy in m["chunks"]:
        tx, tv = (gx + cx) * cp, (cy - gy - 1) * cp
        c0, r0 = max(tx, ux0), max(tv, vy0)
        c1, r1 = min(tx + cp, ux0 + size), min(tv + cp, vy0 + size)
        if c1 <= c0 or r1 <= r0:
            continue
        t = np.asarray(Image.open(Path(out) / "tiles" / f"{cx}_{cy}.png").convert("RGBA"))
        img[r0 - vy0:r1 - vy0, c0 - ux0:c1 - ux0] = t[r0 - tv:r1 - tv, c0 - tx:c1 - tx]
        cov[r0 - vy0:r1 - vy0, c0 - ux0:c1 - ux0] = True
    return img, cov


def cmd_seams(a):
    m = manifest(a.A)
    cx, cy, n = (int(v) for v in a.window.split(","))
    cp = m["chunk_px"]
    ux0, vy0 = (m["grid_anchor"]["gx_min"] + cx) * cp, (cy - m["grid_anchor"]["gy_max"] - 1) * cp
    size = n * cp
    A, ca = stitch(a.A, ux0, vy0, size)
    B, cb = stitch(a.B, ux0, vy0, size)
    both = ca & cb
    d = (A != B).any(axis=-1) & both
    print(f"seams: window chunks ({cx},{cy}) +{n}x{n} of {cp}px = abs ux {ux0}..{ux0 + size}, vy {vy0}..{vy0 + size}; "
          f"covered by both {both.sum()} / {size * size} px; differing {int(d.sum())}")
    if d.any():
        rr, cc = np.nonzero(d)
        for r, c in list(zip(rr.tolist(), cc.tolist()))[:40]:
            print(f"  ux={ux0 + c} vy={vy0 + r}  {A[r, c].tolist()} vs {B[r, c].tolist()}")
    if a.save:
        Image.fromarray(A).save(a.save)
    return 1 if d.any() or not both.any() else 0


def kit_colors(kit):
    pal = {tuple(c) for c in kit.palette}
    return pal


def fallback_colors(out):
    st = __import__("yaml").safe_load((Path(out) / "style_used.yaml").read_text())
    fb = st["pixel"].get("fallback_ground") or {}
    cols = {}
    for cls, v in fb.items():
        if v in st["colors"] and isinstance(st["colors"][v], str):
            h = st["colors"][v].lstrip("#")
            cols[f"{cls}->colors.{v}"] = tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))
    return cols


def cmd_palette(a):
    kit = load_kit(a.kit)
    pal = kit_colors(kit)
    fb = fallback_colors(a.OUT)
    allowed = pal | set(fb.values())
    seen = {}
    m = manifest(a.OUT)
    for cx, cy in m["chunks"]:
        t = np.asarray(Image.open(Path(a.OUT) / "tiles" / f"{cx}_{cy}.png").convert("RGBA"))
        alpha = t[..., 3]
        if not np.isin(alpha, (0, 255)).all():
            print(f"palette: tile {cx}_{cy} has alpha other than 0/255")
            return 1
        rgb = t[..., :3][alpha == 255]
        u, c = np.unique(rgb.reshape(-1, 3), axis=0, return_counts=True)
        for col, k in zip(map(tuple, u.tolist()), c.tolist()):
            seen[col] = seen.get(col, 0) + k
    off = {c: k for c, k in seen.items() if c not in allowed}
    total = sum(seen.values())
    print(f"palette: {total} opaque px, {len(seen)} distinct colors; kit palette {len(pal)}; fallbacks "
          + ", ".join(f"{k} #{'%02x%02x%02x' % v} ({seen.get(v, 0)} px)" for k, v in fb.items()))
    print(f"palette: off-palette colors: {len(off)}" + (f" {sorted(off.items(), key=lambda x: -x[1])[:10]}" if off else ""))
    return 1 if off else 0


def tile_color_sets(kit):
    g = {n: {tuple(c) for im in s.images for c in np.asarray(im).reshape(-1, 3).tolist()} for n, s in kit.ground.items()}
    r = {f.id: {tuple(c) for im in f.images for c in np.asarray(im).reshape(-1, 3).tolist()} for f in kit.roofs}
    return g, r


def prop_mask(out, ux0, vy0, w, h, oe_px, on_px):
    """Pixels covered by any prop rectangle (props.json, world px) for a tile."""
    m = np.zeros((h, w), bool)
    pj = Path(out) / "props.json"
    if not pj.exists():
        return m
    if not hasattr(prop_mask, "cache"):
        prop_mask.cache = {}
    if out not in prop_mask.cache:
        items = json.loads(pj.read_text())["items"]
        prop_mask.cache[out] = np.array([it["rect"] for it in items], np.int64).reshape(-1, 4)
    R = prop_mask.cache[out]
    # world px -> abs: ux = x + oe_px, vy = y - on_px
    x0, y0 = R[:, 0] + oe_px - ux0, R[:, 1] - on_px - vy0
    sel = (x0 < w) & (x0 + R[:, 2] > 0) & (y0 < h) & (y0 + R[:, 3] > 0)
    for a, b, c, d in zip(x0[sel], y0[sel], R[sel, 2], R[sel, 3]):
        m[max(b, 0):max(b + d, 0), max(a, 0):max(a + c, 0)] = True
    return m


def cmd_mapping(a):
    kit = load_kit(a.kit)
    st = __import__("yaml").safe_load((Path(a.OUT) / "style_used.yaml").read_text())
    pc = st["pixel"]
    gcols, rcols = tile_color_sets(kit)
    road_grounds = {pc["class_to_ground"]["road"]} | set((pc.get("surface_to_ground") or {}).values())
    mark_cols = {tuple(c) for c in kit.markings.values()}
    sem = st["semantic"]
    want = {
        "road": set().union(*(gcols[g] for g in road_grounds)),
        "sidewalk": gcols[pc["class_to_ground"]["sidewalk"]],
        "grass": gcols[pc["class_to_ground"]["grass"]],
        "building": set().union(*rcols.values()),
    }
    if "median" in sem and "median" in pc["class_to_ground"]:
        want["median"] = gcols[pc["class_to_ground"]["median"]]
    m = manifest(a.OUT)
    cp, ppm = m["chunk_px"], m["px_per_m"]
    oe_px, on_px = round(m["origin_e"] * ppm), round(m["origin_n"] * ppm)
    gx, gy = m["grid_anchor"]["gx_min"], m["grid_anchor"]["gy_max"]
    k = cp // m["semantic_px"]
    agree = {c: [0, 0, 0] for c in want}   # match, match incl. markings, total
    margin = a.margin
    for cx, cy in m["chunks"]:
        t = np.asarray(Image.open(Path(a.OUT) / "tiles" / f"{cx}_{cy}.png").convert("RGBA"))
        s = np.asarray(Image.open(Path(a.OUT) / "sem" / f"{cx}_{cy}.png"))
        s = np.repeat(np.repeat(s, k, axis=0), k, axis=1)
        # distance-to-class-change margin
        near = np.zeros(s.shape, bool)
        for dr in range(-margin, margin + 1):
            for dc in range(-margin, margin + 1):
                sh = np.roll(np.roll(s, dr, 0), dc, 1)
                near |= sh != s
        near[:margin] = near[-margin:] = True
        near[:, :margin] = near[:, -margin:] = True
        ux0, vy0 = (gx + cx) * cp, (cy - gy - 1) * cp
        pm = prop_mask(a.OUT, ux0, vy0, cp, cp, oe_px, on_px)
        ok = ~near & ~pm & (t[..., 3] == 255)
        rgb = t[..., :3]
        for c, cols in want.items():
            sel = ok & (s == sem[c])
            if not sel.any():
                continue
            px = rgb[sel]
            key = px[:, 0].astype(np.int64) << 16 | px[:, 1].astype(np.int64) << 8 | px[:, 2]
            ck = np.array([r << 16 | g << 8 | b for r, g, b in cols], np.int64)
            mk = np.array([r << 16 | g << 8 | b for r, g, b in cols | mark_cols], np.int64)
            agree[c][0] += int(np.isin(key, ck).sum())
            agree[c][1] += int(np.isin(key, mk).sum())
            agree[c][2] += int(sel.sum())
    fail = 0
    for c, (n, nm, tot) in agree.items():
        r = n / tot if tot else float("nan")
        rm = nm / tot if tot else float("nan")
        flag = "OK " if r >= a.min else "LOW"
        fail |= r < a.min
        print(f"mapping: {flag} sem {c:9s} {tot:9d} px  kit {'roof' if c == 'building' else 'ground'} colors "
              f"{r:7.2%}   (+marking colors {rm:7.2%})")
    return 1 if fail else 0


def cmd_variants(a):
    kit = load_kit(a.kit)
    m = manifest(a.OUT)
    cp = m["chunk_px"]
    tiles = {}
    for n, s in kit.ground.items():
        for i, im in enumerate(s.images):
            tiles[np.asarray(im).tobytes()] = ("ground", n, i)
    for f in kit.roofs:
        for i, im in enumerate(f.images):
            tiles.setdefault(np.asarray(im).tobytes(), ("roof", f.id, i))
    # colors that only one roof family uses -> family presence even on roofs smaller than a 16 px block
    _, rcols = tile_color_sets(kit)
    gcols, _ = tile_color_sets(kit)
    other = set().union(*gcols.values()) | {tuple(c) for c in kit.markings.values()}
    uniq = {}
    for f, cols in rcols.items():
        rest = set().union(*(c for g, c in rcols.items() if g != f)) | other
        uniq[f] = cols - rest
    T = kit.tile_px
    used, fam_px = {}, {f: 0 for f in rcols}
    for cx, cy in m["chunks"]:
        t = np.asarray(Image.open(Path(a.OUT) / "tiles" / f"{cx}_{cy}.png").convert("RGBA"))
        rgb = np.ascontiguousarray(t[..., :3])
        for r in range(0, cp, T):
            for c in range(0, cp, T):
                b = rgb[r:r + T, c:c + T]
                hit = tiles.get(np.ascontiguousarray(b).tobytes())
                if hit:
                    used[hit] = used.get(hit, 0) + 1
        flat = rgb.reshape(-1, 3)
        key = flat[:, 0].astype(np.int64) << 16 | flat[:, 1].astype(np.int64) << 8 | flat[:, 2]
        for f, cols in uniq.items():
            if cols:
                fam_px[f] += int(np.isin(key, [r << 16 | g << 8 | b for r, g, b in cols]).sum())
    # ground blocks cut by edges/props never match whole: count blocks where one variant matches >= 60 % of px
    gv = {n: np.stack([np.asarray(im) for im in s.images]) for n, s in kit.ground.items()}
    soft = {}
    for cx, cy in m["chunks"][::7]:
        t = np.asarray(Image.open(Path(a.OUT) / "tiles" / f"{cx}_{cy}.png").convert("RGBA"))[..., :3]
        for r in range(0, cp, T):
            for c in range(0, cp, T):
                b = t[r:r + T, c:c + T]
                for n, v in gv.items():
                    mt = (v == b[None]).all(-1).mean(axis=(1, 2))
                    k = int(mt.argmax())
                    if mt[k] >= 0.6 and (mt > 0.6).sum() == 1:
                        soft[(n, k)] = soft.get((n, k), 0) + 1
    for (n, k), c in soft.items():
        used.setdefault(("ground", n, k), c)
    print("variants: blocks matched >=60% (sampled 1/7 chunks): " + ", ".join(f"{n}[{k}]={c}" for (n, k), c in sorted(soft.items())))
    unused = []
    for kind, n, i in sorted(set(tiles.values())):
        c = used.get((kind, n, i), 0)
        if kind == "ground" and not c:
            unused.append(f"ground.{n}[{i}]")
    print("variants: exact 16x16 block matches: " + ", ".join(f"{k}.{n}[{i}]={c}" for (k, n, i), c in sorted(used.items())))
    print("variants: roof family pixels (family-unique colors): " + ", ".join(f"{f}={c}" for f, c in fam_px.items()))
    unused += [f"roof family {f}" for f, c in fam_px.items() if not c and not any(u[1] == f for u in used)]
    print(f"variants: unused: {unused or 'none'}")
    return 1 if unused else 0


def cmd_samples(a):
    """Pick a dense window (most building cells) and a green window (most grass cells) from the first
    folder's sem/, crop the same absolute 3x3-chunk window from every folder, save at 2x nearest."""
    ref = a.OUTS[0]
    m = manifest(ref)
    st = __import__("yaml").safe_load((Path(ref) / "style_used.yaml").read_text())
    sem = st["semantic"]
    have = {tuple(c) for c in m["chunks"]}
    score = {}
    for cx, cy in have:
        s = np.asarray(Image.open(Path(ref) / "sem" / f"{cx}_{cy}.png"))
        score[(cx, cy)] = (int((s == sem["building"]).sum()), int(np.isin(s, (sem["grass"], sem["tree"])).sum()))
    best = {}
    for cx, cy in have:
        if all((cx + i, cy + j) in have for i in range(3) for j in range(3)):
            for k, name in enumerate(("dense", "green")):
                v = sum(score[(cx + i, cy + j)][k] for i in range(3) for j in range(3))
                if v > best.get(name, (-1,))[0]:
                    best[name] = (v, cx, cy)
    dest = Path(a.dest)
    dest.mkdir(parents=True, exist_ok=True)
    cp = m["chunk_px"]
    for name, (_, cx, cy) in best.items():
        ux0, vy0 = (m["grid_anchor"]["gx_min"] + cx) * cp, (cy - m["grid_anchor"]["gy_max"] - 1) * cp
        for out, label in zip(a.OUTS, a.names):
            img, _ = stitch(out, ux0, vy0, 3 * cp)
            im = Image.fromarray(img).resize((6 * cp, 6 * cp), Image.NEAREST)
            p = dest / f"{name}_{label}.png"
            im.save(p, optimize=True)
            print(f"samples: {p} (chunks {cx},{cy} +3x3)")
    return 0


class SemGrid:
    """Class id lookup in world px (x right, y down) from an output folder's sem/ chunks. -1 = no chunk."""

    def __init__(self, out):
        self.out = Path(out)
        m = manifest(out)
        self.cp, self.sp = m["chunk_px"], m["semantic_px"]
        self.cs = self.cp / self.sp                    # world px per sem cell
        self.ids = m["semantic_classes"]
        self.chunks = {tuple(c) for c in m["chunks"]}
        self.cache = {}

    def tile(self, cx, cy):
        k = (cx, cy)
        if k not in self.cache:
            self.cache[k] = (np.asarray(Image.open(self.out / "sem" / f"{cx}_{cy}.png"))
                             if k in self.chunks else None)
        return self.cache[k]

    def cell(self, i, j):
        """Class of sem cell (i, j) (column, row in world cells)."""
        per = self.sp
        t = self.tile(i // per, j // per)
        return -1 if t is None else int(t[j % per, i % per])

    def at(self, x, y):
        return self.cell(int(np.floor(x / self.cs)), int(np.floor(y / self.cs)))

    def cells_in(self, x, y, w, h):
        """Classes of the cells whose centre is inside the rect, or of the cell under its centre if none."""
        cs = self.cs
        i0, i1 = int(np.ceil(x / cs - 0.5)), int(np.floor((x + w) / cs - 0.5))
        j0, j1 = int(np.ceil(y / cs - 0.5)), int(np.floor((y + h) / cs - 0.5))
        if i1 < i0 or j1 < j0:
            return [self.at(x + w / 2, y + h / 2)]
        return [self.cell(i, j) for j in range(j0, j1 + 1) for i in range(i0, i1 + 1)]


def cmd_props(a):
    g = SemGrid(a.OUT)
    out = Path(a.OUT)
    drivable = {g.ids[k] for k in ("road", "crosswalk", "parking") if k in g.ids}
    void = g.ids.get("void", 0)
    items = json.loads((out / "props.json").read_text())["items"]
    outside, on_drive, n_solid = [], [], 0
    for it in items:
        if it["surface"] == "roof":
            continue
        x, y, w, h = it["rect"]
        if any(c in (-1, void) for c in (g.at(x, y), g.at(x + w - 1, y + h - 1), g.at(x + w - 1, y), g.at(x, y + h - 1))):
            outside.append(it)
        if it.get("solid"):
            n_solid += 1
            hx, hy, hw, hh = it.get("hit") or it["rect"]
            if any(c in drivable for c in g.cells_in(hx, hy, hw, hh)):
                on_drive.append(it)
    furn = json.loads((out / "furniture.json").read_text())["items"]
    lamps = [f for f in furn if f["kind"] == "street_lamp"]
    lamp_out = [f for f in lamps if g.at(f["x"], f["y"]) in (-1, void)]
    print(f"props: {len(items)} items ({n_solid} solid, off roofs); outside the map {len(outside)}; "
          f"solid footprint on a drivable cell {len(on_drive)}; street lamps outside the map {len(lamp_out)} / {len(lamps)}")
    for lbl, lst in (("outside", outside), ("on drivable", on_drive)):
        for it in lst[:10]:
            print(f"  {lbl}: {it['id']} rect {it['rect']} hit {it.get('hit')} road_class {it.get('road_class')}")
    # the sem grid is rasterized by PIL (coarser, slightly different edges than the exact placement geometry), so a
    # sprite exactly at the clearance limit can disagree by one cell: allow a tiny fraction
    lim = a.tolerance * max(n_solid, 1)
    return 1 if len(outside) > lim or len(on_drive) > lim or len(lamp_out) > lim else 0


def cmd_semdiff(a):
    A, B = SemGrid(a.A), SemGrid(a.B)
    allow = {B.ids[n] for n in a.allow.split(",")}
    keys = sorted(A.chunks | B.chunks)
    changed = bad = 0
    bad_pairs = {}
    for cx, cy in keys:
        ta, tb = A.tile(cx, cy), B.tile(cx, cy)
        if ta is None or tb is None:
            bad += 1
            continue
        d = ta != tb
        changed += int(d.sum())
        nb = d & ~np.isin(tb, list(allow))
        if nb.any():
            bad += int(nb.sum())
            for va, vb in zip(ta[nb].tolist(), tb[nb].tolist()):
                bad_pairs[(va, vb)] = bad_pairs.get((va, vb), 0) + 1
    print(f"semdiff: {len(keys)} chunks, {changed} cells differ, {bad} not explained by B in {sorted(allow)}"
          + (f"; A->B {sorted(bad_pairs.items(), key=lambda kv: -kv[1])[:10]}" if bad_pairs else ""))
    return 1 if bad else 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sp = ap.add_subparsers(dest="cmd", required=True)
    p = sp.add_parser("same"); p.add_argument("A"); p.add_argument("B")
    p.add_argument("--only", default="tiles,sem,pois.json,furniture.json,roads.json,preview.png")
    p = sp.add_parser("seams"); p.add_argument("A"); p.add_argument("B"); p.add_argument("--window", required=True)
    p.add_argument("--save")
    for n in ("palette", "mapping", "variants"):
        p = sp.add_parser(n); p.add_argument("OUT"); p.add_argument("--kit", required=True)
        if n == "mapping":
            p.add_argument("--margin", type=int, default=2)
            p.add_argument("--min", type=float, default=0.97)
    p = sp.add_parser("samples"); p.add_argument("OUTS", nargs="+"); p.add_argument("--names", nargs="+", required=True)
    p.add_argument("--dest", required=True)
    p = sp.add_parser("props"); p.add_argument("OUT")
    p.add_argument("--tolerance", type=float, default=0.001, help="allowed fraction of failures (sem raster noise)")
    p = sp.add_parser("semdiff"); p.add_argument("A"); p.add_argument("B"); p.add_argument("--allow", default="median")
    a = ap.parse_args()
    sys.exit(globals()[f"cmd_{a.cmd}"](a))


if __name__ == "__main__":
    main()
