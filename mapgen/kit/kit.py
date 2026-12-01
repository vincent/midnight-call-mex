"""Art kit loader for the pixel-art map renderer.

    from kit import load_kit          # with mapgen/ on sys.path (kit/ is a package)
    k = load_kit("mapgen/kit/placeholder")

`load_kit()` parses `<kit>/kit.yaml`, validates it against the schema (see README.md), opens every
referenced PNG and checks sizes, modes, palette and alpha. If anything is wrong it raises `KitError`
listing EVERY problem found, not just the first. Quality checks that are about the art rather than the
format (seamless tiles, distinct variants, spec sizes) live in `quality_problems()` and are run by
kit_check.py.

Dependencies: Pillow, numpy, PyYAML.
"""
from __future__ import annotations

import re
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import numpy as np
import yaml
from PIL import Image

__all__ = [
    "KitError", "Kit", "GroundSet", "EdgeStyle", "RoofFamily", "Sprite", "Clothesline", "Vehicle",
    "Stall", "load_kit", "validate_kit", "quality_problems", "seam_ratios", "variant_difference",
    "SPEC_SIZES", "SHEET_NAME",
]

RGB = tuple[int, int, int]

SCHEMA_VERSION = 1
PX_PER_M = 4
TILE_PX = 16
MAX_PALETTE = 32
SHEET_NAME = "kit_sheet.png"          # contact sheet next to kit.yaml; the only PNG not referenced by kit.yaml

# Vocabulary the renderer understands. Edge-key classes are the semantic classes of style.yaml
# (`semantic:`) plus the ground material names and the wildcard "any".
SEMANTIC_CLASSES = {"void", "ground", "grass", "water", "sidewalk", "road", "building", "path", "parking",
                    "crosswalk", "tree", "steps"}
REQUIRED_GROUND = ("asphalt", "cobblestone", "sidewalk", "dirt", "grass", "ground", "parking")
EDGE_CLASSES = SEMANTIC_CLASSES | set(REQUIRED_GROUND) | {"any"}
REQUIRED_EDGES = ("road|sidewalk", "sidewalk|ground", "building|any")
REQUIRED_ROOFS = ("terracotta", "slate", "concrete", "tar", "teal", "sand")
WHERE = {"roof", "sidewalk", "park", "median", "ground", "road_edge"}
POI_CATEGORIES = {"food", "shop", "health", "education", "religion", "fuel", "parking", "money", "civic",
                  "leisure", "tourism", "transit", "other"}          # style.yaml poi_categories
REQUIRED_PROPS = ("water_tank", "dish", "ac_unit", "crate_stack", "skylight",
                  "planter", "bench", "bollard", "trash_bin", "lamp")
REQUIRED_VEGETATION = ("palm", "tree", "shrub")
REQUIRED_VEHICLES = ("car", "ambulance", "bus")
REQUIRED_STALLS = ("food_stall",)
REQUIRED_MARKINGS = ("dash_white", "solid_yellow", "crosswalk")
MIN_GROUND_VARIANTS = 3

# Native sizes fixed by the spec (w, h). Checked by kit_check (quality), not by load_kit: the renderer
# reads sizes from kit.yaml, so a deliberate size change is a kit decision, not a code change.
SPEC_SIZES: dict[str, tuple[int, int]] = {
    "props.water_tank": (8, 8), "props.dish": (4, 4), "props.ac_unit": (4, 3), "props.crate_stack": (5, 4),
    "props.skylight": (6, 6), "props.planter": (6, 6), "props.bench": (8, 3), "props.bollard": (2, 2),
    "props.trash_bin": (3, 3), "props.lamp": (6, 6), "clothesline.pole": (2, 2),
    "vegetation.palm": (20, 20), "vegetation.tree": (20, 20), "vegetation.shrub": (6, 6),
    "vehicles.car": (18, 8), "vehicles.ambulance": (22, 8), "vehicles.bus": (48, 10),
    "stalls.food_stall": (12, 10),
}
SPEC_VARIANT_COUNTS = {"vegetation.tree": 2, "vehicles.car": 4}

SEAM_MAX_RATIO = 1.15        # seam mean-abs-diff <= this x interior mean-abs-diff
VARIANT_MIN_DIFF = 0.10      # variants must differ in >= 10 % of pixels

_HEX = re.compile(r"^#[0-9a-fA-F]{6}$")


class KitError(ValueError):
    """Raised by load_kit(); `.problems` holds every problem found."""

    def __init__(self, path: Path, problems: list[str]):
        self.path = path
        self.problems = list(problems)
        lines = "\n".join(f"  - {p}" for p in self.problems)
        super().__init__(f"invalid art kit {path} ({len(self.problems)} problem(s)):\n{lines}")


# ----------------------------------------------------------------------------- dataclasses

@dataclass(frozen=True)
class GroundSet:
    name: str
    files: tuple[Path, ...]
    images: tuple[Image.Image, ...] = field(repr=False, compare=False)   # RGB, tile_px x tile_px


@dataclass(frozen=True)
class EdgeStyle:
    a: str                      # class on one side ("any" = wildcard)
    b: str
    highlight: RGB              # lit side (light from top-left)
    shadow: RGB
    width_px: int = 1


@dataclass(frozen=True)
class RoofFamily:
    id: str
    files: tuple[Path, ...]
    parapet: RGB
    parapet_width_px: int
    images: tuple[Image.Image, ...] = field(repr=False, compare=False)   # RGB, tileable


@dataclass(frozen=True)
class Sprite:
    """A prop / vegetation / stall sprite. `files` holds >= 1 variants of identical size."""
    kind: str                   # "props" | "vegetation" | "stalls"
    id: str
    files: tuple[Path, ...]
    size_px: tuple[int, int]    # (w, h)
    anchor: tuple[int, int]     # (x, y) pixel that sits on the placement point
    where: tuple[str, ...]
    weight: float
    min_spacing_px: int
    solid: bool
    poi_categories: tuple[str, ...] = ()            # stalls only
    footprint_px: tuple[int, int] | None = None     # solid sprites: collision box (w, h) centred on the anchor;
                                                    # None = the whole sprite rectangle
    images: tuple[Image.Image, ...] = field(default=(), repr=False, compare=False)   # RGBA


@dataclass(frozen=True)
class Clothesline:
    pole: Path
    pole_size_px: tuple[int, int]
    line_color: RGB
    hang_colors: tuple[RGB, ...]
    span_m: tuple[float, float]
    pole_image: Image.Image = field(repr=False, compare=False)


@dataclass(frozen=True)
class Vehicle:
    """Drawn facing east (+x). Anchor is the sprite center; the game rotates it."""
    id: str
    files: tuple[Path, ...]
    size_px: tuple[int, int]
    images: tuple[Image.Image, ...] = field(repr=False, compare=False)   # RGBA


Stall = Sprite   # stalls are sprites with kind="stalls" and poi_categories set


@dataclass(frozen=True)
class Kit:
    path: Path
    version: int
    px_per_m: int
    tile_px: int
    palette: tuple[RGB, ...]
    ground: dict[str, GroundSet]
    edges: dict[str, EdgeStyle]             # key as written, e.g. "road|sidewalk"
    roofs: tuple[RoofFamily, ...]
    props: tuple[Sprite, ...]
    clothesline: Clothesline
    vegetation: tuple[Sprite, ...]
    vehicles: dict[str, Vehicle]
    stalls: tuple[Sprite, ...]
    markings: dict[str, RGB]

    def edge(self, a: str, b: str) -> EdgeStyle | None:
        """Edge style between classes a and b (order-insensitive, 'any' matches anything)."""
        for key in (f"{a}|{b}", f"{b}|{a}", f"{a}|any", f"{b}|any", f"any|{a}", f"any|{b}"):
            if key in self.edges:
                return self.edges[key]
        return None

    def prop(self, id_: str) -> Sprite:
        return next(p for p in self.props if p.id == id_)

    def sprites_for(self, where: str) -> list[Sprite]:
        """All props, vegetation and stalls that may be placed on surface `where`."""
        return [s for s in (*self.props, *self.vegetation, *self.stalls) if where in s.where]

    def all_files(self) -> list[Path]:
        out: list[Path] = []
        for g in self.ground.values():
            out += g.files
        for r in self.roofs:
            out += r.files
        for s in (*self.props, *self.vegetation, *self.stalls):
            out += s.files
        out.append(self.clothesline.pole)
        for v in self.vehicles.values():
            out += v.files
        return out


# ----------------------------------------------------------------------------- helpers

def hex_to_rgb(s: str) -> RGB:
    return (int(s[1:3], 16), int(s[3:5], 16), int(s[5:7], 16))


class _V:
    """Collects problems while walking the YAML tree."""

    def __init__(self, root: Path):
        self.root = root
        self.problems: list[str] = []
        self.palette: set[RGB] = set()
        self.referenced: set[Path] = set()

    def err(self, where: str, msg: str) -> None:
        self.problems.append(f"{where}: {msg}")

    # --- typed getters: return None (after recording a problem) when invalid
    def mapping(self, node: Any, where: str, required: tuple[str, ...], optional: tuple[str, ...] = ()) -> dict | None:
        if not isinstance(node, dict):
            self.err(where, f"expected a mapping, got {type(node).__name__}")
            return None
        for k in required:
            if k not in node:
                self.err(where, f"missing key '{k}'")
        for k in node:
            if k not in required and k not in optional:
                self.err(where, f"unknown key '{k}' (allowed: {', '.join(required + optional)})")
        return node

    def int_(self, v: Any, where: str, lo: int | None = None) -> int | None:
        if not isinstance(v, int) or isinstance(v, bool):
            self.err(where, f"expected an integer, got {v!r}")
            return None
        if lo is not None and v < lo:
            self.err(where, f"must be >= {lo}, got {v}")
            return None
        return v

    def num(self, v: Any, where: str, positive: bool = True) -> float | None:
        if not isinstance(v, (int, float)) or isinstance(v, bool):
            self.err(where, f"expected a number, got {v!r}")
            return None
        if positive and v <= 0:
            self.err(where, f"must be > 0, got {v}")
            return None
        return float(v)

    def str_(self, v: Any, where: str) -> str | None:
        if not isinstance(v, str) or not v:
            self.err(where, f"expected a non-empty string, got {v!r}")
            return None
        return v

    def color(self, v: Any, where: str) -> RGB | None:
        if not isinstance(v, str) or not _HEX.match(v):
            self.err(where, f"expected a color '#rrggbb', got {v!r}")
            return None
        rgb = hex_to_rgb(v)
        if self.palette and rgb not in self.palette:
            self.err(where, f"color {v} is not in the palette")
        return rgb

    def pair(self, v: Any, where: str, lo: int = 0) -> tuple[int, int] | None:
        if (not isinstance(v, list) or len(v) != 2
                or not all(isinstance(x, int) and not isinstance(x, bool) for x in v)):
            self.err(where, f"expected [int, int], got {v!r}")
            return None
        if min(v) < lo:
            self.err(where, f"values must be >= {lo}, got {v}")
            return None
        return (v[0], v[1])

    def str_list(self, v: Any, where: str, allowed: set[str] | None = None, nonempty: bool = True) -> tuple[str, ...] | None:
        if not isinstance(v, list) or not all(isinstance(x, str) for x in v) or (nonempty and not v):
            self.err(where, f"expected a {'non-empty ' if nonempty else ''}list of strings, got {v!r}")
            return None
        if allowed is not None:
            bad = [x for x in v if x not in allowed]
            if bad:
                self.err(where, f"unknown value(s) {bad} (allowed: {', '.join(sorted(allowed))})")
                return None
        return tuple(v)

    # --- images
    def image(self, rel: Any, where: str, size: tuple[int, int], opaque: bool) -> tuple[Path, Image.Image] | None:
        """Open a referenced PNG and check size, mode, alpha and palette."""
        if not isinstance(rel, str) or not rel.endswith(".png"):
            self.err(where, f"expected a relative path to a .png, got {rel!r}")
            return None
        p = Path(rel)
        if p.is_absolute() or ".." in p.parts:
            self.err(where, f"path must be relative and inside the kit: {rel}")
            return None
        full = self.root / p
        self.referenced.add(full.resolve())
        if not full.is_file():
            self.err(where, f"file not found: {rel}")
            return None
        try:
            im = Image.open(full)
            im.load()
        except Exception as e:  # noqa: BLE001 - report any decoding failure
            self.err(where, f"{rel}: cannot read PNG ({e})")
            return None
        if im.format != "PNG":
            self.err(where, f"{rel}: not a PNG (format {im.format})")
        if im.size != size:
            self.err(where, f"{rel}: size {im.size[0]}x{im.size[1]}, expected {size[0]}x{size[1]}")
        if opaque:
            if im.mode not in ("RGB", "RGBA"):
                self.err(where, f"{rel}: mode {im.mode}, expected RGB (opaque tile)")
                return None
            if im.mode == "RGBA" and np.asarray(im)[..., 3].min() < 255:
                self.err(where, f"{rel}: tile must be fully opaque (found alpha < 255)")
            im = im.convert("RGB")
        else:
            if im.mode != "RGBA":
                self.err(where, f"{rel}: mode {im.mode}, expected RGBA (sprite with transparency)")
                return None
            a = np.asarray(im)[..., 3]
            if not np.isin(a, (0, 255)).all():
                n = int((~np.isin(a, (0, 255))).sum())
                self.err(where, f"{rel}: {n} pixel(s) with alpha other than 0 or 255")
            if not (a == 255).any():
                self.err(where, f"{rel}: sprite is fully transparent")
        self._check_palette(im, rel, where)
        return p, im

    def _check_palette(self, im: Image.Image, rel: str, where: str) -> None:
        if not self.palette:
            return
        arr = np.asarray(im)
        rgb = arr[..., :3].reshape(-1, 3)
        if arr.shape[-1] == 4:
            rgb = rgb[arr[..., 3].reshape(-1) == 255]
        if rgb.size == 0:
            return
        uniq = np.unique(rgb, axis=0)
        off = [tuple(int(c) for c in u) for u in uniq if tuple(int(c) for c in u) not in self.palette]
        if off:
            shown = ", ".join("#%02x%02x%02x" % c for c in off[:6])
            more = f" (+{len(off) - 6} more)" if len(off) > 6 else ""
            self.err(where, f"{rel}: {len(off)} color(s) not in palette: {shown}{more}")

    def file_list(self, v: Any, where: str, size: tuple[int, int], opaque: bool, min_len: int = 1):
        if not isinstance(v, list) or len(v) < min_len:
            self.err(where, f"expected a list of >= {min_len} PNG path(s), got {v!r}")
            return None
        files, images = [], []
        for i, rel in enumerate(v):
            r = self.image(rel, f"{where}[{i}]", size, opaque)
            if r:
                files.append(r[0])
                images.append(r[1])
        if len(set(v)) != len(v):
            self.err(where, "the same file is listed twice")
        return tuple(files), tuple(images)

    def files_field(self, node: dict, where: str, size: tuple[int, int]):
        """Sprite entries take exactly one of `file: x.png` or `files: [a.png, b.png]`."""
        has_f, has_fs = "file" in node, "files" in node
        if has_f == has_fs:
            self.err(where, "needs exactly one of 'file' or 'files'")
            return None
        if has_f:
            return self.file_list([node["file"]], f"{where}.file", size, opaque=False)
        return self.file_list(node["files"], f"{where}.files", size, opaque=False)


def _sprite(v: _V, node: Any, where: str, kind: str, req: tuple[str, ...], opt: tuple[str, ...],
            where_allowed: set[str] = WHERE) -> Sprite | None:
    m = v.mapping(node, where, req, opt + ("file", "files"))
    if m is None:
        return None
    sid = v.str_(m.get("id"), f"{where}.id")
    where = f"{kind}[{sid}]" if sid else where
    size = v.pair(m.get("size_px"), f"{where}.size_px", lo=1)
    anchor = v.pair(m.get("anchor"), f"{where}.anchor") if "anchor" in m else None
    if size and anchor and not (0 <= anchor[0] < size[0] and 0 <= anchor[1] < size[1]):
        v.err(f"{where}.anchor", f"{list(anchor)} is outside the sprite (valid x 0..{size[0] - 1}, y 0..{size[1] - 1})")
    places = v.str_list(m.get("where"), f"{where}.where", where_allowed)
    weight = v.num(m.get("weight", 1), f"{where}.weight")
    spacing = v.int_(m["min_spacing_px"], f"{where}.min_spacing_px", lo=0) if "min_spacing_px" in m else None
    if size and spacing is not None and spacing < max(size) / 2:
        v.err(f"{where}.min_spacing_px", f"{spacing} is less than half the sprite size ({max(size) / 2:g}); "
                                          "sprites of this kind would overlap")
    solid = m.get("solid", False)
    if not isinstance(solid, bool):
        v.err(f"{where}.solid", f"expected true/false, got {solid!r}")
    footprint = v.pair(m.get("footprint_px"), f"{where}.footprint_px", lo=1) if "footprint_px" in m else None
    if footprint and size and (footprint[0] > size[0] or footprint[1] > size[1]):
        v.err(f"{where}.footprint_px", f"{list(footprint)} is larger than the sprite {list(size)}")
    if footprint and solid is not True:
        v.err(f"{where}.footprint_px", "only meaningful on a solid sprite (solid: true)")
    cats = ()
    if "poi_categories" in m:
        cats = v.str_list(m["poi_categories"], f"{where}.poi_categories", POI_CATEGORIES) or ()
    fl = v.files_field(m, where, size) if size else None
    if None in (sid, size, places, weight) or fl is None or (anchor is None and "anchor" in req):
        return None
    if anchor is None:
        anchor = (size[0] // 2, size[1] // 2)
    if spacing is None:
        spacing = max(size)
    return Sprite(kind=kind, id=sid, files=fl[0], size_px=size, anchor=anchor, where=places, weight=weight,
                  min_spacing_px=spacing, solid=bool(solid), poi_categories=tuple(cats), images=fl[1],
                  footprint_px=tuple(footprint) if footprint else None)


def _unique_ids(v: _V, items: list, where: str) -> None:
    seen: set[str] = set()
    for it in items:
        if it.id in seen:
            v.err(where, f"duplicate id '{it.id}'")
        seen.add(it.id)


def _require(v: _V, have, required, where: str) -> None:
    missing = [r for r in required if r not in have]
    if missing:
        v.err(where, f"missing required entr{'y' if len(missing) == 1 else 'ies'}: {', '.join(missing)}")


# ----------------------------------------------------------------------------- validation

TOP_KEYS = ("version", "px_per_m", "tile_px", "palette", "ground", "edges", "roofs", "props", "clothesline",
            "vegetation", "vehicles", "stalls", "markings")


def validate_kit(path: str | Path) -> tuple[Kit | None, list[str]]:
    """Validate a kit folder. Returns (kit or None, problems). Never raises for bad content."""
    root = Path(path)
    if root.is_file():
        root = root.parent
    v = _V(root)
    yml = root / "kit.yaml"
    if not yml.is_file():
        return None, [f"{yml}: not found"]
    try:
        doc = yaml.safe_load(yml.read_text(encoding="utf-8"))
    except yaml.YAMLError as e:
        return None, [f"kit.yaml: YAML parse error: {e}"]
    m = v.mapping(doc, "kit.yaml", TOP_KEYS)
    if m is None:
        return None, v.problems

    version = m.get("version")
    if version != SCHEMA_VERSION:
        v.err("version", f"expected {SCHEMA_VERSION}, got {version!r}")
    if m.get("px_per_m") != PX_PER_M:
        v.err("px_per_m", f"scale is fixed at {PX_PER_M} px/m, got {m.get('px_per_m')!r}")
    tile = m.get("tile_px")
    if tile != TILE_PX:
        v.err("tile_px", f"expected {TILE_PX}, got {tile!r}")
    tile = TILE_PX

    # palette first: everything else is checked against it
    pal_raw = m.get("palette")
    palette: list[RGB] = []
    if not isinstance(pal_raw, list) or not pal_raw:
        v.err("palette", "expected a non-empty list of '#rrggbb' colors")
    else:
        if len(pal_raw) > MAX_PALETTE:
            v.err("palette", f"{len(pal_raw)} colors, at most {MAX_PALETTE} allowed")
        for i, c in enumerate(pal_raw):
            rgb = v.color(c, f"palette[{i}]")
            if rgb is not None:
                if rgb in palette:
                    v.err(f"palette[{i}]", f"duplicate color {c}")
                palette.append(rgb)
    v.palette = set(palette)

    # ground
    ground: dict[str, GroundSet] = {}
    g = m.get("ground")
    if not isinstance(g, dict):
        v.err("ground", "expected a mapping name -> list of tile PNGs")
    else:
        _require(v, g, REQUIRED_GROUND, "ground")
        for name, files in g.items():
            r = v.file_list(files, f"ground.{name}", (tile, tile), opaque=True, min_len=MIN_GROUND_VARIANTS)
            if r:
                ground[str(name)] = GroundSet(str(name), *r)

    # edges
    edges: dict[str, EdgeStyle] = {}
    e = m.get("edges")
    if not isinstance(e, dict):
        v.err("edges", "expected a mapping 'classA|classB' -> {highlight, shadow[, width_px]}")
    else:
        _require(v, e, REQUIRED_EDGES, "edges")
        for key, node in e.items():
            w = f"edges.{key}"
            parts = str(key).split("|")
            if len(parts) != 2 or not all(parts):
                v.err(w, "key must be 'classA|classB'")
                continue
            bad = [p for p in parts if p not in EDGE_CLASSES]
            if bad:
                v.err(w, f"unknown class(es) {bad} (allowed: {', '.join(sorted(EDGE_CLASSES))})")
            n = v.mapping(node, w, ("highlight", "shadow"), ("width_px",))
            if n is None:
                continue
            hi, sh = v.color(n.get("highlight"), f"{w}.highlight"), v.color(n.get("shadow"), f"{w}.shadow")
            width = v.int_(n.get("width_px", 1), f"{w}.width_px", lo=1)
            if hi and sh and width:
                edges[str(key)] = EdgeStyle(parts[0], parts[1], hi, sh, width)

    # roofs
    roofs: list[RoofFamily] = []
    rl = m.get("roofs")
    if not isinstance(rl, list) or not rl:
        v.err("roofs", "expected a non-empty list of roof families")
    else:
        for i, node in enumerate(rl):
            n = v.mapping(node, f"roofs[{i}]", ("id", "fill", "parapet", "parapet_width_px"))
            if n is None:
                continue
            rid = v.str_(n.get("id"), f"roofs[{i}].id")
            w = f"roofs[{rid or i}]"
            fl = v.file_list(n.get("fill"), f"{w}.fill", (tile, tile), opaque=True)
            par = v.color(n.get("parapet"), f"{w}.parapet")
            pw = v.int_(n.get("parapet_width_px"), f"{w}.parapet_width_px", lo=1)
            if pw is not None and pw > 2:
                v.err(f"{w}.parapet_width_px", f"must be 1 or 2, got {pw}")
            if rid and fl and par and pw:
                roofs.append(RoofFamily(rid, fl[0], par, pw, fl[1]))
        _unique_ids(v, roofs, "roofs")
        _require(v, {r.id for r in roofs}, REQUIRED_ROOFS, "roofs")

    # props / vegetation / stalls
    def sprite_list(key: str, req, opt, required_ids, allowed=WHERE) -> list[Sprite]:
        out: list[Sprite] = []
        lst = m.get(key)
        if not isinstance(lst, list) or not lst:
            v.err(key, "expected a non-empty list")
            return out
        for i, node in enumerate(lst):
            s = _sprite(v, node, f"{key}[{i}]", key, req, opt, allowed)
            if s:
                out.append(s)
        _unique_ids(v, out, key)
        _require(v, {s.id for s in out}, required_ids, key)
        return out

    props = sprite_list("props", ("id", "size_px", "anchor", "where", "weight", "min_spacing_px", "solid"),
                        ("footprint_px",), REQUIRED_PROPS)
    vegetation = sprite_list("vegetation", ("id", "size_px", "anchor", "where", "weight", "min_spacing_px"),
                             ("solid", "footprint_px"), REQUIRED_VEGETATION)
    stalls = sprite_list("stalls", ("id", "size_px", "anchor", "where", "poi_categories"),
                         ("weight", "min_spacing_px", "solid", "footprint_px"), REQUIRED_STALLS)

    # clothesline
    clothesline = None
    c = v.mapping(m.get("clothesline"), "clothesline", ("pole", "line_color", "hang_colors", "span_m"),
                  ("pole_size_px",))
    if c is not None:
        psize = v.pair(c.get("pole_size_px", [2, 2]), "clothesline.pole_size_px", lo=1)
        pole = v.image(c.get("pole"), "clothesline.pole", psize or (2, 2), opaque=False)
        line = v.color(c.get("line_color"), "clothesline.line_color")
        hang_raw = c.get("hang_colors")
        hang: list[RGB] = []
        if not isinstance(hang_raw, list) or not hang_raw:
            v.err("clothesline.hang_colors", "expected a non-empty list of colors")
        else:
            hang = [h for i, x in enumerate(hang_raw) if (h := v.color(x, f"clothesline.hang_colors[{i}]"))]
        span = c.get("span_m")
        sp = None
        if (not isinstance(span, list) or len(span) != 2
                or not all(isinstance(x, (int, float)) and not isinstance(x, bool) for x in span)
                or not 0 < span[0] <= span[1]):
            v.err("clothesline.span_m", f"expected [min, max] with 0 < min <= max, got {span!r}")
        else:
            sp = (float(span[0]), float(span[1]))
        if pole and line and hang and sp and psize:
            clothesline = Clothesline(pole[0], psize, line, tuple(hang), sp, pole[1])

    # vehicles
    vehicles: dict[str, Vehicle] = {}
    vh = m.get("vehicles")
    if not isinstance(vh, dict):
        v.err("vehicles", "expected a mapping id -> {file|files, size_px}")
    else:
        _require(v, vh, REQUIRED_VEHICLES, "vehicles")
        for vid, node in vh.items():
            w = f"vehicles.{vid}"
            n = v.mapping(node, w, ("size_px",), ("file", "files"))
            if n is None:
                continue
            size = v.pair(n.get("size_px"), f"{w}.size_px", lo=1)
            if size and size[0] < size[1]:
                v.err(f"{w}.size_px", f"vehicles face east: width must be >= height, got {list(size)}")
            fl = v.files_field(n, w, size) if size else None
            if size and fl:
                vehicles[str(vid)] = Vehicle(str(vid), fl[0], size, fl[1])

    # markings
    markings: dict[str, RGB] = {}
    mk = m.get("markings")
    if not isinstance(mk, dict):
        v.err("markings", "expected a mapping name -> color")
    else:
        _require(v, mk, REQUIRED_MARKINGS, "markings")
        for name, col in mk.items():
            rgb = v.color(col, f"markings.{name}")
            if rgb:
                markings[str(name)] = rgb

    # unreferenced PNGs (the contact sheet is the only allowed extra)
    for png in sorted(root.rglob("*.png")):
        if png.resolve() in v.referenced or png.relative_to(root).as_posix() == SHEET_NAME:
            continue
        v.err("files", f"unreferenced PNG: {png.relative_to(root).as_posix()}")

    if v.problems or clothesline is None:
        return None, v.problems or ["clothesline: invalid"]
    kit = Kit(path=root, version=version, px_per_m=PX_PER_M, tile_px=tile, palette=tuple(palette),
              ground=ground, edges=edges, roofs=tuple(roofs), props=tuple(props), clothesline=clothesline,
              vegetation=tuple(vegetation), vehicles=vehicles, stalls=tuple(stalls), markings=markings)
    return kit, []


def load_kit(path: str | Path) -> Kit:
    """Load and validate an art kit folder (or its kit.yaml). Raises KitError listing every problem."""
    kit, problems = validate_kit(path)
    if problems or kit is None:
        raise KitError(Path(path), problems)
    return kit


# ----------------------------------------------------------------------------- quality checks

def _rgb_f(im: Image.Image) -> np.ndarray:
    return np.asarray(im.convert("RGB"), dtype=np.float64)


def seam_ratios(im: Image.Image) -> dict[str, float]:
    """Seamlessness of a tile, as seam / interior mean-abs-diff ratios (<= SEAM_MAX_RATIO passes).

    edge_rows / edge_cols: last row vs first row (what meets when tiled) against the mean diff of
    adjacent interior rows. tiled_rows / tiled_cols: the same measured on a 3x3 repeat, comparing
    the 2 seam transitions against every other transition of the 48 px tall/wide image.
    Ratio is 0 when the seam is identical to its neighbours; inf when the interior is perfectly flat
    but the seam is not.
    """
    a = _rgb_f(im)

    def ratio(seam: float, interior: float) -> float:
        if interior == 0:
            return 0.0 if seam == 0 else float("inf")
        return seam / interior

    out = {}
    for axis, name in ((0, "rows"), (1, "cols")):
        b = np.moveaxis(a, axis, 0)                       # transitions along the first axis
        n = b.shape[0]
        interior = np.abs(b[1:] - b[:-1]).mean()
        edge = np.abs(b[-1] - b[0]).mean()
        out[f"edge_{name}"] = ratio(edge, interior)
        t = np.tile(b, (3, 3, 1))
        d = np.abs(t[1:] - t[:-1]).mean(axis=(1, 2))     # d[i] = diff between line i and i+1
        seam_idx = [n - 1, 2 * n - 1]
        mask = np.ones(len(d), bool)
        mask[seam_idx] = False
        out[f"tiled_{name}"] = ratio(d[seam_idx].mean(), d[mask].mean())
    return out


def variant_difference(a: Image.Image, b: Image.Image) -> float:
    """Fraction of pixels that differ (any RGBA channel) between two same-size images."""
    x, y = np.asarray(a.convert("RGBA")), np.asarray(b.convert("RGBA"))
    if x.shape != y.shape:
        return 1.0
    return float((x != y).any(axis=-1).mean())


def _variant_groups(kit: Kit) -> list[tuple[str, tuple[Path, ...], tuple[Image.Image, ...]]]:
    groups = [(f"ground.{g.name}", g.files, g.images) for g in kit.ground.values()]
    groups += [(f"roofs.{r.id}", r.files, r.images) for r in kit.roofs]
    groups += [(f"{s.kind}.{s.id}", s.files, s.images) for s in (*kit.props, *kit.vegetation, *kit.stalls)]
    groups += [(f"vehicles.{v.id}", v.files, v.images) for v in kit.vehicles.values()]
    return groups


def quality_problems(kit: Kit) -> tuple[list[str], dict[str, Any]]:
    """Art-quality checks on a loaded kit. Returns (problems, stats for reporting)."""
    problems: list[str] = []
    worst_seam = 0.0
    tiles = [(f"ground.{g.name}", f, im) for g in kit.ground.values() for f, im in zip(g.files, g.images)]
    tiles += [(f"roofs.{r.id}", f, im) for r in kit.roofs for f, im in zip(r.files, r.images)]
    for where, f, im in tiles:
        r = seam_ratios(im)
        worst_seam = max(worst_seam, *r.values())
        bad = {k: v for k, v in r.items() if v > SEAM_MAX_RATIO}
        if bad:
            problems.append(f"{where}: {f.as_posix()} is not seamless: "
                            + ", ".join(f"{k} {v:.2f}x" for k, v in bad.items())
                            + f" (max {SEAM_MAX_RATIO}x interior)")

    min_diff = 1.0
    for where, files, images in _variant_groups(kit):
        for i in range(len(images)):
            for j in range(i + 1, len(images)):
                d = variant_difference(images[i], images[j])
                min_diff = min(min_diff, d)
                if d < VARIANT_MIN_DIFF:
                    problems.append(f"{where}: variants {files[i].as_posix()} and {files[j].as_posix()} differ in "
                                    f"only {d:.1%} of pixels (need >= {VARIANT_MIN_DIFF:.0%})")

    sizes: dict[str, tuple[tuple[int, int], int]] = {}
    for s in (*kit.props, *kit.vegetation, *kit.stalls):
        sizes[f"{s.kind}.{s.id}"] = (s.size_px, len(s.files))
    for vh in kit.vehicles.values():
        sizes[f"vehicles.{vh.id}"] = (vh.size_px, len(vh.files))
    sizes["clothesline.pole"] = (kit.clothesline.pole_size_px, 1)
    for key, want in SPEC_SIZES.items():
        if key in sizes and sizes[key][0] != want:
            problems.append(f"{key}: size {list(sizes[key][0])}, spec says {list(want)}")
    for key, n in SPEC_VARIANT_COUNTS.items():
        if key in sizes and sizes[key][1] != n:
            problems.append(f"{key}: {sizes[key][1]} variant(s), spec says {n}")
    return problems, {"worst_seam_ratio": worst_seam, "min_variant_diff": min_diff}
