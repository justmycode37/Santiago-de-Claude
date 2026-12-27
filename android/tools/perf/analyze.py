"""Offline analyzer for Santiago Perfetto traces + /proc + dumpsys sidecars.

Reuses the cached trace_processor_shell from ~/.local/share/perfetto/prebuilts/ (no downloads).
"""
import argparse
import ctypes
import glob
import json
import os
import re
import statistics as st
from typing import Any, Optional

from perfetto.trace_processor import TraceProcessor, TraceProcessorConfig

PKG = "app.omniroute.santiago"
MS = 1e6


def open_trace(path: str) -> TraceProcessor:
    """Open a Perfetto trace with the cached trace_processor_shell at below-normal priority."""
    if os.name == "nt":
        k = ctypes.windll.kernel32
        k.GetCurrentProcess.restype = ctypes.c_void_p
        k.SetPriorityClass.argtypes = [ctypes.c_void_p, ctypes.c_uint]
        k.SetPriorityClass(k.GetCurrentProcess(), 0x4000)
    shells = glob.glob(
        os.path.expanduser("~/.local/share/perfetto/prebuilts/trace_processor_shell*.exe")
    )
    if not shells:
        shells = glob.glob(
            os.path.expanduser("~/.local/share/perfetto/prebuilts/trace_processor_shell*")
        )
    if not shells:
        raise RuntimeError(
            "No cached trace_processor_shell found under ~/.local/share/perfetto/prebuilts/"
        )
    return TraceProcessor(
        trace=path,
        config=TraceProcessorConfig(bin_path=max(shells, key=os.path.getmtime)),
    )


def pct(vals: list[float], p: float) -> Optional[float]:
    if not vals:
        return None
    s = sorted(vals)
    k = (len(s) - 1) * p / 100.0
    f = int(k)
    c = min(f + 1, len(s) - 1)
    return s[f] + (s[c] - s[f]) * (k - f)


def rnd(val: Optional[float], digits: int = 2) -> Optional[float]:
    return None if val is None else round(float(val), digits)


def dedupe(ts: list[int], within_ns: float = 4.0 * MS) -> list[int]:
    out: list[int] = []
    for t in sorted(ts):
        if not out or t - out[-1] > within_ns:
            out.append(t)
    return out


def overlap_ns(intervals: list[tuple[int, int]], a: int, b: int) -> int:
    total = 0
    for s, e in intervals:
        if e <= a:
            continue
        if s >= b:
            break
        ov = min(e, b) - max(s, a)
        if ov > 0:
            total += ov
    return total


def parse_touch_contacts(main_slices: list[Any]) -> list[dict[str, int]]:
    """Extract DOWN..UP/CANCEL spans from main-thread dispatchInputEvent slices (API 37 safe)."""
    contacts: list[dict[str, int]] = []
    cur: Optional[dict[str, int]] = None
    for s in main_slices:
        # API 37 appends "deviceId=... source=... id=..." after the action
        m = re.match(r"dispatchInputEvent MotionEvent (\w+)", s.name)
        if not m:
            continue
        act = m.group(1)
        if act == "DOWN":
            cur = {"down": s.ts, "moves": 0, "up": s.ts + s.dur}
        elif act == "MOVE" and cur is not None:
            cur["moves"] += 1
            cur["up"] = s.ts + s.dur
        elif act in ("UP", "CANCEL") and cur is not None:
            cur["up"] = s.ts + s.dur
            contacts.append(cur)
            cur = None
    if cur is not None:
        contacts.append(cur)
    return contacts


def identify_threads(threads: list[Any], slices: list[Any], pid: int) -> dict[str, Any]:
    """Classify app threads into main, RenderThread (HWUI), MapLibre GL, and others."""
    by_utid = {t.utid: {"tid": t.tid, "name": t.name or f"tid-{t.tid}"} for t in threads}
    main_utid = next((t.utid for t in threads if t.tid == pid), None)
    rt_utid = next(
        (t.utid for t in threads if (t.name or "") == "RenderThread"),
        None,
    )
    # MapLibre GL thread: prefer thread that executes Santiago.glass, then 'RenderThread <digits>' or 'GLThread*',
    # then non-HWUI thread with the most eglSwapBuffers slices.
    gl_utid = None
    for s in slices:
        if s.name == "Santiago.glass":
            gl_utid = s.utid
            break
    if gl_utid is None:
        for t in threads:
            nm = t.name or ""
            if re.match(r"^RenderThread \d+$", nm) or nm.startswith("GLThread"):
                gl_utid = t.utid
                break
    if gl_utid is None:
        swap_counts: dict[int, int] = {}
        for s in slices:
            if s.name == "eglSwapBuffers" and s.utid != rt_utid:
                swap_counts[s.utid] = swap_counts.get(s.utid, 0) + 1
        if swap_counts:
            gl_utid = max(swap_counts, key=swap_counts.get)
    return {
        "main_utid": main_utid,
        "rt_utid": rt_utid,
        "gl_utid": gl_utid,
        "by_utid": by_utid,
    }


def analyze_trace(
    trace_path: str,
    scenario: str = "generic",
    sidecar: Optional[dict[str, Any]] = None,
    hz: float = 60.0,
) -> dict[str, Any]:
    """Analyze one Perfetto trace plus optional sidecar metadata (procfs/netstats/gpu)."""
    sidecar = sidecar or {}
    vs_ms = 1000.0 / hz
    tp = open_trace(trace_path)
    q = lambda sql: list(tp.query(sql))
    try:
        bounds = q("select start_ts a, end_ts z from trace_bounds")[0]
        t_start, t_end = int(bounds.a), int(bounds.z)
        trace_len_s = max((t_end - t_start) / 1e9, 1e-6)

        bad_stats = {
            f"{r.name}[{r.idx}]": r.value
            for r in q(
                "select name, idx, value from stats where value > 0 and "
                "(severity in ('data_loss','error') or name glob '*loss*' "
                "or name glob '*overrun*' or name glob '*dropped*')"
            )
        }

        procs = q(
            f"select p.upid, p.pid from process p where p.name='{PKG}' "
            "or exists (select 1 from thread t where t.upid=p.upid and t.tid=p.pid and t.name='iroute.santiago') "
            "order by (select count(*) from thread t join sched_slice s using(utid) "
            "where t.upid=p.upid) desc"
        )
        if not procs:
            return {
                "scenario": scenario,
                "trace": os.path.basename(trace_path),
                "error": "app process not in trace",
                "data_loss": bad_stats,
            }
        upid, pid = int(procs[0].upid), int(procs[0].pid)

        threads = q(f"select utid, tid, name from thread where upid={upid}")
        app_slices = q(
            "select s.ts, s.dur, s.depth, s.name, t.utid "
            "from slice s join thread_track tt on s.track_id=tt.id "
            f"join thread t using(utid) where t.upid={upid} and s.dur >= 0 order by s.ts"
        )
        cls = identify_threads(threads, app_slices, pid)
        main_utid = cls["main_utid"]
        rt_utid = cls["rt_utid"]
        gl_utid = cls["gl_utid"]
        by_utid = cls["by_utid"]

        # Map & UI latches
        map_lat_rows = q(
            f"select ts from slice where (name like 'acquireNextBufferLocked - %SurfaceView[{PKG}%' "
            f"or name glob 'latchBuffer *SurfaceView[{PKG}*') order by ts"
        )
        # Prefer acquireNextBufferLocked if present (matches map-perf); fallback to latchBuffer
        acq_rows = q(
            f"select ts from slice where name like 'acquireNextBufferLocked - %SurfaceView[{PKG}%' order by ts"
        )
        map_latches = dedupe([int(r.ts) for r in (acq_rows or map_lat_rows)])

        ui_rows = q(
            f"select ts from slice where name glob 'latchBuffer VRI-{PKG}/*' "
            f"or name glob 'latchBuffer {PKG}/*' "
            f"or name glob 'latchBuffer VRI-PopupWindow*' "
            f"or name glob 'latchBuffer PopupWindow*' order by ts"
        )
        ui_latches = dedupe([int(r.ts) for r in ui_rows])

        # FrameTimeline for UI jank
        ft_rows = q(
            "select ts, dur, jank_type jank, present_type present, on_time_finish ok "
            f"from actual_frame_timeline_slice where upid={upid} order by ts"
        )

        # Sched slices: app per-utid, SurfaceFlinger, total guest
        app_sched_by_utid: dict[int, list[tuple[int, int]]] = {}
        app_sched_all: list[tuple[int, int]] = []
        for r in q(
            f"select s.utid, s.ts, s.dur from sched_slice s join thread t using(utid) "
            f"where t.upid={upid} and s.dur > 0 order by s.ts"
        ):
            iv = (int(r.ts), int(r.ts) + int(r.dur))
            app_sched_by_utid.setdefault(int(r.utid), []).append(iv)
            app_sched_all.append(iv)

        sf_sched = [
            (int(r.ts), int(r.ts) + int(r.dur))
            for r in q(
                "select s.ts, s.dur from sched_slice s join thread t using(utid) "
                "join process p using(upid) where p.name like '%surfaceflinger%' "
                "and s.dur > 0 order by s.ts"
            )
        ]
        guest_sched = [
            (int(r.ts), int(r.ts) + int(r.dur))
            for r in q(
                "select s.ts, s.dur from sched_slice s join thread t using(utid) "
                "where t.tid != 0 and s.dur > 0 order by s.ts"
            )
        ]

        # Sched waking events targeting app (for background wakeups)
        waking_count = 0
        try:
            wk = q(
                "select count(*) n from raw r join thread t on r.utid=t.utid "
                f"where r.name='sched_waking' and t.upid={upid}"
            )
            if wk:
                waking_count = int(wk[0].n)
        except Exception:
            waking_count = 0
        # Fallback wakeup count from sched_slice count (context switches into app)
        app_sched_switches = len(app_sched_all)

        # Cold-start launch anchor
        launch_rows = []
        if scenario == "cold-start":
            launch_rows = q(
                f"select ts, name from slice where name like '%launching%{PKG}%' "
                f"or name like '%Start proc: {PKG}%' "
                "or name='bindApplication' or name='activityStart' order by ts limit 15"
            )
    finally:
        tp.close()

    # Determine analysis window [win_a, win_b]
    win_a, win_b = t_start, t_end
    cold_metrics: dict[str, Any] = {}
    if scenario == "cold-start":
        # Anchor at bindApplication or launching slice, or first app sched slice
        t0 = None
        for r in launch_rows:
            if "launching" in r.name:
                t0 = int(r.ts)
                break
        if t0 is None:
            for s in app_slices:
                if s.name in ("bindApplication", "activityStart"):
                    t0 = int(s.ts)
                    break
        if t0 is None and app_sched_all:
            t0 = app_sched_all[0][0]
        if t0 is None:
            t0 = t_start
        win_a = t0
        win_b = min(t_end, t0 + int(5.0 * 1e9))
        first_map = next((t for t in map_latches if t >= t0), None)
        first_ui = next((t for t in ui_latches if t >= t0), None)
        cold_metrics = {
            "first_map_frame_ms": rnd((first_map - t0) / MS, 1) if first_map else None,
            "first_ui_frame_ms": rnd((first_ui - t0) / MS, 1) if first_ui else None,
            "first_5s_window_s": rnd((win_b - win_a) / 1e9, 3),
        }

    win_s = max((win_b - win_a) / 1e9, 1e-6)

    # CPU breakdown in [win_a, win_b]
    app_cpu_ms = overlap_ns(app_sched_all, win_a, win_b) / MS
    main_cpu_ms = overlap_ns(app_sched_by_utid.get(main_utid, []), win_a, win_b) / MS if main_utid is not None else 0.0
    rt_cpu_ms = overlap_ns(app_sched_by_utid.get(rt_utid, []), win_a, win_b) / MS if rt_utid is not None else 0.0
    gl_cpu_ms = overlap_ns(app_sched_by_utid.get(gl_utid, []), win_a, win_b) / MS if gl_utid is not None else 0.0

    other_by_name: dict[str, float] = {}
    other_cpu_ms = 0.0
    for utid, ivs in app_sched_by_utid.items():
        if utid in (main_utid, rt_utid, gl_utid):
            continue
        ms = overlap_ns(ivs, win_a, win_b) / MS
        if ms <= 0:
            continue
        other_cpu_ms += ms
        nm = by_utid.get(utid, {}).get("name", f"utid-{utid}")
        other_by_name[nm] = other_by_name.get(nm, 0.0) + ms

    other_threads_ms_s = {
        k: round(v / win_s, 2)
        for k, v in sorted(other_by_name.items(), key=lambda kv: kv[1], reverse=True)[:15]
    }
    sf_cpu_ms = overlap_ns(sf_sched, win_a, win_b) / MS
    guest_cpu_ms = overlap_ns(guest_sched, win_a, win_b) / MS

    # Frames inside window
    w_map = [t for t in map_latches if win_a <= t <= win_b]
    w_ui = [t for t in ui_latches if win_a <= t <= win_b]
    map_fps = len(w_map) / win_s
    ui_fps = len(w_ui) / win_s

    # Late / janky UI frames from FrameTimeline + busy gaps
    late_ft = 0
    janky_ft = 0
    ft_total = 0
    for r in ft_rows:
        if r.ts + r.dur < win_a or r.ts > win_b:
            continue
        ft_total += 1
        jank = r.jank or ""
        pres = r.present or ""
        if "App Deadline Missed" in jank or "Dropped" in jank:
            janky_ft += 1
        if r.ok == 0 or pres == "Late Present" or "Deadline" in jank or "Dropped" in jank:
            late_ft += 1

    # Touch-down intervals (p50 / p95 while finger is down)
    main_slices = [s for s in app_slices if s.utid == main_utid and win_a <= s.ts <= win_b]
    contacts = parse_touch_contacts(main_slices)
    touch_map_ivs: list[float] = []
    touch_ui_ivs: list[float] = []
    for c in contacts:
        a, b = c["down"], c["up"]
        mf = [t for t in w_map if a <= t <= b]
        uf = [t for t in w_ui if a <= t <= b]
        touch_map_ivs.extend((y - x) / MS for x, y in zip(mf, mf[1:]))
        touch_ui_ivs.extend((y - x) / MS for x, y in zip(uf, uf[1:]))

    # Also overall map/ui gaps (useful when finger isn't down, e.g. rest-vehicles)
    all_map_ivs = [(y - x) / MS for x, y in zip(w_map, w_map[1:])]
    all_ui_ivs = [(y - x) / MS for x, y in zip(w_ui, w_ui[1:])]

    # Busy UI gaps (> 1.5 vsync where app main or RT ran >= 1 vsync inside gap)
    busy_ui_gaps = 0
    for x, y in zip(w_ui, w_ui[1:]):
        if (y - x) / MS > 1.5 * vs_ms:
            work = (
                (overlap_ns(app_sched_by_utid.get(main_utid, []), x, y) if main_utid else 0)
                + (overlap_ns(app_sched_by_utid.get(rt_utid, []), x, y) if rt_utid else 0)
            ) / MS
            if work >= vs_ms:
                busy_ui_gaps += 1

    # GC count from dalvik atrace slices (depth-0 GC events on app threads)
    gc_re = re.compile(r"(?:^|\b)(?:GC|Concurrent copying|Young concurrent|Background concurrent)", re.I)
    gc_slices = [
        s
        for s in app_slices
        if win_a <= s.ts <= win_b
        and s.depth == 0
        and gc_re.search(s.name)
        and not s.name.startswith("Choreographer")
    ]
    gc_count = len(gc_slices)
    heap_daemon_ms = sum(
        overlap_ns(ivs, win_a, win_b) / MS
        for utid, ivs in app_sched_by_utid.items()
        if "HeapTaskDaemon" in by_utid.get(utid, {}).get("name", "")
    )

    # Glass slices
    glass_slices = [s for s in app_slices if win_a <= s.ts <= win_b and s.name == "Santiago.glass"]
    glass_durs = [s.dur / MS for s in glass_slices]

    # CPU per map frame
    cpu_per_map = (app_cpu_ms / len(w_map)) if w_map else None
    gl_per_map = (gl_cpu_ms / len(w_map)) if w_map else None

    # Sidecar values (procfs fallback, network delta, host GPU rough %, wakeups)
    net = sidecar.get("net_delta") or {}
    gpu = sidecar.get("host_gpu") or {}
    proc_delta = sidecar.get("proc_delta") or {}

    res: dict[str, Any] = {
        "scenario": scenario,
        "trace": os.path.basename(trace_path),
        "duration_s": rnd(win_s, 2),
        "trace_len_s": rnd(trace_len_s, 2),
        "app_cpu_ms_s": rnd(app_cpu_ms / win_s, 1),
        "main_cpu_ms_s": rnd(main_cpu_ms / win_s, 1),
        "rt_cpu_ms_s": rnd(rt_cpu_ms / win_s, 1),
        "gl_cpu_ms_s": rnd(gl_cpu_ms / win_s, 1),
        "other_cpu_ms_s": rnd(other_cpu_ms / win_s, 1),
        "sf_cpu_ms_s": rnd(sf_cpu_ms / win_s, 1),
        "guest_cpu_ms_s": rnd(guest_cpu_ms / win_s, 1),
        "map_frames": len(w_map),
        "map_fps": rnd(map_fps, 2),
        "ui_frames": len(w_ui),
        "ui_fps": rnd(ui_fps, 2),
        "janky_ui_frames": janky_ft,
        "late_ui_frames": late_ft,
        "ui_ft_total": ft_total,
        "ui_busy_gaps": busy_ui_gaps,
        "touch_contacts": len(contacts),
        "touch_map_iv_p50_ms": rnd(pct(touch_map_ivs, 50), 1),
        "touch_map_iv_p95_ms": rnd(pct(touch_map_ivs, 95), 1),
        "touch_ui_iv_p50_ms": rnd(pct(touch_ui_ivs, 50), 1),
        "touch_ui_iv_p95_ms": rnd(pct(touch_ui_ivs, 95), 1),
        "all_map_iv_p50_ms": rnd(pct(all_map_ivs, 50), 1),
        "all_map_iv_p95_ms": rnd(pct(all_map_ivs, 95), 1),
        "cpu_ms_per_map_frame": rnd(cpu_per_map, 2),
        "gl_ms_per_map_frame": rnd(gl_per_map, 2),
        "gc_count": gc_count,
        "gc_daemon_cpu_ms_s": rnd(heap_daemon_ms / win_s, 2),
        "net_rx_bytes": net.get("rx_bytes"),
        "net_tx_bytes": net.get("tx_bytes"),
        "host_gpu_rough_pct": gpu.get("gpu_pct_median"),
        "host_gpu_rough_max_pct": gpu.get("gpu_pct_max"),
        "glass_slices": len(glass_slices),
        "glass_ms_p50": rnd(pct(glass_durs, 50), 2),
        "gl_thread_name": by_utid.get(gl_utid, {}).get("name") if gl_utid is not None else None,
        "other_threads_ms_s": other_threads_ms_s,
        "data_loss": bad_stats,
    }

    if scenario == "cold-start":
        res["first_map_frame_ms"] = cold_metrics.get("first_map_frame_ms")
        res["first_ui_frame_ms"] = cold_metrics.get("first_ui_frame_ms")
        res["first_5s_cpu_ms"] = rnd(app_cpu_ms, 1)
        res["first_5s_main_ms"] = rnd(main_cpu_ms, 1)
        res["first_5s_gl_ms"] = rnd(gl_cpu_ms, 1)

    if scenario == "background":
        res["bg_sched_switches"] = app_sched_switches
        res["bg_waking_events"] = waking_count
        res["bg_alarm_wakeups"] = sidecar.get("alarm_wakeups_delta")
        res["proc_cpu_ms_s"] = proc_delta.get("cpu_ms_s")

    return res


def aggregate_runs(runs: list[dict[str, Any]]) -> dict[str, Any]:
    """Compute median [min..max] across repeats for every numeric metric."""
    valid = [r for r in runs if "error" not in r]
    if not valid:
        return {"n": 0, "errors": [r.get("error") for r in runs]}
    numeric_keys = [
        "duration_s",
        "app_cpu_ms_s",
        "main_cpu_ms_s",
        "rt_cpu_ms_s",
        "gl_cpu_ms_s",
        "other_cpu_ms_s",
        "sf_cpu_ms_s",
        "guest_cpu_ms_s",
        "map_frames",
        "map_fps",
        "ui_frames",
        "ui_fps",
        "janky_ui_frames",
        "late_ui_frames",
        "ui_busy_gaps",
        "touch_map_iv_p50_ms",
        "touch_map_iv_p95_ms",
        "touch_ui_iv_p50_ms",
        "touch_ui_iv_p95_ms",
        "all_map_iv_p50_ms",
        "all_map_iv_p95_ms",
        "cpu_ms_per_map_frame",
        "gl_ms_per_map_frame",
        "gc_count",
        "gc_daemon_cpu_ms_s",
        "net_rx_bytes",
        "net_tx_bytes",
        "host_gpu_rough_pct",
        "glass_slices",
        "glass_ms_p50",
        "first_map_frame_ms",
        "first_ui_frame_ms",
        "first_5s_cpu_ms",
        "first_5s_main_ms",
        "first_5s_gl_ms",
        "bg_sched_switches",
        "bg_waking_events",
        "bg_alarm_wakeups",
        "proc_cpu_ms_s",
    ]
    metrics: dict[str, Any] = {}
    for k in numeric_keys:
        vals = [r[k] for r in valid if isinstance(r.get(k), (int, float))]
        if vals:
            metrics[k] = {
                "median": rnd(st.median(vals), 2),
                "min": rnd(min(vals), 2),
                "max": rnd(max(vals), 2),
                "n": len(vals),
            }
    # Merge top other_threads across repeats (median)
    all_thr = sorted({nm for r in valid for nm in (r.get("other_threads_ms_s") or {})})
    thr_med: dict[str, float] = {}
    for nm in all_thr:
        vs = [r.get("other_threads_ms_s", {}).get(nm, 0.0) for r in valid]
        m = round(st.median(vs), 2)
        if m > 0:
            thr_med[nm] = m
    top_other = dict(sorted(thr_med.items(), key=lambda kv: kv[1], reverse=True)[:10])
    data_loss_runs = sum(1 for r in valid if r.get("data_loss"))
    return {
        "n": len(valid),
        "data_loss_runs": data_loss_runs,
        "metrics": metrics,
        "top_other_threads_ms_s": top_other,
    }


def main() -> None:
    ap = argparse.ArgumentParser(description="Analyze a single Santiago Perfetto trace.")
    ap.add_argument("trace", help="Path to .pftrace")
    ap.add_argument("--scenario", default="generic")
    ap.add_argument("--sidecar", help="Optional JSON sidecar from bench.py")
    ap.add_argument("--hz", type=float, default=60.0)
    args = ap.parse_args()
    sc = json.load(open(args.sidecar, encoding="utf-8")) if args.sidecar else {}
    out = analyze_trace(args.trace, scenario=args.scenario, sidecar=sc, hz=args.hz)
    print(json.dumps(out, indent=2))


if __name__ == "__main__":
    main()
