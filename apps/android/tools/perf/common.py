"""Shared helpers for the Santiago Android benchmark suite."""

import json
import os
import re
import shutil
import subprocess
import threading
import time
from typing import Any, Optional

PKG = "app.omniroute.santiago"
DEFAULT_SERIAL = "emulator-5556"
DEFAULT_ADB = os.path.join(
    os.environ.get("USERPROFILE", ""),
    "Android",
    "Sdk",
    "platform-tools",
    "adb.exe",
)
# The checkout that keeps the shared lock, the results and the Python venv. In a worktree, name the main one.
MAIN_CHECKOUT = os.environ.get("SANTIAGO_CHECKOUT") or os.path.abspath(
    os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "..", "..")
)
HEAVY_PY = os.path.join(MAIN_CHECKOUT, "apps", "android", "build", "perf-opt", "heavy.py")
DEFAULT_RESULTS_DIR = os.path.join(MAIN_CHECKOUT, "apps", "android", "build", "perf-opt", "results")
DEFAULT_APK = os.path.join(
    MAIN_CHECKOUT,
    "apps",
    "android",
    "build",
    "deliveries",
    "Santiago-0.3.512080-b8755730d.apk",
)
DISPLAY_HZ = 60.0
ZURICH_HB = (8.5402, 47.3779)  # (lon, lat) for adb emu geo fix


def resolve_adb(adb_path: Optional[str] = None) -> str:
    if adb_path and os.path.isfile(adb_path):
        return adb_path
    if os.path.isfile(DEFAULT_ADB):
        return DEFAULT_ADB
    found = shutil.which("adb")
    if found:
        return found
    raise FileNotFoundError("adb executable not found; pass --adb or add adb to PATH")


def resolve_agent_device(path: Optional[str] = None) -> str:
    cand = path or os.environ.get("SANTIAGO_AGENT_DEVICE")
    if cand and os.path.isfile(cand):
        return cand
    raise FileNotFoundError(
        "agent-device.cmd not provided; pass --agent-device <path> (from device_open) or set SANTIAGO_AGENT_DEVICE"
    )


def perfetto_config(duration_ms: int, mode: str = "full") -> str:
    """Build a Perfetto text config for the emulator (API 37)."""
    if mode == "background":
        return (
            "buffers { size_kb: 32768 fill_policy: RING_BUFFER }\n"
            'data_sources { config { name: "linux.process_stats" '
            "process_stats_config { scan_all_processes_on_start: true } } }\n"
            'data_sources { config { name: "linux.ftrace" ftrace_config {\n'
            '  ftrace_events: "sched/sched_switch"\n'
            '  ftrace_events: "sched/sched_waking"\n'
            "} } }\n"
            f"duration_ms: {int(duration_ms)}\n"
        )
    return (
        "buffers { size_kb: 65536 fill_policy: RING_BUFFER }\n"
        'data_sources { config { name: "android.surfaceflinger.frametimeline" } }\n'
        'data_sources { config { name: "linux.process_stats" '
        "process_stats_config { scan_all_processes_on_start: true proc_stats_poll_ms: 500 } } }\n"
        'data_sources { config { name: "linux.ftrace" ftrace_config {\n'
        '  atrace_categories: "gfx"\n'
        '  atrace_categories: "view"\n'
        '  atrace_categories: "input"\n'
        '  atrace_categories: "dalvik"\n'
        '  atrace_categories: "am"\n'
        '  atrace_categories: "wm"\n'
        f'  atrace_apps: "{PKG}"\n'
        '  ftrace_events: "sched/sched_switch"\n'
        '  ftrace_events: "sched/sched_waking"\n'
        "} } }\n"
        f"duration_ms: {int(duration_ms)}\n"
    )


class Adb:
    def __init__(self, serial: str = DEFAULT_SERIAL, adb_path: Optional[str] = None):
        self.serial = serial
        self.exe = resolve_adb(adb_path)

    def run(
        self,
        *args: str,
        input_bytes: Optional[bytes] = None,
        timeout: float = 60.0,
        check: bool = True,
    ) -> subprocess.CompletedProcess:
        cmd = [self.exe, "-s", self.serial, *args]
        return subprocess.run(
            cmd,
            input=input_bytes,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=timeout,
            check=check,
        )

    def shell(self, *args: str, timeout: float = 30.0, check: bool = False) -> str:
        cp = self.run("shell", *args, timeout=timeout, check=check)
        return cp.stdout.decode("utf-8", "replace")

    def require_fast_clock(self) -> None:
        """An emulator that boots while the computer is busy may drop the TSC for good. Every clock read then leaves the
        virtual machine, everything runs several times slower, and the numbers say nothing about the app."""
        clock = self.shell("cat", "/sys/devices/system/clocksource/clocksource0/current_clocksource").strip()
        if clock in ("hpet", "acpi_pm", "pit", "jiffies"):
            raise SystemExit(
                f"{self.serial} reads the time from '{clock}' and is far too slow to measure on. "
                "Restart the emulator while the computer is idle."
            )

    def install_apk(self, apk_path: str) -> None:
        if not os.path.isfile(apk_path):
            raise FileNotFoundError(f"APK not found: {apk_path}")
        cp = self.run("install", "-r", apk_path, timeout=180.0, check=False)
        out = (cp.stdout + cp.stderr).decode("utf-8", "replace")
        if cp.returncode == 0 and "Success" in out:
            return
        # Allowed on this emulator when downgrade/signature blocks -r
        self.run("uninstall", PKG, timeout=60.0, check=False)
        cp2 = self.run("install", apk_path, timeout=180.0, check=False)
        out2 = (cp2.stdout + cp2.stderr).decode("utf-8", "replace")
        if cp2.returncode != 0 or "Success" not in out2:
            raise RuntimeError(f"adb install failed:\n{out}\nRetry after uninstall:\n{out2}")

    def package_info(self) -> dict[str, Any]:
        out = self.shell("dumpsys", "package", PKG)
        ver_name = re.search(r"versionName=([^\s]+)", out)
        ver_code = re.search(r"versionCode=(\d+)", out)
        app_id = re.search(r"appId=(\d+)", out) or re.search(r"userId=(\d+)", out)
        return {
            "versionName": ver_name.group(1) if ver_name else None,
            "versionCode": int(ver_code.group(1)) if ver_code else None,
            "uid": int(app_id.group(1)) if app_id else None,
        }

    def pidof(self) -> Optional[int]:
        out = self.shell("pidof", PKG).strip()
        if not out:
            return None
        try:
            return int(out.split()[0])
        except ValueError:
            return None

    def force_stop(self) -> None:
        self.shell("am", "force-stop", PKG)

    def geo_fix(self, lon: float, lat: float) -> None:
        self.run("emu", "geo", "fix", f"{lon:.6f}", f"{lat:.6f}", timeout=15.0, check=False)

    def read_proc_cpu_ticks(self, pid: int) -> Optional[dict[str, Any]]:
        """Read utime + stime (clock ticks, 100 Hz on Android) for process and per-thread."""
        stat = self.shell("cat", f"/proc/{pid}/stat").strip()
        if not stat or "No such file" in stat:
            return None
        rparen = stat.rfind(")")
        if rparen < 0:
            return None
        fields = stat[rparen + 2 :].split()
        if len(fields) < 15:
            return None
        utime, stime = int(fields[11]), int(fields[12])
        # Also read per-thread CPU ticks in one shell invocation
        script = (
            f'for f in /proc/{pid}/task/*/stat; do '
            'tid=$(basename $(dirname "$f")); '
            'c=$(cat "/proc/' + str(pid) + '/task/$tid/comm" 2>/dev/null); '
            's=$(cat "$f" 2>/dev/null); '
            'echo "$tid|$c|$s"; done'
        )
        raw = self.shell(script)
        threads = {}
        for line in raw.splitlines():
            parts = line.split("|", 2)
            if len(parts) != 3:
                continue
            tid_s, comm, sline = parts
            rp = sline.rfind(")")
            if rp < 0:
                continue
            fs = sline[rp + 2 :].split()
            if len(fs) < 15:
                continue
            threads[int(tid_s)] = {
                "name": comm.strip(),
                "utime": int(fs[11]),
                "stime": int(fs[12]),
            }
        return {"pid": pid, "utime": utime, "stime": stime, "threads": threads}

    def read_netstats_uid(self, uid: Optional[int]) -> dict[str, int]:
        """Force netstats poll and sum FOREGROUND+BACKGROUND tag=0x0 rx/tx bytes for uid."""
        if uid is None:
            return {"rx_bytes": 0, "tx_bytes": 0}
        self.shell("dumpsys", "netstats", "--poll")
        out = self.shell("dumpsys", "netstats", "detail", timeout=30.0)
        cur = None
        rx = 0
        tx = 0
        for line in out.splitlines():
            m = re.search(r"uid=(\d+)\s+set=(\w+)\s+tag=(0x[0-9a-fA-F]+)", line)
            if m:
                cur = (int(m.group(1)), m.group(2), m.group(3).lower())
            elif cur and cur[0] == uid and cur[2] == "0x0":
                m2 = re.search(r"\brb=(\d+)\b.*\btb=(\d+)\b", line)
                if m2:
                    rx += int(m2.group(1))
                    tx += int(m2.group(2))
        return {"rx_bytes": rx, "tx_bytes": tx}

    def read_alarm_wakeups(self) -> int:
        """Count alarm wakeups attributed to PKG from dumpsys alarm."""
        out = self.shell("dumpsys", "alarm", timeout=20.0)
        total = 0
        for line in out.splitlines():
            if PKG in line:
                m = re.search(r"(\d+)\s+wakeups", line)
                if m:
                    total += int(m.group(1))
        return total

    def read_display_hz(self) -> float:
        out = self.shell("dumpsys", "display")
        m = re.search(r"renderFrameRate\s+([0-9.]+)", out) or re.search(r"fps=([0-9.]+)", out)
        if m:
            try:
                val = float(m.group(1))
                if 20.0 <= val <= 240.0:
                    return val
            except ValueError:
                pass
        return DISPLAY_HZ

    def start_perfetto(self, config_text: str, remote_path: str) -> subprocess.Popen:
        cmd = [
            self.exe,
            "-s",
            self.serial,
            "shell",
            "perfetto",
            "-c",
            "-",
            "--txt",
            "-o",
            remote_path,
        ]
        proc = subprocess.Popen(
            cmd,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        assert proc.stdin is not None
        proc.stdin.write(config_text.encode("ascii"))
        proc.stdin.close()
        return proc

    def pull_and_remove(self, remote_path: str, local_path: str) -> None:
        os.makedirs(os.path.dirname(os.path.abspath(local_path)), exist_ok=True)
        self.run("pull", remote_path, local_path, timeout=120.0, check=True)
        self.shell("rm", "-f", remote_path)

    def recent_glass_logcat(self, tail: int = 80) -> list[str]:
        out = self.shell("logcat", "-d", "-t", str(tail), "-s", "GlassLayer", "GlassRenderer")
        return [l.strip() for l in out.splitlines() if l.strip() and not l.startswith("---------")]


class HostGpuSampler:
    """Rough host GPU utilisation sampler via nvidia-smi (not guest GPU time)."""

    def __init__(self, interval_s: float = 0.25):
        self.interval_s = interval_s
        self.samples: list[dict[str, float]] = []
        self._stop = threading.Event()
        self._thread: Optional[threading.Thread] = None
        self.available = shutil.which("nvidia-smi") is not None

    def start(self) -> None:
        if not self.available:
            return
        self._stop.clear()
        self.samples = []
        self._thread = threading.Thread(target=self._loop, daemon=True)
        self._thread.start()

    def _loop(self) -> None:
        while not self._stop.is_set():
            t0 = time.monotonic()
            try:
                cp = subprocess.run(
                    [
                        "nvidia-smi",
                        "--query-gpu=utilization.gpu,utilization.memory,memory.used",
                        "--format=csv,noheader,nounits",
                    ],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.DEVNULL,
                    timeout=2.0,
                    check=False,
                )
                line = cp.stdout.decode("utf-8", "replace").strip().splitlines()
                if line:
                    parts = [p.strip() for p in line[0].split(",")]
                    if len(parts) >= 3:
                        self.samples.append(
                            {
                                "ts": time.time(),
                                "gpu_pct": float(parts[0]),
                                "mem_pct": float(parts[1]),
                                "mem_mib": float(parts[2]),
                            }
                        )
            except Exception:
                pass
            wait = self.interval_s - (time.monotonic() - t0)
            if wait > 0:
                self._stop.wait(wait)

    def stop(self) -> dict[str, Any]:
        if self._thread:
            self._stop.set()
            self._thread.join(timeout=3.0)
            self._thread = None
        if not self.samples:
            return {
                "available": self.available,
                "n": 0,
                "gpu_pct_median": None,
                "gpu_pct_mean": None,
                "gpu_pct_max": None,
            }
        vals = sorted(s["gpu_pct"] for s in self.samples)
        mid = len(vals) // 2
        med = vals[mid] if len(vals) % 2 == 1 else (vals[mid - 1] + vals[mid]) / 2.0
        return {
            "available": True,
            "n": len(vals),
            "gpu_pct_median": round(med, 1),
            "gpu_pct_mean": round(sum(vals) / len(vals), 1),
            "gpu_pct_max": round(max(vals), 1),
        }


class AgentDevice:
    """Wrapper around the bound agent-device.cmd returned by device_open."""

    def __init__(self, cmd_path: str):
        self.cmd_path = resolve_agent_device(cmd_path)

    def run(self, *args: str, timeout: float = 45.0, check: bool = True) -> subprocess.CompletedProcess:
        cmd = ["cmd", "/c", self.cmd_path, *args]
        cp = subprocess.run(
            cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=timeout,
            check=False,
        )
        if check and cp.returncode != 0:
            err = (cp.stdout + cp.stderr).decode("utf-8", "replace")
            raise RuntimeError(f"agent-device {' '.join(args)} failed ({cp.returncode}):\n{err}")
        return cp

    def open(self, pkg: str = PKG, relaunch: bool = False) -> str:
        args = ["open", pkg]
        if relaunch:
            args.append("--relaunch")
        return self.run(*args, timeout=60.0).stdout.decode("utf-8", "replace")

    def home(self) -> None:
        self.run("home", timeout=20.0)

    def back(self, settle: bool = False) -> None:
        args = ["back"]
        if settle:
            args.append("--settle")
        self.run(*args, timeout=25.0)

    def press_xy(self, x: int, y: int, settle: bool = False, double_tap: bool = False) -> None:
        args = ["press", str(int(x)), str(int(y))]
        if double_tap:
            args.append("--double-tap")
        if settle:
            args.append("--settle")
        self.run(*args, timeout=25.0)

    def press_ref(self, ref: str, settle: bool = False) -> None:
        r = ref if ref.startswith("@") else f"@{ref}"
        args = ["press", r]
        if settle:
            args.append("--settle")
        self.run(*args, timeout=35.0)
        if not settle:
            time.sleep(0.8)

    def swipe(
        self,
        x1: int,
        y1: int,
        x2: int,
        y2: int,
        count: int = 1,
        pause_ms: int = 0,
        pattern: Optional[str] = None,
        no_stab: bool = True,
    ) -> None:
        args = ["swipe", str(x1), str(y1), str(x2), str(y2)]
        if count > 1:
            args += ["--count", str(count)]
        if pause_ms > 0:
            args += ["--pause-ms", str(pause_ms)]
        if pattern:
            args += ["--pattern", pattern]
        if no_stab:
            args.append("--no-post-gesture-stabilization")
        self.run(*args, timeout=45.0)

    def pan(self, x: int, y: int, dx: int, dy: int, duration_ms: int) -> None:
        self.run(
            "gesture",
            "pan",
            str(x),
            str(y),
            str(dx),
            str(dy),
            str(int(duration_ms)),
            timeout=max(30.0, duration_ms / 1000.0 + 20.0),
        )

    def pinch(self, scale: float, x: int, y: int) -> None:
        self.run("gesture", "pinch", f"{scale:.2f}", str(x), str(y), timeout=30.0)

    def screenshot(self, path: str) -> None:
        os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
        self.run("screenshot", path, timeout=30.0)

    def snapshot(self) -> dict[str, Any]:
        cp = self.run("snapshot", "-i", "--json", timeout=30.0)
        text = cp.stdout.decode("utf-8", "replace")
        start = text.find("{")
        if start < 0:
            raise RuntimeError(f"Invalid snapshot JSON:\n{text[:400]}")
        return json.loads(text[start:])

    @staticmethod
    def find_node(
        snap: dict[str, Any],
        label_contains: str,
        exact: bool = False,
        kind: Optional[str] = None,
    ) -> Optional[dict[str, Any]]:
        nodes = snap.get("data", {}).get("nodes", [])
        target = label_contains.lower()
        for n in nodes:
            if kind and n.get("kind") != kind:
                continue
            lbl = (n.get("label") or "").lower()
            txt = (n.get("text") or "").lower()
            if exact:
                if lbl == target or txt == target:
                    return n
            else:
                if target in lbl or target in txt:
                    return n
        return None

    @staticmethod
    def center(node: dict[str, Any]) -> tuple[int, int]:
        r = node["rect"]
        return int(r["x"] + r["width"] / 2), int(r["y"] + r["height"] / 2)

    @staticmethod
    def parent_or_self(snap: dict[str, Any], node: dict[str, Any]) -> dict[str, Any]:
        nodes = snap.get("data", {}).get("nodes", [])
        pidx = node.get("parentIndex")
        if pidx is not None and 0 <= pidx < len(nodes):
            parent = nodes[pidx]
            if parent.get("hittable"):
                return parent
        return node

    def ensure_on_map(self, max_backs: int = 4) -> dict[str, Any]:
        for _ in range(max_backs + 1):
            snap = self.snapshot()
            if self.find_node(snap, "Search places") and self.find_node(snap, "Map. Drag with two fingers"):
                return snap
            maps_tab = self.find_node(snap, "Maps", exact=True)
            if maps_tab and not maps_tab.get("checked"):
                self.press_ref(maps_tab["ref"], settle=False)
                continue
            done_btn = self.find_node(snap, "Done", exact=True)
            if done_btn:
                self.press_ref(done_btn["ref"], settle=False)
                continue
            self.back(settle=False)
            time.sleep(0.8)
        return self.snapshot()

    def open_settings(self) -> dict[str, Any]:
        snap = self.snapshot()
        if self.find_node(snap, "Jump to section"):
            return snap
        st_tab = self.find_node(snap, "Settings", exact=True)
        if st_tab:
            self.press_ref(st_tab["ref"], settle=False)
            snap = self.snapshot()
            if self.find_node(snap, "Jump to section"):
                return snap
        more = self.find_node(snap, "More", exact=True)
        if more:
            self.press_ref(more["ref"], settle=False)
            snap = self.snapshot()
            st_btn = self.find_node(snap, "Settings", exact=True)
            if st_btn:
                self.press_ref(st_btn["ref"], settle=False)
                return self.snapshot()
        raise RuntimeError("Could not navigate to Settings")

    def configure_app(
        self,
        glass: Optional[bool] = None,
        bottom_bar: Optional[bool] = None,
        live_vehicles: Optional[bool] = None,
        ensure_3d: bool = False,
    ) -> dict[str, Any]:
        """Ensure Liquid Glass, Bottom map bar, Live vehicles, and optional 3D layers match desired states."""
        # Fast check: see if bottom bar is already present on map
        cur_snap = self.ensure_on_map()
        has_bar = (
            self.find_node(cur_snap, "Maps", exact=True) is not None
            and self.find_node(cur_snap, "Settings", exact=True) is not None
        )
        need_bar_change = bottom_bar is not None and (has_bar != bottom_bar)

        snap = self.open_settings()
        # 1. Liquid Glass
        if glass is not None:
            app_node = self.find_node(snap, "Liquid Glass")
            if app_node is None:
                jmp = self.find_node(snap, "Jump to section")
                if jmp:
                    self.press_ref(jmp["ref"], settle=False)
                    snap = self.snapshot()
                    pp = self.find_node(snap, "Personal preferences")
                    if pp:
                        self.press_ref(self.parent_or_self(snap, pp)["ref"], settle=False)
                        snap = self.snapshot()
                app_node = self.find_node(snap, "Liquid Glass")
            if app_node is not None:
                is_on = "off" not in (app_node.get("label") or "").lower()
                if is_on != glass:
                    btn = self.parent_or_self(snap, app_node)
                    self.press_ref(btn["ref"], settle=False)
                    esnap = self.snapshot()
                    sw = self.find_node(esnap, "Liquid Glass")
                    if sw is not None:
                        sw_parent = self.parent_or_self(esnap, sw)
                        if bool(sw_parent.get("checked")) != glass:
                            self.press_ref(sw_parent["ref"], settle=False)
                    esnap = self.snapshot()
                    done = self.find_node(esnap, "Done", exact=True)
                    if done:
                        self.press_ref(done["ref"], settle=False)
                    else:
                        self.back(settle=False)
                        time.sleep(0.8)
                    snap = self.snapshot()

        # 2. Bottom map bar, Live vehicles, and 3D buildings/stations (only navigate if needed)
        if need_bar_change or ensure_3d or (live_vehicles is not None and not has_bar):
            jmp = self.find_node(snap, "Jump to section")
            if jmp:
                self.press_ref(jmp["ref"], settle=False)
                jsnap = self.snapshot()
                md = self.find_node(jsnap, "Map and display")
                if md:
                    self.press_ref(self.parent_or_self(jsnap, md)["ref"], settle=False)
                    snap = self.snapshot()

            if live_vehicles is not None:
                lv = self.find_node(snap, "Live vehicles", exact=True)
                if lv:
                    row = self.parent_or_self(snap, lv)
                    if bool(row.get("checked")) != live_vehicles:
                        self.press_ref(row["ref"], settle=False)
                        snap = self.snapshot()

            if ensure_3d:
                for lbl in ("3D stations when tilted", "3D buildings"):
                    node = self.find_node(snap, lbl)
                    if node:
                        row = self.parent_or_self(snap, node)
                        if not bool(row.get("checked")):
                            self.press_ref(row["ref"], settle=False)
                            snap = self.snapshot()

            if bottom_bar is not None:
                bb = self.find_node(snap, "Bottom map bar")
                if bb:
                    row = self.parent_or_self(snap, bb)
                    if bool(row.get("checked")) != bottom_bar:
                        self.press_ref(row["ref"], settle=False)
                        snap = self.snapshot()

        res = self.ensure_on_map()
        if live_vehicles is not None and has_bar and not need_bar_change and not ensure_3d:
            res = self.set_live_vehicles_via_layers(live_vehicles)
        return res

    def set_live_vehicles_via_layers(self, enabled: bool) -> dict[str, Any]:
        """Quickly toggle Live vehicles from the Map layers drawer (requires bottom bar)."""
        snap = self.ensure_on_map()
        maps_tab = self.find_node(snap, "Maps", exact=True)
        if not maps_tab:
            return self.configure_app(live_vehicles=enabled)
        mx, my = self.center(maps_tab)
        self.pan(mx, my, 0, -550, 500)
        time.sleep(0.7)
        lsnap = self.snapshot()
        lv = self.find_node(lsnap, "Live vehicles", exact=True)
        if lv:
            row = self.parent_or_self(lsnap, lv)
            if bool(row.get("checked")) != enabled:
                self.press_ref(row["ref"], settle=False)
        self.back(settle=False)
        time.sleep(0.8)
        return self.ensure_on_map()

    def ensure_flat_map(self) -> dict[str, Any]:
        """Reset 3D tilt / rotation to flat north-up 2D via the compass button when present."""
        snap = self.ensure_on_map()
        compass = self.find_node(snap, "Turn the map north up")
        if compass:
            self.press_ref(self.parent_or_self(snap, compass)["ref"], settle=False)
            time.sleep(1.5)
            snap = self.snapshot()
        return snap

    def ensure_tilted_map(self) -> dict[str, Any]:
        """Tilt the map into 3D (45 deg) via double-tap on empty map, verified by compass appearance."""
        snap = self.ensure_on_map()
        if self.find_node(snap, "Turn the map north up"):
            return snap
        vp = snap.get("data", {}).get("viewport", {"width": 1080, "height": 2400})
        w, h = int(vp["width"]), int(vp["height"])
        for fx, fy in ((0.25, 0.35), (0.75, 0.35), (0.50, 0.55)):
            self.press_xy(int(w * fx), int(h * fy), double_tap=True)
            time.sleep(1.5)
            snap = self.snapshot()
            if self.find_node(snap, "Turn the map north up"):
                return snap
        return snap

    def position_zurich_hb(self, adb: Adb, zoom_in: bool = True) -> dict[str, Any]:
        """Set emulator GPS to Zurich HB, reset to flat 2D north-up, and zoom to ~z16."""
        adb.geo_fix(*ZURICH_HB)
        snap = self.ensure_flat_map()
        vp = snap.get("data", {}).get("viewport", {"width": 1080, "height": 2400})
        cx, cy = int(vp["width"] / 2), int(vp["height"] / 2)
        # Zoom out first so Show my location always lands at the same default zoom (~z14.5)
        self.pinch(0.35, cx, cy)
        time.sleep(0.6)
        self.pinch(0.35, cx, cy)
        time.sleep(0.6)
        snap = self.snapshot()
        loc = self.find_node(snap, "Show my location")
        if loc:
            row = self.parent_or_self(snap, loc)
            self.press_ref(row["ref"], settle=False)
            time.sleep(2.0)
        if zoom_in:
            # Default locate zoom (~14.5) + log2(2.4) ~= zoom 15.8-16.0 over Zurich HB
            self.pinch(2.4, cx, cy)
            time.sleep(3.5)
        return self.ensure_flat_map()
