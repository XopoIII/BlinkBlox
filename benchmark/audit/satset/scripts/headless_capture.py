#!/usr/bin/env python3
"""Capture real BlinkBlox RemoteEvent buffers in Satset's headless Luau harness.

This reuses Satset's mocked Roblox environment from
benchmarks/cpu/benchmark.py, swaps in generated BlinkBlox modules, runs the
six benchmark payloads, and saves every measured frame's buffer as base64.
It then reports zstd-3 sizes as a transport-compression proxy. It is not a
replacement for the Studio capture; it is the fast iteration loop.

Usage:
    python headless_capture.py --satset PATH --generated PATH --luau PATH --out DIR
"""

from __future__ import annotations

import argparse
import base64
import importlib.util
import json
import pathlib
import shutil
import subprocess
import sys
import tempfile
import zlib

import zstandard

BENCHES = ["Vectors", "Booleans", "Mixed", "Entities", "SingleValue", "Strings"]


def load_satset_bench(satset: pathlib.Path):
    path = satset / "benchmarks" / "cpu" / "benchmark.py"
    spec = importlib.util.spec_from_file_location("satset_cpu_benchmark", path)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


ADAPTER = r'''--!optimize 2
local shim = require("./_shim")
local M = {}

local function makeHandlers(bench)
	local st = { recv = 0, chk = 0, samples = {}, targets = {} }
	local function onVal(v)
		st.recv += 1
		st.chk = (st.chk + shim.checksum(bench, v)) % 2147483647
		if st.targets[st.recv] then st.samples[st.recv] = v end
	end
	return st, onVal
end

local function finish(st, sendFn, flushFn)
	return {
		send = sendFn,
		flush = function() flushFn(); shim.drainDeferred() end,
		deliver = shim.deliverWire,
		setTargets = function(t) st.targets = t end,
		getSamples = function() return st.samples end,
		getRecv = function() return st.recv end,
		getChk = function() return st.chk end,
	}
end

function M.setup(tool, bench)
	assert(tool == "blinkblox", "blinkblox-only adapter")
	local envC = require("./_env_client")
	local srv = require("./blinkblox_server/Server")
	local cli = require("./blinkblox_client/Client")
	local st, onVal = makeHandlers(bench)
	srv[bench].On(function(_p, v) onVal(v) end)
	return finish(st, cli[bench].Fire, function()
		envC.heartbeat:_fire(1 / 60)
	end)
end

return M
'''

RUNNER = r'''--!optimize 2
local shim = require("./_shim")
local Benches = require("./_benches_loader")
local PV = require("./PayloadVariants")
local adapters = require("./_adapters")

local BENCH, WARMUP, FRAMES, EVENTS = "__BENCH__", __WARMUP__, __FRAMES__, __EVENTS__
local VARIANT = "__VARIANT__"
local TOTAL = WARMUP + FRAMES
local base = Benches[BENCH]
local payloads = table.create(TOTAL)
for f = 1, TOTAL do
	local row = table.create(EVENTS)
	for s = 1, EVENTS do row[s] = PV.make(BENCH, base, f, VARIANT, s) end
	payloads[f] = row
end

local capList = __CAP__
shim.setCapture(capList)
local a = adapters.setup("blinkblox", BENCH)
a.setTargets({ [1] = true, [TOTAL * EVENTS] = true })
collectgarbage("collect")

local frameMs = table.create(FRAMES)
local totalStart = 0
for f = 1, TOTAL do
	if f == WARMUP + 1 then
		shim.resetWire()
		totalStart = os.clock()
	end
	local row = payloads[f]
	local t0 = os.clock()
	for s = 1, EVENTS do a.send(row[s]) end
	a.flush()
	shim.deliverWire()
	local t1 = os.clock()
	if f > WARMUP then frameMs[f - WARMUP] = (t1 - t0) * 1000 end
end
local totalMs = (os.clock() - totalStart) * 1000
local recv = a.getRecv()
local exp = TOTAL * EVENTS
local eq = false
if recv == exp then
	local smp = a.getSamples()
	eq = shim.compareValues(payloads[1][1], smp[1]) and shim.compareValues(payloads[TOTAL][EVENTS], smp[exp])
end
local rawBytes, commits = shim.getWireStats()
print(string.format("RES|blinkblox|%s|recv=%d|exp=%d|eq=%s|chk=%d|totalMs=%.3f|rawBytes=%d|commits=%d",
	BENCH, recv, exp, tostring(eq), a.getChk(), totalMs, rawBytes, commits))
print("MS|" .. table.concat(frameMs, ","))
if capList then
	for i = 1, #capList do print("PKT|" .. shim.toBase64(capList[i])) end
end
'''


def percentiles(values: list[float]) -> dict:
    values = sorted(values)
    if not values:
        return {"p50": 0.0, "p95": 0.0}
    def pct(p: float) -> float:
        k = (len(values) - 1) * p / 100.0
        lo, hi = int(k), min(int(k) + 1, len(values) - 1)
        return values[lo] + (values[hi] - values[lo]) * (k - lo)
    return {"p50": round(pct(50), 4), "p95": round(pct(95), 4)}


def prepare(assembled: pathlib.Path, satset_bench, generated: pathlib.Path) -> None:
    satset_bench.assemble_all(assembled)
    for side, directory, env, name in (
        ("server", "blinkblox_server", "_env_server", "Server.luau"),
        ("client", "blinkblox_client", "_env_client", "Client.luau"),
    ):
        dest = assembled / directory
        dest.mkdir(parents=True, exist_ok=True)
        text = (generated / name).read_text(encoding="utf-8")
        (dest / name).write_text(satset_bench.inject_env(text, f"../{env}", "../_shim"), encoding="utf-8")
    shim_path = assembled / "_shim.luau"
    shim = shim_path.read_text(encoding="utf-8")
    shim = shim.replace(
        "\tGetPlayers = function() return M.playersList end,",
        "\tMaxPlayers = 10,\n\tGetPlayers = function() return M.playersList end,",
    )
    shim = shim.replace(
        '\tIsA = function(_, cls) return cls == "Player" or cls == "Instance" end,\n}',
        '\tIsA = function(_, cls) return cls == "Player" or cls == "Instance" end,\n\tIsDescendantOf = function() return true end,\n}',
    )
    shim_path.write_text(shim, encoding="utf-8")
    (assembled / "_adapters.luau").write_text(ADAPTER, encoding="utf-8")


def run_one(assembled: pathlib.Path, luau: pathlib.Path, flags: list[str], bench: str, variant: str,
            frames: int, events: int, warmup: int, capture: bool, timeout: int) -> dict:
    runner = RUNNER
    runner = runner.replace("__BENCH__", bench).replace("__VARIANT__", variant)
    runner = runner.replace("__WARMUP__", str(warmup)).replace("__FRAMES__", str(frames))
    runner = runner.replace("__EVENTS__", str(events)).replace("__CAP__", "{}" if capture else "nil")
    script = assembled / "_run_blinkblox_audit.luau"
    script.write_text(runner, encoding="utf-8")
    proc = subprocess.run(
        [str(luau), *flags, str(script)],
        cwd=assembled,
        capture_output=True,
        text=True,
        timeout=timeout,
    )
    if proc.returncode != 0:
        raise RuntimeError(f"{bench}/{variant}: {proc.stderr.strip()[:2000]}")
    res = next((ln for ln in proc.stdout.splitlines() if ln.startswith("RES|")), None)
    ms_line = next((ln for ln in proc.stdout.splitlines() if ln.startswith("MS|")), "MS|")
    if not res:
        raise RuntimeError(f"{bench}/{variant}: missing RES\n{proc.stdout[:1000]}\n{proc.stderr[:1000]}")
    parts = dict(kv.split("=", 1) for kv in res.split("|")[3:])
    packets = [base64.b64decode(ln[4:]) for ln in proc.stdout.splitlines() if ln.startswith("PKT|")]
    ms = [float(x) for x in ms_line[3:].split(",") if x]
    return {
        "result": res,
        "recv": int(parts["recv"]),
        "exp": int(parts["exp"]),
        "eq": parts["eq"] == "true",
        "chk": int(parts["chk"]),
        "total_ms": float(parts["totalMs"]),
        "raw_bytes": int(parts["rawBytes"]),
        "commits": int(parts["commits"]),
        "ms": ms,
        "packets": packets,
    }


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--satset", type=pathlib.Path, required=True, help="Satset checkout")
    ap.add_argument("--generated", type=pathlib.Path, required=True, help="dir with Client.luau and Server.luau")
    ap.add_argument("--luau", type=pathlib.Path, required=True)
    ap.add_argument("--out", type=pathlib.Path, required=True)
    ap.add_argument("--frames", type=int, default=600)
    ap.add_argument("--events", type=int, default=200)
    ap.add_argument("--warmup", type=int, default=5)
    ap.add_argument("--variant", choices=["moving", "static", "both"], default="both")
    ap.add_argument("--benches", default=",".join(BENCHES))
    ap.add_argument("--flags", default="--codegen -O2")
    ap.add_argument("--zstd-level", type=int, default=3)
    ap.add_argument("--no-packets", action="store_true", help="do not store base64 packets")
    ap.add_argument("--timeout", type=int, default=240)
    args = ap.parse_args()

    satset_bench = load_satset_bench(args.satset.resolve())
    variants = ["moving", "static"] if args.variant == "both" else [args.variant]
    benches = [b.strip() for b in args.benches.split(",") if b.strip()]
    flags = args.flags.split()
    cctx = zstandard.ZstdCompressor(level=args.zstd_level)

    args.out.mkdir(parents=True, exist_ok=True)
    summary = {"meta": {"frames": args.frames, "events": args.events, "warmup": args.warmup,
                        "zstd_level": args.zstd_level, "generated": str(args.generated.resolve()),
                        "satset": str(args.satset.resolve())}, "results": {}}

    with tempfile.TemporaryDirectory(prefix="satset-audit-headless-") as tmp:
        assembled = pathlib.Path(tmp)
        prepare(assembled, satset_bench, args.generated.resolve())
        for variant in variants:
            summary["results"][variant] = {}
            for bench in benches:
                run = run_one(assembled, args.luau.resolve(), flags, bench, variant, args.frames,
                              args.events, args.warmup, True, args.timeout)
                packets = run["packets"]
                z_commits = [len(cctx.compress(pkt)) for pkt in packets]
                total_z = sum(z_commits)
                # Roblox's Stats.DataSendKbps is kilobytes per second (see our own benchmark's
                # methodology note); Satset's table keeps that unit under the name Kbps.
                est_kbps = (total_z / max(1, args.frames)) * 60 / 1024
                row = {
                    "recv": run["recv"], "exp": run["exp"], "eq": run["eq"], "chk": run["chk"],
                    "total_ms": round(run["total_ms"], 4),
                    "cpu_ms": percentiles(run["ms"]),
                    "raw_bytes": run["raw_bytes"], "commits": run["commits"],
                    "commits_per_frame": round(run["commits"] / max(1, args.frames), 3),
                    "packets": len(packets),
                    "raw_per_event": round(sum(len(p) for p in packets) / (args.frames * args.events), 4),
                    "zstd_per_event": round(total_z / (args.frames * args.events), 4),
                    "est_kbps": round(est_kbps, 3),
                    "zstd_packet_bytes": {"p50": round(percentiles([float(x) for x in z_commits])["p50"], 2),
                                          "p95": round(percentiles([float(x) for x in z_commits])["p95"], 2)},
                }
                if not args.no_packets:
                    row["packets_b64"] = [base64.b64encode(p).decode("ascii") for p in packets]
                summary["results"][variant][bench] = row
                (args.out / f"{variant}-{bench}.json").write_text(json.dumps({
                    "meta": summary["meta"], "variant": variant, "bench": bench, "row": row,
                }, indent=2) + "\n", encoding="utf-8")
                status = "OK" if run["recv"] == run["exp"] and run["eq"] else "FAIL"
                print(f"{variant:6s} {bench:11s} {status} recv={run['recv']}/{run['exp']} "
                      f"commits={run['commits']} raw/ev={row['raw_per_event']:.2f} "
                      f"zstd3/ev={row['zstd_per_event']:.2f} estKbps={row['est_kbps']:.1f}")
    (args.out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print(f"wrote {args.out / 'summary.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
