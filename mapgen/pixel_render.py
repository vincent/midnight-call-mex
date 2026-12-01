"""pixel_render.py - pixel-art renderer for build_map.py (`renderer: pixel` in style.yaml).

Paints each visual chunk with an art kit (mapgen/kit/) instead of flat colors. The semantic grid is NOT
produced here: build_map.render_chunk() still draws sem/ with the flat code, so collision never depends on art.

Chunk independence. Every output pixel is a function of its absolute position only, never of the chunk it
falls in. All work happens in ABSOLUTE integer pixel coordinates of the map frame:

    ux = floor(E * px_per_m)          (column, grows east)
    uy = floor(N * px_per_m)          (row, grows north)
    vy = -uy - 1                      (the same row counted downwards, i.e. image order)

  * Geometry is rasterized by our own scanline (pixel-centre rule, float64, from absolute coordinates).
    PIL's polygon fill is not used: it truncates vertices to int (towards zero) and scans in float32, so the
    same polygon drawn at a different offset can differ by a pixel.
  * Textures are sampled at (vy % 16, ux % 16) (vy so tiles appear upright), variants are picked per 16 px
    block with crc32(f"{seed}:ground:{ux//16}:{uy//16}").
  * Props are placed ONCE for the whole map (prepare(), in the parent before the worker pool forks) and each
    chunk draws the ones overlapping it (STRtree query), clipped, with negative offsets where needed.
  * Each chunk is rendered with a halo of halo_px pixels so neighbour lookups (edges, parapets) see the same
    pixels as the neighbouring chunk does. Halo >= widest edge / parapet.
"""
from __future__ import annotations

import hashlib
import json
import math
import time
import zlib
from pathlib import Path

import numpy as np
import shapely
from shapely import STRtree, box

from kit import load_kit

# --------------------------------------------------------------------------- rasterizer (absolute pixels)


def _flatten_polygons(geoms):
    """-> (polygons array, owner index into geoms), order preserved, non-polygon parts dropped."""
    geoms = np.asarray(geoms, dtype=object)
    owner = np.arange(len(geoms))
    while len(geoms):
        t = shapely.get_type_id(geoms)
        if not (t >= 4).any():
            break
        geoms, idx = shapely.get_parts(geoms, return_index=True)
        owner = owner[idx]
    if not len(geoms):
        return geoms, owner
    keep = shapely.get_type_id(geoms) == 3
    return geoms[keep], owner[keep]


def scan_polygons(geoms, ppm, ox, oy, w, h):
    """Exact even-odd scanline of polygons on the window [ox, ox+w) x [oy, oy+h) (absolute ux, vy).
    A pixel is inside when its centre is inside. Returns (geom index, row, col0, col1) arrays of horizontal
    runs [col0, col1) in window coordinates, sorted by geom index (= draw order) then row."""
    empty = (np.empty(0, np.int64),) * 4
    polys, owner = _flatten_polygons(geoms)
    if not len(polys):
        return empty
    rings, ring_poly = shapely.get_rings(polys, return_index=True)
    xy, ci = shapely.get_coordinates(rings, return_index=True)
    X = xy[:, 0] * ppm
    V = -(xy[:, 1] * ppm)
    same = ci[1:] == ci[:-1]
    xa, va, xb, vb = X[:-1][same], V[:-1][same], X[1:][same], V[1:][same]
    part = ring_poly[ci[:-1][same]]
    # one orientation per edge, so an edge shared by two polygons gives bit-identical crossings
    sw = (va > vb) | ((va == vb) & (xa > xb))
    xa, xb = np.where(sw, xb, xa), np.where(sw, xa, xb)
    va, vb = np.where(sw, vb, va), np.where(sw, va, vb)
    # rows whose centre vy+0.5 is in [va, vb)
    r0 = np.maximum(np.ceil(va - 0.5).astype(np.int64), oy)
    r1 = np.minimum(np.ceil(vb - 0.5).astype(np.int64), oy + h)
    n = np.maximum(r1 - r0, 0)
    sel = n > 0
    if not sel.any():
        return empty
    xa, va, xb, vb, part, r0, n = xa[sel], va[sel], xb[sel], vb[sel], part[sel], r0[sel], n[sel]
    e = np.repeat(np.arange(len(n)), n)
    start = np.cumsum(n) - n
    vy = r0[e] + (np.arange(int(n.sum())) - start[e])
    xc = xa[e] + (vy + 0.5 - va[e]) * (xb[e] - xa[e]) / (vb[e] - va[e])
    col = np.ceil(xc - 0.5).astype(np.int64)
    pe = part[e]
    o = np.lexsort((col, vy, pe))
    col, vy, pe = col[o], vy[o], pe[o]
    # closed rings cross every scanline an even number of times; guard anyway
    key_change = np.r_[True, (pe[1:] != pe[:-1]) | (vy[1:] != vy[:-1])]
    gid = np.cumsum(key_change) - 1
    cnt = np.bincount(gid)
    ok = (cnt % 2 == 0)[gid]
    col, vy, pe = col[ok], vy[ok], pe[ok]
    c0 = np.clip(col[0::2] - ox, 0, w)
    c1 = np.clip(col[1::2] - ox, 0, w)
    row = vy[0::2] - oy
    pe = pe[0::2]
    keep = c1 > c0
    return owner[pe[keep]], row[keep], c0[keep], c1[keep]


def scan_lines(lines, ppm, ox, oy, w, h):
    """1-px lines (no AA): for each segment, one pixel per column (x-major) or per row (y-major), from
    absolute coordinates. Returns (line index, row, col) in window coordinates, in input order."""
    empty = (np.empty(0, np.int64),) * 3
    if not len(lines):
        return empty
    xy, ci = shapely.get_coordinates(np.asarray(lines, dtype=object), return_index=True)
    X = xy[:, 0] * ppm
    V = -(xy[:, 1] * ppm)
    same = ci[1:] == ci[:-1]
    xa, va, xb, vb = X[:-1][same], V[:-1][same], X[1:][same], V[1:][same]
    li = ci[:-1][same]
    out_l, out_r, out_c = [], [], []
    xmaj = np.abs(xb - xa) >= np.abs(vb - va)
    for major in (True, False):
        s = xmaj if major else ~xmaj
        if not s.any():
            continue
        a, b, c, d, l = (xa[s], xb[s], va[s], vb[s], li[s]) if major else (va[s], vb[s], xa[s], xb[s], li[s])
        sw = a > b
        a, b = np.where(sw, b, a), np.where(sw, a, b)
        c, d = np.where(sw, d, c), np.where(sw, c, d)
        lo, size = (ox, w) if major else (oy, h)
        k0 = np.maximum(np.ceil(a - 0.5).astype(np.int64), lo)
        k1 = np.minimum(np.ceil(b - 0.5).astype(np.int64), lo + size)
        n = np.maximum(k1 - k0, 0)
        if not n.sum():
            continue
        e = np.repeat(np.arange(len(n)), n)
        start = np.cumsum(n) - n
        k = k0[e] + (np.arange(int(n.sum())) - start[e])
        m = np.floor(c[e] + (k + 0.5 - a[e]) * (d[e] - c[e]) / (b[e] - a[e])).astype(np.int64)
        if major:
            col, row = k - ox, m - oy
        else:
            row, col = k - oy, m - ox
        ok = (row >= 0) & (row < h) & (col >= 0) & (col < w)
        out_l.append(l[e][ok])
        out_r.append(row[ok])
        out_c.append(col[ok])
    if not out_l:
        return empty
    li, rr, cc = np.concatenate(out_l), np.concatenate(out_r), np.concatenate(out_c)
    o = np.argsort(li, kind="stable")          # draw order: later lines win
    return li[o], rr[o], cc[o]


def paint_runs(runs, values, rasters):
    """Painter's algorithm: rasters = [(array, per-geom value array or scalar), ...]."""
    g, r, a, b = runs
    if not len(g):
        return
    for gi, rr, aa, bb in zip(g.tolist(), r.tolist(), a.tolist(), b.tolist()):
        for arr, val in rasters:
            arr[rr, aa:bb] = val if np.isscalar(val) else val[gi]


# --------------------------------------------------------------------------- state built once (parent)

def _rgb(h):
    h = h.lstrip("#")
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


class PixelState:
    pass


def _resolve_kit_path(cfg, cfg_path, cli_kit):
    if cli_kit:
        return Path(cli_kit).resolve()
    p = Path(cfg["pixel"]["kit"])
    return p if p.is_absolute() else (Path(cfg_path).resolve().parent / p).resolve()


def prepare(cfg, cfg_path, cli_kit, ppm, chunk_px, roads, layers, area_rows, pois, origin, scatter, log):
    """Load the kit, build lookup tables and place every prop of the map. Runs once, before the fork."""
    pc = cfg["pixel"]
    P = PixelState()
    P.kit_path = _resolve_kit_path(cfg, cfg_path, cli_kit)
    kit = load_kit(P.kit_path)
    P.kit = kit
    P.kit_sha = hashlib.sha256((P.kit_path / "kit.yaml").read_bytes()).hexdigest()
    if int(round(ppm)) != kit.px_per_m or ppm != kit.px_per_m:
        raise SystemExit(f"pixel renderer: scale.px_per_m={ppm} but the kit is drawn at {kit.px_per_m} px/m")
    P.seed = cfg["seed"]
    P.halo = int(pc["halo_px"])
    T = kit.tile_px
    P.tile = T
    widths = [e.width_px for e in kit.edges.values()] + [r.parapet_width_px for r in kit.roofs]
    if P.halo < max(widths):
        raise SystemExit(f"pixel.halo_px={P.halo} is smaller than the widest kit edge/parapet ({max(widths)})")

    # ---- visual classes
    sem = cfg["semantic"]
    c2g = pc["class_to_ground"]
    s2g = pc.get("surface_to_ground") or {}
    road_grounds = [c2g["road"]] + sorted(set(s2g.values()) - {c2g["road"]})
    names = ["ground", "grass", "water", "sidewalk", "building", "path", "parking", "crosswalk", "steps", "rail",
             "median"]
    names += [f"road:{g}" for g in road_grounds]
    P.names = names
    P.cid = {n: i for i, n in enumerate(names)}
    P.sem_to_cid = {v: P.cid[k] for k, v in sem.items() if k in P.cid}
    P.road_cid = {g: P.cid[f"road:{g}"] for g in road_grounds}
    P.surface_cid = {s: P.road_cid[g] for s, g in s2g.items()}
    P.default_road_cid = P.road_cid[c2g["road"]]

    # paint source per class: ("ground", array n x T x T x 3) | ("color", rgb) | ("roof", None)
    colors = cfg["colors"]
    fb = pc.get("fallback_ground") or {}
    P.src, P.fallback_colors = [], {}
    cls_ground = {}
    for n in names:
        if n == "building":
            P.src.append(("roof", None))
            continue
        g = n.split(":", 1)[1] if n.startswith("road:") else c2g.get(n)
        if g is None or g not in kit.ground:
            g = fb.get(n, g)
        if g in kit.ground:
            cls_ground[n] = g
            P.src.append(("ground", np.stack([np.asarray(im) for im in kit.ground[g].images])))
        elif g in colors and isinstance(colors[g], str):
            P.src.append(("color", _rgb(colors[g])))
            P.fallback_colors[n] = colors[g]
        else:
            raise SystemExit(f"pixel renderer: no kit ground or style color for visual class '{n}' "
                             f"(class_to_ground / fallback_ground)")
    P.class_ground = cls_ground

    # edges: lookup tables over class ids. Key "A|B": B raised, A lower; anything with "building" is applied
    # after the roofs, with the building raised. `edge_alias` lets a class use another one's edges (median: the
    # road|sidewalk curb) without a kit change.
    alias = pc.get("edge_alias") or {}

    def names_of(n):
        base = "road" if n.startswith("road:") else n
        return {base, cls_ground.get(n, base)} | ({alias[base]} if base in alias else set())

    def table(side, other):
        if side == "any":
            return np.array([not (other in names_of(n)) for n in names])
        return np.array([side in names_of(n) for n in names])

    P.ground_edges, P.building_edges = [], []
    for key, e in kit.edges.items():
        a, b = e.a, e.b
        if "building" in (a, b):
            other = b if a == "building" else a
            P.building_edges.append((other, np.array(e.highlight, np.uint8), np.array(e.shadow, np.uint8),
                                     e.width_px))
            continue
        P.ground_edges.append((table(a, b), table(b, a), np.array(e.highlight, np.uint8),
                               np.array(e.shadow, np.uint8), e.width_px))

    # roofs: per building (bid = index + 1) family and variant
    fam_ids = [r.id for r in kit.roofs]
    by_type = pc.get("roof_family_by_building") or {}
    bad = sorted({f for f in by_type.values() if f not in fam_ids})
    if bad:
        raise SystemExit(f"pixel.roof_family_by_building: unknown kit roof families {bad} (kit has {fam_ids})")
    B = layers["buildings"]
    nb = len(B)
    P.roof_fam = np.full(nb + 1, -1, np.int32)
    P.roof_var = np.zeros(nb + 1, np.int64)
    for i in range(nb):
        oid, bt = B.attrs["oid"][i], B.attrs["btype"][i]
        h = zlib.crc32(f"{P.seed}:{oid}".encode())
        f = fam_ids.index(by_type[bt]) if bt in by_type else h % len(fam_ids)
        P.roof_fam[i + 1] = f
        P.roof_var[i + 1] = zlib.crc32(f"{P.seed}:roofvar:{oid}".encode())
    P.roof_tiles = [np.stack([np.asarray(im) for im in r.images]) for r in kit.roofs]
    P.parapet = np.array([r.parapet for r in kit.roofs], np.uint8)
    P.parapet_w = np.array([r.parapet_width_px for r in kit.roofs], np.int32)

    # markings: flat color key -> index into P.mark_rgb (0 = none)
    m2k = pc["markings_to_kit"]
    P.mark_keys = sorted(m2k)
    P.mark_idx = {k: i + 1 for i, k in enumerate(P.mark_keys)}
    P.mark_rgb = np.array([(0, 0, 0)] + [kit.markings[m2k[k]] for k in P.mark_keys], np.uint8)

    # sprites: (kind, id) -> [RGBA arrays per variant]
    P.sprites = {}
    for s in (*kit.props, *kit.vegetation, *kit.stalls):
        P.sprites[(s.kind, s.id)] = [np.asarray(im) for im in s.images]
    P.sprites[("clothesline", "pole")] = [np.asarray(kit.clothesline.pole_image)]

    # ---- global prop placement
    t = time.time()
    place_props(P, cfg, ppm, roads, layers, area_rows, pois, origin, scatter)
    log(f"pixel: kit {P.kit_path.name} ({P.kit_sha[:12]}), {len(P.placements)} placements "
        f"{json.dumps(P.counts, sort_keys=True)} in {time.time() - t:.1f}s")
    return P


# --------------------------------------------------------------------------- prop placement

class Placer:
    """Spatial hash of placed sprite rectangles (absolute px, [x0, x1) x [v0, v1)).
    Enforces: no rectangle overlaps another (all surfaces), and min spacing between anchors of the same
    spacing group (max of both sprites' min_spacing_px)."""

    def __init__(self, cell=32):
        self.cell = cell
        self.cells = {}
        self.max_spacing = 0

    def _keys(self, x0, v0, x1, v1):
        c = self.cell
        for gx in range(x0 // c, (x1 - 1) // c + 1):
            for gy in range(v0 // c, (v1 - 1) // c + 1):
                yield gx, gy

    def free(self, rect, anchor, spacing, group):
        x0, v0, x1, v1 = rect
        s = max(spacing, self.max_spacing)
        ax, av = anchor
        q = (min(x0, ax - s), min(v0, av - s), max(x1, ax + s + 1), max(v1, av + s + 1))
        seen = set()
        for k in self._keys(*q):
            for it in self.cells.get(k, ()):
                if id(it) in seen:
                    continue
                seen.add(id(it))
                r2, a2, s2, g2 = it
                if x0 < r2[2] and r2[0] < x1 and v0 < r2[3] and r2[1] < v1:
                    return False
                if g2 == group:
                    m = max(spacing, s2)
                    if (ax - a2[0]) ** 2 + (av - a2[1]) ** 2 < m * m:
                        return False
        return True

    def add(self, rect, anchor, spacing, group):
        it = (rect, anchor, spacing, group)
        self.max_spacing = max(self.max_spacing, spacing)
        for k in self._keys(*rect):
            self.cells.setdefault(k, []).append(it)


def _weighted(rng, sprites):
    w = np.array([s.weight for s in sprites], float)
    return sprites[int(rng.choice(len(sprites), p=w / w.sum()))]


def _rect_box(rect, ppm):
    x0, v0, x1, v1 = rect
    return box(x0 / ppm, -v1 / ppm, x1 / ppm, -v0 / ppm)


def footprint_rect(sp, ax, av):
    """Collision rectangle of a sprite anchored at (ax, av): `footprint_px` centred on the anchor, or the whole
    sprite rectangle. Absolute px, [x0, x1) x [v0, v1)."""
    if getattr(sp, "footprint_px", None):
        fw, fh = sp.footprint_px
        return (ax - fw // 2, av - fh // 2, ax - fw // 2 + fw, av - fh // 2 + fh)
    tlx, tlv = ax - sp.anchor[0], av - sp.anchor[1]
    return (tlx, tlv, tlx + sp.size_px[0], tlv + sp.size_px[1])


def _grow(rect, d):
    return (rect[0] - d, rect[1] - d, rect[2] + d, rect[3] + d)


def place_props(P, cfg, ppm, roads, layers, area_rows, pois, origin, scatter):
    kit, pc = P.kit, cfg["pixel"]["props"]
    seed = P.seed
    tries = int(pc["tries_per_prop"])
    placer = Placer()
    out = []                       # placements, in placement order
    lamps_world = []
    origin_e, origin_n = origin
    mask = layers.get("mask")      # extract outline: no sprite may stick out of the map
    if mask is not None:
        shapely.prepare(mask)

    def in_map(rect):
        return mask is None or mask.contains(_rect_box(rect, ppm))

    # solid sprites keep their footprint this far from any asphalt (every layer): the sem grid is coarser than the
    # art, and a blocking box poking into a lane would catch cars driving along the curb
    clear_px = int(pc["solid_clearance_px"])
    asph_all = layers["asph"]

    def clear_of_roads(sp, ax, av):
        if not sp.solid or asph_all.tree is None:
            return True
        return not len(asph_all.tree.query(_rect_box(_grow(footprint_rect(sp, ax, av), clear_px), ppm),
                                           predicate="intersects"))

    def anchor_px(x, y):
        return int(math.floor(x * ppm)), -int(math.floor(y * ppm)) - 1

    def rect_at(sp, ax, av):
        tlx, tlv = ax - sp.anchor[0], av - sp.anchor[1]
        return (tlx, tlv, tlx + sp.size_px[0], tlv + sp.size_px[1])

    def centered(sp, x, y):
        """Anchor such that the sprite rectangle is centred on (x, y) meters."""
        tlx = int(math.floor(x * ppm - sp.size_px[0] / 2 + 0.5))
        tlv = int(math.floor(-y * ppm - sp.size_px[1] / 2 + 0.5))
        return tlx + sp.anchor[0], tlv + sp.anchor[1]

    def record(sp, surface, group, rank, ax, av, variant, ref, prop_id=None):
        rect = rect_at(sp, ax, av)
        bx = _rect_box(rect, ppm)
        ops = [("sprite", (sp.kind, sp.id), variant, rect[0], rect[1])]
        it = dict(prop_id=prop_id or sp.id, kind=sp.kind, surface=surface, x_m=(ax + 0.5) / ppm,
                  y_m=-(av + 0.5) / ppm, sprite_file=sp.files[variant].as_posix(), bbox_m=list(bx.bounds),
                  variant=variant, solid=bool(sp.solid), rank=rank, anchor_px=(ax, av), rect_px=rect, ops=ops,
                  hit_px=footprint_rect(sp, ax, av) if sp.solid else None,
                  ref=ref, spacing=sp.min_spacing_px, group=group)
        out.append(it)
        placer.add(rect, (ax, av), sp.min_spacing_px, group)
        return it

    def try_place(sp, ax, av, surface_geom, group, fit="rect", trunk=0):
        rect = rect_at(sp, ax, av)
        if not in_map(rect) or not placer.free(rect, (ax, av), sp.min_spacing_px, group):
            return False
        if fit == "rect":
            fr = rect
        elif fit == "footprint":                # e.g. lamps: the pole base is on the surface, the head overhangs
            fr = footprint_rect(sp, ax, av)
        else:                                   # vegetation: the trunk must be on the surface
            fr = (ax - trunk, av - trunk, ax + trunk + 1, av + trunk + 1)
        return surface_geom.contains(_rect_box(fr, ppm)) and clear_of_roads(sp, ax, av)

    # ---------------- roofs (+ clotheslines)
    B = layers["buildings"]
    roof_sprites = [s for s in kit.sprites_for("roof")]
    margin = int(pc["roof_edge_margin_px"])
    cl = kit.clothesline
    pole = type("Pole", (), dict(kind="clothesline", id="pole", anchor=(cl.pole_size_px[0] // 2, cl.pole_size_px[1] // 2),
                                 size_px=cl.pole_size_px, files=(cl.pole,), solid=False, min_spacing_px=0))
    cl_rgb = tuple(int(c) for c in cl.line_color)
    for i in range(len(B)):
        g = B.geoms[i]
        oid = B.attrs["oid"][i]
        fam = int(P.roof_fam[i + 1])
        er = g.buffer(-(int(P.parapet_w[fam]) + margin) / ppm)
        if er.is_empty:
            continue
        shapely.prepare(er)
        rng = np.random.default_rng(zlib.crc32(f"{seed}:roofprops:{oid}".encode()))
        n = int(g.area / 100.0 * pc["roof_per_100m2"] + rng.random())
        minx, miny, maxx, maxy = er.bounds
        group = ("roof", i)
        for _ in range(n if roof_sprites else 0):
            sp = _weighted(rng, roof_sprites)
            var = int(rng.integers(len(sp.files)))
            for _t in range(tries):
                ax, av = centered(sp, rng.uniform(minx, maxx), rng.uniform(miny, maxy))
                if try_place(sp, ax, av, er, group):
                    record(sp, "roof", group, 1, ax, av, var, ("roof", i))
                    break
        # clothesline: two axis-aligned poles on the eroded roof, nothing in between
        if g.area < pc["clothesline_min_roof_m2"] or rng.random() >= pc["clothesline_probability"]:
            continue
        lo, hi = int(math.ceil(cl.span_m[0] * ppm)), int(math.floor(cl.span_m[1] * ppm))
        for _t in range(tries):
            ax, av = anchor_px(rng.uniform(minx, maxx), rng.uniform(miny, maxy))
            span = int(rng.integers(lo, hi + 1))
            horiz = bool(rng.integers(2))
            bx2, bv2 = (ax + span, av) if horiz else (ax, av + span)
            r1, r2 = rect_at(pole, ax, av), rect_at(pole, bx2, bv2)
            # line runs on the anchor row/column between the poles; garments hang 1 px past it
            if horiz:
                full = (r1[0], min(r1[1], av), r2[2], max(r1[3], av + 2))
            else:
                full = (min(r1[0], ax), r1[1], max(r1[2], ax + 2), r2[3])
            fa = (ax, av)
            if not in_map(full) or not placer.free(full, fa, 0, ("cl", i)) or not er.contains(_rect_box(full, ppm)):
                continue
            ops = []
            if horiz:
                ops.append(("rect", cl_rgb, r1[2], av, r2[0] - r1[2], 1))
                p = r1[2] + 1
                while p < r2[0] - 1:
                    ops.append(("rect", tuple(int(c) for c in cl.hang_colors[int(rng.integers(len(cl.hang_colors)))]),
                                p, av, 1, 2))
                    p += int(rng.integers(3, 5))
            else:
                ops.append(("rect", cl_rgb, ax, r1[3], 1, r2[1] - r1[3]))
                p = r1[3] + 1
                while p < r2[1] - 1:
                    ops.append(("rect", tuple(int(c) for c in cl.hang_colors[int(rng.integers(len(cl.hang_colors)))]),
                                ax, p, 2, 1))
                    p += int(rng.integers(3, 5))
            ops.append(("sprite", ("clothesline", "pole"), 0, r1[0], r1[1]))
            ops.append(("sprite", ("clothesline", "pole"), 0, r2[0], r2[1]))
            bxm = _rect_box(full, ppm)
            out.append(dict(prop_id="clothesline", kind="clothesline", surface="roof", x_m=(ax + 0.5) / ppm,
                            y_m=-(av + 0.5) / ppm, sprite_file=cl.pole.as_posix(), bbox_m=list(bxm.bounds),
                            variant=0, solid=False, rank=2, anchor_px=(ax, av), rect_px=full, ops=ops,
                            poles_px=[[ax, av], [bx2, bv2]], ref=("roof", i), spacing=0, group=("cl", i)))
            placer.add(full, fa, 0, ("cl", i))
            break

    # ---------------- sidewalk strips (per road: casing - nearby asphalt - nearby buildings)
    asph = layers["asph"]
    sw = cfg["sidewalk_width"]
    strips = []                    # (road index, strip geometry, [centre lines])
    a0 = [j for j in range(len(asph)) if asph.attrs["layer"][j] == 0]
    atree = STRtree(asph.geoms[a0]) if a0 else None
    for ri, r in enumerate(roads):
        if r["kind"] != "road" or not r["sidewalk"] or r["layer"] != 0:
            continue
        cas = r["geom"].buffer(r["width"] / 2 + sw, cap_style="round", resolution=8)
        cut = [asph.geoms[a0[j]] for j in atree.query(cas)] if atree is not None else []
        cut += [B.geoms[j] for j in B.query(cas)]
        st = cas.difference(shapely.unary_union(cut)) if cut else cas
        if st.is_empty:
            continue
        shapely.prepare(st)
        off = r["width"] / 2 + sw / 2
        centre = []
        for side in (1, -1):
            c = r["geom"].offset_curve(side * off)
            centre.append(c)
        strips.append((ri, st, centre))
    P.strips = [s[1] for s in strips]

    def along(line, s, side, off):
        """Point at distance s along line, offset by side*off to the left."""
        L = line.length
        a = line.interpolate(max(s - 1.0, 0.0))
        b = line.interpolate(min(s + 1.0, L))
        vx, vy = b.x - a.x, b.y - a.y
        nn = math.hypot(vx, vy)
        c = line.interpolate(s)
        if nn < 1e-9:
            return c.x, c.y
        return c.x - vy / nn * off * side, c.y + vx / nn * off * side

    # ---------------- lamps
    lamp = kit.prop(pc["lamp_prop"])
    lamp_cls = set(pc["lamp_classes"])
    spacing = float(pc["lamp_spacing_m"])
    for si, (ri, st, _c) in enumerate(strips):
        r = roads[ri]
        if r["cls"] not in lamp_cls:
            continue
        line, L = r["geom"], r["geom"].length
        off = r["width"] / 2 + sw / 2
        for k in range(int(L // spacing)):
            x, y = along(line, (k + 0.5) * spacing, 1 if k % 2 == 0 else -1, off)
            ax, av = anchor_px(x, y)            # the anchor is the pole base, on the sidewalk centre line
            if try_place(lamp, ax, av, st, "sidewalk", "footprint"):
                it = record(lamp, "sidewalk", "sidewalk", 0, ax, av, 0, ("foot", si), prop_id="street_lamp")
                it["road_class"] = r["cls"]
                lamps_world.append(dict(kind="street_lamp", x=round((ax + 0.5) - origin_e * ppm, 1),
                                        y=round(origin_n * ppm - (-(av + 0.5)), 1)))

    # ---------------- stalls at food/shop POIs
    every = int(pc["stall_every_nth_poi"])
    stall_tree = STRtree(np.array([c for _, _, cs in strips for c in cs], dtype=object)) if strips else None
    cl_owner = [k for k, (_, _, cs) in enumerate(strips) for _ in cs]
    for poi in pois:
        stalls = [s for s in kit.stalls if poi["category"] in s.poi_categories and "sidewalk" in s.where]
        if not stalls or stall_tree is None:
            continue
        if zlib.crc32(f"{seed}:stall:{poi['osm_id']}".encode()) % every != 0:
            continue
        rng = np.random.default_rng(zlib.crc32(f"{seed}:stallpick:{poi['osm_id']}".encode()))
        sp = _weighted(rng, stalls)
        e, nn = origin_e + poi["x"] / ppm, origin_n - poi["y"] / ppm
        pt = shapely.Point(e, nn)
        hit = stall_tree.query_nearest(pt, max_distance=float(pc["stall_snap_m"]))
        if not len(hit):
            continue
        j = int(min(hit))
        line = stall_tree.geometries[j]
        st = strips[cl_owner[j]][1]
        s0 = line.project(pt)
        for ds in (0, 1, -1, 2, -2, 3, -3, 4, -4):
            s = s0 + ds
            if not 0 <= s <= line.length:
                continue
            c = line.interpolate(s)
            ax, av = centered(sp, c.x, c.y)
            if try_place(sp, ax, av, st, "sidewalk"):
                it = record(sp, "sidewalk", "sidewalk", 0, ax, av, int(rng.integers(len(sp.files))),
                            ("strip", cl_owner[j]))
                it["poi_id"] = poi["id"]
                break

    # ---------------- sidewalk props and sidewalk trees
    sw_props = [s for s in kit.props if "sidewalk" in s.where and s.id != lamp.id]
    sw_trees = [s for s in kit.vegetation if "sidewalk" in s.where]
    trunk = int(pc["trunk_radius_px"])
    for label, sprites, dens, rank, fit in (("swp", sw_props, pc["sidewalk_per_100m_of_road"], 0, "rect"),
                                           ("swt", sw_trees, pc["sidewalk_trees_per_100m_of_road"], 3, "trunk")):
        if not sprites:
            continue
        for si, (ri, st, centre) in enumerate(strips):
            r = roads[ri]
            rng = np.random.default_rng(zlib.crc32(f"{seed}:{label}:{r['osm_id']}:{ri}".encode()))
            L = r["geom"].length
            n = int(L / 100.0 * dens + rng.random())
            off = r["width"] / 2 + sw / 2
            for _ in range(n):
                sp = _weighted(rng, sprites)
                var = int(rng.integers(len(sp.files)))
                for _t in range(tries):
                    x, y = along(r["geom"], rng.uniform(0, L), 1 if rng.integers(2) else -1, off)
                    ax, av = centered(sp, x, y) if fit == "rect" else anchor_px(x, y)
                    if try_place(sp, ax, av, st, "sidewalk", fit, trunk):
                        record(sp, "sidewalk", "sidewalk", rank, ax, av, var, ("strip", si) if fit == "rect" else ("trunk", si))
                        break

    # ---------------- parks / green (replaces the disc trees, visual only)
    park_sprites = kit.sprites_for("park")
    obstacle = layers["obstacle"]
    pcfg = dict(cfg, trees=dict(cfg["trees"], density_per_100m2=pc["park_per_100m2"]))
    for k, row in enumerate(r for r in area_rows if r[4]):
        g, oid = row[1], row[5]
        xs, ys, _ = scatter([g], [oid], pcfg, obstacle)   # flat scatter + obstacle filter
        if not len(xs) or not park_sprites:
            continue
        shapely.prepare(g)
        rng = np.random.default_rng(zlib.crc32(f"{seed}:park:{oid}".encode()))
        for x, y in zip(xs.tolist(), ys.tolist()):
            sp = _weighted(rng, park_sprites)
            var = int(rng.integers(len(sp.files)))
            ax, av = anchor_px(x, y)
            if not try_place(sp, ax, av, g, "park"):
                continue
            if obstacle.tree is not None and len(obstacle.tree.query(_rect_box(rect_at(sp, ax, av), ppm),
                                                                     predicate="intersects")):
                continue
            record(sp, "park", "park", 3, ax, av, var, ("park", k))

    # ---------------- medians (vegetation + props allowed on `median`; the trunk / footprint must be on it)
    med_sprites = kit.sprites_for("median")
    M = layers.get("medians")
    if med_sprites and M is not None:
        for k in range(len(M)):
            g = M.geoms[k]
            shapely.prepare(g)
            rng = np.random.default_rng(zlib.crc32(f"{seed}:median:{k}:{g.area:.3f}".encode()))
            n = int(g.area / 100.0 * pc["median_per_100m2"] + rng.random())
            minx, miny, maxx, maxy = g.bounds
            for _ in range(n):
                sp = _weighted(rng, med_sprites)
                var = int(rng.integers(len(sp.files)))
                veg = sp.kind == "vegetation"
                for _t in range(tries):
                    ax, av = anchor_px(rng.uniform(minx, maxx), rng.uniform(miny, maxy))
                    if try_place(sp, ax, av, g, "median", "trunk" if veg else "rect", trunk):
                        record(sp, "median", "median", 3 if veg else 0, ax, av, var, ("trunk_med" if veg else "med", k))
                        break

    # ---------------- index: global draw order, STRtree on sprite bounding boxes
    order = sorted(range(len(out)), key=lambda j: (out[j]["rank"], out[j]["anchor_px"][1], out[j]["anchor_px"][0], j))
    P.placements = [out[j] for j in order]
    P.prop_tree = STRtree(np.array([box(*it["bbox_m"]) for it in P.placements], dtype=object)) if out else None
    P.lamps = lamps_world
    P.surfaces = dict(roof_margin=margin, buildings=B, park=[r[1] for r in area_rows if r[4]], obstacle=obstacle,
                      trunk=trunk, roads=roads, strip_road=[ri for ri, _, _ in strips], mask=mask, medians=M,
                      asph=asph_all, clear_px=clear_px)
    counts = {}
    for it in out:
        counts[it["prop_id"]] = counts.get(it["prop_id"], 0) + 1
    P.counts = dict(sorted(counts.items()))


def verify_placements(P, ppm):
    """Independent geometric re-check of the placement list (no Placer): every sprite rectangle is on its
    surface, no two rectangles overlap, clotheslines are axis-aligned, lamps per km per road class."""
    S = P.surfaces
    B = S["buildings"]
    rects = [it["rect_px"] for it in P.placements]
    boxes = np.array([_rect_box(r, ppm) for r in rects], dtype=object)
    bad_surface, overlaps, outside_map, near_road = [], [], [], []
    eroded = {}
    for j, it in enumerate(P.placements):
        kind, k = it["ref"]
        r = it["rect_px"]
        if kind == "roof":
            if k not in eroded:
                eroded[k] = B.geoms[k].buffer(-(int(P.parapet_w[P.roof_fam[k + 1]]) + S["roof_margin"]) / ppm)
            ok = eroded[k].contains(boxes[j])
        elif kind == "strip":
            ok = P.strips[k].contains(boxes[j])
        elif kind == "trunk":
            ax, av = it["anchor_px"]
            t = S["trunk"]
            ok = P.strips[k].contains(_rect_box((ax - t, av - t, ax + t + 1, av + t + 1), ppm))
        elif kind == "foot":
            ok = P.strips[k].contains(_rect_box(it["hit_px"], ppm))
        elif kind == "med":
            ok = S["medians"].geoms[k].contains(boxes[j])
        elif kind == "trunk_med":
            ax, av = it["anchor_px"]
            t = S["trunk"]
            ok = S["medians"].geoms[k].contains(_rect_box((ax - t, av - t, ax + t + 1, av + t + 1), ppm))
        else:   # park: inside the area, clear of roads and buildings
            ok = S["park"][k].contains(boxes[j]) and not len(S["obstacle"].tree.query(boxes[j], predicate="intersects"))
        if not ok:
            bad_surface.append(dict(i=j, id=it["prop_id"], ref=list(it["ref"]), rect=list(r)))
        if S["mask"] is not None and not S["mask"].contains(boxes[j]):
            outside_map.append(dict(i=j, id=it["prop_id"], rect=list(r)))
        if it.get("hit_px") is not None and S["asph"].tree is not None and len(S["asph"].tree.query(
                _rect_box(_grow(it["hit_px"], S["clear_px"]), ppm), predicate="intersects")):
            near_road.append(dict(i=j, id=it["prop_id"], hit=list(it["hit_px"])))
    if len(boxes):
        a, b = STRtree(boxes).query(boxes, predicate="intersects")
        for x, y in zip(a.tolist(), b.tolist()):
            if x < y:
                r1, r2 = rects[x], rects[y]
                # touching edges are not an overlap: rects are half-open [x0, x1)
                if r1[0] < r2[2] and r2[0] < r1[2] and r1[1] < r2[3] and r2[1] < r1[3]:
                    overlaps.append([x, y])
    not_axis = [j for j, it in enumerate(P.placements) if "poles_px" in it
                and it["poles_px"][0][0] != it["poles_px"][1][0] and it["poles_px"][0][1] != it["poles_px"][1][1]]
    roads = S["roads"]
    km = {}
    for ri in set(S["strip_road"]):
        km[roads[ri]["cls"]] = km.get(roads[ri]["cls"], 0.0) + roads[ri]["geom"].length / 1000.0
    lamps = {}
    for it in P.placements:
        if it["prop_id"] == "street_lamp":
            lamps[it["road_class"]] = lamps.get(it["road_class"], 0) + 1
    per_km = {c: dict(lamps=lamps.get(c, 0), km=round(km.get(c, 0), 2),
                      per_km=round(lamps.get(c, 0) / km[c], 2) if km.get(c) else None) for c in sorted(km)}
    n_cl = sum(1 for it in P.placements if "poles_px" in it)
    return dict(summary=dict(placements=len(P.placements), outside_surface=len(bad_surface), overlaps=len(overlaps),
                             clotheslines=n_cl, clotheslines_not_axis_aligned=len(not_axis),
                             outside_map=len(outside_map), solid_near_road=len(near_road)),
                lamps_per_km=per_km, outside_surface=bad_surface[:50], overlaps=overlaps[:50],
                outside_map=outside_map[:50], solid_near_road=near_road[:50])


def props_json(P, origin, ppm):
    """props.json: every placed sprite, world px (x right, y down) like pois.json."""
    oe, on = origin
    items = []
    for it in P.placements:
        x0, v0, x1, v1 = it["rect_px"]
        d = dict(id=it["prop_id"], kind=it["kind"], surface=it["surface"],
                 x=round(it["x_m"] * ppm - oe * ppm, 1), y=round(on * ppm - it["y_m"] * ppm, 1),
                 rect=[int(x0 - round(oe * ppm)), int(v0 + round(on * ppm)), int(x1 - x0), int(v1 - v0)],
                 solid=it["solid"], sprite=it["sprite_file"], variant=it["variant"], bbox_m=it["bbox_m"])
        if it.get("hit_px") is not None:
            h0, g0, h1, g1 = it["hit_px"]
            d["hit"] = [int(h0 - round(oe * ppm)), int(g0 + round(on * ppm)), int(h1 - h0), int(g1 - g0)]
        if "poles_px" in it:
            d["poles"] = [[int(a - round(oe * ppm)), int(b + round(on * ppm))] for a, b in it["poles_px"]]
        for k in ("road_class", "poi_id"):
            if k in it:
                d[k] = it[k]
        items.append(d)
    return dict(version=1, kit=P.kit_path.name, items=items)


# --------------------------------------------------------------------------- per chunk

def _near_top_left(m, w):
    out = np.zeros_like(m)
    for k in range(1, w + 1):
        out[k:] |= m[:-k]
        out[:, k:] |= m[:, :-k]
    return out


def _shift(a, dr, dc, fill):
    out = np.full_like(a, fill)
    h, w = a.shape
    out[max(dr, 0):h + min(dr, 0), max(dc, 0):w + min(dc, 0)] = a[max(-dr, 0):h + min(-dr, 0), max(-dc, 0):w + min(-dc, 0)]
    return out


def render(g, cx, cy):
    """RGBA numpy array (chunk_px x chunk_px) for chunk (cx, cy), alpha from the extract outline."""
    P = g["pix"]
    ppm, cp, halo = g["ppm"], g["chunk_px"], P.halo
    W = cp + 2 * halo
    ox = (g["gx0"] + cx) * cp - halo               # absolute ux of window column 0
    oy = (cy - g["gy1"] - 1) * cp - halo           # absolute vy of window row 0
    win = box(ox / ppm, -(oy + W) / ppm, (ox + W) / ppm, -oy / ppm)
    C = P.cid

    cls = np.full((W, W), C["ground"], np.uint8)
    mark = np.zeros((W, W), np.uint8)
    bid = np.zeros((W, W), np.int32)

    def fill(layer, idx, vals, extra=()):
        if not len(idx):
            return
        runs = scan_polygons(layer.geoms[idx], ppm, ox, oy, W, W)
        paint_runs(runs, vals, [(cls, vals), (mark, 0), *extra])

    # terrain (same order as the flat renderer, no clipping: clipping moves vertices)
    A = g["areas"]
    ia = A.query(win)
    fill(A, ia, np.array([P.sem_to_cid[A.attrs["sem"][i]] for i in ia], np.uint8))
    fill(g["water_lines"], g["water_lines"].query(win), C["water"])
    fill(g["rail"], g["rail"].query(win), C["rail"])

    paths, casing, asph = g["paths"], g["casing"], g["asph"]
    marks, bars, rects = g["marks"], g["bars"], g["rects"]
    ip, ic, iq = paths.query(win), casing.query(win), asph.query(win)
    im, ib, ir = marks.query(win), bars.query(win), rects.query(win)
    steps_sem = g["cfg"]["semantic"]["steps"]

    def road_layer(L):
        i = sorted((i for i in ip if paths.attrs["layer"][i] == L), key=lambda i: paths.attrs["order"][i])
        fill(paths, np.array(i, int), np.array([C["steps"] if paths.attrs["sem"][k] == steps_sem else C["path"]
                                                 for k in i], np.uint8))
        i = sorted((i for i in ic if casing.attrs["layer"][i] == L), key=lambda i: casing.attrs["order"][i])
        fill(casing, np.array(i, int), C["sidewalk"])
        if L == 0:      # medians: over the casings, under the asphalt (same order as build_map.render_chunk)
            fill(g["medians"], g["medians"].query(win), C["median"])
        i = sorted((i for i in iq if asph.attrs["layer"][i] == L), key=lambda i: asph.attrs["order"][i])
        fill(asph, np.array(i, int), np.array([P.surface_cid.get(asph.attrs["surface"][k], P.default_road_cid)
                                                for k in i], np.uint8))
        fill(rects, np.array([i for i in ir if rects.attrs["layer"][i] == L], int), C["crosswalk"])
        i = [i for i in im if marks.attrs["layer"][i] == L]
        if i:
            li, rr, cc = scan_lines(np.array([marks.attrs["line"][k] for k in i], dtype=object), ppm, ox, oy, W, W)
            mark[rr, cc] = np.array([P.mark_idx[marks.attrs["color"][k]] for k in i], np.uint8)[li]
        i = np.array([i for i in ib if bars.attrs["layer"][i] == L], int)
        if len(i):
            paint_runs(scan_polygons(bars.geoms[i], ppm, ox, oy, W, W), None, [(mark, P.mark_idx["crosswalk"])])

    layers = sorted(set(paths.attrs["layer"][i] for i in ip) | set(asph.attrs["layer"][i] for i in iq) | {0})
    for L in layers:
        if L <= 0:
            road_layer(L)
    B = g["buildings"]
    ibd = B.query(win)
    if len(ibd):
        fill(B, ibd, C["building"], extra=[(bid, (ibd + 1).astype(np.int32))])
    # (procedural tree discs are not drawn: kit vegetation replaces them; sem/ still has them)
    for L in layers:
        if L >= 1:
            road_layer(L)

    # ---------------- composite
    img = np.zeros((W, W, 4), np.uint8)
    img[..., 3] = 255
    T = P.tile
    ux = ox + np.arange(W)
    vy = oy + np.arange(W)
    tx, ty = ux % T, vy % T
    bx = ux // T
    by = (-vy - 1) // T                            # uy // T
    ubx, ibx = np.unique(bx, return_inverse=True)
    uby, iby = np.unique(by, return_inverse=True)
    htab = np.array([[zlib.crc32(f"{P.seed}:ground:{a}:{b}".encode()) for a in ubx.tolist()] for b in uby.tolist()],
                    np.int64)
    H = htab[iby[:, None], ibx[None, :]]

    # 1. ground
    for c in np.unique(cls).tolist():
        kind, src = P.src[c]
        if kind == "roof":
            continue
        rr, cc = np.nonzero(cls == c)
        if kind == "ground":
            img[rr, cc, :3] = src[H[rr, cc] % len(src), ty[rr], tx[cc]]
        else:
            img[rr, cc, :3] = src

    # 2. ground edges (light from the top-left)
    for lower_t, raised_t, hi, sh, w in P.ground_edges:
        lo, ra = lower_t[cls], raised_t[cls]
        if not lo.any() or not ra.any():
            continue
        img[ra & _near_top_left(lo, w), :3] = hi
        img[lo & _near_top_left(ra, w), :3] = sh

    # 3. roofs, parapets, building edges
    bm = cls == C["building"]
    if bm.any():
        be = np.where(bm, bid, 0)
        fam = P.roof_fam[be]
        var = P.roof_var[be]
        for f in np.unique(fam[bm]).tolist():
            rr, cc = np.nonzero(bm & (fam == f))
            tiles = P.roof_tiles[f]
            img[rr, cc, :3] = tiles[var[rr, cc] % len(tiles), ty[rr], tx[cc]]
        pw = np.where(bm, P.parapet_w[np.maximum(fam, 0)], 0)
        core = bm.copy()
        for k in range(1, int(pw.max()) + 1):
            nxt = core.copy()
            for dr in (-1, 0, 1):
                for dc in (-1, 0, 1):
                    if dr or dc:
                        nxt &= _shift(core, dr, dc, False) & (_shift(be, dr, dc, 0) == be)
            core = nxt
            sel = bm & (pw == k) & ~core
            img[sel, :3] = P.parapet[fam[sel]]
        for other, hi, sh, w in P.building_edges:
            lo = ~bm if other == "any" else np.isin(cls, [i for i, n in enumerate(P.names)
                                                          if other in (n, n.split(":")[0], P.class_ground.get(n))])
            img[bm & _near_top_left(lo, w), :3] = hi
            img[lo & _near_top_left(bm, w), :3] = sh

    # 4. markings and crosswalk bars
    mm = mark > 0
    img[mm, :3] = P.mark_rgb[mark[mm]]

    # 5. props: global placements overlapping the window, in global draw order
    if P.prop_tree is not None:
        for j in np.sort(P.prop_tree.query(win)).tolist():
            for op in P.placements[j]["ops"]:
                if op[0] == "sprite":
                    _, key, var, x0, v0 = op
                    spr = P.sprites[key][var]
                    _paste(img, spr, x0 - ox, v0 - oy)
                else:
                    _, rgb, x0, v0, w, h = op
                    c0, r0 = max(x0 - ox, 0), max(v0 - oy, 0)
                    c1, r1 = min(x0 - ox + w, W), min(v0 - oy + h, W)
                    if c1 > c0 and r1 > r0:
                        img[r0:r1, c0:c1, :3] = rgb

    # extract outline: alpha 0 outside (same rule as the flat path, exact pixel-centre test)
    mask = g["mask"]
    if mask is not None and not mask.contains(win):
        inside = np.zeros((W, W), bool)
        paint_runs(scan_polygons(np.array([mask], dtype=object), ppm, ox, oy, W, W), None, [(inside, True)])
        img[~inside, 3] = 0
    return img[halo:halo + cp, halo:halo + cp]


def _paste(img, spr, c, r):
    h, w = spr.shape[:2]
    H, W = img.shape[:2]
    c0, r0, c1, r1 = max(c, 0), max(r, 0), min(c + w, W), min(r + h, H)
    if c1 <= c0 or r1 <= r0:
        return
    s = spr[r0 - r:r1 - r, c0 - c:c1 - c]
    a = s[..., 3] == 255
    dst = img[r0:r1, c0:c1]
    dst[a, :3] = s[a, :3]
