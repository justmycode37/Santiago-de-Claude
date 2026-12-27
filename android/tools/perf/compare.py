"""Compare two Santiago benchmark result folders.

Prints before/after medians with per-repeat [min..max] spread, delta, % change, and says
"not separated" whenever the per-repeat ranges overlap.
"""
import argparse
import json
import os
import sys
from typing import Any, Optional

KEY_METRICS = [
    ("app_cpu_ms_s", "lower"),
    ("main_cpu_ms_s", "lower"),
    ("rt_cpu_ms_s", "lower"),
    ("gl_cpu_ms_s", "lower"),
    ("other_cpu_ms_s", "lower"),
    ("sf_cpu_ms_s", "lower"),
    ("guest_cpu_ms_s", "lower"),
    ("map_fps", "info"),
    ("ui_fps", "info"),
    ("late_ui_frames", "lower"),
    ("touch_map_iv_p50_ms", "lower"),
    ("touch_map_iv_p95_ms", "lower"),
    ("touch_ui_iv_p50_ms", "lower"),
    ("touch_ui_iv_p95_ms", "lower"),
    ("cpu_ms_per_map_frame", "lower"),
    ("gc_count", "lower"),
    ("net_rx_bytes", "lower"),
    ("net_tx_bytes", "lower"),
    ("host_gpu_rough_pct", "lower"),
    ("first_map_frame_ms", "lower"),
    ("first_5s_cpu_ms", "lower"),
    ("bg_waking_events", "lower"),
]


def _fmt(entry: Optional[dict[str, Any]]) -> str:
    if not entry:
        return "-"
    return f"{entry['median']} [{entry['min']}..{entry['max']}]"


def _verdict(a: dict[str, Any], b: dict[str, Any], direction: str) -> str:
    if min(a.get("n", 0), b.get("n", 0)) < 2:
        return "too few repeats"
    if a["min"] <= b["max"] and b["min"] <= a["max"]:
        return "not separated"
    if direction == "lower":
        return "better" if b["median"] < a["median"] else "worse"
    if direction == "higher":
        return "better" if b["median"] > a["median"] else "worse"
    return "separated"


def compare_dirs(dir_a: str, dir_b: str, only: Optional[list[str]] = None) -> str:
    pa = os.path.join(dir_a, "summary.json")
    pb = os.path.join(dir_b, "summary.json")
    if not os.path.isfile(pa):
        raise FileNotFoundError(f"Missing {pa}")
    if not os.path.isfile(pb):
        raise FileNotFoundError(f"Missing {pb}")
    with open(pa, encoding="utf-8") as fa:
        da = json.load(fa)
    with open(pb, encoding="utf-8") as fb:
        db = json.load(fb)
    la = da.get("label") or os.path.basename(os.path.abspath(dir_a))
    lb = db.get("label") or os.path.basename(os.path.abspath(dir_b))

    common = [s for s in da.get("scenarios", {}) if s in db.get("scenarios", {})]
    if only:
        common = [s for s in common if s in only]

    lines = [
        f"=== Compare: {la} (before) vs {lb} (after) ===",
        f"Before: apk={da.get('apk_version')} glass={da.get('glass')} repeats={da.get('repeats')}",
        f"After : apk={db.get('apk_version')} glass={db.get('glass')} repeats={db.get('repeats')}",
        "Spread: median [min..max]. Overlapping per-repeat ranges are marked 'not separated'.",
        "",
    ]

    for sc in common:
        ma = da["scenarios"][sc].get("summary", {}).get("metrics", {})
        mb = db["scenarios"][sc].get("summary", {}).get("metrics", {})
        lines.append(f"-- {sc}")
        lines.append(
            f"  {'metric':22s} | {'before':22s} | {'after':22s} | {'delta':10s} | {'pct':8s} | verdict"
        )
        lines.append("  " + "-" * 100)
        for key, direction in KEY_METRICS:
            ea, eb = ma.get(key), mb.get(key)
            if not ea or not eb:
                continue
            delta = eb["median"] - ea["median"]
            pct_s = f"{(delta / ea['median'] * 100.0):+.1f}%" if ea["median"] not in (0, None) else "-"
            verdict = _verdict(ea, eb, direction)
            lines.append(
                f"  {key:22s} | {_fmt(ea):22s} | {_fmt(eb):22s} | {delta:+10.2f} | {pct_s:>8s} | {verdict}"
            )
        lines.append("")
    return "\n".join(lines)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("before_dir", help="Path to before result directory")
    ap.add_argument("after_dir", help="Path to after result directory")
    ap.add_argument("--only", help="Comma-separated scenario names to compare")
    args = ap.parse_args()
    only = [s.strip() for s in args.only.split(",") if s.strip()] if args.only else None
    print(compare_dirs(args.before_dir, args.after_dir, only=only))


if __name__ == "__main__":
    main()
