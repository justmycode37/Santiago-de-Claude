#!/usr/bin/env python3
"""Standalone phone performance burst collector for Santiago Android.

Designed for a Windows (or macOS/Linux) laptop with ONLY Python 3 (stdlib) and adb on PATH,
connected to an unrooted physical phone (e.g. Galaxy S25 Ultra, signed non-debuggable release
build). Changes nothing permanently, asks nothing after start, finishes in under 5 minutes,
prints a short summary, and writes a single .zip file to send back.

Usage:
  python phone_burst.py [--serial SERIAL] [--out PATH.zip]
"""

import argparse
import datetime as dt
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import zipfile
from typing import Any, Optional

PKG = "app.omniroute.santiago"


def adb_cmd(adb: str, serial: Optional[str], *args: str) -> list[str]:
    cmd = [adb]
    if serial:
        cmd += ["-s", serial]
    cmd += list(args)
    return cmd


def run_adb(
    adb: str,
    serial: Optional[str],
    *args: str,
    input_bytes: Optional[bytes] = None,
    timeout: float = 40.0,
) -> tuple[int, str, str]:
    try:
        cp = subprocess.run(
            adb_cmd(adb, serial, *args),
            input=input_bytes,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=timeout,
            check=False,
        )
        return (
            cp.returncode,
            cp.stdout.decode("utf-8", "replace"),
            cp.stderr.decode("utf-8", "replace"),
        )
    except subprocess.TimeoutExpired:
        return 124, "", f"timeout after {timeout}s"
    except Exception as exc:
        return 1, "", str(exc)


def pick_device(adb: str, requested: Optional[str]) -> str:
    rc, out, err = run_adb(adb, None, "devices")
    if rc != 0:
        sys.exit(f"adb devices failed: {err or out}")
    devs = []
    for line in out.splitlines()[1:]:
        parts = line.strip().split()
        if len(parts) >= 2 and parts[1] == "device":
            devs.append(parts[0])
    if requested:
        if requested not in devs:
            sys.exit(f"Device '{requested}' not found in online devices: {devs}")
        return requested
    if not devs:
        sys.exit("No online adb device found. Connect the phone and enable USB debugging.")
    if len(devs) > 1:
        sys.exit(f"Multiple devices connected ({', '.join(devs)}); pass --serial <id>.")
    return devs[0]


def safe_shell(
    adb: str,
    serial: str,
    name: str,
    shell_args: list[str],
    skipped: list[str],
    timeout: float = 30.0,
) -> Optional[str]:
    rc, out, err = run_adb(adb, serial, "shell", *shell_args, timeout=timeout)
    if rc != 0:
        skipped.append(f"{name}: rc={rc} ({(err or out).strip()[:120]})")
        return None
    if not out.strip():
        skipped.append(f"{name}: empty output")
        return None
    return out


def parse_wm_size(out: Optional[str]) -> tuple[int, int]:
    if out:
        # Prefer Override size if present, else Physical size
        ov = re.search(r"Override size:\s*(\d+)x(\d+)", out)
        ph = re.search(r"Physical size:\s*(\d+)x(\d+)", out)
        m = ov or ph
        if m:
            return int(m.group(1)), int(m.group(2))
    return 1080, 2400


def parse_refresh_rate(display_out: Optional[str]) -> Optional[float]:
    if not display_out:
        return None
    for pat in (
        r"mActiveRenderFrameRate\s*[:=]\s*([0-9.]+)",
        r"mActiveSfDisplayMode[^\n]*?fps=([0-9.]+)",
        r"renderFrameRate\s*[:=]?\s*([0-9.]+)",
        r"refresh-rate\s*:\s*([0-9.]+)",
        r"mRefreshRate\s*=\s*([0-9.]+)",
        r"activeMode\s*=\s*[^\n]*?fps=([0-9.]+)",
        r"\bfps=([0-9.]+)",
    ):
        m = re.search(pat, display_out)
        if m:
            try:
                v = float(m.group(1))
                if 10.0 <= v <= 240.0:
                    return round(v, 2)
            except ValueError:
                pass
    return None


def parse_sf_votes(sf_out: Optional[str]) -> list[str]:
    """Extract active refresh/vote lines for SurfaceView[app.omniroute.santiago...] from dumpsys SurfaceFlinger."""
    if not sf_out:
        return []
    lines = sf_out.splitlines()
    hits: list[str] = []
    for i, line in enumerate(lines):
        if f"SurfaceView[{PKG}" in line or (PKG in line and "SurfaceView" in line):
            chunk = [line.strip()]
            for j in range(i + 1, min(len(lines), i + 12)):
                nxt = lines[j].strip()
                if any(k in nxt.lower() for k in ("framerate", "frame rate", "vote", "compatibility", "hz", "fps")):
                    chunk.append(nxt)
            hits.append(" | ".join(chunk)[:240])
        elif any(k in line for k in ("FrameRate", "frameRateVote", "overrideFrameRate")) and PKG in line:
            hits.append(line.strip()[:240])
    # Dedupe preserving order
    seen: set[str] = set()
    out: list[str] = []
    for h in hits:
        if h not in seen:
            seen.add(h)
            out.append(h)
    return out[:6]


def sample_active_refresh_once(adb: str, serial: str) -> dict[str, Any]:
    """Cheap (~150-300 ms) single adb call sampling active display refresh rate and SF layer votes."""
    shell_cmd = (
        'dumpsys display | grep -E "mActiveRenderFrameRate|mActiveSfDisplayMode|renderFrameRate|mRefreshRate|activeMode" | head -n 12; '
        'echo "===SF==="; '
        'dumpsys SurfaceFlinger | grep -E "refresh-rate|activeMode|FrameRate|frameRate|vote|SurfaceView\\[app\\.omniroute\\.santiago" -A 3 | head -n 40'
    )
    rc, out, _ = run_adb(adb, serial, "shell", shell_cmd, timeout=8.0)
    if rc != 0 or not out:
        return {"ts": round(time.time(), 2), "hz": None, "sf_votes": [], "raw": ""}
    disp_part, _, sf_part = out.partition("===SF===")
    hz = parse_refresh_rate(disp_part) or parse_refresh_rate(sf_part)
    votes = parse_sf_votes(sf_part)
    return {"ts": round(time.time(), 2), "hz": hz, "sf_votes": votes, "raw": out[:4000]}


def _median(vals: list[float]) -> Optional[float]:
    if not vals:
        return None
    s = sorted(vals)
    m = len(s) // 2
    return round(s[m] if len(s) % 2 == 1 else (s[m - 1] + s[m]) / 2.0, 2)


def parse_thermal(out: Optional[str]) -> dict[str, Any]:
    if not out:
        return {}
    res: dict[str, Any] = {}
    m = re.search(r"Thermal Status:\s*(\d+)", out)
    if m:
        res["thermal_status"] = int(m.group(1))
    temps: dict[str, float] = {}
    for tm in re.finditer(r"Temperature\{mValue=([0-9.\-]+),\s*mType=\d+,\s*mName=([^,]+),", out):
        try:
            temps[tm.group(2).strip()] = round(float(tm.group(1)), 1)
        except ValueError:
            pass
    if temps:
        res["temps_c"] = temps
    return res


def parse_battery(out: Optional[str]) -> dict[str, Any]:
    if not out:
        return {}
    res: dict[str, Any] = {}
    for key, pat in (
        ("level", r"level:\s*(\d+)"),
        ("temp_tenth_c", r"temperature:\s*(\d+)"),
        ("voltage_mv", r"voltage:\s*(\d+)"),
        ("status", r"status:\s*(\d+)"),
    ):
        m = re.search(pat, out)
        if m:
            res[key] = int(m.group(1))
    if "temp_tenth_c" in res:
        res["temp_c"] = round(res.pop("temp_tenth_c") / 10.0, 1)
    return res


def parse_gfxinfo(out: Optional[str]) -> dict[str, Any]:
    if not out:
        return {}
    res: dict[str, Any] = {}
    patterns = {
        "total_frames": r"Total frames rendered:\s*(\d+)",
        "janky_frames": r"Janky frames:\s*(\d+)\s*\(([0-9.]+)%\)",
        "p50_ms": r"50th percentile:\s*(\d+)ms",
        "p90_ms": r"90th percentile:\s*(\d+)ms",
        "p95_ms": r"95th percentile:\s*(\d+)ms",
        "p99_ms": r"99th percentile:\s*(\d+)ms",
        "missed_vsync": r"Number Missed Vsync:\s*(\d+)",
        "slow_ui": r"Number Slow UI thread:\s*(\d+)",
        "deadline_missed": r"Number Frame deadline missed:\s*(\d+)",
        "gpu_p50_ms": r"50th gpu percentile:\s*(\d+)ms",
        "gpu_p95_ms": r"95th gpu percentile:\s*(\d+)ms",
    }
    for key, pat in patterns.items():
        m = re.search(pat, out)
        if not m:
            continue
        if key == "janky_frames":
            res["janky_frames"] = int(m.group(1))
            res["janky_pct"] = float(m.group(2))
        else:
            res[key] = int(m.group(1))
    return res


def parse_netstats_uid(out: Optional[str], uid: Optional[int]) -> Optional[dict[str, int]]:
    if not out or uid is None:
        return None
    cur = None
    rx = 0
    tx = 0
    matched = False
    for line in out.splitlines():
        m = re.search(r"uid=(\d+)\s+set=(\w+)\s+tag=(0x[0-9a-fA-F]+)", line)
        if m:
            cur = (int(m.group(1)), m.group(2), m.group(3).lower())
        elif cur and cur[0] == uid and cur[2] == "0x0":
            m2 = re.search(r"\brb=(\d+)\b.*\btb=(\d+)\b", line)
            if m2:
                rx += int(m2.group(1))
                tx += int(m2.group(2))
                matched = True
    return {"rx_bytes": rx, "tx_bytes": tx} if matched else None


def parse_cpuinfo_app(out: Optional[str]) -> Optional[str]:
    if not out:
        return None
    for line in out.splitlines():
        if PKG in line:
            return line.strip()
    return None


def build_perfetto_config(
    duration_ms: int,
    avail_sources: set[str],
    include_power: bool,
    include_cpu_freq: bool,
    include_sched: bool,
) -> str:
    lines = ["buffers { size_kb: 65536 fill_policy: RING_BUFFER }"]
    if "android.surfaceflinger.frametimeline" in avail_sources:
        lines.append('data_sources { config { name: "android.surfaceflinger.frametimeline" } }')
    if "linux.process_stats" in avail_sources:
        lines.append(
            'data_sources { config { name: "linux.process_stats" '
            "process_stats_config { scan_all_processes_on_start: true } } }"
        )
    if include_power and "android.power" in avail_sources:
        lines.append(
            'data_sources { config { name: "android.power" android_power_config {\n'
            "  battery_poll_ms: 500\n"
            "  collect_power_rails: true\n"
            "  battery_counters: BATTERY_COUNTER_CAPACITY_PERCENT\n"
            "  battery_counters: BATTERY_COUNTER_CHARGE\n"
            "  battery_counters: BATTERY_COUNTER_CURRENT\n"
            "  battery_counters: BATTERY_COUNTER_CURRENT_AVG\n"
            "  battery_counters: BATTERY_COUNTER_VOLTAGE\n"
            "} } }"
        )
    if "linux.ftrace" in avail_sources:
        ft = [
            '  atrace_categories: "gfx"',
            '  atrace_categories: "view"',
            '  atrace_categories: "input"',
            f'  atrace_apps: "{PKG}"',
        ]
        if include_sched:
            ft.append('  ftrace_events: "sched/sched_switch"')
        if include_cpu_freq:
            ft.append('  ftrace_events: "power/cpu_frequency"')
        lines.append('data_sources { config { name: "linux.ftrace" ftrace_config {\n' + "\n".join(ft) + "\n} } }")
    lines.append(f"duration_ms: {int(duration_ms)}")
    return "\n".join(lines) + "\n"


def parse_perfetto_query(qout: str) -> set[str]:
    """Parse data source names from `perfetto --query` human table (or proto-like lines)."""
    avail: set[str] = set()
    in_ds = False
    for line in qout.splitlines():
        s = line.strip()
        if "DATA SOURCES REGISTERED" in s:
            in_ds = True
            continue
        if in_ds and s and not s.startswith(("NAME", "===")):
            tok = s.split()[0]
            if "." in tok:
                avail.add(tok)
    if not avail:
        avail.update(re.findall(r'name:\s*"([^"]+)"', qout))
    return avail


def probe_perfetto_profile(adb: str, serial: str, skipped: list[str]) -> dict[str, Any]:
    """Query perfetto data sources and do a 500ms trial trace to fall back gracefully if a source is denied."""
    rc, qout, qerr = run_adb(adb, serial, "shell", "perfetto", "--query", timeout=20.0)
    if rc != 0 or not qout.strip():
        skipped.append(f"perfetto: --query failed ({(qerr or qout).strip()[:120]})")
        return {"enabled": False}

    avail = parse_perfetto_query(qout)
    for src in ("android.surfaceflinger.frametimeline", "android.power", "linux.ftrace"):
        if src not in avail:
            skipped.append(f"perfetto source missing: {src}")

    # Try progressively more conservative profiles until a 500 ms probe succeeds
    profiles = [
        {"power": "android.power" in avail, "cpu_freq": True, "sched": True, "label": "full"},
        {"power": False, "cpu_freq": True, "sched": True, "label": "no-power-rails"},
        {"power": False, "cpu_freq": False, "sched": True, "label": "no-power-no-cpufreq"},
        {"power": False, "cpu_freq": False, "sched": False, "label": "atrace-frametimeline-only"},
    ]
    probe_remote = "/data/misc/perfetto-traces/santiago-probe.pftrace"
    for prof in profiles:
        cfg = build_perfetto_config(500, avail, prof["power"], prof["cpu_freq"], prof["sched"])
        rc2, out2, err2 = run_adb(
            adb,
            serial,
            "shell",
            "perfetto",
            "-c",
            "-",
            "--txt",
            "-o",
            probe_remote,
            input_bytes=cfg.encode("ascii"),
            timeout=20.0,
        )
        run_adb(adb, serial, "shell", "rm", "-f", probe_remote, timeout=10.0)
        if rc2 == 0:
            if prof["label"] != "full":
                skipped.append(f"perfetto downgraded to profile '{prof['label']}'")
            return {
                "enabled": True,
                "avail": sorted(avail),
                "power": prof["power"],
                "cpu_freq": prof["cpu_freq"],
                "sched": prof["sched"],
                "profile": prof["label"],
            }
    skipped.append("perfetto: all probe configs failed on this device")
    return {"enabled": False}


def run_burst(
    name: str,
    dur_ms: int,
    gesture_fn,
    adb: str,
    serial: str,
    perf_prof: dict[str, Any],
    work_dir: str,
    skipped: list[str],
    skip_gestures: bool,
    sample_refresh: bool = False,
) -> dict[str, Any]:
    print(f"  [{name}] capturing ({dur_ms / 1000.0:.0f}s) ...", flush=True)
    # Reset gfxinfo counters for this burst (in-memory only, no persistent change)
    run_adb(adb, serial, "shell", "dumpsys", "gfxinfo", PKG, "reset", timeout=15.0)

    remote_trace = f"/data/misc/perfetto-traces/santiago-phone-{name}.pftrace"
    local_trace = os.path.join(work_dir, f"{name}.pftrace")
    p_perf = None
    if perf_prof.get("enabled"):
        cfg = build_perfetto_config(
            dur_ms,
            set(perf_prof["avail"]),
            perf_prof["power"],
            perf_prof["cpu_freq"],
            perf_prof["sched"],
        )
        p_perf = subprocess.Popen(
            adb_cmd(adb, serial, "shell", "perfetto", "-c", "-", "--txt", "-o", remote_trace),
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        assert p_perf.stdin is not None
        p_perf.stdin.write(cfg.encode("ascii"))
        p_perf.stdin.close()

    refresh_samples: list[dict[str, Any]] = []
    stop_refresh = threading.Event()
    refresh_thread: Optional[threading.Thread] = None
    if sample_refresh:

        def _refresh_loop() -> None:
            while not stop_refresh.is_set():
                t_s = time.monotonic()
                try:
                    refresh_samples.append(sample_active_refresh_once(adb, serial))
                except Exception:
                    pass
                wait = 1.0 - (time.monotonic() - t_s)
                if wait > 0:
                    stop_refresh.wait(wait)

        refresh_thread = threading.Thread(target=_refresh_loop, daemon=True)
        refresh_thread.start()

    t0 = time.monotonic()
    try:
        if skip_gestures or gesture_fn is None:
            time.sleep(dur_ms / 1000.0 + 0.5)
        else:
            gesture_fn()
            rem = (dur_ms / 1000.0 + 0.5) - (time.monotonic() - t0)
            if rem > 0:
                time.sleep(rem)
    finally:
        if refresh_thread is not None:
            stop_refresh.set()
            refresh_thread.join(timeout=6.0)

    trace_bytes = 0
    if p_perf is not None:
        try:
            _, perr = p_perf.communicate(timeout=dur_ms / 1000.0 + 25.0)
            if p_perf.returncode == 0:
                rc_p, _, err_p = run_adb(adb, serial, "pull", remote_trace, local_trace, timeout=90.0)
                if rc_p == 0 and os.path.isfile(local_trace):
                    trace_bytes = os.path.getsize(local_trace)
                else:
                    skipped.append(f"{name} trace pull failed: {err_p.strip()[:100]}")
            else:
                skipped.append(
                    f"{name} perfetto failed (rc={p_perf.returncode}): {perr.decode('utf-8', 'replace').strip()[:120]}"
                )
        except subprocess.TimeoutExpired:
            p_perf.kill()
            skipped.append(f"{name} perfetto timed out")
        finally:
            run_adb(adb, serial, "shell", "rm", "-f", remote_trace, timeout=15.0)

    gfx_out = safe_shell(adb, serial, f"gfxinfo-{name}", ["dumpsys", "gfxinfo", PKG, "framestats"], skipped)
    if gfx_out:
        with open(os.path.join(work_dir, f"gfxinfo_{name}.txt"), "w", encoding="utf-8") as fh:
            fh.write(gfx_out)

    hz_vals = [s["hz"] for s in refresh_samples if s.get("hz") is not None]
    sf_votes: list[str] = []
    if sample_refresh:
        raw_log = []
        for idx, s in enumerate(refresh_samples, 1):
            raw_log.append(f"--- sample {idx} ts={s['ts']} hz={s['hz']} ---\n{s.get('raw', '')}\n")
            for v in s.get("sf_votes", []):
                if v not in sf_votes:
                    sf_votes.append(v)
        with open(os.path.join(work_dir, f"refresh_{name}.txt"), "w", encoding="utf-8") as fh:
            fh.write("\n".join(raw_log))
        if not hz_vals:
            skipped.append(f"active refresh rate ({name}): no parseable Hz in {len(refresh_samples)} samples")

    return {
        "name": name,
        "duration_s": round(time.monotonic() - t0, 1),
        "trace_bytes": trace_bytes,
        "gfxinfo": parse_gfxinfo(gfx_out),
        "refresh_hz_median": _median(hz_vals) if sample_refresh else None,
        "refresh_hz_samples": hz_vals if sample_refresh else None,
        "sf_votes": sf_votes[:6] if sample_refresh else None,
    }


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--serial", help="ADB device serial (optional if only one device is connected)")
    ap.add_argument("--out", help="Output .zip path (default: santiago-phone-burst-<timestamp>.zip)")
    ap.add_argument("--duration-scale", type=float, default=1.0, help="Scale burst durations (e.g. 0.5 for quick test)")
    ap.add_argument(
        "--skip-gestures", action="store_true", help="Skip adb shell input gestures (collect passive telemetry only)"
    )
    args = ap.parse_args()

    adb = shutil.which("adb")
    if not adb:
        # Check standard Windows SDK path as a convenience fallback
        win_adb = os.path.join(os.environ.get("USERPROFILE", ""), "Android", "Sdk", "platform-tools", "adb.exe")
        if os.path.isfile(win_adb):
            adb = win_adb
        else:
            sys.exit("adb not found on PATH.")

    serial = pick_device(adb, args.serial)
    stamp = dt.datetime.now().strftime("%Y%m%d-%H%M%S")
    out_zip = os.path.abspath(args.out or f"santiago-phone-burst-{stamp}.zip")
    skipped: list[str] = []

    print(f"Santiago phone burst collector -> device {serial}", flush=True)
    print("Keep the screen unlocked with Santiago open on the map (glass + bottom bar on).", flush=True)

    work_dir = tempfile.mkdtemp(prefix="santiago_phone_burst_")
    try:
        # 1. Device & app metadata
        model = (safe_shell(adb, serial, "model", ["getprop", "ro.product.model"], skipped) or "unknown").strip()
        rel = (
            safe_shell(adb, serial, "android-release", ["getprop", "ro.build.version.release"], skipped) or "?"
        ).strip()
        sdk = (safe_shell(adb, serial, "android-sdk", ["getprop", "ro.build.version.sdk"], skipped) or "?").strip()
        wm = safe_shell(adb, serial, "wm-size", ["wm", "size"], skipped)
        w, h = parse_wm_size(wm)

        pkg_out = safe_shell(adb, serial, "dumpsys-package", ["dumpsys", "package", PKG], skipped) or ""
        ver_m = re.search(r"versionName=([^\s]+)", pkg_out)
        code_m = re.search(r"versionCode=(\d+)", pkg_out)
        uid_m = re.search(r"appId=(\d+)", pkg_out) or re.search(r"userId=(\d+)", pkg_out)
        uid = int(uid_m.group(1)) if uid_m else None
        apk_ver = ver_m.group(1) if ver_m else "unknown"
        apk_code = int(code_m.group(1)) if code_m else None

        if not args.skip_gestures:
            # Bring Santiago to foreground cleanly without clearing state
            run_adb(
                adb, serial, "shell", "monkey", "-p", PKG, "-c", "android.intent.category.LAUNCHER", "1", timeout=15.0
            )
            time.sleep(2.5)

        perf_prof = probe_perfetto_profile(adb, serial, skipped)

        # 2. Before snapshots
        disp_before = safe_shell(adb, serial, "display-before", ["dumpsys", "display"], skipped)
        therm_before = safe_shell(adb, serial, "thermal-before", ["dumpsys", "thermalservice"], skipped)
        batt_before = safe_shell(adb, serial, "battery-before", ["dumpsys", "battery"], skipped)
        bstat_before = safe_shell(
            adb, serial, "batterystats-before", ["dumpsys", "batterystats", PKG], skipped, timeout=45.0
        )
        cpu_before = safe_shell(adb, serial, "cpuinfo-before", ["dumpsys", "cpuinfo"], skipped)
        run_adb(adb, serial, "shell", "dumpsys", "netstats", "--poll", timeout=15.0)
        net_before_raw = safe_shell(adb, serial, "netstats-before", ["dumpsys", "netstats", "detail"], skipped)
        net_before = parse_netstats_uid(net_before_raw, uid)

        for fname, content in (
            ("display_before.txt", disp_before),
            ("thermal_before.txt", therm_before),
            ("battery_before.txt", batt_before),
            ("batterystats_before.txt", bstat_before),
            ("cpuinfo_before.txt", cpu_before),
        ):
            if content:
                with open(os.path.join(work_dir, fname), "w", encoding="utf-8") as fh:
                    fh.write(content)

        # Helper gestures using adb shell input (scaled to screen size)
        def inp(*iargs: str) -> None:
            run_adb(adb, serial, "shell", "input", *iargs, timeout=20.0)

        scale = max(0.3, min(1.5, args.duration_scale))

        def g_map_pan() -> None:
            time.sleep(1.0)
            cx = str(int(w * 0.5))
            y1 = str(int(h * 0.62))
            y2 = str(int(h * 0.32))
            dur = str(int(3000 * scale))
            inp("swipe", cx, y1, cx, y2, dur)
            time.sleep(0.6)
            inp("swipe", cx, y2, cx, y1, dur)

        def g_search() -> None:
            time.sleep(1.0)
            sx, sy = str(int(w * 0.50)), str(int(h * 0.095))
            for _ in range(4):
                inp("tap", sx, sy)
                time.sleep(1.2)
                inp("keyevent", "KEYCODE_BACK")
                time.sleep(1.2)

        def g_bar_settings() -> None:
            time.sleep(1.0)
            mx, my = str(int(w * 0.50)), str(int(h * 0.93))
            sx, sy = str(int(w * 0.75)), str(int(h * 0.93))
            # Slow drag Maps -> Settings and back, then flick Maps -> Settings and back
            inp("swipe", mx, my, sx, sy, "900")
            time.sleep(1.2)
            inp("swipe", sx, sy, mx, my, "900")
            time.sleep(1.2)
            inp("swipe", mx, my, sx, sy, "120")
            time.sleep(1.2)
            inp("swipe", sx, sy, mx, my, "120")

        # 3. Bursts (~1 min total capture time, well under 5 min end-to-end)
        bursts = [
            run_burst(
                "rest",
                int(15000 * scale),
                None,
                adb,
                serial,
                perf_prof,
                work_dir,
                skipped,
                args.skip_gestures,
                sample_refresh=True,
            ),
            run_burst(
                "map-pan",
                int(11000 * scale),
                g_map_pan,
                adb,
                serial,
                perf_prof,
                work_dir,
                skipped,
                args.skip_gestures,
                sample_refresh=True,
            ),
            run_burst(
                "search-open-back",
                int(12000 * scale),
                g_search,
                adb,
                serial,
                perf_prof,
                work_dir,
                skipped,
                args.skip_gestures,
            ),
            run_burst(
                "bar-settings",
                int(11000 * scale),
                g_bar_settings,
                adb,
                serial,
                perf_prof,
                work_dir,
                skipped,
                args.skip_gestures,
            ),
        ]

        # 4. After snapshots
        disp_after = safe_shell(adb, serial, "display-after", ["dumpsys", "display"], skipped)
        therm_after = safe_shell(adb, serial, "thermal-after", ["dumpsys", "thermalservice"], skipped)
        batt_after = safe_shell(adb, serial, "battery-after", ["dumpsys", "battery"], skipped)
        bstat_after = safe_shell(
            adb, serial, "batterystats-after", ["dumpsys", "batterystats", PKG], skipped, timeout=45.0
        )
        cpu_after = safe_shell(adb, serial, "cpuinfo-after", ["dumpsys", "cpuinfo"], skipped)
        run_adb(adb, serial, "shell", "dumpsys", "netstats", "--poll", timeout=15.0)
        net_after_raw = safe_shell(adb, serial, "netstats-after", ["dumpsys", "netstats", "detail"], skipped)
        net_after = parse_netstats_uid(net_after_raw, uid)

        for fname, content in (
            ("display_after.txt", disp_after),
            ("thermal_after.txt", therm_after),
            ("battery_after.txt", batt_after),
            ("batterystats_after.txt", bstat_after),
            ("cpuinfo_after.txt", cpu_after),
        ):
            if content:
                with open(os.path.join(work_dir, fname), "w", encoding="utf-8") as fh:
                    fh.write(content)

        net_delta = None
        if net_before and net_after:
            net_delta = {
                "rx_bytes": max(0, net_after["rx_bytes"] - net_before["rx_bytes"]),
                "tx_bytes": max(0, net_after["tx_bytes"] - net_before["tx_bytes"]),
            }
        else:
            skipped.append("netstats delta: UID stats unavailable")

        meta = {
            "timestamp": dt.datetime.now().isoformat(timespec="seconds"),
            "serial": serial,
            "model": model,
            "android_release": rel,
            "sdk": sdk,
            "screen": f"{w}x{h}",
            "refresh_hz_before": parse_refresh_rate(disp_before),
            "refresh_hz_after": parse_refresh_rate(disp_after),
            "apk_version": apk_ver,
            "apk_code": apk_code,
            "uid": uid,
            "perfetto": perf_prof,
            "thermal_before": parse_thermal(therm_before),
            "thermal_after": parse_thermal(therm_after),
            "battery_before": parse_battery(batt_before),
            "battery_after": parse_battery(batt_after),
            "cpuinfo_app_after": parse_cpuinfo_app(cpu_after),
            "net_delta": net_delta,
            "bursts": bursts,
            "skipped": skipped,
        }
        with open(os.path.join(work_dir, "metadata.json"), "w", encoding="utf-8") as fh:
            json.dump(meta, fh, indent=2)

        # Build human-readable summary
        summary_lines = [
            f"=== Santiago Phone Burst Summary ({meta['timestamp']}) ===",
            f"Device : {model} | Android {rel} (SDK {sdk}) | {w}x{h} @ {meta['refresh_hz_before']}->{meta['refresh_hz_after']} Hz",
            f"App    : {PKG} {apk_ver} (code {apk_code})",
            f"Perfetto: {perf_prof.get('profile', 'disabled')}",
            f"Thermal: status {meta['thermal_before'].get('thermal_status')} -> {meta['thermal_after'].get('thermal_status')} | "
            f"temps {meta['thermal_before'].get('temps_c')} -> {meta['thermal_after'].get('temps_c')}",
            f"Battery: {meta['battery_before'].get('level')}% ({meta['battery_before'].get('temp_c')}C) -> "
            f"{meta['battery_after'].get('level')}% ({meta['battery_after'].get('temp_c')}C)",
            f"Network: {net_delta if net_delta else 'skipped'}",
            f"CPUInfo: {meta['cpuinfo_app_after'] or 'skipped'}",
            "",
            f"{'burst':18s} | {'frames':6s} | {'jank':12s} | {'p50/p95/p99 ms':16s} | {'trace KB':9s}",
            "-" * 72,
        ]
        for b in bursts:
            g = b["gfxinfo"]
            fr_n = g.get("total_frames")
            fr = str(fr_n) if fr_n is not None else "-"
            jk = f"{g['janky_frames']} ({g['janky_pct']:.1f}%)" if "janky_frames" in g else "-"
            pcts = (
                f"{g.get('p50_ms', '-')}/{g.get('p95_ms', '-')}/{g.get('p99_ms', '-')}"
                if fr_n and "p50_ms" in g
                else "-"
            )
            tkb = f"{b['trace_bytes'] / 1024.0:.0f}" if b["trace_bytes"] else "skipped"
            summary_lines.append(f"{b['name']:18s} | {fr:6s} | {jk:12s} | {pcts:16s} | {tkb:9s}")

        refresh_lines = []
        for b in bursts:
            if b.get("refresh_hz_samples") is not None:
                med = b.get("refresh_hz_median")
                vals = b.get("refresh_hz_samples") or []
                refresh_lines.append(f"  {b['name']:10s}: median={med} Hz  samples={vals}")
                for v in b.get("sf_votes") or []:
                    refresh_lines.append(f"    SF vote: {v}")
        if refresh_lines:
            summary_lines += ["", "Active display refresh rate (~1 Hz samples):"] + refresh_lines

        if skipped:
            summary_lines += ["", "Skipped / fallback items:"] + [f"  - {s}" for s in skipped]

        summary_text = "\n".join(summary_lines) + "\n"
        with open(os.path.join(work_dir, "summary.txt"), "w", encoding="utf-8") as fh:
            fh.write(summary_text)
        with open(os.path.join(work_dir, "skipped.txt"), "w", encoding="utf-8") as fh:
            fh.write("\n".join(skipped) + ("\n" if skipped else ""))

        # Pack into one zip
        os.makedirs(os.path.dirname(out_zip) or ".", exist_ok=True)
        with zipfile.ZipFile(out_zip, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            for root_d, _, files in os.walk(work_dir):
                for fn in sorted(files):
                    full = os.path.join(root_d, fn)
                    zf.write(full, arcname=os.path.relpath(full, work_dir))

        print("\n" + summary_text, flush=True)
        print(f"ZIP saved: {out_zip} ({os.path.getsize(out_zip) / (1024 * 1024):.2f} MiB)", flush=True)
    finally:
        shutil.rmtree(work_dir, ignore_errors=True)


if __name__ == "__main__":
    main()
