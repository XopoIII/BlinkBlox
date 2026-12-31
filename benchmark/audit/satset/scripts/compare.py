#!/usr/bin/env python3
"""Join the published Satset capture with the headless corrected BlinkBlox runs."""

from __future__ import annotations

import argparse
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BENCHES = ["Vectors", "Booleans", "Mixed", "Entities", "SingleValue", "Strings"]
VARIANTS = ["moving", "static"]


def load(path: Path) -> dict:
    return json.loads(path.read_text(encoding="utf-8"))


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--normalized", type=Path, default=ROOT / "results" / "normalized.json")
    ap.add_argument("--fixed", type=Path, default=ROOT / "results" / "headless-fixed.json")
    ap.add_argument("--final", type=Path, default=ROOT / "results" / "headless-final.json")
    ap.add_argument("--out", type=Path, default=ROOT / "results")
    args = ap.parse_args()
    normalized = load(args.normalized)
    fixed = load(args.fixed)
    final = load(args.final)
    out = {"rows": [], "summary": {}}
    lines = [
        "# Published Satset Studio vs corrected BlinkBlox (headless zstd-3 proxy)",
        "",
        "The corrected runs use one BlinkBlox commit per frame, 200 events per frame, matching f16 vectors,",
        "and (for `final`) `option ReliableDelta = \"Auto\"`. Their `est_kbps` is kilobytes per second:",
        "compressed bytes per frame x 60 / 1024, the unit Roblox exposes as `Stats.DataSendKbps`.",
        "Headless zstd-3 is a proxy for Roblox transport compression, not a Studio capture.",
        "",
    ]
    for variant in VARIANTS:
        lines += [
            f"## {variant.title()}",
            "",
            "| Payload | Satset studio | BlinkBlox published | Blink fixed headless | Blink delta headless | Delta / Satset | CPU fixed -> delta (ms p50) |",
            "|---|---:|---:|---:|---:|---:|---:|",
        ]
        ratios = []
        for bench in BENCHES:
            sat = normalized["captures"][variant][bench]["satset"]["kbps_p50"]
            pub = normalized["captures"][variant][bench]["blinkblox"]["kbps_p50"]
            fixed_row = fixed["results"][variant][bench]
            final_row = final["results"][variant][bench]
            ratio = final_row["est_kbps"] / sat if sat else None
            ratios.append(ratio)
            row = {
                "variant": variant,
                "bench": bench,
                "satset_studio_kbps": sat,
                "blinkblox_published_studio_kbps": pub,
                "blinkblox_fixed_headless_kbps": fixed_row["est_kbps"],
                "blinkblox_delta_headless_kbps": final_row["est_kbps"],
                "delta_vs_satset": round(ratio, 4) if ratio else None,
                "cpu_ms_fixed": fixed_row["cpu_ms"]["p50"],
                "cpu_ms_delta": final_row["cpu_ms"]["p50"],
                "commits": final_row["commits"],
                "calls_per_frame": final_row["commits_per_frame"],
            }
            out["rows"].append(row)
            lines.append(
                f"| {bench} | {sat:.2f} | {pub:.2f} | {fixed_row['est_kbps']:.1f} | {final_row['est_kbps']:.1f} | "
                f"{ratio:.3f}x | {fixed_row['cpu_ms']['p50']:.3f} -> {final_row['cpu_ms']['p50']:.3f} |"
            )
        geo = 1.0
        for r in ratios:
            geo *= r
        geo = geo ** (1 / len(ratios))
        out["summary"][variant] = {"geomean_delta_vs_satset": round(geo, 4)}
        lines += ["", f"Geometric mean delta / Satset: **{geo:.3f}x**", ""]
    args.out.mkdir(parents=True, exist_ok=True)
    (args.out / "headless-comparison.json").write_text(json.dumps(out, indent=2) + "\n", encoding="utf-8")
    (args.out / "headless-comparison.md").write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"wrote {args.out / 'headless-comparison.md'}")
    for variant in VARIANTS:
        print(variant, out["summary"][variant])
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

