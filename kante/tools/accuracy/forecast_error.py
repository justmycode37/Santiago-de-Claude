"""Score upcoming calls from saved successive GetTrip snapshots against later measured arrivals.

Each input is a JSON list of [retrieval_unix_seconds, trip], the trip as protobuf's JSON of the engine's Trip
(kante_client.to_json(kante.get_trip(...))), or as the old JSON API's /api/trip gave it (snapshots saved before).
Give the snapshots in time order.
Take one forecast per (trip, service date, call), the first time it is seen within ten minutes.
"""
import argparse
import csv
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from google.protobuf import json_format  # noqa: E402
from kante_client import message, pb, word  # noqa: E402


def from_old_api(raw):
    """A trip of the old JSON API (/api/trip: `arr`/`dep` as timetabled, `arrDelayS`/`depDelayS` where live; enums as
    words) as the Trip message, with only what the scoring reads."""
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
    return message(pb.Trip, {"tripId": raw["tripId"], "serviceDate": raw["serviceDate"], "cancelled": bool(raw.get("cancelled")),
                             "line": {"mode": mode} if mode else {}, "liveInfo": info,
                             "calls": [call(c) for c in raw.get("calls", [])]})


def live_arr(c):
    """When a call is expected (live) and timetabled: (expected, aimed), or None without live data for it."""
    return (c.arr, c.aimed_arr) if c.live and c.HasField("arr") and c.HasField("aimed_arr") else None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("snapshots", nargs="+")
    args = parser.parse_args()
    predictions = {}
    confirmed = set()
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(("mode", "observation_age_s", "feed_age_s", "ahead_stops", "flagged",
                     "forecast_error_s", "carry_delay_error_s", "timetable_error_s"))
    for path in args.snapshots:
        with open(path, encoding="utf-8") as f:
            trips = json.load(f)
        for t, raw in trips:
            old = (raw.get("liveInfo") or {}).get("state") in ("observed", "predicted", "timetable", "stale")
            trip = from_old_api(raw) if old else json_format.ParseDict(raw, pb.Trip())
            info = trip.live_info
            if info.state != pb.LIVE_STATE_OBSERVED or not info.HasField("observed_seq") or trip.cancelled:
                continue
            seq = info.observed_seq
            calls = trip.calls
            call = calls[seq]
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
            delay = call.dep - call.aimed_dep
            age = t - call.dep
            if age < 0:
                continue
            for n in calls[seq + 1:]:
                expected = live_arr(n)
                if n.skipped or not expected:
                    continue
                forecast, sched = expected
                if not t < forecast <= t + 600:
                    continue
                group = (word(pb.Mode, trip.line.mode), age, info.age_s, n.seq - seq,
                         int(info.inaccurate or info.congestion))
                key = (trip.trip_id, trip.service_date, n.seq)
                predictions.setdefault(key, (t, group, (forecast, sched + delay, sched)))

if __name__ == "__main__":
    main()
