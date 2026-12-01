#!/usr/bin/env python3
"""Turn raw image-model output into palette-exact pixel art for the kit.

  sprite  RAW OUT W H [--vehicle] [--bg R,G,B] [--outline]   chroma-key, crop, downscale, snap, hard alpha
  tiles   RAW OUT_PREFIX N W [--seed S] [--src 64]           N seamless WxW tiles cut from a texture

Run with: mapgen/.venv/bin/python -I tools/artgen_ai/process.py ...
Palette: the 32 colours of art/style_v1/STYLE_SPEC.md (read from mapgen/kit/placeholder/kit.yaml).
"""
import sys, argparse, random
from pathlib import Path
import numpy as np
import yaml
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
PAL = np.array([[int(h[i:i + 2], 16) for i in (1, 3, 5)]
                for h in yaml.safe_load(open(ROOT / "mapgen/kit/placeholder/kit.yaml"))["palette"]], dtype=np.float32)
INK = 0


def to_lab(rgb):
    a = (rgb / 255.0).astype(np.float64)
    a = np.where(a > 0.04045, ((a + 0.055) / 1.055) ** 2.4, a / 12.92)
    m = np.array([[0.4124, 0.3576, 0.1805], [0.2126, 0.7152, 0.0722], [0.0193, 0.1192, 0.9505]])
    xyz = a @ m.T / np.array([0.95047, 1.0, 1.08883])
    f = np.where(xyz > 0.008856, np.cbrt(xyz), 7.787 * xyz + 16 / 116)
    return np.stack([116 * f[..., 1] - 16, 500 * (f[..., 0] - f[..., 1]), 200 * (f[..., 1] - f[..., 2])], -1)


PAL_LAB = to_lab(PAL)


def snap(rgb):
    """rgb HxWx3 float -> palette indices HxW (nearest in Lab)."""
    lab = to_lab(rgb)
    d = ((lab[:, :, None, :] - PAL_LAB[None, None]) ** 2).sum(-1)
    return d.argmin(-1)


def from_idx(idx):
    return PAL[idx].astype(np.uint8)


def boost(rgb, k):
    if k == 1:
        return rgb
    l = rgb.mean(-1, keepdims=True)
    return np.clip(l + (rgb - l) * k, 0, 255)


def cmd_sprite(a):
    im = Image.open(a.raw).convert("RGB")
    px = np.asarray(im).astype(np.float32)
    if a.bg:
        bg = np.array([int(v) for v in a.bg.split(",")], dtype=np.float32)
    else:
        h, w = px.shape[:2]
        corners = np.concatenate([px[:8, :8].reshape(-1, 3), px[:8, -8:].reshape(-1, 3),
                                  px[-8:, :8].reshape(-1, 3), px[-8:, -8:].reshape(-1, 3)])
        bg = np.median(corners, 0)
    dist = np.sqrt(((px - bg) ** 2).sum(-1))
    fg = dist > a.tol
    if a.vehicle:  # drop thin protrusions (mirrors, antennas): keep rows/cols with >= 45 % of the max extent
        rows, cols = fg.sum(1), fg.sum(0)
        fg &= (rows >= 0.45 * rows.max())[:, None] & (cols >= 0.45 * cols.max())[None, :]
    ys, xs = np.where(fg)
    if len(xs) == 0:
        sys.exit("no foreground found")
    box = (xs.min(), ys.min(), xs.max() + 1, ys.max() + 1)
    px = px[box[1]:box[3], box[0]:box[2]]
    fg = fg[box[1]:box[3], box[0]:box[2]]
    W, H = a.w, a.h
    sw, sh = fg.shape[1], fg.shape[0]
    s = min(W / sw, H / sh)
    nw, nh = max(1, round(sw * s)), max(1, round(sh * s))
    if a.stretch:
        nw, nh = W, H
    k = 8  # supersample, then per-cell mode of palette indices keeps flat colours crisp
    big = (nh * k, nw * k)
    # edge-aware resize: weight by foreground so the key colour never bleeds in
    wimg = Image.fromarray((fg * 255).astype(np.uint8)).resize(big[::-1], Image.BOX)
    wgt = np.asarray(wimg).astype(np.float32) / 255
    chans = [np.asarray(Image.fromarray((px[..., c] * fg).clip(0, 255).astype(np.uint8)).resize(big[::-1], Image.BOX)).astype(np.float32) for c in range(3)]
    rgb_big = np.stack(chans, -1) / np.maximum(wgt[..., None], 1e-3)
    idx_big = snap(boost(rgb_big, a.sat))
    onehot = idx_big.reshape(nh, k, nw, k).transpose(0, 2, 1, 3).reshape(nh, nw, k * k)
    counts = np.apply_along_axis(lambda v: np.bincount(v, minlength=32), -1, onehot)
    wblk = wgt.reshape(nh, k, nw, k).mean((1, 3))
    alpha = wblk >= 0.5
    idx = np.zeros((nh, nw), int)
    for y in range(nh):
        for x in range(nw):
            idx[y, x] = counts[y, x].argmax()
    for d in a.drop or []:  # key-colour contamination: drop palette index d
        alpha &= idx != d
    if a.vehicle:  # symmetric about the long axis
        idx = idx[: (nh + 1) // 2]
        idx = np.concatenate([idx, idx[: nh // 2][::-1]])
        alpha = alpha & alpha[::-1]
    if a.vehicle or a.outline:
        # 1 px ink border on the silhouette
        pad = np.pad(alpha, 1)
        interior = pad[1:-1, 1:-1] & pad[:-2, 1:-1] & pad[2:, 1:-1] & pad[1:-1, :-2] & pad[1:-1, 2:]
        idx = np.where(alpha & ~interior, INK, idx)
    out = np.zeros((H, W, 4), np.uint8)
    ox, oy = (W - nw) // 2, (H - nh) // 2
    rgba = np.zeros((nh, nw, 4), np.uint8)
    rgba[..., :3] = from_idx(idx)
    rgba[..., 3] = np.where(alpha, 255, 0)
    out[oy:oy + nh, ox:ox + nw] = rgba
    Image.fromarray(out, "RGBA").save(a.out)
    print("wrote", a.out, (W, H), "colours", len(np.unique(idx[alpha])))


def seamless(arr):
    """Cross-fade with a half-rolled copy so the wrap edge is continuous."""
    h, w = arr.shape[:2]
    mx = 1 - np.abs(np.linspace(-1, 1, w, endpoint=False) + 1 / w)
    my = 1 - np.abs(np.linspace(-1, 1, h, endpoint=False) + 1 / h)
    m = np.clip(np.minimum.outer(my, mx) * 1.6, 0, 1)[..., None]
    rolled = np.roll(arr, (h // 2, w // 2), (0, 1))
    return arr * m + rolled * (1 - m)


def seam_score(t):
    """wrap-edge difference vs interior adjacent-row/col difference (same idea as kit_check)."""
    t = t.astype(np.float32)
    inner = (np.abs(t[1:] - t[:-1]).mean() + np.abs(t[:, 1:] - t[:, :-1]).mean()) / 2 + 1e-3
    edge = (np.abs(t[0] - t[-1]).mean() + np.abs(t[:, 0] - t[:, -1]).mean()) / 2
    return edge / inner


def cmd_tiles(a):
    """Pick N tiles from many random windows: must pass the kit's own seam test and differ from each other."""
    sys.path.insert(0, str(ROOT / "mapgen"))
    from kit.kit import seam_ratios
    im = Image.open(a.raw).convert("RGB")
    src = im.resize((a.src, a.src), Image.BOX)
    arr = np.asarray(src).astype(np.float32)
    rnd = random.Random(a.seed)
    win = a.win or a.src // 2
    chosen = []
    best = []
    for _ in range(a.tries):
        x, y = rnd.randrange(0, a.src - win + 1), rnd.randrange(0, a.src - win + 1)
        patch = arr[y:y + win, x:x + win]
        if not a.noblend:
            patch = seamless(patch)
        t = np.asarray(Image.fromarray(np.clip(patch, 0, 255).astype(np.uint8)).resize((a.w, a.w), Image.BOX)).astype(np.float32)
        idx = snap(boost(t, a.sat))
        rgb = Image.fromarray(from_idx(idx), "RGB")
        worst = max(seam_ratios(rgb).values())
        best.append((worst, idx, rgb))
        if worst <= a.max_seam and all((idx != c).mean() >= 0.14 for _, c, _ in chosen):
            chosen.append((worst, idx, rgb))
            if len(chosen) == a.n:
                break
    if len(chosen) < a.n:  # fall back to the best-seam candidates that are distinct enough
        for cand in sorted(best, key=lambda c: c[0]):
            if all((cand[1] != c).mean() >= 0.11 for _, c, _ in chosen):
                chosen.append(cand)
            if len(chosen) == a.n:
                break
    print("seam worst ratios", [round(float(c[0]), 2) for c in chosen])
    for k, (_, _, rgb) in enumerate(chosen):
        rgb.save(f"{a.out}_{k}.png")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    sp = p.add_subparsers(dest="c", required=True)
    s = sp.add_parser("sprite")
    s.add_argument("raw"); s.add_argument("out"); s.add_argument("w", type=int); s.add_argument("h", type=int)
    s.add_argument("--vehicle", action="store_true"); s.add_argument("--outline", action="store_true")
    s.add_argument("--bg"); s.add_argument("--tol", type=float, default=60)
    s.add_argument("--stretch", action="store_true"); s.add_argument("--drop", type=int, action="append"); s.add_argument("--sat", type=float, default=1.0)
    t = sp.add_parser("tiles")
    t.add_argument("raw"); t.add_argument("out"); t.add_argument("n", type=int); t.add_argument("w", type=int)
    t.add_argument("--sat", type=float, default=1.0); t.add_argument("--seed", type=int, default=1); t.add_argument("--win", type=int, default=0); t.add_argument("--tries", type=int, default=600); t.add_argument("--max-seam", type=float, default=1.05); t.add_argument("--noblend", action="store_true"); t.add_argument("--src", type=int, default=64)
    a = p.parse_args()
    {"sprite": cmd_sprite, "tiles": cmd_tiles}[a.c](a)
