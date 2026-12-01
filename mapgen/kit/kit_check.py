"""Validate one or more art kits. Exits non-zero on any failure.

    python3 -I kit_check.py path/to/kit [more kits...]
    python3 -I kit_check.py mapgen/kit/placeholder mapgen/kit/debug --determinism

Checks: schema + files + sizes + modes + palette + alpha + anchors + spacing + unreferenced PNGs
(all via load_kit), seamless ground/roof tiles, distinct variants, spec sizes. `--determinism` also runs
make_placeholder_kit.py twice into temp folders, compares hashes between the runs and with the kits given
on the command line (only meaningful for the generated kits, so it is opt-in).
"""
from __future__ import annotations

import argparse
import hashlib
import importlib.util
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent


def _core():
    name = "mapgen_kit_core"
    if name not in sys.modules:
        spec = importlib.util.spec_from_file_location(name, HERE / "kit.py")
        mod = importlib.util.module_from_spec(spec)
        sys.modules[name] = mod
        spec.loader.exec_module(mod)
    return sys.modules[name]


def summary_row(kit) -> dict:
    files = kit.all_files()
    return {
        "kit": kit.path.name,
        "ground": f"{len(kit.ground)} x {sum(len(g.files) for g in kit.ground.values())}t",
        "edges": len(kit.edges),
        "roofs": f"{len(kit.roofs)} x {sum(len(r.files) for r in kit.roofs)}t",
        "props": len(kit.props) + 1,                       # + clothesline pole
        "vegetation": f"{len(kit.vegetation)} ({sum(len(v.files) for v in kit.vegetation)} img)",
        "vehicles": f"{len(kit.vehicles)} ({sum(len(v.files) for v in kit.vehicles.values())} img)",
        "stalls": len(kit.stalls),
        "markings": len(kit.markings),
        "palette": len(kit.palette),
        "files": len(set(files)),
    }


def print_table(rows: list[dict]) -> None:
    if not rows:
        return
    cols = list(rows[0])
    w = {c: max(len(c), *(len(str(r[c])) for r in rows)) for c in cols}
    print("  ".join(c.ljust(w[c]) for c in cols))
    print("  ".join("-" * w[c] for c in cols))
    for r in rows:
        print("  ".join(str(r[c]).ljust(w[c]) for c in cols))
    print("(ground/roofs: classes x tiles; props includes the clothesline pole; files = PNGs referenced by kit.yaml)")


def check_kit(path: Path) -> tuple[bool, dict | None]:
    core = _core()
    print(f"== {path}")
    kit, problems = core.validate_kit(path)
    if problems:
        print(f"  FAIL load_kit: {len(problems)} problem(s)")
        for p in problems:
            print(f"    - {p}")
        return False, None
    print(f"  ok   load_kit: schema, {len(set(kit.all_files()))} files, sizes, modes, palette "
          f"({len(kit.palette)} colors), alpha 0/255, anchors, spacing, no unreferenced PNGs")
    qp, stats = core.quality_problems(kit)
    if qp:
        print(f"  FAIL quality: {len(qp)} problem(s)")
        for p in qp:
            print(f"    - {p}")
    else:
        print(f"  ok   seamless tiles (worst seam ratio {stats['worst_seam_ratio']:.2f}x, max {core.SEAM_MAX_RATIO}x)")
        print(f"  ok   variants distinct (min pairwise diff {stats['min_variant_diff']:.1%}, "
              f"min {core.VARIANT_MIN_DIFF:.0%})")
        print("  ok   spec sizes and variant counts")
    sheet = kit.path / core.SHEET_NAME
    print(f"  {'ok  ' if sheet.is_file() else 'warn'} contact sheet {'present' if sheet.is_file() else 'missing'}: {sheet}")
    return not qp, summary_row(kit)


def _hashes(root: Path) -> dict[str, str]:
    return {p.relative_to(root).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in sorted(root.rglob("*")) if p.is_file()}


def check_determinism(kits: list[Path]) -> bool:
    print("== determinism: running make_placeholder_kit.py twice")
    gen = HERE / "make_placeholder_kit.py"
    runs = []
    with tempfile.TemporaryDirectory() as t:
        for i in range(2):
            out = Path(t) / f"run{i}"
            r = subprocess.run([sys.executable, "-I", str(gen), "--out", str(out)], capture_output=True, text=True)
            if r.returncode != 0:
                print(f"  FAIL generator exited {r.returncode}:\n{r.stderr}")
                return False
            runs.append({k: _hashes(out / k) for k in ("placeholder", "debug")})
    ok = True
    for k in ("placeholder", "debug"):
        a, b = runs[0][k], runs[1][k]
        if a != b:
            diff = sorted(f for f in set(a) | set(b) if a.get(f) != b.get(f))
            print(f"  FAIL {k}: runs differ in {len(diff)} file(s): {diff[:8]}")
            ok = False
        else:
            print(f"  ok   {k}: {len(a)} files byte-identical across 2 runs")
    for path in kits:
        name = path.resolve().name
        if name in runs[0]:
            have = _hashes(path)
            if have != runs[0][name]:
                diff = sorted(f for f in set(have) | set(runs[0][name]) if have.get(f) != runs[0][name].get(f))
                print(f"  FAIL {path}: differs from a fresh generation in {len(diff)} file(s): {diff[:8]}")
                ok = False
            else:
                print(f"  ok   {path}: matches a fresh generation byte for byte")
    return ok


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="Validate art kits (kit.yaml + PNGs).")
    ap.add_argument("kits", nargs="+", type=Path, help="kit folder(s) or kit.yaml path(s)")
    ap.add_argument("--determinism", action="store_true",
                    help="also regenerate the procedural kits twice and compare hashes")
    args = ap.parse_args(argv)
    kits = [k.parent if k.is_file() else k for k in args.kits]
    ok, rows = True, []
    for k in kits:
        good, row = check_kit(k)
        ok &= good
        if row:
            rows.append(row)
    if args.determinism:
        ok &= check_determinism(kits)
    print()
    print_table(rows)
    print(f"\n{'PASS' if ok else 'FAIL'}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
