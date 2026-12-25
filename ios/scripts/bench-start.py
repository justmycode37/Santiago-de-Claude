#!/usr/bin/env python3
"""
Repeatable Release-build iOS Simulator launch & map-open benchmark harness.

Supports:
  1) Single-build profiling (--app): produces a sorted breakdown of where launch time goes
     (median & p90 across N runs, Cold and Warm), main-thread blocks > 16 ms in the first 3 s,
     Map open latency & frame-1 content, plus app size / dylib / static initializer audit.
  2) Alternating A/B on the same runner (--app-a, --app-b): runs A/B, B/A across N rounds
     for Warm, Cold, and Early-Map-Tap (+150 ms) on the same simulator and emits median & p90
     deltas and speedups.
  3) Part-by-part execution (--phase seed|warm|cold|early-map|audit|combine with --state-dir)
     so CI jobs and local scripts can upload/save artifacts right after each part finishes.
"""
import argparse
import json
import math
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from collections import defaultdict

BUNDLE_ID = "app.omniroute.santiago"
BERN_COORD = "46.9488,7.4391"


def sh(cmd, check=True, timeout=None):
    return subprocess.run(cmd, text=True, capture_output=True, check=check, timeout=timeout)


def percentile(values, p):
    if not values:
        return None
    s = sorted(values)
    if len(s) == 1:
        return s[0]
    k = (len(s) - 1) * p
    lo = math.floor(k)
    hi = math.ceil(k)
    if lo == hi:
        return s[lo]
    return s[lo] + (s[hi] - s[lo]) * (k - lo)


def fmt(v, unit="", dec=1):
    if v is None:
        return "—"
    if dec == 0:
        return f"{v:.0f}{unit}"
    return f"{v:.{dec}f}{unit}"


def container_dir(sim):
    return sh(["xcrun", "simctl", "get_app_container", sim, BUNDLE_ID, "data"]).stdout.strip()


def install_app(sim, app_path):
    sh(["xcrun", "simctl", "terminate", sim, BUNDLE_ID], check=False)
    sh(["xcrun", "simctl", "install", sim, app_path], check=True)
    sh(["xcrun", "simctl", "privacy", sim, "grant", "location", BUNDLE_ID], check=False)
    sh(["xcrun", "simctl", "privacy", sim, "grant", "motion", BUNDLE_ID], check=False)
    sh(["xcrun", "simctl", "location", sim, "set", BERN_COORD], check=False)


def clear_caches(data_dir):
    for sub in ("Library/Caches", "Library/Application Support", "tmp"):
        p = os.path.join(data_dir, sub)
        if os.path.isdir(p):
            for name in os.listdir(p):
                full = os.path.join(p, name)
                if os.path.isdir(full) and not os.path.islink(full):
                    shutil.rmtree(full, ignore_errors=True)
                else:
                    try:
                        os.unlink(full)
                    except OSError:
                        pass


def copy_caches(src_data, dst_cache_dir):
    if os.path.isdir(dst_cache_dir):
        shutil.rmtree(dst_cache_dir, ignore_errors=True)
    os.makedirs(dst_cache_dir, exist_ok=True)
    for key, rel in (("caches", "Library/Caches"), ("app_support", "Library/Application Support")):
        src = os.path.join(src_data, rel)
        dst = os.path.join(dst_cache_dir, key)
        if os.path.isdir(src):
            shutil.copytree(src, dst, symlinks=True)


def restore_caches(src_cache_dir, dst_data):
    for key, rel in (("caches", "Library/Caches"), ("app_support", "Library/Application Support")):
        dst = os.path.join(dst_data, rel)
        if os.path.isdir(dst):
            shutil.rmtree(dst, ignore_errors=True)
        src = os.path.join(src_cache_dir, key)
        if os.path.isdir(src):
            shutil.copytree(src, dst, symlinks=True)
        else:
            os.makedirs(dst, exist_ok=True)


def export_defaults(sim, plist_path):
    sh(["xcrun", "simctl", "spawn", sim, "defaults", "export", BUNDLE_ID, plist_path], check=False)


def import_defaults(sim, plist_path):
    if plist_path and os.path.exists(plist_path):
        sh(["xcrun", "simctl", "spawn", sim, "defaults", "import", BUNDLE_ID, plist_path], check=False)


def delete_defaults_keys(sim, keys):
    for key in keys:
        sh(["xcrun", "simctl", "spawn", sim, "defaults", "delete", BUNDLE_ID, key], check=False)


def warmup_launch(sim, timeout_s=15):
    """Unmeasured post-install warmup launch so Warm runs never measure first-launch-after-install overhead."""
    sh(["xcrun", "simctl", "terminate", sim, BUNDLE_ID], check=False)
    data = container_dir(sim)
    ok_file = os.path.join(data, "tmp", "start-bench-warmup.ok")
    if os.path.exists(ok_file):
        os.unlink(ok_file)
    sh(["xcrun", "simctl", "launch", sim, BUNDLE_ID, "-santiago.start-bench-warmup"], check=True)
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        if os.path.exists(ok_file):
            break
        time.sleep(0.05)
    sh(["xcrun", "simctl", "terminate", sim, BUNDLE_ID], check=False)
    time.sleep(0.2)


def seed_warm_state(sim, app_path, cache_backup_dir, defaults_backup_path, timeout_s=45):
    sh(["xcrun", "simctl", "uninstall", sim, BUNDLE_ID], check=False)
    install_app(sim, app_path)
    sh(["xcrun", "simctl", "spawn", sim, "defaults", "write", BUNDLE_ID, "santiago.onboarded", "-bool", "YES"], check=False)
    data = container_dir(sim)
    ok_file = os.path.join(data, "tmp", "start-bench-seeded.ok")
    if os.path.exists(ok_file):
        os.unlink(ok_file)
    sh(["xcrun", "simctl", "launch", sim, BUNDLE_ID, "-santiago.start-bench-seed"], check=True)
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        if os.path.exists(ok_file):
            break
        time.sleep(0.2)
    sh(["xcrun", "simctl", "terminate", sim, BUNDLE_ID], check=False)
    time.sleep(0.4)
    # Run one extra warm pass so MapWarmUp / Metal shader cache & snapshots are fully flushed.
    run_once(sim, app_path, extra_args=["-santiago.start-bench-map"], install=False, cold=False, timeout_s=25)
    data = container_dir(sim)
    copy_caches(data, cache_backup_dir)
    export_defaults(sim, defaults_backup_path)
    # Log seeded artifacts so missing caches/snapshots are visible immediately.
    snap_dir = os.path.join(data, "Library/Caches/map-snapshots")
    world_dir = os.path.join(data, "Library/Caches/World")
    has_now = sh(["xcrun", "simctl", "spawn", sim, "defaults", "read", BUNDLE_ID, "santiago.now.v1"], check=False).returncode == 0
    has_nearby = sh(["xcrun", "simctl", "spawn", sim, "defaults", "read", BUNDLE_ID, "santiago.nearby.v1"], check=False).returncode == 0
    has_snap = os.path.isdir(snap_dir) and bool(os.listdir(snap_dir))
    world_files = sum(len(fs) for _, _, fs in os.walk(world_dir)) if os.path.isdir(world_dir) else 0
    mb_db = os.path.join(data, "Library/Application Support", BUNDLE_ID, ".mapbox", "cache.db")
    mb_kb = round(os.path.getsize(mb_db) / 1024, 1) if os.path.exists(mb_db) else 0
    print(f"  seeded: now={has_now} nearby={has_nearby} snapshot={has_snap} world_files={world_files} maplibre_db={mb_kb}KB", flush=True)


def run_once(sim, app_path, extra_args=None, install=True, warmup_after_install=False, cold=False, warm_cache_dir=None, warm_defaults_path=None, timeout_s=30):
    sh(["xcrun", "simctl", "terminate", sim, BUNDLE_ID], check=False)
    if install:
        install_app(sim, app_path)
        if warmup_after_install:
            if warm_defaults_path is not None:
                import_defaults(sim, warm_defaults_path)
            if warm_cache_dir is not None:
                restore_caches(warm_cache_dir, container_dir(sim))
            warmup_launch(sim)
    data = container_dir(sim)
    if warm_defaults_path is not None:
        import_defaults(sim, warm_defaults_path)
    if cold:
        clear_caches(data)
        delete_defaults_keys(sim, [
            "santiago.map.warm",
            "santiago.world.ahead",
        ])
    elif warm_cache_dir is not None:
        restore_caches(warm_cache_dir, data)
    out_file = os.path.join(data, "tmp", "start-bench.json")
    if os.path.exists(out_file):
        os.unlink(out_file)
    args = ["xcrun", "simctl", "launch", sim, BUNDLE_ID, "-santiago.start-bench"]
    if extra_args:
        args.extend(extra_args)
    sh(args, check=True)
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        if os.path.exists(out_file) and os.path.getsize(out_file) > 10:
            try:
                with open(out_file, "r", encoding="utf-8") as f:
                    result = json.load(f)
                sh(["xcrun", "simctl", "terminate", sim, BUNDLE_ID], check=False)
                time.sleep(0.25)
                return result
            except (json.JSONDecodeError, OSError):
                pass
        time.sleep(0.1)
    sh(["xcrun", "simctl", "terminate", sim, BUNDLE_ID], check=False)
    print(f"WARNING: run timed out after {timeout_s}s waiting for {out_file}", file=sys.stderr, flush=True)
    return None


def audit_bundle(app_path):
    info = {}
    total_bytes = 0
    file_sizes = []
    for root, _, files in os.walk(app_path):
        for fn in files:
            fp = os.path.join(root, fn)
            try:
                sz = os.path.getsize(fp)
            except OSError:
                continue
            total_bytes += sz
            rel = os.path.relpath(fp, app_path)
            file_sizes.append((sz, rel))
    file_sizes.sort(reverse=True)
    info["app_mb"] = round(total_bytes / (1024 * 1024), 2)
    exe = os.path.join(app_path, "Santiago")
    info["binary_mb"] = round(os.path.getsize(exe) / (1024 * 1024), 2) if os.path.exists(exe) else 0
    dylibs = []
    if os.path.exists(exe):
        out = sh(["otool", "-L", exe], check=False).stdout
        for line in out.splitlines()[1:]:
            s = line.strip().split(" (")[0]
            if s:
                dylibs.append(s)
    info["dylib_count"] = len(dylibs)
    info["non_system_dylibs"] = [d for d in dylibs if not d.startswith(("/System/", "/usr/lib/"))]
    mod_init_bytes = 0
    if os.path.exists(exe):
        out = sh(["otool", "-l", exe], check=False).stdout
        m = re.search(r"sectname __mod_init_func\b.*?size 0x([0-9a-fA-F]+)", out, re.S)
        if m:
            mod_init_bytes = int(m.group(1), 16)
    info["mod_init_count"] = mod_init_bytes // 8
    fw_dir = os.path.join(app_path, "Frameworks")
    fw_bytes = 0
    if os.path.isdir(fw_dir):
        for root, _, files in os.walk(fw_dir):
            for fn in files:
                try:
                    fw_bytes += os.path.getsize(os.path.join(root, fn))
                except OSError:
                    pass
    info["frameworks_mb"] = round(fw_bytes / (1024 * 1024), 2)
    info["largest_files"] = [{"path": r, "kb": round(sz / 1024, 1)} for sz, r in file_sizes[:15]]
    return info


def extract_metric(run, key):
    if run is None:
        return None
    if key.startswith("mark:"):
        return run.get("marks_ms", {}).get(key[5:])
    if key.startswith("total:"):
        return run.get("total_marks_ms", {}).get(key[6:])
    if key.startswith("span:"):
        return run.get("span_totals_ms", {}).get(key[5:])
    v = run.get(key)
    if isinstance(v, bool):
        return 1.0 if v else 0.0
    return v


CORE_METRICS = [
    ("Pre-main (dyld + static init)", "pre_main_ms", " ms", 1),
    ("Own time → first frame commit", "mark:first_frame_commit", " ms", 1),
    ("Own time → first interactive (takes tap)", "mark:first_interactive", " ms", 1),
    ("Own time → first VSync", "mark:first_vsync", " ms", 1),
    ("Process start → first frame commit", "total:first_frame_commit", " ms", 1),
    ("Process start → first interactive", "total:first_interactive", " ms", 1),
    ("Now cards on frame 1 (rate)", "now_cards_on_frame1", "", 2),
    ("Now departures on frame 1 (rate)", "now_departures_on_frame1", "", 2),
    ("Now cards first shown", "mark:now_cards_first", " ms", 1),
    ("Now departures first shown", "mark:now_departures_first", " ms", 1),
    ("Now departures cached shown", "mark:now_departures_cached", " ms", 1),
    ("Now departures live shown", "mark:now_departures_live", " ms", 1),
    ("Main-thread blocks > 16 ms (first 3 s)", "mt_blocks_over_16ms", "", 1),
    ("Main-thread max block (first 3 s)", "mt_max_block_ms", " ms", 1),
    ("Main-thread total busy (first 3 s)", "mt_total_busy_3s_ms", " ms", 1),
    ("Map open → first frame commit", "map_open_commit_ms", " ms", 1),
    ("Map open frame 1 has content (rate)", "map_open_had_content_frame1", "", 2),
    ("Map open max main block (1.5 s)", "map_open_max_block_ms", " ms", 1),
    ("Map open → flat whole", "map_open_flat_whole_ms", " ms", 1),
    ("Map open → 3D seen", "map_open_3d_seen_ms", " ms", 1),
    ("Map open → 3D complete", "map_open_3d_whole_ms", " ms", 1),
    ("Process CPU at frame 1", "proc_cpu_first_frame_ms", " ms", 1),
    ("Process CPU at 3 s", "proc_cpu_3s_ms", " ms", 1),
    ("RSS at frame 1", "rss_first_frame_mb", " MB", 1),
    ("RSS at 3 s", "rss_3s_mb", " MB", 1),
]


def fmt_spread(vals, unit="", dec=1):
    if not vals:
        return "—"
    p10 = percentile(vals, 0.1)
    p90 = percentile(vals, 0.9)
    lo, hi = min(vals), max(vals)
    return f"{fmt(p10, '', dec)}–{fmt(p90, unit, dec)} ({fmt(lo, '', dec)}–{fmt(hi, unit, dec)})"


def emit_single_table(title, runs, lines):
    lines.append(f"### {title} (n={len(runs)})")
    lines.append("")
    lines.append("| Metric | Median | p10–p90 (min–max) |")
    lines.append("|---|---:|---:|")
    for label, key, unit, dec in CORE_METRICS:
        vals = [v for v in (extract_metric(r, key) for r in runs) if v is not None]
        if not vals:
            continue
        med = percentile(vals, 0.5)
        lines.append(f"| {label} | {fmt(med, unit, dec)} | {fmt_spread(vals, unit, dec)} |")
    lines.append("")


def emit_span_breakdown(title, runs, lines):
    span_vals = defaultdict(list)
    span_main = {}
    for r in runs:
        if not r:
            continue
        totals = r.get("span_totals_ms", {})
        for sp in r.get("spans", []):
            span_main[sp["name"]] = span_main.get(sp["name"], False) or bool(sp.get("main"))
        for k, v in totals.items():
            span_vals[k].append(v)
    rows = []
    for k, vals in span_vals.items():
        rows.append((percentile(vals, 0.5), percentile(vals, 0.9), k, span_main.get(k, False), len(vals)))
    rows.sort(reverse=True)
    lines.append(f"### {title}: Where the Time Goes (sorted by median)")
    lines.append("")
    lines.append("| Span | Thread | Median | p90 | Seen |")
    lines.append("|---|---|---:|---:|---:|")
    for med, p90, name, is_main, n in rows:
        if med is not None and med < 0.05 and p90 < 0.2:
            continue
        lines.append(f"| `{name}` | {'main' if is_main else 'bg'} | {fmt(med, ' ms', 2)} | {fmt(p90, ' ms', 2)} | {n}/{len(runs)} |")
    lines.append("")
    valid = [r for r in runs if r]
    if valid:
        valid.sort(key=lambda r: r.get("mt_max_block_ms", 0))
        rep = valid[len(valid) // 2]
        blocks = rep.get("mt_top_blocks", [])
        if blocks:
            lines.append(f"Top main-thread blocks in first 3 s (median run, max={rep.get('mt_max_block_ms', 0):.1f} ms):")
            lines.append("")
            lines.append("| At (+ms after frame 1) | Duration | Active/last tag |")
            lines.append("|---:|---:|---|")
            for b in blocks[:8]:
                lines.append(f"| +{b['at_ms']:.1f} ms | {b['dur_ms']:.1f} ms | `{b['tag']}` |")
            lines.append("")


def emit_ab_table(title, runs_a, runs_b, label_a, label_b, lines):
    lines.append(f"### {title} ({label_a} vs {label_b}, n={len(runs_a)}/{len(runs_b)})")
    lines.append("")
    lines.append(f"| Metric | {label_a} med | {label_a} p10–p90 (min–max) | {label_b} med | {label_b} p10–p90 (min–max) | Speedup / Δ |")
    lines.append("|---|---:|---:|---:|---:|---:|")
    for label, key, unit, dec in CORE_METRICS:
        va = [v for v in (extract_metric(r, key) for r in runs_a) if v is not None]
        vb = [v for v in (extract_metric(r, key) for r in runs_b) if v is not None]
        if not va and not vb:
            continue
        ma = percentile(va, 0.5)
        mb = percentile(vb, 0.5)
        sp = "—"
        if ma is not None and mb is not None and mb > 0.01 and ma > 0.01 and unit != "":
            sp = f"{ma / mb:.2f}×"
        elif ma is not None and mb is not None and unit == "":
            sp = f"{mb - ma:+.2f}"
        lines.append(f"| {label} | {fmt(ma, unit, dec)} | {fmt_spread(va, unit, dec)} | {fmt(mb, unit, dec)} | {fmt_spread(vb, unit, dec)} | {sp} |")
    lines.append("")


def emit_audit(title, audit, lines):
    lines.append(f"### Size & Pre-Main Audit: {title}")
    lines.append("")
    lines.append(f"- Bundle size: **{audit['app_mb']} MB** (executable `{audit['binary_mb']} MB`, embedded frameworks `{audit['frameworks_mb']} MB`)")
    lines.append(f"- Dynamic libraries: **{audit['dylib_count']}** total, non-system: `{audit['non_system_dylibs']}`")
    lines.append(f"- Static initializers (`__mod_init_func` entries): **{audit['mod_init_count']}**")
    lines.append("")
    lines.append("| Largest files in bundle | Size |")
    lines.append("|---|---:|")
    for f in audit["largest_files"][:12]:
        lines.append(f"| `{f['path']}` | {f['kb']:.1f} KB |")
    lines.append("")


def state_paths(state_dir, is_ab):
    os.makedirs(state_dir, exist_ok=True)
    if is_ab:
        return {
            "cache_a": os.path.join(state_dir, "warm-a"),
            "cache_b": os.path.join(state_dir, "warm-b"),
            "defs_a": os.path.join(state_dir, "warm-a.plist"),
            "defs_b": os.path.join(state_dir, "warm-b.plist"),
        }
    return {
        "cache": os.path.join(state_dir, "warm-caches"),
        "defs": os.path.join(state_dir, "warm-defaults.plist"),
    }


def run_ab_warm(sim, app_a, app_b, sp, rounds):
    warm_a, warm_b = [], []
    installed = None
    print(f"Running {rounds} alternating A/B Warm rounds (ABBA; 1 unmeasured warmup launch after each install)...", flush=True)
    for i in range(rounds):
        order = [("A", app_a, sp["cache_a"], sp["defs_a"], warm_a), ("B", app_b, sp["cache_b"], sp["defs_b"], warm_b)]
        if i % 2 == 1:
            order.reverse()
        for tag, path, cdir, dpath, bucket in order:
            need_install = installed != path
            r = run_once(sim, path, extra_args=["-santiago.start-bench-map"], install=need_install, warmup_after_install=need_install, cold=False, warm_cache_dir=cdir, warm_defaults_path=dpath)
            installed = path
            if r:
                bucket.append(r)
                print(f"  [warm r={i+1}/{rounds} {tag}] pre={r['pre_main_ms']:.1f}ms ff={r['marks_ms'].get('first_frame_commit', -1):.1f}ms inter={r['marks_ms'].get('first_interactive', -1):.1f}ms blk16={r['mt_blocks_over_16ms']} max={r['mt_max_block_ms']:.1f}ms map_c={r.get('map_open_had_content_frame1')} 3d={r.get('map_open_3d_seen_ms', -1)}/{r.get('map_open_3d_whole_ms', -1)}ms", flush=True)
    return warm_a, warm_b


def run_ab_cold(sim, app_a, app_b, sp, rounds):
    cold_a, cold_b = [], []
    print(f"Running {rounds} alternating A/B Cold rounds (ABAB; fresh install + wiped Caches/Application Support)...", flush=True)
    for i in range(rounds):
        order = [("A", app_a, sp["defs_a"], cold_a), ("B", app_b, sp["defs_b"], cold_b)]
        for tag, path, dpath, bucket in order:
            r = run_once(sim, path, extra_args=["-santiago.start-bench-map"], install=True, warmup_after_install=False, cold=True, warm_defaults_path=dpath)
            if r:
                bucket.append(r)
                print(f"  [cold r={i+1}/{rounds} {tag}] pre={r['pre_main_ms']:.1f}ms ff={r['marks_ms'].get('first_frame_commit', -1):.1f}ms inter={r['marks_ms'].get('first_interactive', -1):.1f}ms blk16={r['mt_blocks_over_16ms']} max={r['mt_max_block_ms']:.1f}ms 3d={r.get('map_open_3d_seen_ms', -1)}/{r.get('map_open_3d_whole_ms', -1)}ms", flush=True)
    return cold_a, cold_b


def run_ab_early_map(sim, app_a, app_b, sp, early_n):
    early_a, early_b = [], []
    installed = None
    print(f"Running {early_n} alternating A/B Early-Map-Tap (+150 ms) rounds...", flush=True)
    for i in range(early_n):
        order = [("A", app_a, sp["cache_a"], sp["defs_a"], early_a), ("B", app_b, sp["cache_b"], sp["defs_b"], early_b)]
        if i % 2 == 1:
            order.reverse()
        for tag, path, cdir, dpath, bucket in order:
            need_install = installed != path
            r = run_once(sim, path, extra_args=["-santiago.start-bench-map-early"], install=need_install, warmup_after_install=need_install, cold=False, warm_cache_dir=cdir, warm_defaults_path=dpath)
            installed = path
            if r:
                bucket.append(r)
                print(f"  [early-map r={i+1}/{early_n} {tag}] map_commit={r.get('map_open_commit_ms', -1)}ms content={r.get('map_open_had_content_frame1')} flat={r.get('map_open_flat_whole_ms', -1)}ms 3d={r.get('map_open_3d_seen_ms', -1)}/{r.get('map_open_3d_whole_ms', -1)}ms", flush=True)
    return early_a, early_b


def write_outputs(raw, lines, json_out, summary_path, report_out=""):
    if json_out:
        out_dir = os.path.dirname(os.path.abspath(json_out))
        if out_dir:
            os.makedirs(out_dir, exist_ok=True)
        with open(json_out, "w", encoding="utf-8") as f:
            json.dump(raw, f, indent=2)
    md = "\n".join(lines) + "\n"
    if report_out:
        out_dir = os.path.dirname(os.path.abspath(report_out))
        if out_dir:
            os.makedirs(out_dir, exist_ok=True)
        with open(report_out, "w", encoding="utf-8") as f:
            f.write(md)
    if summary_path:
        with open(summary_path, "a", encoding="utf-8") as f:
            f.write(md)
    print(md, flush=True)


def run_combine(args):
    merged = {"mode": "ab", "label_a": args.label_a, "label_b": args.label_b}
    for path in args.combine:
        if not os.path.exists(path):
            continue
        with open(path, "r", encoding="utf-8") as f:
            part = json.load(f)
        for k, v in part.items():
            if k == "phase":
                continue
            merged[k] = v
    label_a = merged.get("label_a", args.label_a)
    label_b = merged.get("label_b", args.label_b)
    lines = ["## Santiago Launch & Map-Open Benchmark (Release, iOS Simulator)", ""]
    if merged.get("mode") == "single":
        if merged.get("warm"):
            emit_single_table("Warm Start", merged["warm"], lines)
            emit_span_breakdown("Warm Start", merged["warm"], lines)
        if merged.get("cold"):
            emit_single_table("Cold Start", merged["cold"], lines)
            emit_span_breakdown("Cold Start", merged["cold"], lines)
        if merged.get("early_map"):
            emit_single_table("Warm Start + Early Map Tap (+150 ms)", merged["early_map"], lines)
        if merged.get("audit"):
            emit_audit(merged.get("label", "HEAD"), merged["audit"], lines)
    else:
        if merged.get("warm_a") or merged.get("warm_b"):
            emit_ab_table("Warm Start A/B", merged.get("warm_a", []), merged.get("warm_b", []), label_a, label_b, lines)
        if merged.get("cold_a") or merged.get("cold_b"):
            emit_ab_table("Cold Start A/B", merged.get("cold_a", []), merged.get("cold_b", []), label_a, label_b, lines)
        if merged.get("early_a") or merged.get("early_b"):
            emit_ab_table("Warm Early-Map-Tap (+150 ms) A/B", merged.get("early_a", []), merged.get("early_b", []), label_a, label_b, lines)
        if merged.get("warm_a"):
            emit_span_breakdown(f"Warm Start ({label_a})", merged["warm_a"], lines)
        if merged.get("cold_a"):
            emit_span_breakdown(f"Cold Start ({label_a})", merged["cold_a"], lines)
        if merged.get("warm_b"):
            emit_span_breakdown(f"Warm Start ({label_b})", merged["warm_b"], lines)
        if merged.get("cold_b"):
            emit_span_breakdown(f"Cold Start ({label_b})", merged["cold_b"], lines)
        if merged.get("audit_a"):
            emit_audit(label_a, merged["audit_a"], lines)
        if merged.get("audit_b"):
            emit_audit(label_b, merged["audit_b"], lines)
    write_outputs(merged, lines, args.json_out, args.summary, args.report_out)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim", default="", help="Booted simulator UDID (required except for --phase audit/combine)")
    ap.add_argument("--app", help="Single .app path to profile")
    ap.add_argument("--app-a", help="Baseline .app path for A/B")
    ap.add_argument("--app-b", help="Candidate .app path for A/B")
    ap.add_argument("--label-a", default="Base")
    ap.add_argument("--label-b", default="New")
    ap.add_argument("--rounds", type=int, default=10)
    ap.add_argument("--early-rounds", type=int, default=0, help="Early-Map-Tap rounds (default: min(5, rounds))")
    ap.add_argument("--phase", choices=["all", "seed", "warm", "cold", "early-map", "audit", "combine"], default="all")
    ap.add_argument("--state-dir", default="", help="Directory holding seeded warm caches/defaults across phases")
    ap.add_argument("--combine", nargs="*", default=[], help="Part JSON files to merge for --phase combine")
    ap.add_argument("--step", action="append", default=[], help="Optional extra progression step as label=/path/to/Santiago.app (3 warm + 3 cold)")
    ap.add_argument("--step-rounds", type=int, default=3)
    ap.add_argument("--summary", default="", help="Markdown summary path to append to (e.g. $GITHUB_STEP_SUMMARY)")
    ap.add_argument("--report-out", default="", help="Standalone Markdown report path to write")
    ap.add_argument("--json-out", default="bench-start-results.json")
    args = ap.parse_args()

    if args.phase == "combine":
        run_combine(args)
        return

    is_ab = bool(args.app_a and args.app_b)
    if not is_ab and not args.app:
        sys.exit("Pass either --app or both --app-a and --app-b")
    if args.phase != "audit" and not args.sim:
        sys.exit("--sim is required for this phase")

    early_n = args.early_rounds if args.early_rounds > 0 else min(5, args.rounds)
    state_dir = args.state_dir or tempfile.mkdtemp(prefix="santiago-start-bench-")
    sp = state_paths(state_dir, is_ab)

    if args.phase == "seed":
        if is_ab:
            print(f"Seeding warm state for {args.label_a}...", flush=True)
            seed_warm_state(args.sim, args.app_a, sp["cache_a"], sp["defs_a"])
            print(f"Seeding warm state for {args.label_b}...", flush=True)
            seed_warm_state(args.sim, args.app_b, sp["cache_b"], sp["defs_b"])
        else:
            print("Seeding warm state...", flush=True)
            seed_warm_state(args.sim, args.app, sp["cache"], sp["defs"])
        meta = {"phase": "seed", "mode": "ab" if is_ab else "single", "label_a": args.label_a, "label_b": args.label_b, "state_dir": state_dir}
        if args.json_out:
            with open(args.json_out, "w", encoding="utf-8") as f:
                json.dump(meta, f, indent=2)
        return

    if args.phase == "audit":
        lines = []
        if is_ab:
            audit_a = audit_bundle(args.app_a)
            audit_b = audit_bundle(args.app_b)
            raw = {"phase": "audit", "mode": "ab", "label_a": args.label_a, "label_b": args.label_b, "audit_a": audit_a, "audit_b": audit_b}
            emit_audit(args.label_a, audit_a, lines)
            emit_audit(args.label_b, audit_b, lines)
        else:
            audit = audit_bundle(args.app)
            raw = {"phase": "audit", "mode": "single", "label": os.path.basename(args.app), "audit": audit}
            emit_audit(os.path.basename(args.app), audit, lines)
        write_outputs(raw, lines, args.json_out, args.summary, args.report_out)
        return

    if args.phase in ("warm", "cold", "early-map"):
        lines = []
        if is_ab:
            if args.phase == "warm":
                wa, wb = run_ab_warm(args.sim, args.app_a, args.app_b, sp, args.rounds)
                raw = {"phase": "warm", "mode": "ab", "rounds": args.rounds, "label_a": args.label_a, "label_b": args.label_b, "warm_a": wa, "warm_b": wb}
                emit_ab_table("Warm Start A/B", wa, wb, args.label_a, args.label_b, lines)
                emit_span_breakdown(f"Warm Start ({args.label_a})", wa, lines)
                emit_span_breakdown(f"Warm Start ({args.label_b})", wb, lines)
            elif args.phase == "cold":
                ca, cb = run_ab_cold(args.sim, args.app_a, args.app_b, sp, args.rounds)
                raw = {"phase": "cold", "mode": "ab", "rounds": args.rounds, "label_a": args.label_a, "label_b": args.label_b, "cold_a": ca, "cold_b": cb}
                emit_ab_table("Cold Start A/B", ca, cb, args.label_a, args.label_b, lines)
                emit_span_breakdown(f"Cold Start ({args.label_a})", ca, lines)
                emit_span_breakdown(f"Cold Start ({args.label_b})", cb, lines)
            else:
                ea, eb = run_ab_early_map(args.sim, args.app_a, args.app_b, sp, early_n)
                raw = {"phase": "early-map", "mode": "ab", "early_rounds": early_n, "label_a": args.label_a, "label_b": args.label_b, "early_a": ea, "early_b": eb}
                emit_ab_table("Warm Early-Map-Tap (+150 ms) A/B", ea, eb, args.label_a, args.label_b, lines)
        else:
            if args.phase == "warm":
                runs = [r for _ in range(args.rounds) if (r := run_once(args.sim, args.app, extra_args=["-santiago.start-bench-map"], install=False, cold=False, warm_cache_dir=sp["cache"], warm_defaults_path=sp["defs"]))]
                raw = {"phase": "warm", "mode": "single", "rounds": args.rounds, "warm": runs}
                emit_single_table("Warm Start", runs, lines)
                emit_span_breakdown("Warm Start", runs, lines)
            elif args.phase == "cold":
                runs = [r for _ in range(args.rounds) if (r := run_once(args.sim, args.app, extra_args=["-santiago.start-bench-map"], install=False, cold=True, warm_defaults_path=sp["defs"]))]
                raw = {"phase": "cold", "mode": "single", "rounds": args.rounds, "cold": runs}
                emit_single_table("Cold Start", runs, lines)
                emit_span_breakdown("Cold Start", runs, lines)
            else:
                runs = [r for _ in range(early_n) if (r := run_once(args.sim, args.app, extra_args=["-santiago.start-bench-map-early"], install=False, cold=False, warm_cache_dir=sp["cache"], warm_defaults_path=sp["defs"]))]
                raw = {"phase": "early-map", "mode": "single", "early_rounds": early_n, "early_map": runs}
                emit_single_table("Warm Start + Early Map Tap (+150 ms)", runs, lines)
        write_outputs(raw, lines, args.json_out, args.summary, args.report_out)
        return

    # Full run (--phase all)
    lines = ["## Santiago Launch & Map-Open Benchmark (Release, iOS Simulator)", ""]
    raw = {"mode": "ab" if is_ab else "single", "rounds": args.rounds, "label_a": args.label_a, "label_b": args.label_b}

    if not is_ab:
        print("Seeding warm state...", flush=True)
        seed_warm_state(args.sim, args.app, sp["cache"], sp["defs"])

        warm_runs, cold_runs, early_map_runs = [], [], []
        print(f"Running {args.rounds} Warm starts...", flush=True)
        for i in range(args.rounds):
            r = run_once(args.sim, args.app, extra_args=["-santiago.start-bench-map"], install=False, cold=False, warm_cache_dir=sp["cache"], warm_defaults_path=sp["defs"])
            if r:
                warm_runs.append(r)
                print(f"  [warm {i+1}/{args.rounds}] pre={r['pre_main_ms']:.1f}ms ff={r['marks_ms'].get('first_frame_commit', -1):.1f}ms inter={r['marks_ms'].get('first_interactive', -1):.1f}ms blk16={r['mt_blocks_over_16ms']} max={r['mt_max_block_ms']:.1f}ms map={r.get('map_open_commit_ms', -1)}ms", flush=True)

        print(f"Running {args.rounds} Cold starts...", flush=True)
        for i in range(args.rounds):
            r = run_once(args.sim, args.app, extra_args=["-santiago.start-bench-map"], install=False, cold=True, warm_defaults_path=sp["defs"])
            if r:
                cold_runs.append(r)
                print(f"  [cold {i+1}/{args.rounds}] pre={r['pre_main_ms']:.1f}ms ff={r['marks_ms'].get('first_frame_commit', -1):.1f}ms inter={r['marks_ms'].get('first_interactive', -1):.1f}ms blk16={r['mt_blocks_over_16ms']} max={r['mt_max_block_ms']:.1f}ms map={r.get('map_open_commit_ms', -1)}ms", flush=True)

        print(f"Running {early_n} Warm Early-Map-Tap starts...", flush=True)
        for i in range(early_n):
            r = run_once(args.sim, args.app, extra_args=["-santiago.start-bench-map-early"], install=False, cold=False, warm_cache_dir=sp["cache"], warm_defaults_path=sp["defs"])
            if r:
                early_map_runs.append(r)

        audit = audit_bundle(args.app)
        raw.update({"warm": warm_runs, "cold": cold_runs, "early_map": early_map_runs, "audit": audit})
        emit_single_table("Warm Start", warm_runs, lines)
        emit_span_breakdown("Warm Start", warm_runs, lines)
        emit_single_table("Cold Start", cold_runs, lines)
        emit_span_breakdown("Cold Start", cold_runs, lines)
        if early_map_runs:
            emit_single_table("Warm Start + Early Map Tap (+150 ms)", early_map_runs, lines)
        emit_audit(os.path.basename(args.app), audit, lines)
    else:
        print(f"Seeding warm state for {args.label_a}...", flush=True)
        seed_warm_state(args.sim, args.app_a, sp["cache_a"], sp["defs_a"])
        print(f"Seeding warm state for {args.label_b}...", flush=True)
        seed_warm_state(args.sim, args.app_b, sp["cache_b"], sp["defs_b"])

        warm_a, warm_b = run_ab_warm(args.sim, args.app_a, args.app_b, sp, args.rounds)
        cold_a, cold_b = run_ab_cold(args.sim, args.app_a, args.app_b, sp, args.rounds)
        early_a, early_b = run_ab_early_map(args.sim, args.app_a, args.app_b, sp, early_n)
        audit_a = audit_bundle(args.app_a)
        audit_b = audit_bundle(args.app_b)
        raw.update({
            "warm_a": warm_a, "warm_b": warm_b,
            "cold_a": cold_a, "cold_b": cold_b,
            "early_a": early_a, "early_b": early_b,
            "audit_a": audit_a, "audit_b": audit_b,
        })
        emit_ab_table("Warm Start A/B", warm_a, warm_b, args.label_a, args.label_b, lines)
        emit_ab_table("Cold Start A/B", cold_a, cold_b, args.label_a, args.label_b, lines)
        if early_a or early_b:
            emit_ab_table("Warm Early-Map-Tap (+150 ms) A/B", early_a, early_b, args.label_a, args.label_b, lines)
        emit_span_breakdown(f"Warm Start ({args.label_a})", warm_a, lines)
        emit_span_breakdown(f"Cold Start ({args.label_a})", cold_a, lines)
        emit_span_breakdown(f"Warm Start ({args.label_b})", warm_b, lines)
        emit_span_breakdown(f"Cold Start ({args.label_b})", cold_b, lines)
        emit_audit(args.label_a, audit_a, lines)
        emit_audit(args.label_b, audit_b, lines)

    if args.step:
        step_results = []
        lines.append("### Step-by-Step Progression Across Commits")
        lines.append("")
        lines.append("| Step | Warm Own→FF (med) | Warm Inter (med) | Warm >16ms Blks | Warm Max Blk | Now Cards F1 | Now Deps F1 | Cold Own→FF (med) | Map Open Content F1 |")
        lines.append("|---|---:|---:|---:|---:|---:|---:|---:|---:|")
        if is_ab:
            def row_from(label, w, c):
                w_ff = percentile([x for x in (extract_metric(r, "mark:first_frame_commit") for r in w) if x is not None], 0.5)
                w_in = percentile([x for x in (extract_metric(r, "mark:first_interactive") for r in w) if x is not None], 0.5)
                w_b16 = percentile([x for x in (extract_metric(r, "mt_blocks_over_16ms") for r in w) if x is not None], 0.5)
                w_mb = percentile([x for x in (extract_metric(r, "mt_max_block_ms") for r in w) if x is not None], 0.5)
                w_nc = percentile([x for x in (extract_metric(r, "now_cards_on_frame1") for r in w) if x is not None], 0.5)
                w_nd = percentile([x for x in (extract_metric(r, "now_departures_on_frame1") for r in w) if x is not None], 0.5)
                c_ff = percentile([x for x in (extract_metric(r, "mark:first_frame_commit") for r in c) if x is not None], 0.5)
                m_c = percentile([x for x in (extract_metric(r, "map_open_had_content_frame1") for r in w) if x is not None], 0.5)
                return f"| {label} | {fmt(w_ff, ' ms')} | {fmt(w_in, ' ms')} | {fmt(w_b16, '', 1)} | {fmt(w_mb, ' ms')} | {fmt(w_nc, '', 2)} | {fmt(w_nd, '', 2)} | {fmt(c_ff, ' ms')} | {fmt(m_c, '', 2)} |"
            lines.append(row_from(args.label_a, warm_a, cold_a))
        for spec in args.step:
            if "=" not in spec:
                continue
            slabel, spath = spec.split("=", 1)
            scache = os.path.join(state_dir, f"step-{len(step_results)}")
            sdefs = os.path.join(state_dir, f"step-{len(step_results)}.plist")
            print(f"Benchmarking step {slabel}...", flush=True)
            seed_warm_state(args.sim, spath, scache, sdefs)
            sw, sc = [], []
            for _ in range(args.step_rounds):
                r = run_once(args.sim, spath, extra_args=["-santiago.start-bench-map"], install=False, cold=False, warm_cache_dir=scache, warm_defaults_path=sdefs)
                if r:
                    sw.append(r)
            for _ in range(args.step_rounds):
                r = run_once(args.sim, spath, extra_args=["-santiago.start-bench-map"], install=False, cold=True, warm_defaults_path=sdefs)
                if r:
                    sc.append(r)
            step_results.append({"label": slabel, "warm": sw, "cold": sc})
            w_ff = percentile([x for x in (extract_metric(r, "mark:first_frame_commit") for r in sw) if x is not None], 0.5)
            w_in = percentile([x for x in (extract_metric(r, "mark:first_interactive") for r in sw) if x is not None], 0.5)
            w_b16 = percentile([x for x in (extract_metric(r, "mt_blocks_over_16ms") for r in sw) if x is not None], 0.5)
            w_mb = percentile([x for x in (extract_metric(r, "mt_max_block_ms") for r in sw) if x is not None], 0.5)
            w_nc = percentile([x for x in (extract_metric(r, "now_cards_on_frame1") for r in sw) if x is not None], 0.5)
            w_nd = percentile([x for x in (extract_metric(r, "now_departures_on_frame1") for r in sw) if x is not None], 0.5)
            c_ff = percentile([x for x in (extract_metric(r, "mark:first_frame_commit") for r in sc) if x is not None], 0.5)
            m_c = percentile([x for x in (extract_metric(r, "map_open_had_content_frame1") for r in sw) if x is not None], 0.5)
            lines.append(f"| {slabel} | {fmt(w_ff, ' ms')} | {fmt(w_in, ' ms')} | {fmt(w_b16, '', 1)} | {fmt(w_mb, ' ms')} | {fmt(w_nc, '', 2)} | {fmt(w_nd, '', 2)} | {fmt(c_ff, ' ms')} | {fmt(m_c, '', 2)} |")
        if is_ab:
            lines.append(row_from(args.label_b, warm_b, cold_b))
        lines.append("")
        raw["steps"] = step_results

    write_outputs(raw, lines, args.json_out, args.summary, args.report_out)


if __name__ == "__main__":
    main()
