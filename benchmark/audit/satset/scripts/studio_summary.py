#!/usr/bin/env python3
"""Summarize three Studio runs of the corrected Satset benchmark."""

from __future__ import annotations

import json
import math
import statistics
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RESULTS = ROOT / "results"
BENCHES = ["Vectors", "Booleans", "Mixed", "Entities", "SingleValue", "Strings"]
VARIANTS = ["moving", "static"]


def kbps(row: dict) -> float:
    return float(row["NormalizedBandwidth"][0])


def gc(row: dict) -> float:
    return float(row["GcShape"]["positiveGcBytesPerPacket"])


def main() -> int:
    baseline = {}
    for variant in VARIANTS:
        baseline[variant] = json.loads((RESULTS / "baseline" / f"{variant}-benchmark.json").read_text(encoding="utf-8"))
    summary = {"variants": {}}
    lines = [
        "# Corrected Satset Studio benchmark: three-run medians",
        "",
        "Each run is one local player, 600 frames x 200 events, 60 FPS, on the Satset v0.7.0 place built",
        "with `Bench.fixed.blink` (raised limits, fixed-length arrays, `vector<f16>`, `ReliableDelta = \"Auto\"`,",
        "and real send counters). Medians are over Run 1, Run 2 and Run 3.",
        "",
    ]
    for variant in VARIANTS:
        runs = [json.loads((RESULTS / f"studio-{variant}-run{i}.json").read_text(encoding="utf-8")) for i in (1, 2, 3)]
        out = {}
        lines += [
            f"## {variant.title()}",
            "",
            "| Payload | BlinkBlox Kbps | Satset Kbps | Blink/Satset | Blink GC | Satset GC | Calls | Drain B/S | Min FPS |",
            "|---|---:|---:|---:|---:|---:|---:|---:|---:|",
        ]
        ratios = []
        for bench in BENCHES:
            bk = [kbps(r[bench]["blinkblox"]) for r in runs]
            sk = [kbps(r[bench]["satset"]) for r in runs]
            bg = [gc(r[bench]["blinkblox"]) for r in runs]
            sg = [gc(r[bench]["satset"]) for r in runs]
            bd = [float(r[bench]["blinkblox"]["DrainDuration"]) for r in runs]
            sd = [float(r[bench]["satset"]["DrainDuration"]) for r in runs]
            calls = statistics.median(int(r[bench]["blinkblox"].get("DebugStats", {}).get("clientSendCalls", 0)) for r in runs)
            fps = min(int(r[bench]["blinkblox"]["Framerate"][0]) for r in runs)
            bkm, skm = statistics.median(bk), statistics.median(sk)
            ratio = bkm / skm
            ratios.append(ratio)
            out[bench] = {
                "blinkblox_kbps_runs": [round(x, 4) for x in bk],
                "satset_kbps_runs": [round(x, 4) for x in sk],
                "blinkblox_kbps_median": round(bkm, 4),
                "satset_kbps_median": round(skm, 4),
                "satset_published_kbps": round(float(baseline[variant][bench]["satset"]["NormalizedBandwidth"][0]), 4),
                "ratio": round(ratio, 4),
                "blinkblox_gc_median": round(statistics.median(bg), 4),
                "satset_gc_median": round(statistics.median(sg), 4),
                "blinkblox_gc_runs": [round(x, 4) for x in bg],
                "satset_gc_runs": [round(x, 4) for x in sg],
                "calls_median": calls,
                "drain_blinkblox_median": round(statistics.median(bd), 4),
                "drain_satset_median": round(statistics.median(sd), 4),
                "min_fps": fps,
            }
            lines.append(
                f"| {bench} | {bkm:.2f} | {skm:.2f} | {ratio:.3f}x | {statistics.median(bg):.2f} | {statistics.median(sg):.2f} | "
                f"{calls} | {statistics.median(bd):.2f} / {statistics.median(sd):.2f} | {fps} |"
            )
        geo = math.exp(sum(math.log(x) for x in ratios) / len(ratios))
        out["geomean_vs_satset"] = round(geo, 4)
        summary["variants"][variant] = out
        lines += ["", f"Geometric mean BlinkBlox / Satset: **{geo:.3f}x**", ""]
    (RESULTS / "studio-comparison.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    (RESULTS / "studio-comparison.md").write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"wrote {RESULTS / 'studio-comparison.md'}")
    for variant in VARIANTS:
        print(variant, summary["variants"][variant]["geomean_vs_satset"])
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
