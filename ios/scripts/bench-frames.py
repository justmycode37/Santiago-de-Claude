#!/usr/bin/env python3
"""Builds and runs the 3D frame benchmark harness across 6 camera paths, 5 dense static views,
and 8 light+dark pixel-comparison places. Works locally or in CI (`only=frames`)."""
import argparse
import json
import os
import shutil
import statistics
import subprocess
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
ROOT = os.environ.get("SANTIAGO_REPO", os.path.abspath(os.path.join(SCRIPT_DIR, "..", "..")))
BENCH_SRC = os.path.join(SCRIPT_DIR, "bench-frames")
SKIP_WORLD_MODEL = {"TunnelHeights.swift", "Traffic.swift", "VehicleModel.swift", "WorldLines.swift", "CablewayRide.swift"}


def build_ref(work: str, tag: str, git_ref: str):
    export_dir = os.path.join(work, f"src-{tag}")
    pkg_dir = os.path.join(work, f"pkg-{tag}")
    src_dir = os.path.join(pkg_dir, "Sources", "FrameBench")
    hook_dir = os.path.join(pkg_dir, "Sources", "AllocHook")

    for d in (export_dir, src_dir, hook_dir):
        if os.path.exists(d):
            shutil.rmtree(d)
        os.makedirs(d, exist_ok=True)

    if git_ref == "WORKTREE":
        shutil.copytree(os.path.join(ROOT, "ios", "Santiago"), os.path.join(export_dir, "ios", "Santiago"))
    else:
        cmd = f'git -C "{ROOT}" archive "{git_ref}" ios/Santiago | tar -x -C "{export_dir}"'
        subprocess.run(cmd, shell=True, check=True)

    s_dir = os.path.join(export_dir, "ios", "Santiago")

    def copy_world_model(src_m, dst_m):
        os.makedirs(dst_m, exist_ok=True)
        for fn in sorted(os.listdir(src_m)):
            if fn in SKIP_WORLD_MODEL:
                continue
            sp = os.path.join(src_m, fn)
            dp = os.path.join(dst_m, fn)
            if os.path.isdir(sp):
                copy_world_model(sp, dp)
            elif fn.endswith(".swift"):
                shutil.copy2(sp, dp)

    copy_world_model(os.path.join(s_dir, "World", "Model"), os.path.join(src_dir, "WorldModel"))
    for rel in [
        "Map/Model/MapProjection.swift",
        "Map/Model/MapZoom.swift",
        "Map/Model/MapBand.swift",
        "Map/Model/MapDolly.swift",
        "Map/Model/SignGround.swift",
        "Live/Model/LiveGeo.swift",
    ]:
        sp = os.path.join(s_dir, rel)
        if os.path.exists(sp):
            shutil.copy2(sp, os.path.join(src_dir, os.path.basename(rel)))

    world_root = os.path.join(s_dir, "World")
    for sub in sorted(os.listdir(world_root)):
        subp = os.path.join(world_root, sub)
        if not os.path.isdir(subp) or sub in ("Model", "Traffic", "Lines"):
            continue
        for fn in sorted(os.listdir(subp)):
            if not fn.endswith(".swift") or fn in ("WorldLayer.swift", "WorldScenes.swift", "WorldRides.swift"):
                continue
            shutil.copy2(os.path.join(subp, fn), os.path.join(src_dir, f"World-{fn}"))

    # Inject identical lightweight per-part profiling hooks into WorldRenderer, WorldGPU, and TileFeed:
    wr_path = os.path.join(src_dir, "World-WorldRenderer.swift")
    wr = open(wr_path).read()
    assert "private(set) var cpu = 0.0" in wr
    wr = wr.replace(
        "private(set) var cpu = 0.0",
        """private(set) var cpu = 0.0
    struct BenchPartStat { var prepMs: [Double] = [], encMs: [Double] = [], draws: [Int] = [], tris: [Int] = [] }
    var benchPartStats: [String: BenchPartStat] = [:]
    func benchResetParts() { benchPartStats.removeAll(keepingCapacity: true) }
    private func benchCpuMs() -> Double { var ts = timespec(); clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts); return Double(ts.tv_sec) * 1000.0 + Double(ts.tv_nsec) / 1_000_000.0 }""",
        1,
    )
    assert "for p in parts where p.prepare(frame, context) { again = true }" in wr
    wr = wr.replace(
        "for p in parts where p.prepare(frame, context) { again = true }",
        """for p in parts {
            let _t0 = benchCpuMs(), _c0 = context.calls, _tr0 = context.triangles
            if p.prepare(frame, context) { again = true }
            let _dt = benchCpuMs() - _t0, _k = String(describing: type(of: p))
            var _st = benchPartStats[_k] ?? BenchPartStat()
            _st.prepMs.append(_dt); _st.draws.append(context.calls - _c0); _st.tris.append(context.triangles - _tr0)
            benchPartStats[_k] = _st
        }""",
        1,
    )
    wr = wr.replace(
        "for p in parts where p !== context.ground { p.encode(pass, e, frame, context) }\n                if let g = context.ground as? any WorldPart { g.encode(pass, e, frame, context) }",
        """for p in parts where p !== context.ground {
                    let _e0 = benchCpuMs()
                    p.encode(pass, e, frame, context)
                    let _dt = benchCpuMs() - _e0, _k = String(describing: type(of: p))
                    var _st = benchPartStats[_k] ?? BenchPartStat()
                    if _st.encMs.count < _st.prepMs.count { _st.encMs.append(_dt) } else if !_st.encMs.isEmpty { _st.encMs[_st.encMs.count - 1] += _dt }
                    benchPartStats[_k] = _st
                }
                if let g = context.ground as? any WorldPart {
                    let _e0 = benchCpuMs()
                    g.encode(pass, e, frame, context)
                    let _dt = benchCpuMs() - _e0, _k = String(describing: type(of: g))
                    var _st = benchPartStats[_k] ?? BenchPartStat()
                    if _st.encMs.count < _st.prepMs.count { _st.encMs.append(_dt) } else if !_st.encMs.isEmpty { _st.encMs[_st.encMs.count - 1] += _dt }
                    benchPartStats[_k] = _st
                }""",
        1,
    )
    assert "for p in parts { p.encode(pass, e, frame, context) }" in wr
    wr = wr.replace(
        "for p in parts { p.encode(pass, e, frame, context) }",
        """for p in parts {
                let _e0 = benchCpuMs()
                p.encode(pass, e, frame, context)
                let _dt = benchCpuMs() - _e0, _k = String(describing: type(of: p))
                var _st = benchPartStats[_k] ?? BenchPartStat()
                if _st.encMs.count < _st.prepMs.count { _st.encMs.append(_dt) } else if !_st.encMs.isEmpty { _st.encMs[_st.encMs.count - 1] += _dt }
                benchPartStats[_k] = _st
            }""",
        1,
    )
    open(wr_path, "w").write(wr)

    wg_path = os.path.join(src_dir, "World-WorldGPU.swift")
    wg = open(wg_path).read()
    assert "private var turn = 0, used = 0" in wg
    wg = wg.replace(
        "private var turn = 0, used = 0",
        "private var turn = 0, used = 0\n    var benchUsed: Int { used }",
        1,
    )
    open(wg_path, "w").write(wg)

    tf_path = os.path.join(src_dir, "WorldModel", "TileFeed.swift")
    tf = open(tf_path).read()
    assert "private(set) var delivered = 0" in tf
    tf = tf.replace(
        "private(set) var delivered = 0",
        "private(set) var delivered = 0\n    private(set) var benchLastUploadBytes = 0",
        1,
    )
    tf = tf.replace(
        "guard !ready.isEmpty else { delivered = 0; return false }",
        "guard !ready.isEmpty else { delivered = 0; benchLastUploadBytes = 0; return false }",
        1,
    )
    tf = tf.replace(
        "delivered = count\n        return !ready.isEmpty",
        "delivered = count\n        benchLastUploadBytes = bytes\n        return !ready.isEmpty",
        1,
    )
    open(tf_path, "w").write(tf)

    shutil.copy2(os.path.join(BENCH_SRC, "AllocHook.h"), os.path.join(hook_dir, "AllocHook.h"))
    shutil.copy2(os.path.join(BENCH_SRC, "AllocHook.c"), os.path.join(hook_dir, "AllocHook.c"))
    open(os.path.join(hook_dir, "module.modulemap"), "w").write('module AllocHook { header "AllocHook.h" export * }\n')
    shutil.copy2(os.path.join(BENCH_SRC, "FrameBench.swift"), os.path.join(src_dir, "FrameBenchMain.swift"))

    open(os.path.join(pkg_dir, "Package.swift"), "w").write("""// swift-tools-version:6.2
import PackageDescription
let settings: [SwiftSetting] = [
  .swiftLanguageMode(.v5),
  .defaultIsolation(MainActor.self),
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
  .enableUpcomingFeature("InferIsolatedConformances"),
]
let package = Package(
  name: "FrameBench",
  platforms: [.macOS(.v15)],
  targets: [
    .target(name: "AllocHook", path: "Sources/AllocHook", publicHeadersPath: "."),
    .executableTarget(name: "FrameBench", dependencies: ["AllocHook"], path: "Sources/FrameBench", swiftSettings: settings)
  ]
)
""")

    print(f"[{tag}] Building release FrameBench from {git_ref}...", flush=True)
    subprocess.run(["swift", "build", "-c", "release"], cwd=pkg_dir, check=True)
    bin_dirs = {os.path.join(pkg_dir, ".build", "release"), os.path.realpath(os.path.join(pkg_dir, ".build", "release"))}
    res_root = os.path.join(ROOT, "ios", "Santiago", "Resources")
    for bin_dir in bin_dirs:
        for sub in ("Data/Map", "Landmarks", "Stations"):
            d = os.path.join(res_root, sub)
            for fn in os.listdir(d):
                sp = os.path.join(d, fn)
                dp = os.path.join(bin_dir, fn)
                if os.path.isfile(sp) and not os.path.exists(dp):
                    os.symlink(sp, dp)
    return os.path.join(pkg_dir, ".build", "release", "FrameBench")


def run_bin(binary, args):
    env = dict(os.environ, SANTIAGO_RESOURCES=os.path.join(ROOT, "ios", "Santiago", "Resources", "Data"), SANTIAGO_REPO=ROOT)
    p = subprocess.run([binary] + args, env=env, capture_output=True, text=True, check=True)
    rows = []
    for line in p.stdout.splitlines():
        if line.startswith("JSON "):
            r = json.loads(line[5:])
            rows.append(r)
            print(
                f"  [{r['tag']} r{r['round']} {r['mode']}:{r['name']}] "
                f"cpu={r['cpuP50']:.3f}/{r['cpuP90']:.3f}/{r['cpuMax']:.3f}ms "
                f"gpu={r['gpuP50']:.3f}/{r['gpuP90']:.3f}ms "
                f"draws={r['drawsP50']}/{r['drawsMax']} tris={r['trisP50']} "
                f"ring={r['ringBytesMax']//1024}KB allocs={r['allocCountP50']}/{r['allocCountMax']}",
                flush=True,
            )
        else:
            print(line, flush=True)
    return rows


def med(vals):
    return statistics.median(vals) if vals else 0.0


def p90(vals):
    if not vals:
        return 0.0
    s = sorted(vals)
    return s[min(len(s) - 1, int(round((len(s) - 1) * 0.90)))]


def summarize(records, tags, mode, names, out):
    out.append(f"\n### {mode.upper()}S (median across rounds)\n")
    out.append("| Name | Side | cpu p50 / p90 / max | gpu p50 / p90 / max | draws p50 / max | tris p50 / max | ring KB | allocs p50 / max | late cpu>0.8 / >1.5 / gpu>3.5 / tot>8.33 |")
    out.append("|---|---|---:|---:|---:|---:|---:|---:|---:|")
    for name in names:
        by_tag = {}
        for tag in tags:
            rs = [r for r in records if r["mode"] == mode and r["name"] == name and r["tag"] == tag]
            by_tag[tag] = rs
            if not rs:
                continue
            tot_f = sum(r["frames"] for r in rs)
            l08 = sum(r["lateCpu0_8"] for r in rs)
            l15 = sum(r["lateCpu1_5"] for r in rs)
            lg35 = sum(r["lateGpu3_5"] for r in rs)
            lt8 = sum(r["lateTotal8_33"] for r in rs)
            out.append(
                f"| **{name}** | `{tag}` | "
                f"{med([r['cpuP50'] for r in rs]):.3f} / {med([r['cpuP90'] for r in rs]):.3f} / {med([r['cpuMax'] for r in rs]):.3f} ms | "
                f"{med([r['gpuP50'] for r in rs]):.3f} / {med([r['gpuP90'] for r in rs]):.3f} / {med([r['gpuMax'] for r in rs]):.3f} ms | "
                f"{int(med([r['drawsP50'] for r in rs]))} / {int(med([r['drawsMax'] for r in rs]))} | "
                f"{int(med([r['trisP50'] for r in rs])):,} / {int(med([r['trisMax'] for r in rs])):,} | "
                f"{med([r['ringBytesMax'] for r in rs]) / 1024:.0f} | "
                f"{int(med([r['allocCountP50'] for r in rs]))} / {int(med([r['allocCountMax'] for r in rs]))} | "
                f"{l08}/{tot_f} ({100*l08/tot_f:.1f}%) / {l15} / {lg35} / {lt8} |"
            )
        if len(tags) == 2 and by_tag.get(tags[0]) and by_tag.get(tags[1]):
            o, n = by_tag[tags[0]], by_tag[tags[1]]
            oc, nc = med([r["cpuP50"] for r in o]), med([r["cpuP50"] for r in n])
            og, ng = med([r["gpuP50"] for r in o]), med([r["gpuP50"] for r in n])
            od, nd = med([r["drawsMax"] for r in o]), med([r["drawsMax"] for r in n])
            oa, na = med([r["allocCountP50"] for r in o]), med([r["allocCountP50"] for r in n])
            out.append(
                f"| **{name}** | **ratio (OLD/NEW)** | **{oc/nc if nc > 0 else 0:.2f}×** | **{og/ng if ng > 0 else 0:.2f}×** | **{od:.0f} → {nd:.0f}** | — | — | **{oa:.0f} → {na:.0f}** | — |"
            )

    # Per-part breakdown for the latest tag on the densest item
    last_tag = tags[-1]
    out.append(f"\n#### Per-part breakdown (`{last_tag}`, {mode}s, median across rounds)\n")
    out.append("| Scene | Part | prep p50 / p90 / max (ms) | enc p50 / p90 (ms) | draws p50 / max | tris p50 / max |")
    out.append("|---|---|---:|---:|---:|---:|")
    for name in names:
        rs = [r for r in records if r["mode"] == mode and r["name"] == name and r["tag"] == last_tag]
        if not rs:
            continue
        pnames = sorted({p["name"] for r in rs for p in r["parts"]})
        for pn in pnames:
            ps = [p for r in rs for p in r["parts"] if p["name"] == pn]
            out.append(
                f"| {name} | `{pn}` | "
                f"{med([p['prepCpuP50'] for p in ps]):.3f} / {med([p['prepCpuP90'] for p in ps]):.3f} / {med([p['prepCpuMax'] for p in ps]):.3f} | "
                f"{med([p['encCpuP50'] for p in ps]):.3f} / {med([p['encCpuP90'] for p in ps]):.3f} | "
                f"{int(med([p['drawsP50'] for p in ps]))} / {int(med([p['drawsMax'] for p in ps]))} | "
                f"{int(med([p['trisP50'] for p in ps])):,} / {int(med([p['trisMax'] for p in ps])):,} |"
            )


def compare_pixels(tags, px_dir, places, out):
    if len(tags) < 2:
        return
    base, other = tags[0], tags[1]
    out.append("\n### PIXEL COMPARISON (8 places × light & dark)\n")
    out.append("| Place | Look | Diff pixels | Max channel diff | Mean abs diff |")
    out.append("|---|---|---:|---:|---:|")
    for place in places:
        for look in ("light", "dark"):
            a = open(os.path.join(px_dir, f"{base}-{place}-{look}.bgra"), "rb").read()
            b = open(os.path.join(px_dir, f"{other}-{place}-{look}.bgra"), "rb").read()
            assert len(a) == len(b)
            npix = len(a) // 4
            if a == b:
                out.append(f"| `{place}` | {look} | **0 / {npix}** (0.00%) | 0 | 0.000 |")
                continue
            diffs = 0
            maxd = 0
            sumd = 0
            for i in range(0, len(a), 4):
                d = max(abs(a[i] - b[i]), abs(a[i + 1] - b[i + 1]), abs(a[i + 2] - b[i + 2]))
                if d > 0:
                    diffs += 1
                    sumd += d
                    if d > maxd:
                        maxd = d
            out.append(f"| `{place}` | {look} | {diffs} / {npix} ({100*diffs/npix:.3f}%) | {maxd} | {sumd/npix:.4f} |")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--old", default="", help="Git ref for baseline (optional; if omitted runs only --new)")
    ap.add_argument("--new", default="WORKTREE", help="Git ref for candidate (or WORKTREE)")
    ap.add_argument("--rounds", type=int, default=5)
    ap.add_argument("--work", default="/tmp/santiago-frame-bench")
    ap.add_argument("--rec", default=os.path.expanduser("~/Library/Caches/santiago-frame-bench/recorded-net"))
    ap.add_argument("--pixels", action="store_true")
    ap.add_argument("--summary", default="")
    args = ap.parse_args()

    os.makedirs(args.work, exist_ok=True)
    cache_dir = os.path.join(args.work, "cache")
    px_dir = os.path.join(args.work, "pixels")

    bins = {}
    tags = []
    if args.old:
        bins["old"] = build_ref(args.work, "old", args.old)
        tags.append("old")
    bins["new"] = build_ref(args.work, "new", args.new)
    tags.append("new")

    print("=== SEEDING FRAME BENCH CACHE ===", flush=True)
    run_bin(bins[tags[0]], ["--mode", "seed", "--tag", tags[0], "--cache", cache_dir, "--rec", args.rec])

    records = []
    path_names = ["pan", "tilt", "turn", "zoom", "flight", "follow"]
    view_names = ["zurich-hb", "zurich-z14", "bern", "zermatt", "lauterbrunnen"]
    place_names = ["zurich-hb", "zurich-z14", "bern", "zermatt", "lauterbrunnen", "jungfraujoch", "landwasser", "basel"]

    for r in range(1, args.rounds + 1):
        la = os.getloadavg()
        order = tags if r % 2 == 1 else list(reversed(tags))
        print(f"\n=== ROUND {r}/{args.rounds} order={order} load={la[0]:.2f} {la[1]:.2f} {la[2]:.2f} ===", flush=True)
        for tag in order:
            records.extend(run_bin(bins[tag], ["--mode", "paths", "--tag", tag, "--round", str(r), "--cache", cache_dir, "--rec", args.rec]))
            records.extend(run_bin(bins[tag], ["--mode", "views", "--tag", tag, "--round", str(r), "--cache", cache_dir, "--rec", args.rec]))
        with open(os.path.join(args.work, "results.json"), "w") as f:
            json.dump(records, f, indent=2)

    if args.pixels:
        print("\n=== RENDERING 8 PLACES (LIGHT + DARK) ===", flush=True)
        for tag in tags:
            run_bin(bins[tag], ["--mode", "pixels", "--tag", tag, "--cache", cache_dir, "--rec", args.rec, "--out", px_dir])

    mtl = records[0]["mtlDevice"] if records else "unknown"
    out = [f"## 3D Frame Benchmark ({args.rounds} alternating rounds) — `{mtl}`\n"]
    if args.old:
        out.append(f"- **OLD**: `{args.old}` | **NEW**: `{args.new}`\n")
    else:
        out.append(f"- **REF**: `{args.new}`\n")
    summarize(records, tags, "path", path_names, out)
    summarize(records, tags, "view", view_names, out)
    if args.pixels:
        compare_pixels(tags, px_dir, place_names, out)

    report = "\n".join(out) + "\n"
    print("\n" + report, flush=True)
    summary_path = args.summary or os.path.join(args.work, "summary.md")
    with open(summary_path, "w") as f:
        f.write(report)
    with open(os.path.join(args.work, "results.json"), "w") as f:
        json.dump(records, f, indent=2)


if __name__ == "__main__":
    main()
