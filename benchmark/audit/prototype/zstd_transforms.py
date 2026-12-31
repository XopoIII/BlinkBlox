#!/usr/bin/env python3
"""Prototype batch compression transforms on real captured BlinkBlox packets.

Reads a headless_capture.py output (or a directory containing moving/static-*.json)
and measures zstd-3 size for raw, XOR, transpose+XOR and adaptive variants.
It exists to choose compiler features from data, not to replace Studio zstd.
"""

from __future__ import annotations

import argparse
import base64
import json
import pathlib
import statistics

import zstandard

BENCHES = ["Vectors", "Booleans", "Mixed", "Entities", "SingleValue", "Strings"]
SATSET_BASELINE = {
    "moving": {"Vectors": 1294.89, "Booleans": 14.84, "Mixed": 47.57, "Entities": 399.16, "SingleValue": 5.93, "Strings": 1365.86},
    "static": {"Vectors": 2.73, "Booleans": 2.53, "Mixed": 2.56, "Entities": 2.80, "SingleValue": 2.41, "Strings": 3.40},
}
# Kbps in the Satset table is Roblox's kilobytes/s.
BYTES_PER_FRAME = 200


def xor_bytes(a: bytes, b: bytes) -> bytes:
    if len(a) != len(b):
        raise ValueError("length mismatch")
    return (int.from_bytes(a, "big") ^ int.from_bytes(b, "big")).to_bytes(len(a), "big")


def transpose_block(data: bytes, rows: int, cols: int) -> bytes:
    """Return col-major bytes for a row-major rows x cols block."""
    if len(data) != rows * cols:
        raise ValueError(f"transpose shape mismatch: {len(data)} != {rows}*{cols}")
    out = bytearray(len(data))
    # out[col * rows + row] = data[row * cols + col]
    for col in range(cols):
        start = col
        dst = col * rows
        out[dst:dst + rows] = data[start::cols]
    return bytes(out)


def split_single_run(pkt: bytes, events: int = 200):
    """Return (offset, rows, width) when the packet is one full run."""
    if len(pkt) >= 3 and pkt[0] == 0xFF:
        body = len(pkt) - 3
        if body > 0 and body % events == 0:
            return 3, events, body // events
    return None


def transforms(pkt: bytes, prev: bytes | None, events: int = 200):
    out = {"raw": pkt, "xor": None, "txor": None}
    if prev is not None and len(prev) == len(pkt):
        delta = xor_bytes(pkt, prev)
        out["xor"] = b"\x01" + delta
        shape = split_single_run(pkt, events)
        if shape is not None:
            offset, rows, width = shape
            # Header is kept verbatim; payload delta is transposed.
            head = pkt[:offset]
            delta_payload = xor_bytes(pkt[offset:], prev[offset:])
            out["txor"] = b"\x02" + head + transpose_block(delta_payload, rows, width)
    return out


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("capture", type=pathlib.Path)
    ap.add_argument("--level", type=int, default=3)
    args = ap.parse_args()
    cctx = zstandard.ZstdCompressor(level=args.level)
    for variant in ("moving", "static"):
        print(f"\n== {variant} (zstd-{args.level}, per-frame buffers) ==")
        print(f"{'payload':11s} {'raw B/ev':>9s} {'raw KB/s':>9s} {'xor KB/s':>9s} {'txor KB/s':>9s} {'best KB/s':>9s} {'satset':>8s} {'best/sat':>8s}")
        out = {}
        for bench in BENCHES:
            path = args.capture / f"{variant}-{bench}.json"
            if not path.exists():
                continue
            data = json.loads(path.read_text(encoding="utf-8"))["row"]
            packets = [base64.b64decode(x) for x in data["packets_b64"]]
            n = len(packets)
            ev = n * BYTES_PER_FRAME
            raw_sizes, xor_sizes, txor_sizes, best_sizes = [], [], [], []
            prev = None
            for pkt in packets:
                ts = transforms(pkt, prev)
                rs = len(cctx.compress(ts["raw"]))
                xs = len(cctx.compress(ts["xor"])) if ts["xor"] is not None else rs
                tx = len(cctx.compress(ts["txor"])) if ts["txor"] is not None else rs
                raw_sizes.append(rs); xor_sizes.append(xs); txor_sizes.append(tx)
                best_sizes.append(min(rs, xs, tx))
                prev = pkt
            def kbps(sizes):
                return sum(sizes) / n * 60 / 1024
            raw_k = kbps(raw_sizes); xor_k = kbps(xor_sizes); tx_k = kbps(txor_sizes); best_k = kbps(best_sizes)
            sat = SATSET_BASELINE[variant][bench]
            out[bench] = {"raw_b_ev": round(sum(raw_sizes) / ev, 3), "raw_kbps": round(raw_k, 2),
                          "xor_kbps": round(xor_k, 2), "txor_kbps": round(tx_k, 2),
                          "oracle_kbps": round(best_k, 2), "satset_kbps": sat,
                          "oracle_vs_satset": round(best_k / sat, 3)}
            print(f"{bench:11s} {sum(raw_sizes)/ev:9.2f} {raw_k:9.1f} {xor_k:9.1f} {tx_k:9.1f} {best_k:9.1f} {sat:8.2f} {best_k/sat:8.2f}")
        if out:
            p = args.capture / f"transforms-zstd{args.level}.json"
            p.write_text(json.dumps(out, indent=2) + "\n", encoding="utf-8")
            print("wrote", p)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
