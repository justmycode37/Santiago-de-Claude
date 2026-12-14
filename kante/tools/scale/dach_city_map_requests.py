#!/usr/bin/env python3
"""Generate reproducible map-only request sets (PlanWalk, Reverse, Reach) for the five
DACH focus cities: Berlin, Munich, Hamburg, Vienna, and Innsbruck.

Reads real GTFS stop coordinates from the shared DACH raw feeds so every coordinate lies
on real streets/transit hubs, and tags each request with `class: <city>` for per-city
latency reporting in `memlimit_bench.py`.
"""
import argparse
import csv
import io
import json
import math
import random
import sys
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from kante_client import SERVICE, message, pb  # noqa: E402

CITIES = {
    'Berlin':    (52.44, 13.25, 52.58, 13.52, 'de'),
    'Munich':    (48.09, 11.48, 48.20, 11.66, 'de'),
    'Hamburg':   (53.50,  9.88, 53.62, 10.10, 'de'),
    'Vienna':    (48.16, 16.28, 48.26, 16.46, 'at'),
    'Innsbruck': (47.24, 11.34, 47.29, 11.44, 'at'),
}


def dist_m(a, b):
    lat0 = 0.5 * (a[0] + b[0])
    dy = (a[0] - b[0]) * 111319.49
    dx = (a[1] - b[1]) * 111319.49 * math.cos(math.radians(lat0))
    return math.hypot(dx, dy)


def load_city_points(raw_root):
    pts = {c: [] for c in CITIES}
    seen = {c: set() for c in CITIES}
    feeds = [
        ('de', Path(raw_root) / 'gtfs-de' / 'delfi.zip'),
        ('at', Path(raw_root) / 'gtfs-at' / 'oebb-2026.zip'),
        ('at', Path(raw_root) / 'gtfs-at' / 'wienerlinien.zip'),
    ]
    for country, zpath in feeds:
        if not zpath.exists():
            continue
        with zipfile.ZipFile(zpath) as zf:
            stops_member = next((m for m in zf.namelist() if m == 'stops.txt' or m.endswith('/stops.txt')), None)
            if not stops_member:
                continue
            with zf.open(stops_member) as f:
                rdr = csv.DictReader(io.TextIOWrapper(f, encoding='utf-8-sig'))
                for row in rdr:
                    try:
                        lat = float(row['stop_lat'])
                        lon = float(row['stop_lon'])
                    except (KeyError, ValueError, TypeError):
                        continue
                    for cname, (s, w, n, e, cty) in CITIES.items():
                        if cty != country:
                            continue
                        if s <= lat <= n and w <= lon <= e:
                            key = (round(lat, 4), round(lon, 4))
                            if key not in seen[cname]:
                                seen[cname].add(key)
                                pts[cname].append((lat, lon, row.get('stop_name', '')))
    for c in pts:
        pts[c].sort()
    return pts


def jitter(rng, lat, lon, max_m=120.0):
    ang = rng.uniform(0.0, 2.0 * math.pi)
    rad = rng.uniform(15.0, max_m)
    dlat = rad * math.sin(ang) / 111319.49
    dlon = rad * math.cos(ang) / (111319.49 * math.cos(math.radians(lat)))
    return round(lat + dlat, 7), round(lon + dlon, 7)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--raw-root', default='/mnt/c/Users/samue/dach-data/raw')
    ap.add_argument('--out', default=str(Path(__file__).resolve().with_name('dach-cities-map-requests.jsonl')))
    ap.add_argument('--seed', type=int, default=20261214)
    ap.add_argument('--n-walk', type=int, default=60)
    ap.add_argument('--n-rev', type=int, default=60)
    ap.add_argument('--n-reach', type=int, default=40)
    args = ap.parse_args()

    rng = random.Random(args.seed)
    pts_by_city = load_city_points(args.raw_root)
    reqs = []
    # Fixed midday timestamp (same date epoch as Swiss request set)
    fixed_t = 1796893200

    for city in ('Berlin', 'Munich', 'Hamburg', 'Vienna', 'Innsbruck'):
        pool = pts_by_city[city]
        if len(pool) < 20:
            raise RuntimeError(f'{city}: only {len(pool)} stops found in {args.raw_root}')
        # PlanWalk: realistic urban walks 200 m .. 3500 m
        w_cnt = 0
        tries = 0
        while w_cnt < args.n_walk and tries < args.n_walk * 40:
            tries += 1
            a = rng.choice(pool)
            b = rng.choice(pool)
            d = dist_m(a, b)
            if 200.0 <= d <= 3500.0:
                la, lo = jitter(rng, a[0], a[1], 80.0)
                lb, lob = jitter(rng, b[0], b[1], 80.0)
                w_cnt += 1
                body = {
                    'from': {'pos': {'lat': la, 'lon': lo}},
                    'to': {'pos': {'lat': lb, 'lon': lob}},
                    'time': fixed_t,
                    'options': {},
                }
                reqs.append({'id': f'PlanWalk/{city}/{w_cnt:03d}', 'method': 'PlanWalk', 'class': city, 'body': body})
        # Reverse: geocoding / nearest street + door
        for i in range(1, args.n_rev + 1):
            a = rng.choice(pool)
            la, lo = jitter(rng, a[0], a[1], 100.0)
            body = {'pos': {'lat': la, 'lon': lo}}
            reqs.append({'id': f'Reverse/{city}/{i:03d}', 'method': 'Reverse', 'class': city, 'body': body})
        # Reach: 10-min walk isochrone / reachable stops from a point
        for i in range(1, args.n_reach + 1):
            a = rng.choice(pool)
            la, lo = jitter(rng, a[0], a[1], 100.0)
            body = {'from': {'pos': {'lat': la, 'lon': lo}}, 'options': {'maxWalkMin': 10}}
            reqs.append({'id': f'Reach/{city}/{i:03d}', 'method': 'Reach', 'class': city, 'body': body})

    # Validate 100% against engine.proto
    for r in reqs:
        m = SERVICE.methods_by_name[r['method']]
        message(getattr(pb, m.input_type.name), r['body']).SerializeToString()

    out_p = Path(args.out)
    with open(out_p, 'w', encoding='utf-8', newline='\n') as f:
        for r in reqs:
            f.write(json.dumps(r, ensure_ascii=False) + '\n')
    print(f'Wrote {len(reqs)} validated map requests across 5 cities to {out_p}')
    for city in ('Berlin', 'Munich', 'Hamburg', 'Vienna', 'Innsbruck'):
        print(f'  {city:<10} stops_pool={len(pts_by_city[city]):5}')


if __name__ == '__main__':
    main()
