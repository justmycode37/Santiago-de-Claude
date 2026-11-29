"""Timing-only error along the example Bern hop shapes. See kante/docs/LIVE-API.md.

python position_error.py CACHE PROFILE_HOP.csv.gz 2026-11-19 2026-11-20
Use profiles trained without the named days, made by livemap/measure/ist_daten_hops.py.
"""
import argparse
import csv
import datetime as dt
import gzip
import math
from collections import defaultdict
from pathlib import Path


# kante-server motion::of: the Bern sample contains S, RE and IR trains.
LONG_DISTANCE = {"IC", "ICE", "ICN", "IR", "IRE", "EC", "EN", "NJ", "TGV", "RJ", "RJX", "PE", "EXT"}


def distance(mode, category, length, duration, age):
    """Metres along the same shape at the same instant; motion.rs profile and share_at."""
    if age >= duration:
        return length
    accel, brake, vmax = {
        "tram": (1.2, 1.2, 19.5), "bus": (1, 1.1, 22),
        "train": (0.5, 0.6, 55) if category in LONG_DISTANCE else (0.9, 0.8, 44),
    }[mode]
    c = 0.5 / accel + 0.5 / brake
    disc = duration**2 - 4 * c * length
    v = (duration - math.sqrt(max(0, disc))) / (2 * c) if disc >= -0.01 else 0
    if not 0 < v <= vmax:
        v = length / (0.75 * duration)
        accel = brake = v / (0.25 * duration)
    if age < v / accel:
        return 0.5 * accel * age**2
    if age < duration - v / brake:
        return v * (age - 0.5 * v / accel)
    return length - 0.5 * brake * (duration - age)**2


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("cache", type=Path)
    ap.add_argument("profile", type=Path)
    ap.add_argument("days", nargs="+", type=dt.date.fromisoformat)
    args = ap.parse_args()
    with Path(__file__).with_name("bern-hops.csv").open() as f:
        shapes = {(r["mode"], r["a"], r["b"]): (r["category"], int(r["length_m"])) for r in csv.DictReader(f)}
    pairs = {(a, b) for _, a, b in shapes}
    med = {}
    with gzip.open(args.profile, "rt") as f:
        for r in csv.DictReader(f):
            if (r["a"], r["b"]) in pairs and int(r["n"]) >= 5:
                med[r["a"], r["b"], r["daytype"], r["hour"]] = int(r["median_s"])
    stats = defaultdict(lambda: [0, 0., 0.])
    for day in args.days:
        daytype = str(max(0, day.weekday() - 4))
        with gzip.open(args.cache / f"{day}.v3.tsv.gz", "rt") as f:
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
                        continue  # still between these stops
                    ref, old, new = (distance(mode, *shape, t, age) for t in (actual, before, after))
                    for group in ("all", mode):
                        s = stats[group, age]
                        s[0] += 1
                        s[1] += abs(old - ref)
                        s[2] += abs(new - ref)
    print("mode,seconds_since_departure,n,pair_mae_m,hourly_mae_m")
    for (mode, age), (n, old, new) in sorted(stats.items()):
        print(f"{mode},{age},{n},{old/n:.2f},{new/n:.2f}")


if __name__ == "__main__":
    main()
