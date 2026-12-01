#!/usr/bin/env python3
"""
build_map.py - OSM GeoPackage -> top-down game map (visual chunks + collision grid + POIs).

Usage:
    python3 build_map.py INPUT [--config style.yaml] [--out out_dir] [--workers N]
                         [--rotate-deg DEG|auto] [--rotate-pivot E,N|auto] [--frame-from OLD/manifest.json]
                         [--extra-buildings OVERTURE.parquet]

INPUT is a BBBike/OSM GeoPackage (.gpkg) or the .zip BBBike gives you (the extract outline
in its README is used as a mask when present).

Outputs (in --out):
    manifest.json        grid origin, scale, chunk list, class ids  (everything a game needs)
    tiles/COL_ROW.png    visual chunks (RGBA, chunk_px x chunk_px)
    sem/COL_ROW.png      semantic class grid (8-bit, chunk_m * semantic_px_per_m square)
    pois.json            points of interest in world pixels
    furniture.json       traffic signals, crossings, bus stops, ...
    roads.json           drivable road network graph (nodes, directed edges, signals) for traffic/pathfinding
    preview.png          overview image
Every run is deterministic: same input + same config = same output.
"""
import argparse
import hashlib
import json
import math
import os
import re
import shutil
import sys
import time
import zipfile
import zlib
from multiprocessing import get_context
from pathlib import Path
from urllib.parse import unquote

import geopandas as gpd
import numpy as np
import pandas as pd
import pyogrio
import shapely
import shapely.affinity
import yaml
from PIL import Image, ImageChops, ImageDraw
from pyproj import Transformer
from shapely import STRtree, box, Point, Polygon, LineString
from shapely.ops import substring, unary_union

# --------------------------------------------------------------------------- helpers

TAG_RE = re.compile(r'"((?:[^"\\]|\\.)*)"=>"((?:[^"\\]|\\.)*)"')
NUM_RE = re.compile(r"[-+]?\d+(?:\.\d+)?")


def log(*a):
    print(*a, file=sys.stderr, flush=True)


def parse_tags(s):
    if not isinstance(s, str):
        return {}
    return {k: v for k, v in TAG_RE.findall(s)}


def expand_tags(df, keys):
    """Pull keys out of the hstore-style other_tags column into real columns."""
    if "other_tags" in df.columns:
        parsed = df["other_tags"].map(parse_tags)
    else:
        parsed = pd.Series([{}] * len(df), index=df.index)
    for k in keys:
        vals = parsed.map(lambda d, k=k: d.get(k))
        if k in df.columns:
            df[k] = df[k].where(df[k].notna(), vals)
        else:
            df[k] = vals
    return df


def num(s):
    if s is None or (isinstance(s, float) and math.isnan(s)):
        return None
    m = NUM_RE.search(str(s))
    return float(m.group()) if m else None


def hex_rgb(h):
    h = h.lstrip("#")
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def rgba(h):
    return hex_rgb(h) + (255,)


def darken(c, f):
    return tuple(int(v * f) for v in c[:3]) + (255,)


def lighten(c, f):
    return tuple(min(255, int(v + (255 - v) * f)) for v in c[:3]) + (255,)


def is_set(v):
    return v is not None and not (isinstance(v, float) and math.isnan(v)) and v != ""


def iter_polys(g):
    if g is None or g.is_empty:
        return
    t = g.geom_type
    if t == "Polygon":
        yield g
    elif t in ("MultiPolygon", "GeometryCollection"):
        for p in g.geoms:
            yield from iter_polys(p)


def iter_lines(g):
    if g is None or g.is_empty:
        return
    t = g.geom_type
    if t == "LineString":
        yield g
    elif t in ("MultiLineString", "GeometryCollection"):
        for p in g.geoms:
            yield from iter_lines(p)


# --------------------------------------------------------------------------- input

def resolve_input(path, out_dir):
    """Return (gpkg_path, readme_path_or_None). Accepts .gpkg, .zip or a directory."""
    p = Path(path)
    if p.is_dir():
        gp = sorted(p.glob("**/*.gpkg"))
        if not gp:
            sys.exit(f"no .gpkg in {p}")
        rd = sorted(p.glob("**/README.txt"))
        return gp[0], (rd[0] if rd else None)
    if p.suffix.lower() == ".zip":
        src = Path(out_dir) / "_source"
        if src.exists():
            shutil.rmtree(src)
        src.mkdir(parents=True)
        gpkg = readme = None
        with zipfile.ZipFile(p) as zf:
            for info in zf.infolist():
                base = os.path.basename(info.filename)
                if info.file_size > 4 * 1024 ** 3:
                    sys.exit("archive member too large")
                if base.lower().endswith(".gpkg"):
                    dst = src / "data.gpkg"
                    gpkg = dst
                elif base.lower() == "readme.txt":
                    dst = src / "README.txt"
                    readme = dst
                else:
                    continue
                with zf.open(info) as fi, open(dst, "wb") as fo:
                    shutil.copyfileobj(fi, fo)
        if gpkg is None:
            sys.exit("no .gpkg inside the zip")
        return gpkg, readme
    return p, None


def read_mask_lonlat(readme):
    """BBBike writes the extract outline as coords=lng,lat|lng,lat|... in the README URL."""
    if not readme or not Path(readme).exists():
        return None
    txt = Path(readme).read_text(errors="ignore")
    m = re.search(r"coords=([^&\s]+)", txt)
    if not m:
        return None
    raw = unquote(m.group(1))
    pts = []
    for part in raw.split("|"):
        try:
            lng, lat = part.split(",")
            pts.append((float(lng), float(lat)))
        except ValueError:
            return None
    if len(pts) < 3:
        return None
    poly = Polygon(pts)
    return shapely.make_valid(poly) if not poly.is_valid else poly


def read_layers(gpkg):
    names = [n for n, _ in pyogrio.list_layers(gpkg)]
    out = {}
    for n in ("points", "lines", "multipolygons"):
        if n in names:
            out[n] = gpd.read_file(gpkg, layer=n, engine="pyogrio")
        else:
            log(f"warning: layer '{n}' missing")
            out[n] = None
    return out


# --------------------------------------------------------------------------- map frame (rotation)
#
# Convention: the whole map is rotated ONCE, right after projection to UTM, about a pivot (E, N) in the UTM
# east/north plane. Positive rotate_deg = counter-clockwise as seen on screen with north up (the
# shapely.affinity.rotate convention). A street with bearing +a (degrees CCW from east) becomes horizontal
# when rotated by -a. Everything downstream works in the rotated frame; only to_lonlat() un-rotates.

def rotate_xy(e, n, deg, pe, pn):
    """Rotate (e, n) by `deg` CCW about (pe, pn). Same convention as shapely.affinity.rotate."""
    t = math.radians(deg)
    c, s = math.cos(t), math.sin(t)
    de, dn = e - pe, n - pn
    return pe + de * c - dn * s, pn + de * s + dn * c


def road_segments(lines, classes):
    """Per-segment bearing folded mod 90 (degrees, [0, 90)) and length of all `highway in classes` lines."""
    if lines is None or not len(lines) or "highway" not in lines.columns:
        return np.empty(0), np.empty(0)
    geoms = lines.geometry[lines["highway"].isin(list(classes))].values
    geoms = shapely.get_parts(np.asarray(geoms, dtype=object))
    geoms = geoms[shapely.get_type_id(geoms) == 1]          # LineStrings only
    if not len(geoms):
        return np.empty(0), np.empty(0)
    xy, idx = shapely.get_coordinates(geoms, return_index=True)
    same = idx[1:] == idx[:-1]
    d = np.diff(xy, axis=0)[same]
    length = np.hypot(d[:, 0], d[:, 1])
    ok = length > 0
    bearing = np.degrees(np.arctan2(d[ok, 1], d[ok, 0])) % 90.0
    return bearing, length[ok]


def aligned_share(bearing, length, rot_deg, tol):
    """Share of total length within `tol` degrees of an axis after rotating by rot_deg."""
    if not len(length):
        return None
    f = (bearing + rot_deg) % 90.0
    dev = np.minimum(f, 90.0 - f)
    return float(length[dev <= tol].sum() / length.sum())


def auto_rotation(bearing, length, tol, step):
    """Rotation in (-45, 45] maximizing the aligned share; ties -> smallest |rotation|, then the positive one."""
    n = max(1, int(round(90.0 / step)))
    best = None
    for k in range(n):
        r = round(k * step, 6)
        rr = r - 90.0 if r > 45.0 else r
        share = aligned_share(bearing, length, r, tol)
        key = (round(share, 12), -abs(rr), rr)
        if best is None or key > best[0]:
            best = (key, rr)
    return best[1]


def resolve_frame(cfg, args, lines, mask, data_bounds):
    """Decide rotate_deg + pivot from style.yaml map_frame, --frame-from, --rotate-deg, --rotate-pivot.
    Precedence: explicit CLI flags > --frame-from manifest > style.yaml. All geometry is unrotated UTM here."""
    fc = cfg.get("map_frame") or {}
    ac = fc.get("auto") or {}
    rot = fc.get("rotate_deg", 0)
    pivot = fc.get("rotate_pivot", "auto")
    if args.frame_from:
        fr = json.loads(Path(args.frame_from).read_text()).get("frame")
        if not fr:
            sys.exit(f"--frame-from: no 'frame' in {args.frame_from}")
        rot, pivot = float(fr["rotate_deg"]), [float(fr["pivot_e"]), float(fr["pivot_n"])]
        log(f"frame from {args.frame_from}: rotate {rot} deg about {pivot}")
    if args.rotate_deg is not None:
        rot = args.rotate_deg
    if args.rotate_pivot is not None:
        pivot = args.rotate_pivot if args.rotate_pivot == "auto" else [float(v) for v in args.rotate_pivot.split(",")]

    # pivot (computed before rotation, whole meters when automatic)
    if pivot == "auto":
        minx, miny, maxx, maxy = mask.bounds if mask is not None else data_bounds
        pe, pn = float(round((minx + maxx) / 2)), float(round((miny + maxy) / 2))
    else:
        if not (isinstance(pivot, (list, tuple)) and len(pivot) == 2):
            sys.exit(f"map_frame.rotate_pivot must be 'auto' or [easting, northing], got {pivot!r}")
        pe, pn = float(pivot[0]), float(pivot[1])

    tol = float(ac.get("tolerance_deg", 5))
    step = float(ac.get("round_to_deg", 0.5))
    classes = ac.get("classes") or [c for c, s in cfg["roads"].items() if s.get("kind", "road") == "road"]
    bearing, length = road_segments(lines, classes)
    is_auto = str(rot).strip().lower() == "auto"
    if is_auto:
        rot = auto_rotation(bearing, length, tol, step) if len(length) else 0.0
    try:
        rot = float(rot)
    except (TypeError, ValueError):
        sys.exit(f"map_frame.rotate_deg must be a number or 'auto', got {rot!r}")
    before = aligned_share(bearing, length, 0.0, tol)
    after = aligned_share(bearing, length, rot, tol)
    fmt = lambda v: "n/a" if v is None else f"{v * 100:.1f}%"
    log(f"map frame: rotate {rot:+g} deg ({'auto' if is_auto else 'fixed'}) about E={pe:.0f} N={pn:.0f}; "
        f"aligned share (+-{tol:g} deg, {len(length)} segments) {fmt(before)} -> {fmt(after)}")
    return dict(rotate_deg=rot, pivot_e=pe, pivot_n=pn, auto=is_auto,
                aligned_share_before=None if before is None else round(before, 4),
                aligned_share_after=None if after is None else round(after, 4))


# --------------------------------------------------------------------------- geometry prep

class Layer:
    """Geometries + parallel attribute lists + an STRtree. Index order == draw order."""

    def __init__(self, geoms, **attrs):
        self.geoms = np.empty(len(geoms), dtype=object)
        for i, g in enumerate(geoms):
            self.geoms[i] = g
        self.attrs = attrs
        self.tree = STRtree(self.geoms) if len(geoms) else None

    def query(self, geom):
        if self.tree is None:
            return np.empty(0, dtype=int)
        return np.sort(self.tree.query(geom))

    def __len__(self):
        return len(self.geoms)


def build_roads(lines, cfg):
    rc = cfg["roads"]
    lane_w = cfg["lane_width"]
    recs = []
    for row in lines.itertuples(index=False):
        hw = row.highway
        if not is_set(hw) or hw not in rc:
            continue
        spec = rc[hw]
        tunnel = row.tunnel if is_set(row.tunnel) else None
        if cfg["skip_tunnels"] and tunnel in ("yes", "culvert", "building_passage", "flooded"):
            continue
        geom = row.geometry
        if geom is None or geom.is_empty or geom.length < 0.5:
            continue
        layer = int(num(row.layer) or 0)
        if is_set(row.bridge) and row.bridge not in ("no",):
            layer = max(layer, 1)
        layer = max(layer, 0)
        kind = spec.get("kind", "road")
        ow_tag = row.oneway if is_set(row.oneway) else None
        junction = row.junction if is_set(row.junction) else None
        oneway = ow_tag in ("yes", "1", "true", "-1") or (
            ow_tag is None and (hw in ("motorway", "motorway_link") or junction in ("roundabout", "circular")))
        if kind == "road":
            lanes = num(row.lanes)
            if lanes is None:
                lanes = spec["lanes"][1 if oneway else 0]
            width = lanes * lane_w
            wtag = num(row.width)
            if wtag and 2.0 <= wtag <= 40:
                width = wtag
                lanes = max(1, round(width / lane_w))
            width = max(width, cfg.get("min_road_width", 4.2))
        else:
            lanes = 0
            width = spec["width"]
        name = getattr(row, "name", None)
        recs.append(dict(geom=geom, cls=hw, kind=kind, width=width, lanes=int(round(lanes)),
                         oneway=oneway, layer=layer, order=spec["order"],
                         sidewalk=bool(spec.get("sidewalk", False)),
                         markings=bool(spec.get("markings", False)),
                         osm_id=row.osm_id,
                         surface=row.surface if is_set(getattr(row, "surface", None)) else None,
                         # graph-only fields (not used for drawing)
                         oneway_tag=ow_tag, name=name if is_set(name) else None,
                         maxspeed=parse_maxspeed(getattr(row, "maxspeed", None))))
    return recs


def _heading(line, s):
    """Unit direction of a line at distance s (central difference over +-1 m)."""
    L = line.length
    a, b = line.interpolate(max(s - 1.0, 0.0)), line.interpolate(min(s + 1.0, L))
    vx, vy = b.x - a.x, b.y - a.y
    n = math.hypot(vx, vy)
    return (vx / n, vy / n) if n > 1e-9 else (0.0, 0.0)


def build_medians(roads, buildings, cfg):
    """Median polygons between the two carriageways of divided roads (see `medians:` in style.yaml).

    For each pair of nearby oneway layer-0 candidates (a, b): sample a every step_m, project each sample p onto b
    (q). Keep the sample when b runs within angle_tol of the opposite direction at q, the segment p-q is roughly
    perpendicular to a, and the asphalt gap (|pq| - half widths) is in (0, max_gap]. Consecutive kept samples give
    quads (p_i, p_i+1, q_i+1, q_i); quads touching a building are dropped. The union minus every layer-0 asphalt
    polygon, opened by min_width/2, is the median. Deterministic: candidates in road order, no randomness."""
    mc = cfg.get("medians") or {}
    if not mc.get("enabled", False):
        return []
    classes = set(mc["classes"])
    step, max_gap = float(mc["step_m"]), float(mc["max_gap_m"])
    cos_tol = math.cos(math.radians(float(mc["angle_tol_deg"])))
    sin_tol = math.sin(math.radians(float(mc["angle_tol_deg"])))
    cand = [r for r in roads if r["kind"] == "road" and r["oneway"] and r["cls"] in classes and r["layer"] == 0]
    if len(cand) < 2:
        return []
    geoms = np.array([r["geom"] for r in cand], dtype=object)
    tree = STRtree(geoms)
    quads = []
    for ia, ra in enumerate(cand):
        a = ra["geom"]
        reach = ra["width"] / 2 + max_gap + max(r["width"] for r in cand) / 2
        for ib in sorted(tree.query(a.buffer(reach)).tolist()):
            if ib <= ia:
                continue                       # each unordered pair once, sampled along the lower index
            rb = cand[ib]
            b = rb["geom"]
            half = (ra["width"] + rb["width"]) / 2
            kept = []                          # (s, p, q) or None (gap)
            n = max(int(a.length // step), 1)
            for k in range(n + 1):
                s = min(k * step, a.length)
                p = a.interpolate(s)
                q = b.interpolate(b.project(p))
                dx, dy = q.x - p.x, q.y - p.y
                d = math.hypot(dx, dy)
                ok = False
                if 1e-6 < d and 0 < d - half <= max_gap:
                    ha = _heading(a, s)
                    hb = _heading(b, b.project(p))
                    anti = -(ha[0] * hb[0] + ha[1] * hb[1])          # cos of angle to the opposite direction
                    perp = abs(ha[0] * dx + ha[1] * dy) / d          # |cos| between a and p->q: 0 = perpendicular
                    ok = anti >= cos_tol and perp <= sin_tol
                kept.append((p, q) if ok else None)
            for k in range(len(kept) - 1):
                if kept[k] is None or kept[k + 1] is None:
                    continue
                (p0, q0), (p1, q1) = kept[k], kept[k + 1]
                quad = shapely.MultiPoint([p0, p1, q1, q0]).convex_hull
                if quad.area <= 0 or len(buildings.tree.query(quad, predicate="intersects")
                                         if buildings.tree is not None else []):
                    continue
                quads.append(quad)
    if not quads:
        return []
    raw = unary_union(quads)
    asph = [r["geom"].buffer(r["width"] / 2, cap_style="round", resolution=8)
            for r in roads if r["kind"] == "road" and r["layer"] == 0]
    atree = STRtree(np.array(asph, dtype=object))
    cut = unary_union([asph[j] for j in sorted(atree.query(raw).tolist())])
    med = raw.difference(cut)
    w = float(mc["min_width_m"]) / 2
    med = med.buffer(-w, join_style="mitre").buffer(w, join_style="mitre")
    out = [g for g in iter_polys(med) if g.area >= float(mc["min_area_m2"])]
    out.sort(key=lambda g: (round(g.bounds[0], 3), round(g.bounds[1], 3), round(g.area, 3)))
    return out


def parse_maxspeed(v):
    """OSM maxspeed -> km/h (int) or None. "50" -> 50, "30 mph" -> 48, "MX:urban" / "none" -> None."""
    if not is_set(v):
        return None
    x = num(v)
    if x is None or x <= 0:
        return None
    if "mph" in str(v).lower():
        x *= 1.609344
    return int(round(x))


def dash_line(line, dash, gap):
    L = line.length
    d = 0.0
    out = []
    while d < L:
        e = min(d + dash, L)
        if e - d > 0.4:
            seg = substring(line, d, e)
            if seg.length > 0.2:
                out.append(seg)
        d += dash + gap
    return out


def build_markings(roads, cfg):
    """Lane dividers as small polygons, cut open at junctions so side streets don't get lines across."""
    mk = cfg["marking"]
    lane_w = cfg["lane_width"]
    lw = mk["line_width"]
    extra = mk["junction_clear_extra"]
    drive = [i for i, r in enumerate(roads) if r["kind"] == "road"]
    lines = [roads[i]["geom"] for i in drive]
    tree = STRtree(np.array(lines, dtype=object)) if lines else None
    cuts = {i: [] for i in drive}
    pos_of = {i: k for k, i in enumerate(drive)}

    for i in drive:
        g = roads[i]["geom"]
        for p in (Point(g.coords[0]), Point(g.coords[-1])):
            nbs = [drive[j] for j in tree.query(p, predicate="dwithin", distance=0.6)]
            nbs = [n for n in nbs if n != i and roads[n]["layer"] == roads[i]["layer"]]
            if not nbs:
                continue
            if len(nbs) == 1:
                ng = roads[nbs[0]]["geom"]
                touches_end = min(p.distance(Point(ng.coords[0])), p.distance(Point(ng.coords[-1]))) < 0.6
                if touches_end and roads[nbs[0]]["cls"] == roads[i]["cls"]:
                    continue  # same road continuing, not a junction
            wmax = max(roads[n]["width"] for n in nbs)
            cuts[i].append(p.buffer(wmax / 2 + extra))
            for n in nbs:
                ng = roads[n]["geom"]
                if min(p.distance(Point(ng.coords[0])), p.distance(Point(ng.coords[-1]))) > 0.6:
                    cuts[n].append(p.buffer(roads[i]["width"] / 2 + extra))

    polys, colors, layers, centre = [], [], [], []

    def add(lines_, color, layer, solid):
        for ln in lines_:
            for piece in iter_lines(ln):
                parts = [piece] if solid else dash_line(piece, mk["dash"], mk["gap"])
                for s in parts:
                    b = s.buffer(lw / 2, cap_style="flat")
                    if not b.is_empty:
                        polys.append(b)
                        colors.append(color)
                        layers.append(layer)
                        centre.append(s)

    for i in drive:
        r = roads[i]
        if not r["markings"] or r["lanes"] < 2:
            continue
        line = r["geom"]
        if cuts[i]:
            line = line.difference(unary_union(cuts[i]))
        for piece in iter_lines(line):
            if piece.length < 4:
                continue
            L = r["lanes"]
            for k in range(1, L):
                off = (k - L / 2) * lane_w
                if abs(off) < 1e-6 and not r["oneway"]:
                    if L >= 4:   # double solid yellow
                        for o in (-0.25, 0.25):
                            add([piece.offset_curve(o)], "mark_yellow", r["layer"], True)
                    else:        # dashed yellow
                        add([piece], "mark_yellow", r["layer"], False)
                else:
                    add([piece.offset_curve(off)], "mark_white", r["layer"], False)
    return polys, colors, layers, centre


def build_crosswalks(points, roads, cfg):
    cw = cfg["crosswalk"]
    drive = [i for i, r in enumerate(roads) if r["kind"] == "road" and r["layer"] == 0]
    if not drive or points is None or not len(points):
        return ([], []), {}
    lines = np.array([roads[i]["geom"] for i in drive], dtype=object)
    tree = STRtree(lines)
    bars, rects, furniture_heading = [], [], {}
    seen = []
    for idx, pt in zip(points.index, points.geometry):
        hit = tree.query_nearest(pt, max_distance=cw["snap_distance"])
        if len(hit) == 0:
            continue
        r = roads[drive[int(hit[0])]]
        line, W = r["geom"], r["width"]
        s = line.project(pt)
        a = line.interpolate(max(s - 1.0, 0.0))
        b = line.interpolate(min(s + 1.0, line.length))
        vx, vy = b.x - a.x, b.y - a.y
        n = math.hypot(vx, vy)
        if n < 1e-6:
            continue
        ux, uy = vx / n, vy / n
        furniture_heading[idx] = math.atan2(uy, ux)
        c = line.interpolate(s)
        if any(c.distance(q) < 2.5 for q in seen):
            continue
        seen.append(c)
        nx, ny = -uy, ux
        cnt = max(1, int((W - 2 * cw["edge_margin"] - cw["bar_width"]) // cw["bar_pitch"]) + 1)
        hl, hw = cw["bar_length"] / 2, cw["bar_width"] / 2
        for k in range(cnt):
            off = (k - (cnt - 1) / 2) * cw["bar_pitch"]
            cx, cy = c.x + nx * off, c.y + ny * off
            bars.append(Polygon([(cx - ux * hl - nx * hw, cy - uy * hl - ny * hw),
                                 (cx + ux * hl - nx * hw, cy + uy * hl - ny * hw),
                                 (cx + ux * hl + nx * hw, cy + uy * hl + ny * hw),
                                 (cx - ux * hl + nx * hw, cy - uy * hl + ny * hw)]))
        HW = W / 2
        rects.append(Polygon([(c.x - ux * hl - nx * HW, c.y - uy * hl - ny * HW),
                              (c.x + ux * hl - nx * HW, c.y + uy * hl - ny * HW),
                              (c.x + ux * hl + nx * HW, c.y + uy * hl + ny * HW),
                              (c.x - ux * hl + nx * HW, c.y - uy * hl + ny * HW)]))
    return (bars, rects), furniture_heading


def scatter_trees(area_geoms, area_ids, cfg, obstacle_layer):
    dens = cfg["trees"]["density_per_100m2"]
    r0, r1 = cfg["trees"]["radius"]
    xs, ys, rs = [], [], []
    for g, oid in zip(area_geoms, area_ids):
        rng = np.random.default_rng(zlib.crc32(f"{cfg['seed']}:t:{oid}".encode()))
        n = min(int(g.area / 100.0 * dens + rng.random()), 6000)
        if n <= 0:
            continue
        minx, miny, maxx, maxy = g.bounds
        got = 0
        tries = 0
        while got < n and tries < n * 20:
            px = rng.uniform(minx, maxx, size=n)
            py = rng.uniform(miny, maxy, size=n)
            ok = shapely.contains_xy(g, px, py)
            for x, y in zip(px[ok], py[ok]):
                if got >= n:
                    break
                xs.append(x)
                ys.append(y)
                rs.append(rng.uniform(r0, r1))
                got += 1
            tries += n
    xs, ys, rs = np.array(xs), np.array(ys), np.array(rs)
    if len(xs) and obstacle_layer.tree is not None:
        pts = shapely.points(xs, ys)
        pi, _ = obstacle_layer.tree.query(pts, predicate="intersects")
        keep = np.ones(len(xs), bool)
        keep[np.unique(pi)] = False
        xs, ys, rs = xs[keep], ys[keep], rs[keep]
    return xs, ys, rs


# --------------------------------------------------------------------------- extra buildings (Overture)

def roof_fill(bt, oid, lv, cfg):
    """(fill, edge) RGBA of a building: roof_override by type, else a seeded palette pick; taller = lighter."""
    if bt in cfg["roof_override"]:
        base = hex_rgb(cfg["roof_override"][bt])
    else:
        pal = cfg["roof_palette"]
        base = hex_rgb(pal[zlib.crc32(f"{cfg['seed']}:{oid}".encode()) % len(pal)])
    if lv:
        base = lighten(base, min(lv * cfg["levels_brighten_per_level"], cfg["levels_brighten_max"]))[:3]
    fill = tuple(base[:3]) + (255,)
    return fill, darken(fill, cfg["colors"]["building_edge_darken"])


def _as_poly(g):
    """Polygon / MultiPolygon made of the non-empty polygonal parts of g, or None."""
    ps = [p for p in iter_polys(g) if p.area > 0]
    if not ps:
        return None
    return ps[0] if len(ps) == 1 else shapely.MultiPolygon(ps)


def _groups(ci, li):
    """Bulk STRtree result (candidate idx, layer idx) -> {candidate: sorted layer idx array}."""
    out = {}
    if not len(ci):
        return out
    order = np.lexsort((li, ci))
    ci, li = ci[order], li[order]
    cut = np.flatnonzero(np.diff(ci)) + 1
    for cg, lg in zip(np.split(ci, cut), np.split(li, cut)):
        out[int(cg[0])] = lg
    return out


def _union(geoms):
    return geoms[0] if len(geoms) == 1 else shapely.union_all(geoms)


def overlap_share(cands, layer):
    """Share (0..1) of each candidate's area covered by the UNION of the `layer` geometries it intersects."""
    share = np.zeros(len(cands))
    if layer.tree is None or not len(cands):
        return share
    ci, li = layer.tree.query(cands, predicate="intersects")
    for c, lg in _groups(ci, li).items():
        share[c] = shapely.intersection(cands[c], _union(layer.geoms[lg])).area / cands[c].area
    return share


def load_extra_buildings(path, epsg, rot, pivot, mask, ll_bounds, ec, log):
    """Overture GeoParquet -> (geoms, ids, datasets, class, subtype, num_floors, stats) in the map frame:
    UTM, make_valid, rotated like every other layer, clipped to the extract mask. Warns (never fails) when the
    file's bounding box does not contain the extract bounds (ll_bounds = W, S, E, N in lon/lat)."""
    gdf = gpd.read_parquet(path)
    if gdf.crs is None:
        gdf = gdf.set_crs(4326)
    st = dict(loaded=len(gdf))
    fb = (gdf.to_crs(4326) if gdf.crs.to_epsg() != 4326 else gdf).total_bounds
    w, s, e, n = ll_bounds
    if not (fb[0] <= w and fb[1] <= s and fb[2] >= e and fb[3] >= n):
        log(f"warning: extra buildings file does not cover the extract: file bounds "
            f"W={fb[0]:.5f} S={fb[1]:.5f} E={fb[2]:.5f} N={fb[3]:.5f}, extract bounds "
            f"W={w:.5f} S={s:.5f} E={e:.5f} N={n:.5f}")
    gdf = gdf.to_crs(epsg)
    gdf["geometry"] = gdf.geometry.apply(lambda g: shapely.make_valid(g) if g is not None and not g.is_valid else g)
    if rot != 0:
        gdf["geometry"] = gdf.geometry.rotate(rot, origin=pivot)
    geoms = np.array(list(gdf.geometry.values), dtype=object)
    keep = np.array([g is not None and not g.is_empty for g in geoms], dtype=bool)
    if mask is not None:
        shapely.prepare(mask)
        keep &= shapely.intersects(geoms, mask)
        inside = keep & shapely.contains(mask, geoms)
        for i in np.flatnonzero(keep & ~inside):
            geoms[i] = shapely.intersection(geoms[i], mask)
    st["in_mask"] = int(keep.sum())

    def col(name):
        return gdf[name].tolist() if name in gdf.columns else [None] * len(gdf)

    ds = [(src[0].get("dataset") if src is not None and len(src) and src[0] is not None else None) or "unknown"
          for src in col("sources")]
    rows = [dict(geom=_as_poly(geoms[i]), id=str(gdf["id"].iloc[i]), dataset=ds[i], cls=c, sub=sb, floors=fl)
            for i, c, sb, fl in zip(range(len(gdf)), col("class"), col("subtype"), col("num_floors")) if keep[i]]
    return [r for r in rows if r["geom"] is not None], st


def regularize(g, rc):
    """simplify, then snap to the minimum rotated rectangle when the shape is nearly one.
    Returns (polygonal geom, number of parts snapped to a rectangle)."""
    parts, snapped = [], 0
    for p in iter_polys(g):
        q = p.simplify(float(rc["simplify_m"]), preserve_topology=True)
        q = q if (q.geom_type == "Polygon" and not q.is_empty and q.is_valid) else p
        if rc["rectangle_snap"] and q.area > 0:
            rect = q.minimum_rotated_rectangle
            if rect.geom_type == "Polygon" and q.area / rect.area >= float(rc["rect_min_fill"]):
                q, snapped = rect, snapped + 1
        parts.append(q)
    if len(parts) == 1:
        return parts[0], snapped
    multi = shapely.MultiPolygon(parts)
    return _as_poly(multi if multi.is_valid else shapely.make_valid(multi)), snapped   # snapped parts may touch


def add_extra_buildings(rows, osm_buildings, asph, ec, log):
    """Dedupe + regularize + road-clip the loaded Overture footprints (see `extra_buildings:` in style.yaml).
    Order: skip_datasets -> min_area -> overlap with OSM -> overlap among added (larger first) -> regularize ->
    road handling. Returns (kept rows with final `geom`, dropped counts)."""
    dropped = dict(skip_dataset=0, too_small=0, overlaps_osm=0, overlaps_added=0, on_road=0)
    min_area = float(ec["min_area_m2"])

    skip = set(ec["skip_datasets"] or [])
    n0 = len(rows)
    rows = [r for r in rows if r["dataset"] not in skip]
    dropped["skip_dataset"] = n0 - len(rows)

    n0 = len(rows)
    rows = [r for r in rows if r["geom"].area >= min_area]
    dropped["too_small"] = n0 - len(rows)

    geoms = np.array([r["geom"] for r in rows], dtype=object)
    share = overlap_share(geoms, osm_buildings)
    ok = share <= float(ec["max_overlap_with_osm"])
    dropped["overlaps_osm"] = int((~ok).sum())
    rows = [r for r, k in zip(rows, ok) if k]

    # overlap among added: larger first (area desc, then id); a footprint is judged against the larger ones kept
    rows.sort(key=lambda r: (-r["geom"].area, r["id"]))
    geoms = np.array([r["geom"] for r in rows], dtype=object)
    keep = np.zeros(len(rows), bool)
    if len(rows):
        ci, li = STRtree(geoms).query(geoms, predicate="intersects")
        nb = _groups(ci, li)
        lim = float(ec["max_overlap_between_added"])
        for k in range(len(rows)):
            prev = [j for j in nb.get(k, ()) if j < k and keep[j]]
            if prev and shapely.intersection(geoms[k], _union(geoms[prev])).area / geoms[k].area > lim:
                continue
            keep[k] = True
    dropped["overlaps_added"] = int((~keep).sum())
    rows = [r for r, k in zip(rows, keep) if k]

    rc = ec["regularize"]
    for r in rows:
        r["geom_raw"], r["snapped"] = r["geom"], 0
        if rc["enabled"]:
            r["geom"], r["snapped"] = regularize(r["geom"], rc)

    if ec["road_clip"] and len(rows):
        roads0 = Layer([g for g, l in zip(asph.geoms, asph.attrs["layer"]) if l <= 0])
        geoms = np.array([r["geom"] for r in rows], dtype=object)
        ci, li = roads0.tree.query(geoms, predicate="intersects") if roads0.tree is not None else ([], [])
        hits = _groups(np.asarray(ci, dtype=int), np.asarray(li, dtype=int))
        rmax, piece_min = float(ec["road_overlap_max"]), float(ec["min_piece_m2"])
        out = []
        for k, r in enumerate(rows):
            if k in hits:
                road = _union(roads0.geoms[hits[k]])
                if shapely.intersection(r["geom"], road).area / r["geom"].area > rmax:
                    dropped["on_road"] += 1
                    continue
                parts = [p for p in iter_polys(shapely.difference(r["geom"], road)) if p.area >= piece_min]
                g = _as_poly(shapely.MultiPolygon(parts)) if len(parts) > 1 else (parts[0] if parts else None)
                if g is None or g.area < min_area:
                    dropped["on_road"] += 1
                    continue
                r["geom"] = g
            out.append(r)
        rows = out
    return rows, dropped


# --------------------------------------------------------------------------- road graph

class _DSU:
    def __init__(self, n):
        self.p = list(range(n))

    def find(self, a):
        while self.p[a] != a:
            self.p[a] = self.p[self.p[a]]
            a = self.p[a]
        return a

    def union(self, a, b):
        a, b = self.find(a), self.find(b)
        if a != b:
            self.p[max(a, b)] = min(a, b)


def _cut(coords, cum, s0, s1):
    """Sub-polyline between distances s0 < s1 along `coords`; original vertices kept exactly."""
    def at(s):
        i = int(np.searchsorted(cum, s))
        if i < len(cum) and cum[i] == s:
            return tuple(coords[i])
        i = min(max(i, 1), len(cum) - 1)
        f = (s - cum[i - 1]) / (cum[i] - cum[i - 1])
        return tuple(coords[i - 1] + (coords[i] - coords[i - 1]) * f)
    mid = [tuple(coords[i]) for i in range(len(cum)) if s0 < cum[i] < s1]
    return [at(s0)] + mid + [at(s1)]


def _graph_parts(roads, cfg, mask):
    """Drivable road lines in travel order, clipped to the extract outline.
    Returns [(record index, coords Nx2, start_is_way_end, end_is_way_end)]."""
    rc = cfg["roads"]
    drivable = [c for c, spec in rc.items() if spec.get("kind", "road") == "road"]
    include = set(cfg.get("graph", {}).get("include_classes") or drivable)
    parts = []
    for ri, r in enumerate(roads):
        if r["kind"] != "road" or r["cls"] not in include:
            continue
        for line in iter_lines(r["geom"]):
            # oneway=-1: travel against the drawn order. build_roads() keeps drawing as is; reverse here only.
            if r["oneway"] and str(r.get("oneway_tag")) == "-1":
                line = LineString(line.coords[::-1])
            if mask is not None and not mask.contains(line):
                pieces = []
                for pc in iter_lines(line.intersection(mask)):
                    if line.project(Point(pc.coords[0])) > line.project(Point(pc.coords[-1])):
                        pc = LineString(pc.coords[::-1])
                    pieces.append(pc)
                pieces.sort(key=lambda pc: line.project(Point(pc.coords[0])))
            else:
                pieces = [line]
            a, b = line.coords[0], line.coords[-1]
            for pc in pieces:
                c = np.asarray(pc.coords, dtype=float)[:, :2]
                if len(c) >= 2 and pc.length > 0:
                    parts.append((ri, c, tuple(c[0]) == tuple(a), tuple(c[-1]) == tuple(b)))
    return parts


def build_graph(roads, signal_pts, mask, cfg, to_world):
    """Drivable road network for the game (roads.json).

    Nodes sit at junctions and dead ends (plus "bend" nodes where two different OSM ways meet end to end).
    Connections, all within graph.node_merge_distance (d):
      - way endpoints of the same layer closer than d are merged;
      - a way endpoint within d of the MIDDLE of a same-layer way splits that way there (T-junction);
      - a vertex shared by two same-layer ways (OSM shared node) splits both (X-junction);
      - across layers, only way END to way END connects (bridge / ramp ends). A bridge never connects to
        the road it passes over, and ways that cross without a shared node are not connected.
    Edges keep the full OSM geometry, ordered from -> to; oneway edges point in the travel direction.
    """
    gc = cfg.get("graph", {})
    d = float(gc.get("node_merge_distance", 0.6))
    snap = float(gc.get("signal_snap_distance", 6.0))
    parts = _graph_parts(roads, cfg, mask)
    if not parts:
        return dict(version=1, nodes=[], edges=[], traffic_signals=[])

    # ---- split positions (distance along each part)
    cums = [np.concatenate([[0.0], np.cumsum(np.hypot(*np.diff(c, axis=0).T))]) for _, c, _, _ in parts]
    splits = [set() for _ in parts]
    lines = [LineString(c) for _, c, _, _ in parts]
    tree = STRtree(np.array(lines, dtype=object)) if lines else None
    layer_of = [roads[ri]["layer"] for ri, _, _, _ in parts]

    shared = {}   # (layer, x, y) -> [(part, vertex)]   shared OSM nodes
    for pi, (_, c, _, _) in enumerate(parts):
        for vi, (x, y) in enumerate(c):
            shared.setdefault((layer_of[pi], round(x, 3), round(y, 3)), []).append((pi, vi))
    for key in sorted(shared):
        occ = shared[key]
        if len({pi for pi, _ in occ}) < 2 and len(occ) < 2:
            continue
        for pi, vi in occ:
            if 0 < vi < len(parts[pi][1]) - 1:
                splits[pi].add(float(cums[pi][vi]))

    for pi, (_, c, _, _) in enumerate(parts):     # T-junctions: an end on the middle of another way
        for end in (c[0], c[-1]):
            p = Point(end)
            for qi in sorted(int(q) for q in tree.query(p, predicate="dwithin", distance=d)):
                if qi == pi or layer_of[qi] != layer_of[pi]:
                    continue
                q = parts[qi][1]
                if min(math.dist(end, q[0]), math.dist(end, q[-1])) <= d:
                    continue                      # end-to-end: merged below
                s = lines[qi].project(p)
                if 1e-6 < s < cums[qi][-1] - 1e-6:
                    splits[qi].add(float(s))

    # ---- pieces
    pieces = []   # dict(part, coords, ends=[(x, y, way_end, split)]*2)
    for pi, (ri, c, a_end, b_end) in enumerate(parts):
        L = float(cums[pi][-1])
        ss = [0.0]
        for s in sorted(splits[pi]):
            if s - ss[-1] > 1e-6 and L - s > 1e-6:
                ss.append(s)
        ss.append(L)
        for k in range(len(ss) - 1):
            pts = _cut(c, cums[pi], ss[k], ss[k + 1])
            pieces.append(dict(ri=ri, pts=pts, length=ss[k + 1] - ss[k],
                               ends=[(a_end and k == 0, k > 0), (b_end and k == len(ss) - 2, k < len(ss) - 2)]))

    # ---- merge piece ends into nodes
    E = [(pc["pts"][0 if j == 0 else -1], roads[pc["ri"]]["layer"]) + pc["ends"][j]
         for pc in pieces for j in (0, 1)]          # (xy, layer, way_end, split)
    dsu = _DSU(len(E))
    if E:
        ept = shapely.points(np.array([e[0] for e in E]))
        a_idx, b_idx = STRtree(ept).query(ept, predicate="dwithin", distance=d)
        for a, b in zip(a_idx.tolist(), b_idx.tolist()):
            if a < b and (E[a][1] == E[b][1] or (E[a][2] and E[b][2])):
                dsu.union(a, b)
    clusters = {}
    for i in range(len(E)):
        clusters.setdefault(dsu.find(i), []).append(i)
    node_xy, node_layer, end_node = {}, {}, [None] * len(E)
    for root in sorted(clusters):
        mem = clusters[root]
        on_split = sorted(E[i][0] for i in mem if E[i][3])
        node_xy[root] = on_split[0] if on_split else tuple(np.mean([E[i][0] for i in mem], axis=0))
        node_layer[root] = min(E[i][1] for i in mem)
        for i in mem:
            end_node[i] = root

    edges = []   # [from_root, to_root, ri, pts(m)]
    for k, pc in enumerate(pieces):
        a, b = end_node[2 * k], end_node[2 * k + 1]
        if a == b and pc["length"] < 2 * d:
            continue                                 # sliver between two merged ends
        pts = [node_xy[a]] + pc["pts"][1:-1] + [node_xy[b]]
        edges.append([a, b, pc["ri"], pts])

    # ---- dissolve degree-2 nodes inside one OSM way (e.g. the start vertex of a closed roundabout)
    alive = [True] * len(edges)
    inc = {}
    for ei, (a, b, _, _) in enumerate(edges):
        inc.setdefault(a, []).append(ei)
        inc.setdefault(b, []).append(ei)
    for n in sorted(inc):
        es = [e for e in inc[n] if alive[e]]
        if len(es) != 2 or es[0] == es[1]:
            continue
        e1, e2 = es
        if edges[e1][2] != edges[e2][2]:
            continue
        if edges[e1][1] != n:
            e1, e2 = e2, e1
        if edges[e1][1] != n or edges[e2][0] != n or edges[e1][0] == n:
            continue
        edges[e1][3] = edges[e1][3] + edges[e2][3][1:]
        edges[e1][1] = edges[e2][1]
        alive[e2] = False
        inc[edges[e2][1]] = [e1 if e == e2 else e for e in inc[edges[e2][1]]]
        inc[n] = []
    edges = [e for e, ok in zip(edges, alive) if ok]

    # ---- output: stable ids
    def wpt(xy):
        x, y = to_world(xy[0], xy[1])
        return [round(x, 1), round(y, 1)]

    used = sorted({e[0] for e in edges} | {e[1] for e in edges},
                  key=lambda n: (wpt(node_xy[n]), node_layer[n], n))
    nid = {n: i for i, n in enumerate(used)}
    degree = {}
    for a, b, _, _ in edges:
        degree[a] = degree.get(a, 0) + 1
        degree[b] = degree.get(b, 0) + 1
    nodes = []
    for n in used:
        x, y = wpt(node_xy[n])
        kind = "end" if degree[n] == 1 else ("bend" if degree[n] == 2 else "junction")
        nodes.append(dict(id=nid[n], x=x, y=y, layer=int(node_layer[n]), kind=kind))

    def osm_key(oid):
        s = str(oid)
        return (int(s) if s.isdigit() else float("inf"), s)

    out_edges = []
    for a, b, ri, pts in edges:
        r = roads[ri]
        wp = [wpt(p) for p in pts]
        dedup = [wp[0]]
        for p in wp[1:]:               # points closer than the 0.1 px rounding collapse
            if p != dedup[-1]:
                dedup.append(p)
        if len(dedup) < 2:
            dedup = [wp[0], wp[-1]]
        length = float(np.sum(np.hypot(*np.diff(np.asarray(pts), axis=0).T)))
        out_edges.append(dict(**{"from": nid[a], "to": nid[b]}, points=dedup, length_m=round(length, 1),
                              **{"class": r["cls"]}, width_m=round(float(r["width"]), 1), lanes=int(r["lanes"]),
                              oneway=bool(r["oneway"]), layer=int(r["layer"]), name=r.get("name"),
                              maxspeed_kph=r.get("maxspeed"), osm_id=str(r["osm_id"])))
    out_edges.sort(key=lambda e: (osm_key(e["osm_id"]), e["points"][0], e["points"][-1], e["from"], e["to"]))
    out_edges = [dict(id=i, **e) for i, e in enumerate(out_edges)]

    signals = []
    if signal_pts and nodes:
        npt = shapely.points(np.array([node_xy[n] for n in used]))
        ntree = STRtree(npt)
        hit = set()
        for sx, sy in signal_pts:
            hit.update(int(i) for i in ntree.query(Point(sx, sy), predicate="dwithin", distance=snap))
        signals = [dict(node=i) for i in sorted(hit)]
    return dict(version=1, nodes=nodes, edges=out_edges, traffic_signals=signals)


# --------------------------------------------------------------------------- POIs / furniture

def poi_tags(row):
    out = []
    for k in ("amenity", "shop", "tourism", "historic", "office", "craft", "leisure"):
        v = getattr(row, k, None)
        if is_set(v) and v != "no":
            out.append((k, v))
    return out


def categorize(tags, cats):
    for cat, pats in cats.items():
        for pat in pats:
            k, v = pat.split("=")
            for tk, tv in tags:
                if tk == k and (v == "*" or tv == v):
                    return cat, tk, tv
    return None


def build_pois(points, polys, cfg, to_world, to_lonlat, frame=None):
    """frame: None when the map is not rotated, else (rotate_fwd, utm_to_lonlat). Rows then carry their
    unrotated geometry in `geom0`: the POI anchor (representative_point is orientation dependent) and lon/lat
    come from the unrotated geometry, so they are exactly those of an unrotated build; x/y use the anchor
    rotated into the map frame."""
    cats = cfg["poi_categories"]
    unnamed_ok = set(cfg.get("poi_include_unnamed", []))
    items = []

    def consider(row, geom, source):
        tags = poi_tags(row)
        if not tags:
            return
        m = categorize(tags, cats)
        if not m:
            return
        cat, k, v = m
        name = row.name if is_set(getattr(row, "name", None)) else None
        brand = row.brand if is_set(getattr(row, "brand", None)) else None
        label = name or brand
        if not label and cat not in unnamed_ok:
            return
        street = getattr(row, "addr_street", None)
        number = getattr(row, "addr_housenumber", None)
        addr = " ".join(str(x) for x in (street, number) if is_set(x)) or None
        e, n = geom.x, geom.y
        g0 = getattr(row, "geom0", None) if frame is not None else None
        if g0 is not None:
            a0 = g0.representative_point() if source == "area" else g0
            lon, lat = frame[1](a0.x, a0.y)
            if source == "area":
                e, n = frame[0](a0.x, a0.y)
        else:
            lon, lat = to_lonlat(e, n)
        x, y = to_world(e, n)
        items.append(dict(name=label, category=cat, key=k, value=v, address=addr, source=source,
                          osm_id=row.oid, lon=round(lon, 6), lat=round(lat, 6),
                          x=round(x, 1), y=round(y, 1), _e=e, _n=n))

    if polys is not None:
        for row in polys.itertuples(index=False):
            if row.geometry is None or row.geometry.is_empty:
                continue
            consider(row, row.geometry.representative_point(), "area")
    if points is not None:
        for row in points.itertuples(index=False):
            consider(row, row.geometry, "node")

    dd = cfg["poi_dedupe_distance"]
    kept = []
    for it in items:   # areas come first -> they win over a node with the same name nearby
        dup = False
        if it["name"]:
            for k in kept:
                if (k["name"] and k["name"].lower() == it["name"].lower() and k["category"] == it["category"]
                        and math.hypot(k["_e"] - it["_e"], k["_n"] - it["_n"]) < dd):
                    dup = True
                    if not k["address"] and it["address"]:
                        k["address"] = it["address"]
                    break
        if not dup:
            kept.append(it)
    out = []
    for i, it in enumerate(kept):
        it = {k: v for k, v in it.items() if not k.startswith("_")}
        it["id"] = i
        out.append(it)
    return out


# --------------------------------------------------------------------------- rendering

class Canvas:
    def __init__(self, mode, size, scale, xmin, ymax, bg):
        self.mode = mode
        self.size = size
        self.scale = scale
        self.xmin, self.ymax = xmin, ymax
        self.img = Image.new("RGBA" if mode == "vis" else "L", (size, size), bg)
        self.d = ImageDraw.Draw(self.img)

    def _px(self, coords):
        a = np.asarray(coords)
        xs = (a[:, 0] - self.xmin) * self.scale
        ys = (self.ymax - a[:, 1]) * self.scale
        return list(zip(xs.tolist(), ys.tolist()))

    def fill(self, geom, color, outline=None):
        for poly in iter_polys(geom):
            pts = self._px(poly.exterior.coords)
            if not poly.interiors:
                self.d.polygon(pts, fill=color, outline=outline)
                continue
            m = Image.new("L", self.img.size, 0)
            md = ImageDraw.Draw(m)
            md.polygon(pts, fill=255)
            for r in poly.interiors:
                md.polygon(self._px(r.coords), fill=0)
            self.img.paste(color, (0, 0), m)
            if outline is not None:
                self.d.line(pts + [pts[0]], fill=outline, width=1)

    def disc(self, x, y, r, color):
        cx = (x - self.xmin) * self.scale
        cy = (self.ymax - y) * self.scale
        rr = max(r * self.scale, 0.8)
        self.d.ellipse([cx - rr, cy - rr, cx + rr, cy + rr], fill=color)


class Pair:
    def __init__(self, V, S):
        self.V, self.S = V, S

    def fill(self, geom, vis, sem=None, outline=None):
        self.V.fill(geom, vis, outline)
        if sem is not None:
            self.S.fill(geom, sem)


G = {}   # shared, read-only state (inherited by forked workers)


def sel(layer, idx, key):
    return [layer.attrs[key][i] for i in idx]


def render_chunk(job):
    cx, cy = job
    g = G
    cfg = g["cfg"]
    s_vis = g["ppm"]
    s_sem = g["sppm"]
    cm = g["chunk_m"]
    xmin = g["origin_e"] + cx * cm
    ymax = g["origin_n"] - cy * cm
    xmax, ymin = xmin + cm, ymax - cm
    bx = box(xmin, ymin, xmax, ymax)
    qbox = box(xmin - 3, ymin - 3, xmax + 3, ymax + 3)

    cols = g["colors"]
    sem_id = cfg["semantic"]
    V = Canvas("vis", g["chunk_px"], s_vis, xmin, ymax, cols["ground"])
    S = Canvas("sem", g["sem_px"], s_sem, xmin, ymax, sem_id["ground"])
    P = Pair(V, S)

    # terrain
    A = g["areas"]
    for i in A.query(qbox):
        geom = shapely.clip_by_rect(A.geoms[i], xmin - 3, ymin - 3, xmax + 3, ymax + 3)
        P.fill(geom, A.attrs["vis"][i], A.attrs["sem"][i])
    W = g["water_lines"]
    for i in W.query(qbox):
        P.fill(W.geoms[i], cols["water"], sem_id["water"])
    R = g["rail"]
    for i in R.query(qbox):
        P.fill(R.geoms[i], cols["rail"])

    paths, casing, asph = g["paths"], g["casing"], g["asph"]
    marks, bars, rects = g["marks"], g["bars"], g["rects"]
    ip, ic, ia = paths.query(qbox), casing.query(qbox), asph.query(qbox)
    im, ib, ir = marks.query(qbox), bars.query(qbox), rects.query(qbox)
    medians = g["medians"]
    imd = medians.query(qbox)

    def road_layer(L):
        for i in sorted((i for i in ip if paths.attrs["layer"][i] == L), key=lambda i: paths.attrs["order"][i]):
            P.fill(paths.geoms[i], paths.attrs["vis"][i], paths.attrs["sem"][i])
        for i in sorted((i for i in ic if casing.attrs["layer"][i] == L), key=lambda i: casing.attrs["order"][i]):
            P.fill(casing.geoms[i], casing.attrs["vis"][i], sem_id["sidewalk"])
        if L == 0:   # medians: over the casings between the carriageways, under the asphalt
            for i in imd:
                P.fill(medians.geoms[i], cols["median"], sem_id["median"])
        for i in sorted((i for i in ia if asph.attrs["layer"][i] == L), key=lambda i: asph.attrs["order"][i]):
            P.fill(asph.geoms[i], cols["asphalt"], sem_id["road"])
        for i in ir:
            if rects.attrs["layer"][i] == L:
                S.fill(rects.geoms[i], sem_id["crosswalk"])
        for i in im:
            if marks.attrs["layer"][i] == L:
                V.fill(marks.geoms[i], cols[marks.attrs["color"][i]])
        for i in ib:
            if bars.attrs["layer"][i] == L:
                V.fill(bars.geoms[i], cols["crosswalk"])

    layers = sorted(set(paths.attrs["layer"][i] for i in ip) | set(asph.attrs["layer"][i] for i in ia) | {0})
    for L in layers:
        if L <= 0:
            road_layer(L)

    # buildings
    B = g["buildings"]
    for i in B.query(qbox):
        P.fill(B.geoms[i], B.attrs["vis"][i], sem_id["building"], outline=B.attrs["edge"][i])

    # trees
    tx, ty, tr = g["trees"]
    if len(tx):
        m = (tx > xmin - 3) & (tx < xmax + 3) & (ty > ymin - 3) & (ty < ymax + 3)
        for x, y, r in zip(tx[m], ty[m], tr[m]):
            V.disc(x, y, r, cols["tree"])
            S.disc(x, y, r, sem_id["tree"])

    for L in layers:
        if L >= 1:
            road_layer(L)

    # clip to extract outline
    vis, sem = V.img, S.img
    pixel = g.get("renderer") == "pixel"
    if pixel:   # art-kit tile replaces the flat one (which is still drawn above, alongside sem, unchanged)
        vis = Image.fromarray(g["pixel_render"].render(g, cx, cy), "RGBA")
    mask = g["mask"]
    if mask is not None and not mask.contains(bx):
        if not pixel:   # pixel tiles carry their own (chunk-independent) outline alpha
            mv = Canvas("sem", g["chunk_px"], s_vis, xmin, ymax, 0)
            mv.fill(mask.intersection(bx), 255)
            vis.putalpha(ImageChops.multiply(vis.getchannel("A"), mv.img))
        ms = Canvas("sem", g["sem_px"], s_sem, xmin, ymax, 0)
        ms.fill(mask.intersection(bx), 255)
        sem = Image.composite(sem, Image.new("L", sem.size, sem_id["void"]), ms.img)

    name = f"{cx}_{cy}.png"
    vis.save(g["out"] / "tiles" / name, compress_level=6)
    sem.save(g["out"] / "sem" / name, compress_level=6)
    thumb = vis.reduce(g["thumb"]).tobytes()
    return cx, cy, thumb


# --------------------------------------------------------------------------- main

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("input", help="OSM GeoPackage (.gpkg), BBBike .zip, or a folder containing one")
    ap.add_argument("--config", default=str(Path(__file__).with_name("style.yaml")))
    ap.add_argument("--out", default="map_out")
    ap.add_argument("--workers", type=int, default=os.cpu_count() or 1)
    ap.add_argument("--limit-chunks", type=int, default=0, help="debug: only render the first N chunks")
    ap.add_argument("--rotate-deg", default=None,
                    help="override map_frame.rotate_deg: degrees CCW (number) or 'auto'")
    ap.add_argument("--rotate-pivot", default=None,
                    help="override map_frame.rotate_pivot: 'E,N' in UTM meters, or 'auto'")
    ap.add_argument("--frame-from", default=None, metavar="MANIFEST",
                    help="reuse rotate_deg + pivot from an earlier manifest.json (same frame for adjacent extracts)")
    ap.add_argument("--extra-buildings", default=None, metavar="PATH",
                    help="override extra_buildings.path: Overture buildings GeoParquet that adds footprints OSM lacks")
    ap.add_argument("--renderer", choices=("flat", "pixel"), default=None,
                    help="override style.yaml renderer: flat colors or the pixel-art kit")
    ap.add_argument("--kit", default=None, help="override pixel.kit: art kit folder (relative to the cwd)")
    ap.add_argument("--chunk-px", type=int, default=None, help="override scale.chunk_px (testing)")
    ap.add_argument("--check-props", action="store_true",
                    help="pixel: re-verify every prop placement geometrically, write props_check.json")
    args = ap.parse_args()

    t0 = time.time()
    cfg = yaml.safe_load(Path(args.config).read_text())
    renderer = args.renderer or cfg.get("renderer", "flat")
    if renderer not in ("flat", "pixel"):
        sys.exit(f"renderer must be flat or pixel, got {renderer!r}")
    if args.chunk_px:
        cfg["scale"]["chunk_px"] = args.chunk_px
    ec = cfg.get("extra_buildings") or {}
    extra_path = None
    if args.extra_buildings:
        extra_path = Path(args.extra_buildings)                      # CLI: relative to the cwd
    elif ec.get("path"):
        extra_path = Path(args.config).resolve().parent / ec["path"]   # style.yaml: relative to that file
    if extra_path is not None and not extra_path.is_file():
        sys.exit(f"extra buildings file not found: {extra_path}")
    out = Path(args.out)
    if out.exists():
        for sub in ("tiles", "sem"):
            if (out / sub).exists():
                shutil.rmtree(out / sub)
        for f in ("props.json", "props_check.json"):     # pixel-only outputs from an earlier run
            if (out / f).exists():
                (out / f).unlink()
    (out / "tiles").mkdir(parents=True, exist_ok=True)
    (out / "sem").mkdir(parents=True, exist_ok=True)

    gpkg, readme = resolve_input(args.input, out)
    sha = hashlib.sha256(Path(gpkg).read_bytes()).hexdigest()
    log(f"input: {gpkg}  sha256={sha[:12]}")
    layers = read_layers(gpkg)
    lines, polys, points = layers["lines"], layers["multipolygons"], layers["points"]

    # ---- CRS: UTM zone from the data centre
    allb = np.array([l.total_bounds for l in (lines, polys, points) if l is not None and len(l)])
    lon0, lat0 = (allb[:, 0].min() + allb[:, 2].max()) / 2, (allb[:, 1].min() + allb[:, 3].max()) / 2
    zone = int((lon0 + 180) // 6) + 1
    epsg = (32600 if lat0 >= 0 else 32700) + zone
    log(f"UTM zone {zone} -> EPSG:{epsg}")
    to_utm = Transformer.from_crs(4326, epsg, always_xy=True)
    to_ll = Transformer.from_crs(epsg, 4326, always_xy=True)

    def proj(df):
        return df.to_crs(epsg) if df is not None else None

    # ---- tags
    lines = expand_tags(lines, ["lanes", "oneway", "layer", "bridge", "tunnel", "width", "junction", "maxspeed",
                                "surface"])
    polys = expand_tags(polys, ["building:levels", "layer", "tunnel"])
    points = expand_tags(points, ["amenity", "shop", "tourism", "historic", "office", "craft", "brand",
                                  "addr:street", "addr:housenumber"])
    for df in (polys, points):
        if df is not None:
            df.rename(columns={"addr:street": "addr_street", "addr:housenumber": "addr_housenumber",
                               "building:levels": "levels"}, inplace=True)
    if polys is not None:
        polys["oid"] = [("w%s" % w) if is_set(w) else ("r%s" % r)
                        for w, r in zip(polys.get("osm_way_id", [None] * len(polys)), polys["osm_id"])]
    if points is not None:
        points["oid"] = ["n%s" % i for i in points["osm_id"]]
    lines, polys, points = proj(lines), proj(polys), proj(points)
    for df in (lines, polys, points):
        if df is not None:
            df["geometry"] = df.geometry.apply(lambda g: shapely.make_valid(g) if g is not None and not g.is_valid else g)

    # ---- mask
    mask = None
    ml = read_mask_lonlat(readme)
    if ml is not None:
        mask = gpd.GeoSeries([ml], crs=4326).to_crs(epsg).iloc[0]
        log("using BBBike extract outline as mask")

    # ---- map frame: rotate everything (lines, polygons, points, mask) once, about the pivot, before the mask,
    # bounds, grid or any classification is used. Downstream code only ever sees the rotated frame.
    b = np.array([l.total_bounds for l in (lines, polys, points) if l is not None and len(l)])
    frame = resolve_frame(cfg, args, lines, mask, (b[:, 0].min(), b[:, 1].min(), b[:, 2].max(), b[:, 3].max()))
    rot, pivot = frame["rotate_deg"], (frame["pivot_e"], frame["pivot_n"])
    if rot != 0:
        for df in (polys, points):     # unrotated copy, only for exact POI lon/lat (see build_pois)
            if df is not None:
                df["geom0"] = pd.Series(list(df.geometry.values), index=df.index, dtype=object)
        for df in (lines, polys, points):
            if df is not None:
                df["geometry"] = df.geometry.rotate(rot, origin=pivot)
        if mask is not None:
            mask = shapely.affinity.rotate(mask, rot, origin=pivot)

    # ---- extra buildings: loaded into the same (rotated) frame as the other layers, deduped later
    extra_rows, extra_stats = [], {}
    if extra_path is not None:
        llb = ml.bounds if ml is not None else tuple(float(v) for v in (allb[:, 0].min(), allb[:, 1].min(),
                                                                       allb[:, 2].max(), allb[:, 3].max()))
        extra_rows, extra_stats = load_extra_buildings(extra_path, epsg, rot, pivot, mask, llb, ec, log)
        log(f"extra buildings: {extra_stats['loaded']} loaded, {extra_stats['in_mask']} in the extract")

    # ---- grid (in the rotated frame)
    if mask is not None:
        minx, miny, maxx, maxy = mask.bounds
    else:
        b = np.array([l.total_bounds for l in (lines, polys, points) if l is not None and len(l)])
        minx, miny, maxx, maxy = b[:, 0].min(), b[:, 1].min(), b[:, 2].max(), b[:, 3].max()

    ppm = float(cfg["scale"]["px_per_m"])
    chunk_px = int(cfg["scale"]["chunk_px"])
    sppm = float(cfg["scale"]["semantic_px_per_m"])
    cm = chunk_px / ppm
    sem_px = int(round(cm * sppm))
    gx0, gx1 = math.floor(minx / cm), math.floor(maxx / cm)
    gy0, gy1 = math.floor(miny / cm), math.floor(maxy / cm)
    origin_e, origin_n = gx0 * cm, (gy1 + 1) * cm
    cols_n, rows_n = gx1 - gx0 + 1, gy1 - gy0 + 1
    log(f"grid {cols_n} x {rows_n} chunks of {cm:.2f} m ({chunk_px}px @ {ppm}px/m)")

    def to_world(e, n):
        return (e - origin_e) * ppm, (origin_n - n) * ppm

    def to_lonlat(e, n):
        # (e, n) are rotated-frame meters: undo the map frame rotation first, then the UTM projection
        if rot != 0:
            e, n = rotate_xy(e, n, -rot, *pivot)
        return to_ll.transform(e, n)

    colors = {k: (rgba(v) if isinstance(v, str) else v) for k, v in cfg["colors"].items() if k != "building_edge_darken"}
    sem = cfg["semantic"]

    # ---- terrain areas
    area_rows = []
    for rule in cfg["areas"]:
        col = rule["tag"]
        if polys is None or col not in polys.columns:
            continue
        sub = polys[polys[col] == rule["value"]]
        for row in sub.itertuples():
            gm = row.geometry
            if gm is None or gm.is_empty:
                continue
            oid = row.osm_way_id if is_set(getattr(row, "osm_way_id", None)) else row.osm_id
            area_rows.append((gm.area, gm, colors[rule["color"]], sem[rule["sem"]], bool(rule.get("trees")), oid))
    area_rows.sort(key=lambda r: -r[0])
    areas = Layer([r[1] for r in area_rows], vis=[r[2] for r in area_rows], sem=[r[3] for r in area_rows])
    log(f"areas: {len(areas)}")

    # ---- buildings
    brow = []
    if polys is not None and "building" in polys.columns:
        bsub = polys[polys["building"].notna() & (polys["building"] != "no")]
        for row in bsub.itertuples():
            gm = row.geometry
            if gm is None or gm.is_empty:
                continue
            oid = row.osm_way_id if is_set(getattr(row, "osm_way_id", None)) else row.osm_id
            bt = row.building
            fill, edge = roof_fill(bt, oid, num(getattr(row, "levels", None)), cfg)
            brow.append((gm, fill, edge, oid, bt))
    buildings = Layer([b[0] for b in brow], vis=[b[1] for b in brow], edge=[b[2] for b in brow],
                      oid=[b[3] for b in brow], btype=[b[4] for b in brow])
    log(f"buildings: {len(buildings)}")

    # ---- roads
    roads = build_roads(lines, cfg) if lines is not None else []
    log(f"roads: {len(roads)}")
    p_geoms, p_attr = [], dict(layer=[], order=[], vis=[], sem=[])
    c_geoms, c_attr = [], dict(layer=[], order=[], vis=[])
    a_geoms, a_attr = [], dict(layer=[], order=[], surface=[], cls=[])
    sw = cfg["sidewalk_width"]
    for r in roads:
        if r["kind"] == "road":
            a_geoms.append(r["geom"].buffer(r["width"] / 2, cap_style="round", resolution=8))
            a_attr["layer"].append(r["layer"])
            a_attr["order"].append(r["order"])
            a_attr["surface"].append(r["surface"])
            a_attr["cls"].append(r["cls"])
            if r["sidewalk"]:
                c_geoms.append(r["geom"].buffer(r["width"] / 2 + sw, cap_style="round", resolution=8))
                c_attr["vis"].append(colors["sidewalk"])
            elif r["layer"] >= 1:
                c_geoms.append(r["geom"].buffer(r["width"] / 2 + 0.7, cap_style="round", resolution=8))
                c_attr["vis"].append(darken(hex_rgb(cfg["colors"]["asphalt"]), 0.6))
            else:
                continue
            c_attr["layer"].append(r["layer"])
            c_attr["order"].append(r["order"])
        else:
            steps = r["cls"] == "steps"
            p_geoms.append(r["geom"].buffer(r["width"] / 2, cap_style="round", resolution=6))
            p_attr["layer"].append(r["layer"])
            p_attr["order"].append(r["order"])
            p_attr["vis"].append(colors["steps" if steps else "path"])
            p_attr["sem"].append(sem["steps" if steps else "path"])
    paths, casing, asph = Layer(p_geoms, **p_attr), Layer(c_geoms, **c_attr), Layer(a_geoms, **a_attr)

    # ---- extra buildings: dedupe against OSM + each other, regularize, clip to the road asphalt, then append to
    # the SAME buildings layer (OSM first, extras after) so everything downstream treats them identically
    n_osm = len(buildings)
    extra_added = []
    if extra_path is not None:
        extra_added, extra_dropped = add_extra_buildings(extra_rows, buildings, asph, ec, log)
        tmap = ec["type_map"] or {}
        eb = []
        for r in extra_added:
            bt = next((tmap[v] for v in (r["cls"], r["sub"]) if isinstance(v, str) and v in tmap), "yes")
            oid = "ov:" + r["id"]
            lv = r["floors"] if is_set(r["floors"]) else None
            fill, edge = roof_fill(bt, oid, lv, cfg)
            eb.append((r["geom"], fill, edge, oid, bt, r["dataset"]))
        buildings = Layer(list(buildings.geoms) + [b[0] for b in eb],
                          vis=buildings.attrs["vis"] + [b[1] for b in eb],
                          edge=buildings.attrs["edge"] + [b[2] for b in eb],
                          oid=buildings.attrs["oid"] + [b[3] for b in eb],
                          btype=buildings.attrs["btype"] + [b[4] for b in eb],
                          source=["OpenStreetMap"] * n_osm + [b[5] for b in eb])
        by_ds = {}
        for b in eb:
            by_ds[b[5]] = by_ds.get(b[5], 0) + 1
        log(f"extra buildings: +{len(eb)} added {dict(sorted(by_ds.items()))}, dropped {extra_dropped}; "
            f"buildings now {len(buildings)}")

    mg = build_medians(roads, buildings, cfg)
    medians = Layer(mg)
    log(f"medians: {len(mg)} pieces, {sum(g.area for g in mg):.0f} m2")

    # ---- waterways + rail
    wl, rl = [], []
    for row in lines.itertuples(index=False):
        if is_set(row.waterway) and row.waterway in cfg["waterways"] and row.tunnel not in ("yes", "culvert"):
            wl.append(row.geometry.buffer(cfg["waterways"][row.waterway] / 2, resolution=6))
        if is_set(row.railway) and row.railway in ("rail", "light_rail", "tram", "narrow_gauge") and row.tunnel not in ("yes",):
            rl.append(row.geometry.buffer(1.2, resolution=4))
    water_lines, rail = Layer(wl), Layer(rl)

    # ---- markings + crosswalks
    mpolys, mcol, mlay, mline = build_markings(roads, cfg)
    marks = Layer(mpolys, layer=mlay, color=mcol, line=mline)
    cross_pts = points[points["highway"] == "crossing"] if points is not None and "highway" in points.columns else None
    (cb, cr), heading = build_crosswalks(cross_pts, roads, cfg) if cross_pts is not None and len(cross_pts) else (([], []), {})
    bars = Layer(cb, layer=[0] * len(cb))
    rects = Layer(cr, layer=[0] * len(cr))
    log(f"markings: {len(marks)}  crosswalks: {len(rects)}")

    # ---- trees (kept off roads and buildings)
    tree_src = [(r[1], r[5]) for r in area_rows if r[4]]
    obstacle = Layer(list(buildings.geoms) + list(casing.geoms) + list(asph.geoms))
    trees = scatter_trees([t[0] for t in tree_src], [t[1] for t in tree_src], cfg, obstacle)
    log(f"trees: {len(trees[0])}")

    # ---- POIs + furniture
    pois = build_pois(points, polys, cfg, to_world, to_lonlat,
                      frame=(lambda e, n: rotate_xy(e, n, rot, *pivot), to_ll.transform) if rot != 0 else None)
    furn = []
    if points is not None:
        fpat = {tuple(k.split("=")): v for k, v in cfg["furniture"].items()}
        for idx, row in points.iterrows():
            for (k, v), kind in fpat.items():
                if k in points.columns and row[k] == v:
                    e, n = row.geometry.x, row.geometry.y
                    x, y = to_world(e, n)
                    f = dict(kind=kind, x=round(x, 1), y=round(y, 1))
                    if idx in heading:
                        f["heading"] = round(heading[idx], 4)
                    furn.append(f)
                    break
    log(f"POIs: {len(pois)}  furniture: {len(furn)}")

    # ---- road graph
    sig_pts = []
    if points is not None:
        for k_v, kind in cfg["furniture"].items():
            k, v = k_v.split("=")
            if kind == "traffic_signal" and k in points.columns:
                sig_pts += [(g.x, g.y) for g in points[points[k] == v].geometry if g is not None and not g.is_empty]
    graph = build_graph(roads, sig_pts, mask, cfg, to_world)
    log(f"road graph: {len(graph['nodes'])} nodes, {len(graph['edges'])} edges, "
        f"{len(graph['traffic_signals'])} signal nodes")

    # ---- chunk list
    jobs = []
    for cy in range(rows_n):
        for cx in range(cols_n):
            xmin = origin_e + cx * cm
            ymax = origin_n - cy * cm
            b = box(xmin, ymax - cm, xmin + cm, ymax)
            if mask is None or mask.intersects(b):
                jobs.append((cx, cy))
    if args.limit_chunks:
        jobs = jobs[:args.limit_chunks]
    log(f"chunks to render: {len(jobs)}")

    # ---- pixel renderer: kit + global prop placement, once, before the fork
    pix = None
    if renderer == "pixel":
        sys.path.insert(0, str(Path(__file__).resolve().parent))   # -I drops the script dir from sys.path
        import pixel_render
        pix = pixel_render.prepare(cfg, args.config, args.kit, ppm, chunk_px, roads,
                                   dict(buildings=buildings, asph=asph, casing=casing, obstacle=obstacle, mask=mask,
                                        medians=medians),
                                   area_rows, pois, (origin_e, origin_n), scatter_trees, log)
        furn = furn + pix.lamps
        if args.check_props:
            chk = pixel_render.verify_placements(pix, ppm)
            (out / "props_check.json").write_text(json.dumps(chk, indent=1))
            log(f"props check: {json.dumps(chk['summary'])}")

    thumb = 16
    G.update(cfg=cfg, ppm=ppm, sppm=sppm, chunk_m=cm, chunk_px=chunk_px, sem_px=sem_px,
             origin_e=origin_e, origin_n=origin_n, colors=colors, areas=areas, buildings=buildings,
             paths=paths, casing=casing, asph=asph, marks=marks, bars=bars, rects=rects, medians=medians,
             water_lines=water_lines, rail=rail, trees=trees, mask=mask, out=out, thumb=thumb,
             renderer=renderer, gx0=gx0, gy1=gy1, pix=pix, pixel_render=pix and pixel_render)
    if mask is not None:
        shapely.prepare(mask)

    ctx = get_context("fork")
    done = []
    tprev = time.time()
    with ctx.Pool(args.workers) as pool:
        for k, res in enumerate(pool.imap_unordered(render_chunk, jobs, chunksize=4), 1):
            done.append(res)
            if k % 200 == 0 or k == len(jobs):
                log(f"  {k}/{len(jobs)} chunks  ({time.time() - tprev:.0f}s)")

    # ---- preview
    tp = chunk_px // thumb
    prev = Image.new("RGBA", (cols_n * tp, rows_n * tp), (12, 12, 14, 255))
    for cx, cy, data in done:
        im = Image.frombytes("RGBA", (tp, tp), data)
        prev.alpha_composite(im, (cx * tp, cy * tp))
    prev.convert("RGB").save(out / "preview.png")

    # ---- JSON
    manifest = dict(
        version=1,
        crs=f"EPSG:{epsg}",
        px_per_m=ppm, chunk_px=chunk_px, chunk_m=cm,
        semantic_px_per_m=sppm, semantic_px=sem_px,
        origin_e=origin_e, origin_n=origin_n,
        grid_anchor=dict(gx_min=gx0, gy_max=gy1),   # in the rotated frame when frame.rotate_deg != 0
        frame=frame,
        cols=cols_n, rows=rows_n,
        world_size_px=[cols_n * chunk_px, rows_n * chunk_px],
        tile_path="tiles/{col}_{row}.png", semantic_path="sem/{col}_{row}.png", roads_path="roads.json",
        semantic_classes=sem,
        chunks=sorted([[c, r] for c, r, _ in done]),
        source_sha256=sha,
        counts=dict(buildings=len(buildings), roads=len(roads), pois=len(pois), furniture=len(furn),
                    trees=int(len(trees[0])), markings=len(marks), crosswalks=len(rects), medians=len(medians),
                    graph_nodes=len(graph["nodes"]), graph_edges=len(graph["edges"])),
        renderer=renderer,
    )
    if extra_path is not None:
        manifest["buildings"] = dict(
            osm=n_osm, extra=len(extra_added), extra_source="overture",
            extra_file_sha256=hashlib.sha256(extra_path.read_bytes()).hexdigest(),
            extra_by_dataset=dict(sorted(by_ds.items())), dropped=extra_dropped)
        manifest["attribution"] = [
            "(c) OpenStreetMap contributors (ODbL)",
            "Overture Maps Foundation building data (includes Microsoft ML Buildings and Google Open Buildings; "
            "credit per their licenses)"]
    if pix is not None:
        manifest["kit"] = dict(path=str(pix.kit_path), sha256_of_kit_yaml=pix.kit_sha)
        manifest["halo_px"] = pix.halo
        manifest["counts"]["props"] = pix.counts
        manifest["props_path"] = "props.json"
        (out / "props.json").write_text(json.dumps(pixel_render.props_json(pix, (origin_e, origin_n), ppm),
                                                   separators=(",", ":")))
    (out / "manifest.json").write_text(json.dumps(manifest, separators=(",", ":")))
    (out / "pois.json").write_text(json.dumps(dict(version=1, pois=pois), ensure_ascii=False, indent=1))
    (out / "furniture.json").write_text(json.dumps(dict(version=1, items=furn), separators=(",", ":")))
    (out / "roads.json").write_text(json.dumps(graph, ensure_ascii=False, separators=(",", ":")))
    shutil.copy(args.config, out / "style_used.yaml")
    log(f"done in {time.time() - t0:.0f}s -> {out}")


if __name__ == "__main__":
    main()
