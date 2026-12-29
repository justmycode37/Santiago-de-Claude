"""Repeatable emulator benchmark runner for Santiago Android.

Runs 9 scenarios (or a named subset) under the shared heavy.py lock (held per scenario,
not for the whole suite), analyzes traces offline, prints one summary table, and writes JSON
under apps/android/build/perf-opt/results/<label>/.

Also supports A/B mode (--ab-apk-a / --ab-apk-b) that alternates APKs (A, B, A, B) on the
same emulator for named scenarios so time-of-day live-vehicle drift is balanced.
"""

import argparse
import datetime as dt
import json
import os
import subprocess
import sys
import time
from typing import Any, Optional

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

from common import (
    DEFAULT_RESULTS_DIR,
    DEFAULT_SERIAL,
    HEAVY_PY,
    PKG,
    Adb,
    AgentDevice,
    HostGpuSampler,
    perfetto_config,
)

ALL_SCENARIOS = [
    "rest-vehicles",
    "rest-tilted",
    "rest-quiet",
    "search-open-back",
    "bar-settings",
    "bar-layers",
    "map-pan",
    "settings-scroll",
    "background",
    "cold-start",
]


def _bar_centers(snap: dict[str, Any]) -> dict[str, tuple[int, int]]:
    out: dict[str, tuple[int, int]] = {}
    for name in ("Satellite", "Maps", "Settings"):
        n = AgentDevice.find_node(snap, name, exact=True)
        if n:
            out[name] = AgentDevice.center(n)
    vp = snap.get("data", {}).get("viewport", {"width": 1080, "height": 2400})
    w, h = vp["width"], vp["height"]
    out.setdefault("Satellite", (int(w * 0.25), int(h * 0.93)))
    out.setdefault("Maps", (int(w * 0.50), int(h * 0.93)))
    out.setdefault("Settings", (int(w * 0.75), int(h * 0.93)))
    return out


def _search_center(snap: dict[str, Any]) -> tuple[int, int]:
    n = AgentDevice.find_node(snap, "Search places")
    if n:
        return AgentDevice.center(AgentDevice.parent_or_self(snap, n))
    vp = snap.get("data", {}).get("viewport", {"width": 1080, "height": 2400})
    return int(vp["width"] * 0.50), int(vp["height"] * 0.095)


def _proc_delta(before: Optional[dict[str, Any]], after: Optional[dict[str, Any]], wall_s: float) -> dict[str, Any]:
    if not before or not after or before["pid"] != after["pid"] or wall_s <= 0:
        return {}
    # Android USER_HZ is 100 (10 ms per tick)
    dticks = (after["utime"] + after["stime"]) - (before["utime"] + before["stime"])
    cpu_ms = max(0, dticks) * 10.0
    thr_ms_s: dict[str, float] = {}
    for tid, a_info in after.get("threads", {}).items():
        b_info = before.get("threads", {}).get(tid, {"utime": 0, "stime": 0})
        t_ticks = (a_info["utime"] + a_info["stime"]) - (b_info["utime"] + b_info["stime"])
        if t_ticks > 0:
            nm = a_info["name"]
            thr_ms_s[nm] = round(thr_ms_s.get(nm, 0.0) + (t_ticks * 10.0) / wall_s, 2)
    return {
        "cpu_ms": round(cpu_ms, 1),
        "cpu_ms_s": round(cpu_ms / wall_s, 1),
        "threads_ms_s": dict(sorted(thr_ms_s.items(), key=lambda kv: kv[1], reverse=True)[:10]),
    }


def _run_one_repeat(
    scenario: str,
    repeat_idx: int,
    adb: Adb,
    ad: AgentDevice,
    out_dir: str,
    glass_on: bool,
    uid: Optional[int],
) -> tuple[str, str]:
    """Capture one repeat of one scenario; returns (trace_path, sidecar_path)."""
    traces_dir = os.path.join(out_dir, "traces")
    os.makedirs(traces_dir, exist_ok=True)
    stem = f"{scenario}-r{repeat_idx}"
    trace_local = os.path.join(traces_dir, f"{stem}.pftrace")
    sidecar_local = os.path.join(traces_dir, f"{stem}.sidecar.json")
    remote_trace = f"/data/misc/perfetto-traces/santiago-bench-{stem}.pftrace"

    # Determine trace duration and prep
    snap = ad.snapshot() if scenario != "cold-start" else {}
    vp = (
        snap.get("data", {}).get("viewport", {"width": 1080, "height": 2400})
        if snap
        else {"width": 1080, "height": 2400}
    )
    w, h = int(vp["width"]), int(vp["height"])

    if scenario in ("rest-vehicles", "rest-tilted"):
        dur_ms = 10000
        mode = "full"
    elif scenario == "rest-quiet":
        dur_ms = 10000
        mode = "full"
    elif scenario == "search-open-back":
        dur_ms = 15000
        mode = "full"
    elif scenario == "bar-settings":
        dur_ms = 12000
        mode = "full"
    elif scenario == "bar-layers":
        dur_ms = 12000
        mode = "full"
    elif scenario == "map-pan":
        dur_ms = 12000
        mode = "full"
    elif scenario == "settings-scroll":
        dur_ms = 11000
        mode = "full"
    elif scenario == "background":
        dur_ms = 30000
        mode = "background"
    elif scenario == "cold-start":
        dur_ms = 9000
        mode = "full"
    else:
        raise ValueError(f"Unknown scenario: {scenario}")

    # Pre-scenario screen positioning
    if scenario == "settings-scroll":
        snap = ad.open_settings()
        time.sleep(0.5)
    elif scenario == "cold-start":
        adb.force_stop()
        time.sleep(1.5)
    else:
        snap = ad.ensure_on_map()

    bars = _bar_centers(snap) if snap else {}
    search_pt = _search_center(snap) if snap else (int(w * 0.5), int(h * 0.095))

    if scenario == "background":
        ad.home()
        time.sleep(1.5)

    # Pre-measurements
    pid_before = adb.pidof()
    proc_before = adb.read_proc_cpu_ticks(pid_before) if pid_before else None
    net_before = adb.read_netstats_uid(uid)
    alarms_before = adb.read_alarm_wakeups() if scenario == "background" else 0

    gpu = HostGpuSampler(interval_s=0.25)
    cfg = perfetto_config(dur_ms, mode=mode)
    t_wall0 = time.monotonic()
    gpu.start()
    p_perf = adb.start_perfetto(cfg, remote_trace)

    try:
        if scenario in ("rest-vehicles", "rest-tilted", "rest-quiet"):
            time.sleep(dur_ms / 1000.0 + 0.5)
        elif scenario == "search-open-back":
            time.sleep(1.0)
            sx, sy = search_pt
            for _ in range(5):
                ad.press_xy(sx, sy, settle=False)
                time.sleep(1.25)
                ad.back(settle=False)
                time.sleep(1.25)
        elif scenario == "bar-settings":
            time.sleep(1.0)
            mx, my = bars["Maps"]
            sx, sy = bars["Settings"]
            dx = sx - mx
            # Slow (~900 ms) Maps -> Settings and back
            ad.pan(mx, my, dx, 0, 900)
            time.sleep(1.2)
            ad.pan(sx, sy, -dx, 0, 900)
            time.sleep(1.2)
            # Flick Maps -> Settings and back
            ad.swipe(mx, my, sx, sy, no_stab=True)
            time.sleep(1.3)
            ad.swipe(sx, sy, mx, my, no_stab=True)
            time.sleep(1.0)
        elif scenario == "bar-layers":
            time.sleep(1.0)
            mx, my = bars["Maps"]
            for _ in range(3):
                ad.pan(mx, my, 0, -550, 550)
                time.sleep(1.2)
                ad.back(settle=False)
                time.sleep(1.1)
        elif scenario == "map-pan":
            time.sleep(1.0)
            cx = int(w * 0.5)
            y1 = int(h * 0.62)
            y2 = int(h * 0.32)
            dy = y2 - y1
            # Slow 3.5 s pan there and 3.5 s pan back
            ad.pan(cx, y1, 0, dy, 3500)
            time.sleep(0.6)
            ad.pan(cx, y2, 0, -dy, 3500)
            time.sleep(0.6)
        elif scenario == "settings-scroll":
            time.sleep(0.8)
            cx = int(w * 0.5)
            for _ in range(3):
                ad.pan(cx, int(h * 0.72), 0, -int(h * 0.42), 700)
                time.sleep(0.35)
                ad.pan(cx, int(h * 0.30), 0, int(h * 0.42), 700)
                time.sleep(0.35)
        elif scenario == "background":
            time.sleep(dur_ms / 1000.0 + 0.5)
        elif scenario == "cold-start":
            time.sleep(0.8)
            ad.open(PKG, relaunch=False)
            time.sleep(6.5)

        p_perf.wait(timeout=dur_ms / 1000.0 + 30.0)
    finally:
        gpu_summary = gpu.stop()
        t_wall = time.monotonic() - t_wall0
        if p_perf.poll() is None:
            p_perf.kill()

    # Post-measurements
    pid_after = adb.pidof()
    proc_after = adb.read_proc_cpu_ticks(pid_after) if pid_after else None
    net_after = adb.read_netstats_uid(uid)
    alarms_after = adb.read_alarm_wakeups() if scenario == "background" else 0

    adb.pull_and_remove(remote_trace, trace_local)

    # Restore app foreground after background / settings-scroll
    if scenario == "background":
        ad.open(PKG, relaunch=False)
        time.sleep(1.0)
    elif scenario == "settings-scroll":
        ad.ensure_on_map()

    sidecar = {
        "scenario": scenario,
        "repeat": repeat_idx,
        "glass": "on" if glass_on else "off",
        "timestamp": dt.datetime.now().isoformat(timespec="seconds"),
        "wall_s": round(t_wall, 2),
        "host_gpu": gpu_summary,
        "net_delta": {
            "rx_bytes": max(0, net_after["rx_bytes"] - net_before["rx_bytes"]),
            "tx_bytes": max(0, net_after["tx_bytes"] - net_before["tx_bytes"]),
        },
        "proc_delta": _proc_delta(proc_before, proc_after, t_wall),
        "alarm_wakeups_delta": max(0, alarms_after - alarms_before),
        "glass_logcat_tail": adb.recent_glass_logcat(15),
    }
    with open(sidecar_local, "w", encoding="utf-8") as fh:
        json.dump(sidecar, fh, indent=2)
    return trace_local, sidecar_local


def capture_scenario_under_lock(
    scenario: str,
    repeats: int,
    repeat_indices: Optional[list[int]],
    adb: Adb,
    ad: AgentDevice,
    out_dir: str,
    glass_on: bool,
    prepare_map: bool = True,
) -> list[tuple[str, str]]:
    """Capture repeats of one scenario (called while holding heavy.py lock)."""
    pkg = adb.package_info()
    uid = pkg.get("uid")

    if prepare_map or scenario == "rest-tilted":
        ad.open(PKG, relaunch=False)
        time.sleep(2.0)
        want_vehicles = scenario != "rest-quiet"
        ad.configure_app(
            glass=glass_on,
            bottom_bar=True,
            live_vehicles=want_vehicles,
            ensure_3d=(scenario == "rest-tilted"),
        )
        if scenario in ("rest-vehicles", "rest-tilted", "map-pan", "search-open-back", "bar-settings", "bar-layers"):
            ad.position_zurich_hb(adb, zoom_in=True)
            time.sleep(3.5)
        elif scenario == "rest-quiet":
            time.sleep(3.0)
    else:
        if scenario == "rest-quiet":
            ad.set_live_vehicles_via_layers(False)
            time.sleep(2.5)
        elif scenario != "cold-start":
            ad.ensure_on_map()

    if scenario == "rest-tilted":
        ad.ensure_tilted_map()
        # Wait ~8 s after tilt settles so 3D buildings and stations finish loading
        time.sleep(8.5)
        ad.screenshot(os.path.join(out_dir, "traces", "rest-tilted-check.png"))

    indices = repeat_indices or list(range(1, repeats + 1))
    captured: list[tuple[str, str]] = []
    try:
        for idx in indices:
            print(f"  [capture] {scenario} repeat {idx} ...", flush=True)
            pair = _run_one_repeat(scenario, idx, adb, ad, out_dir, glass_on, uid)
            captured.append(pair)
            time.sleep(1.5)
    finally:
        # Always reset back to flat 2D via compass button after rest-tilted
        if scenario == "rest-tilted":
            ad.ensure_flat_map()
        # Restore Live vehicles after rest-quiet
        if scenario == "rest-quiet":
            ad.set_live_vehicles_via_layers(True)
            time.sleep(1.5)
    return captured


def _run_under_heavy_lock(cmd: list[str], who: str = "bench") -> None:
    if not os.path.isfile(HEAVY_PY):
        subprocess.run(cmd, check=True)
        return
    lock_cmd = [sys.executable, HEAVY_PY, who, "--dir", HERE, "--"] + cmd
    cp = subprocess.run(lock_cmd)
    if cp.returncode != 0:
        raise RuntimeError(f"Locked capture failed with exit code {cp.returncode}")


def analyze_scenario_files(out_dir: str, scenario: str, hz: float = 60.0) -> dict[str, Any]:
    from analyze import aggregate_runs, analyze_trace

    traces_dir = os.path.join(out_dir, "traces")
    runs: list[dict[str, Any]] = []
    r_idx = 1
    while True:
        stem = f"{scenario}-r{r_idx}"
        tp = os.path.join(traces_dir, f"{stem}.pftrace")
        sp = os.path.join(traces_dir, f"{stem}.sidecar.json")
        if not os.path.isfile(tp):
            break
        sc = json.load(open(sp, encoding="utf-8")) if os.path.isfile(sp) else {}
        runs.append(analyze_trace(tp, scenario=scenario, sidecar=sc, hz=hz))
        r_idx += 1
    agg = aggregate_runs(runs)
    return {"scenario": scenario, "summary": agg, "runs": runs}


def fmt_cell(m: dict[str, Any], key: str, digits: int = 1) -> str:
    v = m.get(key)
    if not v:
        return "-"
    val = v["median"]
    if digits == 0:
        return f"{val:.0f}"
    return f"{val:.{digits}f}"


def format_summary_table(label: str, data: dict[str, Any]) -> str:
    lines = [
        f"=== Santiago Benchmark: {label} (apk={data.get('apk_version')}, glass={data.get('glass')}, repeats={data.get('repeats')}) ===",
        "Note: host_gpu% is a rough host nvidia-smi sample, NOT guest GPU time.",
        "",
    ]
    headers = [
        ("scenario", 17),
        ("app_ms/s", 8),
        ("main", 6),
        ("RT", 6),
        ("GL", 6),
        ("other", 6),
        ("SF", 6),
        ("guest", 7),
        ("mapFPS", 6),
        ("uiFPS", 6),
        ("jank", 5),
        ("t_p50/p95", 11),
        ("ms/mF", 6),
        ("GC", 4),
        ("netKB", 7),
        ("hostGPU%", 8),
        ("extra", 22),
    ]
    hdr = " | ".join(h.ljust(w) for h, w in headers)
    sep = "-+-".join("-" * w for _, w in headers)
    lines.append(hdr)
    lines.append(sep)
    for sc_name, sc in data.get("scenarios", {}).items():
        m = sc.get("summary", {}).get("metrics", {})
        # Touch p50/p95 (prefer map during map-pan, UI during UI scenarios)
        if m.get("touch_map_iv_p50_ms") and sc_name in ("map-pan",):
            tp = f"{fmt_cell(m, 'touch_map_iv_p50_ms')}/{fmt_cell(m, 'touch_map_iv_p95_ms')}"
        elif m.get("touch_ui_iv_p50_ms"):
            tp = f"{fmt_cell(m, 'touch_ui_iv_p50_ms')}/{fmt_cell(m, 'touch_ui_iv_p95_ms')}"
        elif m.get("touch_map_iv_p50_ms"):
            tp = f"{fmt_cell(m, 'touch_map_iv_p50_ms')}/{fmt_cell(m, 'touch_map_iv_p95_ms')}"
        else:
            tp = "-"
        rx = (m.get("net_rx_bytes") or {}).get("median") or 0
        tx = (m.get("net_tx_bytes") or {}).get("median") or 0
        net_kb = f"{(rx + tx) / 1024.0:.1f}"
        extra = ""
        if sc_name == "cold-start":
            extra = f"1stMap={fmt_cell(m, 'first_map_frame_ms', 0)}ms 5s={fmt_cell(m, 'first_5s_cpu_ms', 0)}ms"
        elif sc_name == "background":
            extra = f"wk={fmt_cell(m, 'bg_waking_events', 0)} sw={fmt_cell(m, 'bg_sched_switches', 0)}"
        elif sc_name in ("rest-vehicles", "rest-tilted", "rest-quiet"):
            extra = f"mapF={fmt_cell(m, 'map_frames', 0)} gls={fmt_cell(m, 'glass_slices', 0)}"
        else:
            extra = f"mapF={fmt_cell(m, 'map_frames', 0)} gls={fmt_cell(m, 'glass_slices', 0)}"

        vals = [
            sc_name,
            fmt_cell(m, "app_cpu_ms_s"),
            fmt_cell(m, "main_cpu_ms_s"),
            fmt_cell(m, "rt_cpu_ms_s"),
            fmt_cell(m, "gl_cpu_ms_s"),
            fmt_cell(m, "other_cpu_ms_s"),
            fmt_cell(m, "sf_cpu_ms_s"),
            fmt_cell(m, "guest_cpu_ms_s"),
            fmt_cell(m, "map_fps"),
            fmt_cell(m, "ui_fps"),
            fmt_cell(m, "late_ui_frames", 0),
            tp,
            fmt_cell(m, "cpu_ms_per_map_frame"),
            fmt_cell(m, "gc_count", 0),
            net_kb,
            fmt_cell(m, "host_gpu_rough_pct"),
            extra,
        ]
        lines.append(" | ".join(str(v).ljust(w) for v, (_, w) in zip(vals, headers)))
    return "\n".join(lines)


def write_results(out_dir: str, label: str, meta: dict[str, Any], scenario_results: dict[str, Any]) -> dict[str, Any]:
    data = {
        "label": label,
        "generated": dt.datetime.now().isoformat(timespec="seconds"),
        **meta,
        "scenarios": scenario_results,
    }
    os.makedirs(out_dir, exist_ok=True)
    with open(os.path.join(out_dir, "summary.json"), "w", encoding="utf-8") as fh:
        json.dump(data, fh, indent=2)
    table = format_summary_table(label, data)
    with open(os.path.join(out_dir, "summary.txt"), "w", encoding="utf-8") as fh:
        fh.write(table + "\n")
    return data


def run_ab_mode(args: argparse.Namespace, scenarios: list[str]) -> None:
    """Alternate A, B, A, B across repeats on the same emulator for named scenarios."""
    dir_a = os.path.join(args.results_dir, args.label_a)
    dir_b = os.path.join(args.results_dir, args.label_b)
    os.makedirs(dir_a, exist_ok=True)
    os.makedirs(dir_b, exist_ok=True)

    adb = Adb(serial=args.serial, adb_path=args.adb)
    hz = adb.read_display_hz()

    for r in range(1, args.repeat + 1):
        order = [("A", args.ab_apk_a, dir_a, args.label_a), ("B", args.ab_apk_b, dir_b, args.label_b)]
        if r % 2 == 0:
            order.reverse()  # ABBA alternation
        for tag, apk, odir, lbl in order:
            print(f"\n=== A/B round {r}/{args.repeat} condition {tag} ({lbl}) ===", flush=True)
            for idx_s, sc in enumerate(scenarios):
                cmd = [
                    sys.executable,
                    os.path.abspath(__file__),
                    "--no-lock",
                    "--capture-only",
                    "--label",
                    lbl,
                    "--results-dir",
                    args.results_dir,
                    "--glass",
                    args.glass,
                    "--only",
                    sc,
                    "--repeat-index",
                    str(r),
                    "--serial",
                    args.serial,
                    "--agent-device",
                    args.agent_device,
                ]
                if idx_s == 0:
                    cmd += ["--apk", apk, "--prepare-map"]
                if args.adb:
                    cmd += ["--adb", args.adb]
                _run_under_heavy_lock(cmd, who=args.lock_name)

    # Offline analysis outside lock
    for lbl, odir, apk in ((args.label_a, dir_a, args.ab_apk_a), (args.label_b, dir_b, args.ab_apk_b)):
        sc_res = {sc: analyze_scenario_files(odir, sc, hz=hz) for sc in scenarios}
        meta = {
            "apk_path": apk,
            "apk_version": os.path.basename(apk),
            "glass": args.glass,
            "repeats": args.repeat,
            "serial": args.serial,
            "ab_mode": True,
        }
        data = write_results(odir, lbl, meta, sc_res)
        print("\n" + format_summary_table(lbl, data), flush=True)

    from compare import compare_dirs

    print("\n" + compare_dirs(dir_a, dir_b, only=scenarios), flush=True)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--apk", help="APK path to install first via adb install -r")
    ap.add_argument("--label", help="Result label (writes to <results-dir>/<label>/)")
    ap.add_argument("--glass", choices=["on", "off"], default="on")
    ap.add_argument("--only", help="Comma-separated scenario names (default: all 9)")
    ap.add_argument("--repeat", type=int, default=3, help="Repeats per scenario (default: 3)")
    ap.add_argument("--serial", default=DEFAULT_SERIAL, help=f"Emulator serial (default: {DEFAULT_SERIAL})")
    ap.add_argument(
        "--agent-device", default=os.environ.get("SANTIAGO_AGENT_DEVICE"), help="Bound agent-device.cmd path"
    )
    ap.add_argument("--adb", help="Path to adb.exe")
    ap.add_argument("--results-dir", default=DEFAULT_RESULTS_DIR)
    ap.add_argument("--lock-name", default="bench")
    ap.add_argument(
        "--reanalyze-only",
        action="store_true",
        help="Re-run offline analysis on existing traces in <results-dir>/<label>/",
    )
    # A/B mode
    ap.add_argument("--ab-apk-a", help="A/B mode: APK A path")
    ap.add_argument("--ab-apk-b", help="A/B mode: APK B path")
    ap.add_argument("--label-a", default="ab-A")
    ap.add_argument("--label-b", default="ab-B")
    # Internal flags used by per-scenario locked child invocation
    ap.add_argument("--no-lock", action="store_true", help=argparse.SUPPRESS)
    ap.add_argument("--capture-only", action="store_true", help=argparse.SUPPRESS)
    ap.add_argument("--prepare-map", action="store_true", help=argparse.SUPPRESS)
    ap.add_argument("--repeat-index", type=int, help=argparse.SUPPRESS)
    args = ap.parse_args()
    # The locked child processes run in another folder.
    for name in ("apk", "ab_apk_a", "ab_apk_b", "results_dir"):
        if getattr(args, name):
            setattr(args, name, os.path.abspath(getattr(args, name)))

    scenarios = [s.strip() for s in args.only.split(",") if s.strip()] if args.only else list(ALL_SCENARIOS)
    bad = [s for s in scenarios if s not in ALL_SCENARIOS]
    if bad:
        sys.exit(f"Unknown scenario(s): {bad}. Valid: {', '.join(ALL_SCENARIOS)}")

    if not args.reanalyze_only:
        Adb(serial=args.serial, adb_path=args.adb).require_fast_clock()

    if args.ab_apk_a and args.ab_apk_b:
        if not args.agent_device:
            sys.exit("--agent-device is required")
        run_ab_mode(args, scenarios)
        return

    if not args.label:
        sys.exit("--label is required (or use --ab-apk-a and --ab-apk-b)")

    out_dir = os.path.join(args.results_dir, args.label)
    if args.reanalyze_only:
        existing_path = os.path.join(out_dir, "summary.json")
        existing = json.load(open(existing_path, encoding="utf-8")) if os.path.isfile(existing_path) else {}
        existing_scenarios = existing.get("scenarios", {})
        hz = float(existing.get("display_hz") or 60.0)
        for sc in scenarios:
            if os.path.isfile(os.path.join(out_dir, "traces", f"{sc}-r1.pftrace")):
                print(f"[reanalyze] {sc} ...", flush=True)
                existing_scenarios[sc] = analyze_scenario_files(out_dir, sc, hz=hz)
        ordered = {s: existing_scenarios[s] for s in ALL_SCENARIOS if s in existing_scenarios}
        meta = {
            k: existing.get(k)
            for k in ("apk_path", "apk_version", "apk_code", "glass", "repeats", "serial", "display_hz")
            if k in existing
        }
        data = write_results(out_dir, args.label, meta, ordered)
        print("\n" + format_summary_table(args.label, data), flush=True)
        return

    if not args.agent_device:
        sys.exit("--agent-device is required (path from device_open, or set SANTIAGO_AGENT_DEVICE)")

    os.makedirs(out_dir, exist_ok=True)
    glass_on = args.glass == "on"

    # Child capture-only path (running inside heavy.py lock for one scenario)
    if args.capture_only:
        adb = Adb(serial=args.serial, adb_path=args.adb)
        ad = AgentDevice(args.agent_device)
        if args.apk:
            print(f"[install] {args.apk}", flush=True)
            adb.install_apk(args.apk)
        r_indices = [args.repeat_index] if args.repeat_index else None
        capture_scenario_under_lock(
            scenario=scenarios[0],
            repeats=args.repeat,
            repeat_indices=r_indices,
            adb=adb,
            ad=ad,
            out_dir=out_dir,
            glass_on=glass_on,
            prepare_map=args.prepare_map,
        )
        return

    # Parent coordinator: lock per scenario, then analyze offline immediately outside the lock
    adb = Adb(serial=args.serial, adb_path=args.adb)
    hz = adb.read_display_hz()
    pkg = adb.package_info()

    existing_path = os.path.join(out_dir, "summary.json")
    existing_scenarios = {}
    if os.path.isfile(existing_path):
        try:
            with open(existing_path, encoding="utf-8") as fh:
                existing_scenarios = json.load(fh).get("scenarios", {})
        except Exception:
            existing_scenarios = {}

    meta = {
        "apk_path": args.apk,
        "apk_version": pkg.get("versionName"),
        "apk_code": pkg.get("versionCode"),
        "glass": args.glass,
        "repeats": args.repeat,
        "serial": args.serial,
        "display_hz": hz,
    }

    for idx_s, sc in enumerate(scenarios):
        print(
            f"\n=== Scenario {idx_s + 1}/{len(scenarios)}: {sc} (glass={args.glass}, repeats={args.repeat}) ===",
            flush=True,
        )
        cmd = [
            sys.executable,
            os.path.abspath(__file__),
            "--no-lock",
            "--capture-only",
            "--label",
            args.label,
            "--results-dir",
            args.results_dir,
            "--glass",
            args.glass,
            "--only",
            sc,
            "--repeat",
            str(args.repeat),
            "--serial",
            args.serial,
            "--agent-device",
            args.agent_device,
        ]
        if idx_s == 0:
            if args.apk:
                cmd += ["--apk", args.apk]
            cmd.append("--prepare-map")
        if args.adb:
            cmd += ["--adb", args.adb]

        if args.no_lock:
            subprocess.run(cmd, check=True)
        else:
            _run_under_heavy_lock(cmd, who=args.lock_name)

        # Analyze this scenario offline right after releasing the lock and persist partial progress
        print(f"[analyze] {sc} ...", flush=True)
        existing_scenarios[sc] = analyze_scenario_files(out_dir, sc, hz=hz)
        ordered = {s: existing_scenarios[s] for s in ALL_SCENARIOS if s in existing_scenarios}
        data = write_results(out_dir, args.label, meta, ordered)

    print("\n" + format_summary_table(args.label, data), flush=True)
    print(f"\nSaved JSON: {os.path.join(out_dir, 'summary.json')}", flush=True)


if __name__ == "__main__":
    main()
