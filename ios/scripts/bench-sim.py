#!/usr/bin/env python3
"""
Runs alternating OLD vs NEW iOS Simulator benchmarks (start to first picture, page changes,
scroll frame times, memory, and bundle size) and emits medians + IQR/spread as Markdown.
"""
import argparse
import atexit
import os
import re
import shutil
import statistics
import subprocess
import sys
import time
from collections import defaultdict

BUNDLE_ID = "app.omniroute.santiago"


def sh(cmd, env=None, check=True):
    return subprocess.run(cmd, env=env, text=True, capture_output=True, check=check)


def acquire_sim_slot():
    """Acquires one of dev.sh's two shared simulator slots (sim-A or sim-B) and returns (slot_name, udid)."""
    locks = os.path.join(os.environ.get("TMPDIR", "/tmp"), "santiago-ios-locks")
    os.makedirs(locks, exist_ok=True)
    while True:
        for slot in ("A", "B"):
            slot_dir = os.path.join(locks, f"sim-{slot}")
            try:
                os.mkdir(slot_dir)
                with open(os.path.join(slot_dir, "pid"), "w") as f:
                    f.write(str(os.getpid()))
                atexit.register(lambda d=slot_dir: shutil.rmtree(d, ignore_errors=True))
                # Find or create simulator "Santiago <slot>"
                out = sh(["xcrun", "simctl", "list", "devices", "available"]).stdout
                m = re.search(rf"Santiago {slot} \(([0-9A-F-]{{36}})\)", out)
                if m:
                    udid = m.group(1)
                else:
                    udid = sh(["xcrun", "simctl", "create", f"Santiago {slot}",
                               "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro"]).stdout.strip()
                sh(["xcrun", "simctl", "boot", udid], check=False)
                sh(["xcrun", "simctl", "bootstatus", udid, "-b"], check=False)
                return slot, udid
            except FileExistsError:
                pid_file = os.path.join(slot_dir, "pid")
                try:
                    pid = int(open(pid_file).read().strip())
                    os.kill(pid, 0)
                except Exception:
                    shutil.rmtree(slot_dir, ignore_errors=True)
        time.sleep(2)


def app_data_dir(sim):
    return sh(["xcrun", "simctl", "get_app_container", sim, BUNDLE_ID, "data"]).stdout.strip()


def run_scene(sim, scene, use_old, clear_nearby_cache=False, timeout_s=45):
    sh(["xcrun", "simctl", "terminate", sim, BUNDLE_ID], check=False)
    data_dir = app_data_dir(sim)
    result_path = os.path.join(data_dir, "tmp", "perf-result.txt")
    if os.path.exists(result_path):
        os.remove(result_path)
    if clear_nearby_cache:
        cache_path = os.path.join(data_dir, "Library", "Caches", "nearby-departures.json")
        if os.path.exists(cache_path):
            os.remove(cache_path)

    env = os.environ.copy()
    env["SIMCTL_CHILD_SANTIAGO_SCENE"] = scene
    env["SIMCTL_CHILD_SANTIAGO_OLD_PATH"] = "1" if use_old else "0"
    args = [
        "xcrun", "simctl", "launch", sim, BUNDLE_ID,
        "-santiago.onboarded", "YES",
    ]
    if use_old:
        args += ["-santiago.perf.old", "YES"]
    else:
        args += ["-santiago.perf.old", "NO"]
    sh(args, env=env, check=True)

    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        if os.path.exists(result_path) and os.path.getsize(result_path) > 0:
            time.sleep(0.15)
            with open(result_path, "r", encoding="utf-8") as f:
                text = f.read()
            sh(["xcrun", "simctl", "terminate", sim, BUNDLE_ID], check=False)
            return text
        time.sleep(0.1)

    sh(["xcrun", "simctl", "terminate", sim, BUNDLE_ID], check=False)
    return ""


def parse_metrics(text):
    out = {}
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("SCENE="):
            continue
        parts = line.split()
        if len(parts) == 1 and "=" in parts[0]:
            k, v = parts[0].split("=", 1)
            try:
                out[k] = float(v)
            except ValueError:
                pass
            continue
        prefix = parts[0]
        if "=" in prefix:
            continue
        for tok in parts[1:]:
            if "=" not in tok:
                continue
            k, v = tok.split("=", 1)
            try:
                out[f"{prefix}.{k}"] = float(v)
            except ValueError:
                pass
    return out


def stats_summary(vals):
    if not vals:
        return None
    s = sorted(vals)
    med = statistics.median(s)
    if len(s) >= 4:
        q = statistics.quantiles(s, n=4)
        iqr = q[2] - q[0]
    else:
        iqr = s[-1] - s[0]
    return med, iqr, s[0], s[-1]


def fmt_stat(st, unit=""):
    if st is None:
        return "—"
    med, iqr, lo, hi = st
    u = f" {unit}" if unit else ""
    return f"{med:.2f}{u} (IQR {iqr:.2f}, {lo:.2f}–{hi:.2f})"


def fmt_ratio(old_st, new_st):
    if old_st is None or new_st is None:
        return "—"
    o, n = old_st[0], new_st[0]
    if n <= 0:
        return "—" if o <= 0 else "∞"
    if o <= 0:
        return "—"
    return f"**{o / n:.2f}×**"


def emit_table(title, rows, old_data, new_data, out_lines):
    out_lines.append(f"### {title}")
    out_lines.append("")
    out_lines.append("| Metric | OLD (median, IQR, min–max) | NEW (median, IQR, min–max) | Speedup |")
    out_lines.append("| --- | --- | --- | --- |")
    for label, key, unit in rows:
        o = stats_summary(old_data.get(key, []))
        n = stats_summary(new_data.get(key, []))
        if o is None and n is None:
            continue
        out_lines.append(f"| {label} | {fmt_stat(o, unit)} | {fmt_stat(n, unit)} | {fmt_ratio(o, n)} |")
    out_lines.append("")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim", default="", help="Simulator UDID; if omitted, acquires a dev.sh simulator slot")
    ap.add_argument("--app", required=True)
    ap.add_argument("--install", action="store_true", help="Install --app on the simulator before measuring")
    ap.add_argument("--rounds", type=int, default=10)
    ap.add_argument("--scenes", default="cold,warm,pages", help="Comma-separated: cold,warm,pages")
    ap.add_argument("--summary", default="")
    args = ap.parse_args()

    scenes = {s.strip() for s in args.scenes.split(",") if s.strip()}
    if args.sim:
        sim = args.sim
    else:
        slot, sim = acquire_sim_slot()
        print(f"Acquired simulator slot {slot} ({sim})", flush=True)

    if args.install:
        print(f"Installing {args.app}...", flush=True)
        sh(["xcrun", "simctl", "terminate", sim, BUNDLE_ID], check=False)
        sh(["xcrun", "simctl", "install", sim, args.app], check=True)
        sh(["xcrun", "simctl", "privacy", sim, "grant", "location", BUNDLE_ID], check=False)
        sh(["xcrun", "simctl", "privacy", sim, "grant", "motion", BUNDLE_ID], check=False)

    # Set simulator location to Bern HB so nearby stops & map start are realistic.
    sh(["xcrun", "simctl", "location", sim, "set", "46.9488,7.4391"], check=False)

    # Warm-up launch once (populates dyld shared cache & installs container).
    print("Warm-up launch...", flush=True)
    run_scene(sim, "perf-launch", use_old=False, clear_nearby_cache=True, timeout_s=30)

    # 1. Cold-cache launch (alternating OLD / NEW, reversing order each round to remove drift)
    cold_old, cold_new = defaultdict(list), defaultdict(list)
    if "cold" in scenes:
        print(f"Running {args.rounds} alternating rounds of cold launch...", flush=True)
        for r in range(args.rounds):
            order = [True, False] if r % 2 == 0 else [False, True]
            for is_old in order:
                txt = run_scene(sim, "perf-launch", use_old=is_old, clear_nearby_cache=True, timeout_s=25)
                m = parse_metrics(txt)
                target = cold_old if is_old else cold_new
                for k, v in m.items():
                    target[k].append(v)
                tag = "OLD" if is_old else "NEW"
                print(f"  [cold r={r+1}/{args.rounds} {tag}] first_frame={m.get('first_frame.wall_ms', -1):.1f}ms "
                      f"(proc={m.get('first_frame.proc_cpu_ms', -1):.1f}ms main={m.get('first_frame.cpu_ms', -1):.1f}ms "
                      f"inst={m.get('first_frame.inst_M', -1):.2f}M) live={m.get('usable_live.wall_ms', -1):.1f}ms "
                      f"rss={m.get('settled.rss_MB', -1):.1f}MB", flush=True)

    # 2. Warm-cache launch (seed cache once, then alternating rounds OLD vs NEW)
    warm_old, warm_new = defaultdict(list), defaultdict(list)
    if "warm" in scenes:
        print(f"Running {args.rounds} alternating rounds of warm-cache launch...", flush=True)
        run_scene(sim, "perf-launch", use_old=False, clear_nearby_cache=False, timeout_s=25)
        for r in range(args.rounds):
            order = [True, False] if r % 2 == 0 else [False, True]
            for is_old in order:
                txt = run_scene(sim, "perf-launch", use_old=is_old, clear_nearby_cache=False, timeout_s=25)
                m = parse_metrics(txt)
                target = warm_old if is_old else warm_new
                for k, v in m.items():
                    target[k].append(v)
                tag = "OLD" if is_old else "NEW"
                print(f"  [warm r={r+1}/{args.rounds} {tag}] first_frame={m.get('first_frame.wall_ms', -1):.1f}ms "
                      f"(proc={m.get('first_frame.proc_cpu_ms', -1):.1f}ms) cached={m.get('usable_cached.wall_ms', -1):.1f}ms "
                      f"live={m.get('usable_live.wall_ms', -1):.1f}ms",
                      flush=True)

    # 3. Page changes + scroll frames (alternating rounds OLD vs NEW)
    pages_old, pages_new = defaultdict(list), defaultdict(list)
    if "pages" in scenes:
        print(f"Running {args.rounds} alternating rounds of page changes & scroll...", flush=True)
        for r in range(args.rounds):
            order = [True, False] if r % 2 == 0 else [False, True]
            for is_old in order:
                txt = run_scene(sim, "perf-pages", use_old=is_old, clear_nearby_cache=False, timeout_s=45)
                m = parse_metrics(txt)
                target = pages_old if is_old else pages_new
                for k, v in m.items():
                    target[k].append(v)
                tag = "OLD" if is_old else "NEW"
                print(f"  [pages r={r+1}/{args.rounds} {tag}] search={m.get('search_type_5keys.wall_ms', -1):.1f}ms "
                      f"(proc={m.get('search_type_5keys.proc_cpu_ms', -1):.1f}ms) "
                      f"journeys_cold={m.get('page_journeys_cold_first.wall_ms', -1):.1f}ms "
                      f"events={m.get('page_events_open.wall_ms', -1):.1f}ms "
                      f"j_late={m.get('journeys_scroll_journeys.late', -1):.0f}", flush=True)

    # Bundle & data size
    def dir_bytes(path):
        total = 0
        for root, _, files in os.walk(path):
            for fn in files:
                p = os.path.join(root, fn)
                if not os.path.islink(p):
                    total += os.path.getsize(p)
        return total

    app_mb = dir_bytes(args.app) / (1024 * 1024)
    data_files = []
    for root, _, files in os.walk(args.app):
        for fn in files:
            if fn.endswith((".json", ".bin", ".txt", ".mlmodelc")):
                p = os.path.join(root, fn)
                if not os.path.islink(p):
                    data_files.append((os.path.getsize(p), os.path.relpath(p, args.app)))
    data_files.sort(reverse=True)

    lines = [
        f"## Simulator A/B Benchmark ({args.rounds} alternating rounds, OLD vs NEW in one build)",
        "",
    ]

    launch_rows = [
        ("init_end (clock)", "init_end.wall_ms", "ms"),
        ("init_end (app CPU)", "init_end.proc_cpu_ms", "ms"),
        ("init_end (main CPU)", "init_end.cpu_ms", "ms"),
        ("init_end (inst)", "init_end.inst_M", "M"),
        ("home_appear (clock)", "home_appear.wall_ms", "ms"),
        ("home_appear (app CPU)", "home_appear.proc_cpu_ms", "ms"),
        ("home_appear (inst)", "home_appear.inst_M", "M"),
        ("first_frame (clock)", "first_frame.wall_ms", "ms"),
        ("first_frame (app CPU)", "first_frame.proc_cpu_ms", "ms"),
        ("first_frame (main CPU)", "first_frame.cpu_ms", "ms"),
        ("first_frame (inst)", "first_frame.inst_M", "M"),
        ("usable_cached (clock)", "usable_cached.wall_ms", "ms"),
        ("usable_cached (app CPU)", "usable_cached.proc_cpu_ms", "ms"),
        ("usable_live (clock)", "usable_live.wall_ms", "ms"),
        ("usable_live (app CPU)", "usable_live.proc_cpu_ms", "ms"),
        ("usable_live (inst)", "usable_live.inst_M", "M"),
        ("map_ready (clock)", "map_ready.wall_ms", "ms"),
        ("map_ready (app CPU)", "map_ready.proc_cpu_ms", "ms"),
        ("settled RSS", "settled.rss_MB", "MB"),
    ]
    if "cold" in scenes:
        emit_table("Cold-cache Launch (start → first picture → live)", launch_rows, cold_old, cold_new, lines)
    if "warm" in scenes:
        emit_table("Warm-cache Launch (stored nearby departures → live)", launch_rows, warm_old, warm_new, lines)

    page_rows = [
        ("Home → Search open (clock)", "page_search_open.wall_ms", "ms"),
        ("Home → Search open (app CPU)", "page_search_open.proc_cpu_ms", "ms"),
        ("Home → Search open (inst)", "page_search_open.inst_M", "M"),
        ("Search 5 keystrokes (clock)", "search_type_5keys.wall_ms", "ms"),
        ("Search 5 keystrokes (app CPU)", "search_type_5keys.proc_cpu_ms", "ms"),
        ("Search 5 keystrokes (inst)", "search_type_5keys.inst_M", "M"),
        ("Home → Journeys cold first (clock)", "page_journeys_cold_first.wall_ms", "ms"),
        ("Home → Journeys cold first (app CPU)", "page_journeys_cold_first.proc_cpu_ms", "ms"),
        ("Home → Journeys cold loaded (app CPU)", "page_journeys_cold_loaded.proc_cpu_ms", "ms"),
        ("Home → Journeys cold loaded (inst)", "page_journeys_cold_loaded.inst_M", "M"),
        ("Home → Journeys repeat first (clock)", "page_journeys_repeat_first.wall_ms", "ms"),
        ("Home → Journeys repeat first (app CPU)", "page_journeys_repeat_first.proc_cpu_ms", "ms"),
        ("Journeys → Detail (clock)", "page_journey_detail.wall_ms", "ms"),
        ("Journeys → Detail (app CPU)", "page_journey_detail.proc_cpu_ms", "ms"),
        ("Journeys → Detail (inst)", "page_journey_detail.inst_M", "M"),
        ("Home → Board open (clock)", "page_board_open.wall_ms", "ms"),
        ("Home → Board open (app CPU)", "page_board_open.proc_cpu_ms", "ms"),
        ("Home → Board open (inst)", "page_board_open.inst_M", "M"),
        ("Home → Events open (clock)", "page_events_open.wall_ms", "ms"),
        ("Home → Events open (app CPU)", "page_events_open.proc_cpu_ms", "ms"),
        ("Home → Events open (inst)", "page_events_open.inst_M", "M"),
        ("Scroll Journeys late frames", "journeys_scroll_journeys.late", ""),
        ("Scroll Journeys p95 dt", "journeys_dt_ms.p95", "ms"),
        ("Scroll Journeys p95 busy", "journeys_busy_ms.p95", "ms"),
        ("Scroll Journeys p95 app CPU", "journeys_proc_cpu_ms.p95", "ms"),
        ("Scroll Journeys p95 inst/frame", "journeys_inst_M.p95", "M"),
        ("Scroll Board late frames", "board_scroll_board.late", ""),
        ("Scroll Board p95 dt", "board_dt_ms.p95", "ms"),
        ("Scroll Board p95 busy", "board_busy_ms.p95", "ms"),
        ("Scroll Board p95 app CPU", "board_proc_cpu_ms.p95", "ms"),
        ("Scroll Board p95 inst/frame", "board_inst_M.p95", "M"),
        ("Scroll Events late frames", "events_scroll_events.late", ""),
        ("Scroll Events p95 dt", "events_dt_ms.p95", "ms"),
        ("Scroll Events p95 busy", "events_busy_ms.p95", "ms"),
        ("Scroll Events p95 app CPU", "events_proc_cpu_ms.p95", "ms"),
        ("Scroll Events p95 inst/frame", "events_inst_M.p95", "M"),
        ("Final RSS", "final_rss_MB", "MB"),
    ]
    if "pages" in scenes:
        emit_table("Page Changes & Scrolling", page_rows, pages_old, pages_new, lines)

    lines.append("### App Bundle & Data Size")
    lines.append("")
    lines.append(f"- `Santiago.app` (Debug Simulator arm64): **{app_mb:.2f} MB**")
    for sz, rel in data_files[:15]:
        lines.append(f"- `{rel}`: {sz / 1024:.1f} KB")
    lines.append("")

    md = "\n".join(lines)
    print(md, flush=True)
    if args.summary:
        with open(args.summary, "a", encoding="utf-8") as f:
            f.write(md + "\n")


if __name__ == "__main__":
    main()
