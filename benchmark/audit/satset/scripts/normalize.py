#!/usr/bin/env python3
"""Normalize Satset Studio benchmark captures.

The published capture stores percentiles as arrays in the order p50, p0, p80, p90,
p95, p100. This script turns one or more captures into one flat, comparable table.
It never edits the captures.

Usage:
    python normalize.py CAPTURE_ROOT

CAPTURE_ROOT must contain static-benchmark.json and moving-benchmark.json.
Outputs normalized.json and normalized.md beside this script's results directory.
"""

from __future__ import annotations

import json
import math
import sys
from pathlib import Path

BENCHES = ["Vectors", "Booleans", "Mixed", "Entities", "SingleValue", "Strings"]
VARIANTS = ["static", "moving"]

# Benchmarks.md, 2026-12-31, static Vectors row.
PUBLISHED_STATIC_VECTORS_GC = 5344.94

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_CAPTURE = ROOT / "results" / "baseline"
OUT_DIR = ROOT / "results"


def gc_per_event(row: dict) -> float | None:
    gc = row.get("GcShape") or {}
    value = gc.get("positiveGcBytesPerPacket")
    if value is not None:
        return float(value)
    return None


def calls_per_row(row: dict, tool: str) -> tuple[int | None, str | None, int | None]:
    debug = row.get("DebugStats") or {}
    wire = row.get("WireShape") or {}
    if tool == "satset":
        commits = debug.get("reliableCommits", wire.get("reliableCommits"))
        return commits, "reliableCommits", commits
    if tool == "warp":
        calls = debug.get("clientEncodeCalls", wire.get("encodeCalls"))
        return calls, "clientEncodeCalls", calls
    if "clientSendCalls" in debug:
        calls = debug["clientSendCalls"]
        return calls, "clientSendCalls", calls
    if "clientSendCalls" in wire:
        calls = wire["clientSendCalls"]
        return calls, "clientSendCalls", calls
    return None, None, None


def summarize_capture(capture: Path) -> dict:
    out: dict = {"captures": {}, "notes": []}
    for variant in VARIANTS:
        path = capture / f"{variant}-benchmark.json"
        if not path.exists():
            raise SystemExit(f"missing capture: {path}")
        data = json.loads(path.read_text(encoding="utf-8"))
        out["captures"][variant] = {}
        for bench in BENCHES:
            rows = data.get(bench) or {}
            out["captures"][variant][bench] = {}
            for tool, row in rows.items():
                if not isinstance(row, dict):
                    continue
                status = row.get("Status") or "complete"
                bandwidth = row.get("Bandwidth") or []
                normalized = row.get("NormalizedBandwidth") or []
                p50 = float(normalized[0] if normalized else (bandwidth[0] if bandwidth else 0.0))
                p95 = float(normalized[4] if len(normalized) > 4 else 0.0)
                gc = gc_per_event(row)
                calls, calls_source, frames = calls_per_row(row, tool)
                sent = row.get("Sent") or 0
                recv = row.get("Recieve") or 0
                frames = row.get("Frames") or frames
                wire = row.get("WireShape") or {}
                out["captures"][variant][bench][tool] = {
                    "status": status,
                    "sent": sent,
                    "received": recv,
                    "kbps_p50": round(p50, 4),
                    "kbps_p95": round(p95, 4),
                    "gc_bytes_per_event": round(gc, 4) if gc is not None else None,
                    "calls": calls,
                    "calls_source": calls_source,
                    "calls_per_frame": round(calls / frames, 3) if calls is not None and frames else None,
                    "drain_s": round(float(row.get("DrainDuration") or 0.0), 4),
                    "duration_s": round(float(row.get("Duration") or 0.0), 4),
                    "min_fps": row.get("Framerate", [0, 0, 0, 0, 0, 0])[0] if row.get("Framerate") else None,
                    "wire_bytes_per_event": wire.get("bytesPerPacket"),
                    "wire_byte_source": wire.get("byteSource"),
                    "wire_raw_bytes": wire.get("rawBytes"),
                    "wire_send_calls": wire.get("sendCalls"),
                    "wire_commits": wire.get("reliableCommits"),
                    "wire_encode_calls": wire.get("encodeCalls"),
                }
    out["ratios"] = {}
    for variant in VARIANTS:
        bests = {}
        for bench in BENCHES:
            complete = {
                tool: row
                for tool, row in out["captures"][variant][bench].items()
                if row["status"] == "complete" and row["received"] == row["sent"] and row["kbps_p50"] > 0
            }
            if not complete:
                continue
            best_tool, best_row = min(complete.items(), key=lambda item: item[1]["kbps_p50"])
            satset = complete.get("satset")
            blink = complete.get("blinkblox")
            entry = {
                "lowest_tool": best_tool,
                "lowest_kbps_p50": best_row["kbps_p50"],
                "blinkblox_vs_lowest": round(blink["kbps_p50"] / best_row["kbps_p50"], 4) if blink else None,
                "blinkblox_vs_satset": round(blink["kbps_p50"] / satset["kbps_p50"], 4) if blink and satset else None,
                "blinkblox_gc_vs_satset": (
                    round(blink["gc_bytes_per_event"] / satset["gc_bytes_per_event"], 4)
                    if blink and satset and blink["gc_bytes_per_event"] and satset["gc_bytes_per_event"]
                    else None
                ),
            }
            bests[bench] = entry
        out["ratios"][variant] = bests
    for variant in VARIANTS:
        values = [
            row["blinkblox_vs_satset"]
            for row in out["ratios"][variant].values()
            if row.get("blinkblox_vs_satset")
        ]
        if values:
            out["ratios"][f"{variant}_geomean_vs_satset"] = round(math.exp(sum(math.log(v) for v in values) / len(values)), 4)
    static_vectors_gc = out["captures"].get("static", {}).get("Vectors", {}).get("blinkblox", {}).get("gc_bytes_per_event")
    if static_vectors_gc is not None and abs(static_vectors_gc - PUBLISHED_STATIC_VECTORS_GC) > 0.01:
        out["notes"].append(
            "Published Markdown/chart static Vectors BlinkBlox GC is "
            f"{PUBLISHED_STATIC_VECTORS_GC:.2f}; the capture's GcShape.positiveGcBytesPerPacket is {static_vectors_gc:.2f}."
        )
    return out


def markdown(summary: dict) -> str:
    lines = ["# Satset Studio capture, normalized", ""]
    lines.append("Source: `benchmark/audit/satset/results/baseline` (pinned Satset v0.7.0 capture).")
    lines.append("")
    for variant in VARIANTS:
        lines.append(f"## {variant.title()}")
        lines.append("")
        lines.append("| Payload | Tool | Kbps p50 | GC B/event | Calls | Calls/frame | Drain s |")
        lines.append("|---|---|---:|---:|---:|---:|---:|")
        for bench in BENCHES:
            rows = summary["captures"][variant][bench]
            for tool in ("satset", "blinkblox"):
                row = rows.get(tool)
                if not row:
                    continue
                calls = row["calls"] if row["calls"] is not None else "—"
                cpf = row["calls_per_frame"] if row["calls_per_frame"] is not None else "—"
                gc = f"{row['gc_bytes_per_event']:.2f}" if row["gc_bytes_per_event"] is not None else "—"
                lines.append(
                    f"| {bench} | {tool} | {row['kbps_p50']:.2f} | {gc} | {calls} | {cpf} | {row['drain_s']:.2f} |"
                )
        lines.append("")
        for bench in BENCHES:
            ratio = summary["ratios"][variant].get(bench)
            if ratio:
                lines.append(
                    f"- {bench}: BlinkBlox/Satset = {ratio['blinkblox_vs_satset']}×; "
                    f"lowest = {ratio['lowest_tool']} ({ratio['lowest_kbps_p50']} Kbps); "
                    f"GC ratio = {ratio['blinkblox_gc_vs_satset']}×"
                )
        geo = summary["ratios"].get(f"{variant}_geomean_vs_satset")
        if geo:
            lines.append(f"- Geometric mean BlinkBlox/Satset: **{geo}×**")
        lines.append("")
    if summary["notes"]:
        lines.append("## Notes")
        lines.append("")
        for note in summary["notes"]:
            lines.append(f"- {note}")
        lines.append("")
    return "\n".join(lines)


def main() -> int:
    capture = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else DEFAULT_CAPTURE
    summary = summarize_capture(capture)
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    (OUT_DIR / "normalized.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    (OUT_DIR / "normalized.md").write_text(markdown(summary), encoding="utf-8")
    print(f"wrote {OUT_DIR / 'normalized.json'}")
    print(f"wrote {OUT_DIR / 'normalized.md'}")
    for variant in VARIANTS:
        print(variant, "geomean vs satset:", summary["ratios"].get(f"{variant}_geomean_vs_satset"))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
