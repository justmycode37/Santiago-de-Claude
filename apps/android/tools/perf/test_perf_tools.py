"""Offline unit tests for apps/android/tools/perf/ parsers and comparison logic (no device needed)."""

import json
import os
import sys
import tempfile
import unittest
from types import SimpleNamespace

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

import analyze
import common
import compare
import phone_burst


class TestPerfTools(unittest.TestCase):
    def test_api37_dispatch_input_event_parsing(self):
        # API 37 appends "deviceId=... source=... id=..." after the action
        slices = [
            SimpleNamespace(ts=100, dur=5, name="dispatchInputEvent MotionEvent DOWN deviceId=2 source=0x1002 id=0x1"),
            SimpleNamespace(ts=120, dur=3, name="dispatchInputEvent MotionEvent MOVE deviceId=2 source=0x1002 id=0x2"),
            SimpleNamespace(ts=140, dur=3, name="dispatchInputEvent MotionEvent MOVE deviceId=2 source=0x1002 id=0x3"),
            SimpleNamespace(ts=160, dur=4, name="dispatchInputEvent MotionEvent UP deviceId=2 source=0x1002 id=0x4"),
            SimpleNamespace(ts=300, dur=5, name="dispatchInputEvent MotionEvent DOWN"),
            SimpleNamespace(ts=350, dur=4, name="dispatchInputEvent MotionEvent CANCEL"),
        ]
        contacts = analyze.parse_touch_contacts(slices)
        self.assertEqual(len(contacts), 2)
        self.assertEqual(contacts[0]["down"], 100)
        self.assertEqual(contacts[0]["up"], 164)
        self.assertEqual(contacts[0]["moves"], 2)
        self.assertEqual(contacts[1]["down"], 300)
        self.assertEqual(contacts[1]["up"], 354)

    def test_thread_classification_maplibre_gl(self):
        threads = [
            SimpleNamespace(utid=1, tid=1000, name="iroute.santiago"),
            SimpleNamespace(utid=2, tid=1005, name="RenderThread"),
            SimpleNamespace(utid=3, tid=1020, name="RenderThread 69"),
            SimpleNamespace(utid=4, tid=1030, name="Worker 1"),
        ]
        cls = analyze.identify_threads(threads, [], pid=1000)
        self.assertEqual(cls["main_utid"], 1)
        self.assertEqual(cls["rt_utid"], 2)
        self.assertEqual(cls["gl_utid"], 3)

    def test_compare_not_separated_and_better(self):
        with tempfile.TemporaryDirectory() as tmp:
            da = os.path.join(tmp, "a")
            db = os.path.join(tmp, "b")
            os.makedirs(da)
            os.makedirs(db)
            sum_a = {
                "label": "before",
                "apk_version": "1",
                "glass": "on",
                "repeats": 3,
                "scenarios": {
                    "rest-vehicles": {
                        "summary": {
                            "metrics": {
                                "app_cpu_ms_s": {"median": 400.0, "min": 380.0, "max": 420.0, "n": 3},
                                "gl_cpu_ms_s": {"median": 300.0, "min": 290.0, "max": 310.0, "n": 3},
                            }
                        }
                    }
                },
            }
            sum_b = {
                "label": "after",
                "apk_version": "2",
                "glass": "on",
                "repeats": 3,
                "scenarios": {
                    "rest-vehicles": {
                        "summary": {
                            "metrics": {
                                "app_cpu_ms_s": {"median": 390.0, "min": 370.0, "max": 405.0, "n": 3},
                                "gl_cpu_ms_s": {"median": 120.0, "min": 110.0, "max": 130.0, "n": 3},
                            }
                        }
                    }
                },
            }
            with open(os.path.join(da, "summary.json"), "w", encoding="utf-8") as fa:
                json.dump(sum_a, fa)
            with open(os.path.join(db, "summary.json"), "w", encoding="utf-8") as fb:
                json.dump(sum_b, fb)
            txt = compare.compare_dirs(da, db)
            self.assertIn("not separated", txt)
            self.assertIn("better", txt)

    def test_slow_emulator_clock_is_refused(self):
        adb = common.Adb.__new__(common.Adb)
        adb.serial = "emulator-5556"
        for clock, slow in (("tsc", False), ("arch_sys_counter", False), ("", False), ("hpet", True)):
            adb.shell = lambda *args, value=clock: value + "\n"
            if slow:
                self.assertRaises(SystemExit, adb.require_fast_clock)
            else:
                adb.require_fast_clock()

    def test_phone_burst_parsers_handle_missing_and_valid(self):
        self.assertEqual(phone_burst.parse_wm_size("Physical size: 1440x3120\n"), (1440, 3120))
        self.assertEqual(phone_burst.parse_wm_size(None), (1080, 2400))
        self.assertEqual(phone_burst.parse_refresh_rate("renderFrameRate 120.00"), 120.0)
        self.assertIsNone(phone_burst.parse_refresh_rate("nothing here"))
        g = phone_burst.parse_gfxinfo(
            "Total frames rendered: 120\nJanky frames: 6 (5.00%)\n"
            "50th percentile: 7ms\n95th percentile: 14ms\n99th percentile: 21ms\n"
        )
        self.assertEqual(g["total_frames"], 120)
        self.assertEqual(g["janky_frames"], 6)
        self.assertEqual(g["p95_ms"], 14)
        ns = phone_burst.parse_netstats_uid(
            "  ident=[...] uid=10237 set=FOREGROUND tag=0x0\n"
            "    NetworkStatsHistory: bucketDuration=7200\n"
            "      st=1 rb=1000 rp=1 tb=250 tp=1 op=0\n"
            "  ident=[...] uid=10237 set=FOREGROUND tag=0xffffff82\n"
            "      st=1 rb=9999 rp=1 tb=9999 tp=1 op=0\n",
            10237,
        )
        self.assertEqual(ns, {"rx_bytes": 1000, "tx_bytes": 250})
        pq = phone_burst.parse_perfetto_query(
            "DATA SOURCES REGISTERED:\nNAME PRODUCER\n=== ===\n"
            "android.power perfetto.traced_probes (2)\n"
            "android.surfaceflinger.frametimeline /system/bin/surfaceflinger (3)\n"
            "linux.ftrace perfetto.traced_probes (2)\n"
        )
        self.assertEqual(pq, {"android.power", "android.surfaceflinger.frametimeline", "linux.ftrace"})
        self.assertEqual(phone_burst.parse_refresh_rate("mActiveRenderFrameRate=30.00"), 30.0)
        self.assertEqual(phone_burst.parse_refresh_rate("mActiveSfDisplayMode=DisplayMode{id=1, fps=120.0}"), 120.0)
        votes = phone_burst.parse_sf_votes(
            "SurfaceView[app.omniroute.santiago/app.omniroute.santiago.MainActivity]#123\n"
            "  FrameRate: 30.00 fps (vote=ExplicitExact, compatibility=FIXED_SOURCE)\n"
        )
        self.assertEqual(len(votes), 1)
        self.assertIn("30.00 fps", votes[0])


if __name__ == "__main__":
    unittest.main()
