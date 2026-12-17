"""Score upcoming GetTrip forecasts against measured arrivals, or timing-only position error along Bern hops.

  forecast_error.py SNAPSHOT.json [...]                     # arrival forecast error CSV
  forecast_error.py --position CACHE PROFILE.csv.gz DAY ... # Bern hop position error CSV
"""
import argparse
import csv
import datetime as dt
import gzip
import json
import math
import sys
from collections import defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from google.protobuf import json_format  # noqa: E402
from kante_client import message, pb, word  # noqa: E402

LONG_DISTANCE = {"IC", "ICE", "ICN", "IR", "IRE", "EC", "EN", "NJ", "TGV", "RJ", "RJX", "PE", "EXT"}


def from_old_api(raw):
    """Convert an old JSON /api/trip snapshot dict to pb.Trip with fields needed for scoring."""
    def call(c):
        out = {k: c[k] for k in ("seq", "live", "skipped") if k in c}
        for t in ("arr", "dep"):
            delay = c.get(t + "DelayS")
            if c.get(t) is not None:
                out[t] = c[t] + (delay or 0)
                if delay is not None or not c.get("live"):
                    out["aimed" + t.capitalize()] = c[t]
        return out
    info = {k: v for k, v in (raw.get("liveInfo") or {}).items()
            if k in ("state", "observedSeq", "observedKind", "ageS", "inaccurate", "congestion") and v is not None}
    mode = (raw.get("line") or {}).get("mode")
    return message(pb.Trip, {
        "tripId": raw["tripId"], "serviceDate": raw["serviceDate"], "cancelled": bool(raw.get("cancelled")),
        "line": {"mode": mode} if mode else {}, "liveInfo": info, "calls": [call(c) for c in raw.get("calls", [])],
    })


def live_arr(c):
    return (c.arr, c.aimed_arr) if c.live and c.HasField("arr") and c.HasField("aimed_arr") else None


def distance(mode, category, length, duration, age):
    """Metres along a hop shape at `age` s (mirrors motion.rs profile/share_at)."""
    if age >= duration:
        return length
    accel, brake, vmax = {
        "tram": (1.2, 1.2, 19.5), "bus": (1.0, 1.1, 22.0),
        "train": (0.5, 0.6, 55.0) if category in LONG_DISTANCE else (0.9, 0.8, 44.0),
    }[mode]
    c = 0.5 / accel + 0.5 / brake
    disc = duration ** 2 - 4 * c * length
    v = (duration - math.sqrt(max(0.0, disc))) / (2 * c) if disc >= -0.01 else 0.0
    if not 0 < v <= vmax:
        v = length / (0.75 * duration)
        accel = brake = v / (0.25 * duration)
    if age < v / accel:
        return 0.5 * accel * age ** 2
    if age < duration - v / brake:
        return v * (age - 0.5 * v / accel)
    return length - 0.5 * brake * (duration - age) ** 2


def run_position(cache, profile, days):
    with Path(__file__).with_name("bern-hops.csv").open() as f:
        shapes = {(r["mode"], r["a"], r["b"]): (r["category"], int(r["length_m"])) for r in csv.DictReader(f)}
    pairs = {(a, b) for _, a, b in shapes}
    med = {}
    with gzip.open(profile, "rt") as f:
        for r in csv.DictReader(f):
            if (r["a"], r["b"]) in pairs and int(r["n"]) >= 5:
                med[r["a"], r["b"], r["daytype"], r["hour"]] = int(r["median_s"])
    stats = defaultdict(lambda: [0, 0.0, 0.0])
    for day in days:
        daytype = str(max(0, day.weekday() - 4))
        with gzip.open(cache / f"{day}.v3.tsv.gz", "rt") as f:
            for row in f:
                if not row.startswith("H"):
                    continue
                _, mode, a, b, hour, sched, actual = row.split()
                shape = shapes.get((mode, a, b))
                if not shape:
                    continue
                actual = int(actual)
                before = med.get((a, b, "*", "*"), int(sched))
                after = med.get((a, b, daytype, hour), before)
                for age in (15, 60, 120):
                    if age >= actual:
                        continue
                    ref, old, new = (distance(mode, *shape, t, age) for t in (actual, before, after))
                    for group in ("all", mode):
                        s = stats[group, age]
                        s[0] += 1
                        s[1] += abs(old - ref)
                        s[2] += abs(new - ref)
    print("mode,seconds_since_departure,n,pair_mae_m,hourly_mae_m")
    for (mode, age), (n, old, new) in sorted(stats.items()):
        print(f"{mode},{age},{n},{old / n:.2f},{new / n:.2f}")


def run_forecast(snapshots):
    predictions, confirmed = {}, set()
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(("mode", "observation_age_s", "feed_age_s", "ahead_stops", "flagged",
                     "forecast_error_s", "carry_delay_error_s", "timetable_error_s"))
    for path in snapshots:
        with open(path, encoding="utf-8") as f:
            trips = json.load(f)
        for t, raw in trips:
            old = (raw.get("liveInfo") or {}).get("state") in ("observed", "predicted", "timetable", "stale")
            trip = from_old_api(raw) if old else json_format.ParseDict(raw, pb.Trip())
            info = trip.live_info
            if info.state != pb.LIVE_STATE_OBSERVED or not info.HasField("observed_seq") or trip.cancelled:
                continue
            seq = info.observed_seq
            call = trip.calls[seq]
            key = (trip.trip_id, trip.service_date, seq)
            kind = info.observed_kind
            arrived = live_arr(call)
            if kind in (pb.OBSERVED_KIND_ARR, pb.OBSERVED_KIND_ARR_AND_DEP) and key in predictions and key not in confirmed and arrived:
                actual = arrived[0]
                asked, group, estimates = predictions[key]
                if asked < actual <= t:
                    writer.writerow((*group, *(abs(actual - e) for e in estimates)))
                    confirmed.add(key)
            if kind not in (pb.OBSERVED_KIND_DEP, pb.OBSERVED_KIND_ARR_AND_DEP) or not (call.live and call.HasField("dep") and call.HasField("aimed_dep")):
                continue
            delay, age = call.dep - call.aimed_dep, t - call.dep
            if age < 0:
                continue
            for n in trip.calls[seq + 1:]:
                expected = live_arr(n)
                if n.skipped or not expected:
                    continue
                forecast, sched = expected
                if not t < forecast <= t + 600:
                    continue
                group = (word(pb.Mode, trip.line.mode), age, info.age_s, n.seq - seq, int(info.inaccurate or info.congestion))
                predictions.setdefault((trip.trip_id, trip.service_date, n.seq), (t, group, (forecast, sched + delay, sched)))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--position", action="store_true", help="Position error mode: CACHE PROFILE DAY ...")
    ap.add_argument("inputs", nargs="+")
    args = ap.parse_args()
    if args.position:
        if len(args.inputs) < 3:
            ap.error("--position requires CACHE PROFILE DAY [DAY ...]")
        run_position(Path(args.inputs[0]), Path(args.inputs[1]), [dt.date.fromisoformat(d) for d in args.inputs[2:]])
    else:
        run_forecast(args.inputs)


if __name__ == "__main__":
    main()
