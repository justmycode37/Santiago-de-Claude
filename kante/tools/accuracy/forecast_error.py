"""Score upcoming calls from saved successive /api/trip snapshots against later measured arrivals.

Each input is a JSON list of [retrieval_unix_seconds, trip_response]. Give the snapshots in time order.
Take one forecast per (trip, service date, call), the first time it is seen within ten minutes.
"""
import argparse
import csv
import json
import sys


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
        for t, trip in trips:
            info = trip.get("liveInfo", {})
            seq = info.get("observedSeq")
            if info.get("state") != "observed" or seq is None or trip.get("cancelled"):
                continue
            calls = trip["calls"]
            call = calls[seq]
            key = (trip["tripId"], trip["serviceDate"], seq)
            kind = info["observedKind"]
            if "arr" in kind and key in predictions and key not in confirmed and call.get("arrDelayS") is not None:
                actual = call["arr"] + call["arrDelayS"]
                asked, group, estimates = predictions[key]
                if asked < actual <= t:
                    writer.writerow((*group, *(abs(actual - e) for e in estimates)))
                    confirmed.add(key)
            if "dep" not in kind or call.get("depDelayS") is None:
                continue
            delay = call["depDelayS"]
            age = t - (call["dep"] + delay)
            if age < 0:
                continue
            for n in calls[seq + 1:]:
                if n.get("skipped") or n.get("arrDelayS") is None or not n.get("live"):
                    continue
                sched = n["arr"]
                forecast = sched + n["arrDelayS"]
                if not t < forecast <= t + 600:
                    continue
                group = (trip["line"]["mode"], age, info["ageS"], n["seq"] - seq,
                         int(bool(info.get("inaccurate") or info.get("congestion"))))
                key = (trip["tripId"], trip["serviceDate"], n["seq"])
                predictions.setdefault(key, (t, group, (forecast, sched + delay, sched)))


if __name__ == "__main__":
    main()
