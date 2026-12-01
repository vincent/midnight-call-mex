#!/usr/bin/env python3
"""
check_roads.py - validate roads.json from a build_map.py output folder and draw roads_debug.png.

Usage:
    python3 check_roads.py OUT_DIR [--source data.gpkg] [--zoom 2] [--seed 7]

Checks: counts, connected components (largest must hold >= 80 % of edges), strongly connected core,
endpoint/node consistency, node usage and kinds, oneway=-1 reversal against the source GeoPackage
(default OUT_DIR/_source/data.gpkg, written by build_map.py when given a .zip).
Writes OUT_DIR/roads_debug.png: edges over preview.png, colored by class, arrowheads on oneway edges.
Exit code 1 if an integrity check fails.
"""
import argparse
import json
import math
import random
import re
import sys
from collections import Counter
from pathlib import Path

from PIL import Image, ImageDraw

CLASS_COLORS = {
    "motorway": (230, 80, 80), "motorway_link": (230, 120, 120), "trunk": (240, 130, 60),
    "trunk_link": (240, 160, 110), "primary": (250, 200, 60), "primary_link": (250, 220, 120),
    "secondary": (200, 230, 80), "secondary_link": (210, 235, 140), "tertiary": (90, 220, 140),
    "tertiary_link": (140, 230, 170), "unclassified": (110, 200, 230), "residential": (150, 170, 255),
    "living_street": (200, 160, 255), "service": (150, 150, 160), "busway": (255, 120, 220),
}
TAG_RE = re.compile(r'"((?:[^"\\]|\\.)*)"=>"((?:[^"\\]|\\.)*)"')


def components(n_nodes, edges):
    parent = list(range(n_nodes))

    def find(a):
        while parent[a] != a:
            parent[a] = parent[parent[a]]
            a = parent[a]
        return a
    for e in edges:
        a, b = find(e["from"]), find(e["to"])
        if a != b:
            parent[max(a, b)] = min(a, b)
    comp = {}
    for e in edges:
        comp.setdefault(find(e["from"]), []).append(e["id"])
    return sorted(comp.values(), key=len, reverse=True), find


def largest_scc_edges(n_nodes, edges):
    """Edges whose both ends are in the largest strongly connected component (iterative Kosaraju)."""
    adj = [[] for _ in range(n_nodes)]
    radj = [[] for _ in range(n_nodes)]
    for e in edges:
        pairs = [(e["from"], e["to"])] + ([] if e["oneway"] else [(e["to"], e["from"])])
        for a, b in pairs:
            adj[a].append(b)
            radj[b].append(a)
    seen, order = [False] * n_nodes, []
    for s in range(n_nodes):
        if seen[s]:
            continue
        stack = [(s, 0)]
        seen[s] = True
        while stack:
            v, i = stack.pop()
            if i < len(adj[v]):
                stack.append((v, i + 1))
                w = adj[v][i]
                if not seen[w]:
                    seen[w] = True
                    stack.append((w, 0))
            else:
                order.append(v)
    comp = [-1] * n_nodes
    c = 0
    for s in reversed(order):
        if comp[s] != -1:
            continue
        stack = [s]
        comp[s] = c
        while stack:
            v = stack.pop()
            for w in radj[v]:
                if comp[w] == -1:
                    comp[w] = c
                    stack.append(w)
        c += 1
    sizes = Counter(comp[e["from"]] for e in edges if comp[e["from"]] == comp[e["to"]])
    if not sizes:
        return 0
    return sizes.most_common(1)[0][1]


class Sem:
    """Reads class ids from sem/COL_ROW.png (for 'near the extract border' = void nearby)."""

    def __init__(self, out, manifest):
        self.out, self.m, self.cache = out, manifest, {}

    def at(self, x, y):
        m = self.m
        col, row = math.floor(x / m["chunk_px"]), math.floor(y / m["chunk_px"])
        key = f"{col}_{row}"
        if key not in self.cache:
            p = self.out / m["semantic_path"].format(col=col, row=row)
            self.cache[key] = Image.open(p).load() if p.exists() else None
        img = self.cache[key]
        if img is None:
            return m["semantic_classes"]["void"]
        k = m["semantic_px"] / m["chunk_px"]
        return img[min(int((x - col * m["chunk_px"]) * k), m["semantic_px"] - 1),
                   min(int((y - row * m["chunk_px"]) * k), m["semantic_px"] - 1)]

    def void_near(self, x, y, radius_px):
        void = self.m["semantic_classes"]["void"]
        for i in range(16):
            a = i * math.pi / 8
            for r in (radius_px * 0.5, radius_px):
                if self.at(x + math.cos(a) * r, y + math.sin(a) * r) == void:
                    return True
        return False


def check_reversed(src, manifest, edges, seed, n=5):
    import geopandas as gpd    # only needed for this check
    lines = gpd.read_file(src, layer="lines", engine="pyogrio")
    tags = lines["other_tags"].map(lambda s: dict(TAG_RE.findall(s)) if isinstance(s, str) else {})
    rev = lines[tags.map(lambda d: d.get("oneway") == "-1")]
    by_osm = {}
    for e in edges:
        by_osm.setdefault(e["osm_id"], []).append(e)
    rev = rev[rev["osm_id"].astype(str).isin(by_osm)]
    if not len(rev):
        print("oneway=-1: no such ways in the graph, nothing to check")
        return True
    rev = rev.to_crs(manifest["crs"])
    ids = sorted(rev["osm_id"].astype(str).unique(), key=lambda s: (len(s), s))
    pick = random.Random(seed).sample(ids, min(n, len(ids)))
    ok_all = True
    from shapely.geometry import LineString, Point
    ppm, oe, on = manifest["px_per_m"], manifest["origin_e"], manifest["origin_n"]
    for oid in pick:
        g = rev[rev["osm_id"].astype(str) == oid].geometry.iloc[0]
        drawn = LineString([((x - oe) * ppm, (on - y) * ppm) for x, y in g.coords])
        res = []
        for e in by_osm[oid]:
            s0 = drawn.project(Point(e["points"][0]))
            s1 = drawn.project(Point(e["points"][-1]))
            res.append(s0 > s1)
        ok = all(res)
        ok_all &= ok
        print(f"  oneway=-1 way {oid}: {len(res)} edge(s), reversed vs drawn order: {res} -> {'OK' if ok else 'FAIL'}")
    print(f"oneway=-1: {len(ids)} ways in the graph, checked {len(pick)} (seed {seed})")
    return ok_all


def draw_debug(out, manifest, g, zoom):
    prev = Image.open(out / "preview.png").convert("RGB")
    k = prev.width / manifest["world_size_px"][0] * zoom     # world px -> image px
    if zoom != 1:
        prev = prev.resize((prev.width * zoom, prev.height * zoom), Image.NEAREST)
    prev = Image.blend(prev, Image.new("RGB", prev.size, (0, 0, 0)), 0.45)
    d = ImageDraw.Draw(prev)
    nodes = g["nodes"]
    for e in sorted(g["edges"], key=lambda e: e["layer"]):
        col = CLASS_COLORS.get(e["class"], (255, 255, 255))
        pts = [(x * k, y * k) for x, y in e["points"]]
        d.line(pts, fill=col, width=3 if e["layer"] >= 1 else (2 if e["lanes"] >= 3 else 1))
        if e["oneway"]:
            # arrowhead every ~120 m along the edge (at least one, at the middle)
            step = 120 * manifest["px_per_m"] * k
            total = sum(math.dist(a, b) for a, b in zip(pts, pts[1:]))
            marks = [total / 2] if total < step else [step * (i + 0.5) for i in range(int(total // step))]
            for s in marks:
                acc = 0.0
                for a, b in zip(pts, pts[1:]):
                    seg = math.dist(a, b)
                    if seg > 0 and acc + seg >= s:
                        f = (s - acc) / seg
                        px, py = a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f
                        ux, uy = (b[0] - a[0]) / seg, (b[1] - a[1]) / seg
                        h = 2.5 * zoom
                        d.polygon([(px + ux * h, py + uy * h),
                                   (px - ux * h - uy * h * 0.8, py - uy * h + ux * h * 0.8),
                                   (px - ux * h + uy * h * 0.8, py - uy * h - ux * h * 0.8)], fill=(255, 255, 255))
                        break
                    acc += seg
    sig = {s["node"] for s in g["traffic_signals"]}
    for n in nodes:
        x, y = n["x"] * k, n["y"] * k
        if n["id"] in sig:
            d.ellipse([x - 2, y - 2, x + 2, y + 2], outline=(255, 60, 60))
        elif n["kind"] == "end" and zoom >= 2:
            d.point((x, y), fill=(255, 255, 255))
    # legend
    used = sorted({e["class"] for e in g["edges"]}, key=lambda c: list(CLASS_COLORS).index(c) if c in CLASS_COLORS else 99)
    d.rectangle([4, 4, 130, 10 + 11 * (len(used) + 1)], fill=(0, 0, 0))
    for i, c in enumerate(used):
        d.line([(8, 12 + 11 * i), (24, 12 + 11 * i)], fill=CLASS_COLORS.get(c, (255, 255, 255)), width=3)
        d.text((28, 6 + 11 * i), c, fill=(230, 230, 230))
    d.text((8, 6 + 11 * len(used)), "> oneway  o signal", fill=(230, 230, 230))
    prev.save(out / "roads_debug.png")
    return prev.size


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("out")
    ap.add_argument("--source", help="GeoPackage used for the build (default OUT/_source/data.gpkg)")
    ap.add_argument("--zoom", type=int, default=2, help="roads_debug.png scale relative to preview.png")
    ap.add_argument("--seed", type=int, default=7)
    args = ap.parse_args()
    out = Path(args.out)
    manifest = json.loads((out / "manifest.json").read_text())
    g = json.loads((out / manifest.get("roads_path", "roads.json")).read_text())
    nodes, edges = g["nodes"], g["edges"]
    ppm = manifest["px_per_m"]
    fails = []

    print(f"nodes: {len(nodes)}  edges: {len(edges)}  "
          f"total length: {sum(e['length_m'] for e in edges) / 1000:.1f} km  signal nodes: {len(g['traffic_signals'])}")
    print("node kinds:", dict(sorted(Counter(n["kind"] for n in nodes).items())))
    print("edge classes:", dict(Counter(e["class"] for e in edges).most_common()))
    print(f"oneway edges: {sum(e['oneway'] for e in edges)}  bridge edges (layer>=1): {sum(e['layer'] >= 1 for e in edges)}"
          f"  named: {sum(e['name'] is not None for e in edges)}  with maxspeed: {sum(e['maxspeed_kph'] is not None for e in edges)}")
    print("manifest counts:", {k: manifest["counts"].get(k) for k in ("graph_nodes", "graph_edges")},
          " roads_path:", manifest.get("roads_path"))
    if manifest["counts"].get("graph_nodes") != len(nodes) or manifest["counts"].get("graph_edges") != len(edges):
        fails.append("manifest counts differ from roads.json")

    # ---- integrity
    if [n["id"] for n in nodes] != list(range(len(nodes))) or [e["id"] for e in edges] != list(range(len(edges))):
        fails.append("ids are not 0..N-1 in order")
    tol = 0.6 * ppm
    bad_end = [e["id"] for e in edges
               if math.dist(e["points"][0], (nodes[e["from"]]["x"], nodes[e["from"]]["y"])) > tol
               or math.dist(e["points"][-1], (nodes[e["to"]]["x"], nodes[e["to"]]["y"])) > tol]
    short = [e["id"] for e in edges if len(e["points"]) < 2]
    deg = Counter()
    for e in edges:
        deg[e["from"]] += 1
        deg[e["to"]] += 1
    unused = [n["id"] for n in nodes if deg[n["id"]] == 0]
    want = lambda dg: "end" if dg == 1 else ("bend" if dg == 2 else "junction")
    kind_bad = [n["id"] for n in nodes if deg[n["id"]] and n["kind"] != want(deg[n["id"]])]
    for label, lst in (("edge endpoints off their node by > 0.6 m", bad_end), ("edges with < 2 points", short),
                       ("unused nodes", unused), ("node kind != degree rule", kind_bad)):
        print(f"{'FAIL' if lst else 'ok  '} {label}: {len(lst)} {lst[:10] if lst else ''}")
        if lst:
            fails.append(label)
    loops = sum(e["from"] == e["to"] for e in edges)
    print(f"info self-loop edges (closed ways, e.g. roundabouts): {loops}")

    # ---- connectivity
    comps, _ = components(len(nodes), edges)
    big = len(comps[0]) if comps else 0
    share = big / max(1, len(edges))
    print(f"connected components: {len(comps)}  largest: {big} edges ({share:.1%})  "
          f"sizes of the next: {[len(c) for c in comps[1:8]]}")
    scc = largest_scc_edges(len(nodes), edges)
    print(f"largest strongly connected core (respecting oneway): {scc} edges ({scc / max(1, len(edges)):.1%})")
    if comps:
        sem = Sem(out, manifest)
        node_of = {}
        for e in edges:
            node_of.setdefault(e["id"], (e["from"], e["to"]))
        border, other = 0, 0
        for c in comps[1:]:
            ns = {v for eid in c for v in node_of[eid]}
            ends = [nodes[v] for v in ns if nodes[v]["kind"] == "end"]
            if any(sem.void_near(n["x"], n["y"], 12 * ppm) for n in ends):
                border += 1
            else:
                other += 1
        print(f"  small components: {border} touch the extract border (void within 12 m), {other} are inside "
              f"(driveways/service islands, roads joined only by excluded classes or paths, or OSM gaps > 0.6 m)")
        if share < 0.8:
            print(f"WARN largest component holds only {share:.1%} of edges (< 80 %)")

    # ---- oneway=-1
    src = Path(args.source) if args.source else out / "_source" / "data.gpkg"
    if src.exists():
        if not check_reversed(src, manifest, edges, args.seed):
            fails.append("oneway=-1 edges not reversed")
    else:
        print(f"oneway=-1: source {src} not found, skipped")

    size = draw_debug(out, manifest, g, args.zoom)
    print(f"wrote {out / 'roads_debug.png'} {size[0]}x{size[1]}")
    print("RESULT:", "OK" if not fails else "FAILED: " + "; ".join(fails))
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
