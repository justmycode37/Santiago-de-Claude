#!/usr/bin/env python3
"""Makes the fixed request set same.py asks two engines (README.md, "Same answers").

    same_requests.py --samples samples.json --engine http://127.0.0.1:8211 --seed 1 --out same-requests.jsonl

samples.json: `compare sample <data dir> 1500 7` (crates/link/src/bin/compare.rs). The search queries come from
tools/search-eval/cases*.json. Every time is explicit: Thursday 10 December 2026 (in the timetable of the data built
in December 2026; it ends on 12 December), so the answers do not depend on when they are asked.

The requests that need ids only an answer has (GetTrip's trips, Identify's vehicles, Match's rides, pages of Plan,
quays for Departures and Due) are made from the answers of `--engine` to the first ones, and kept in the file: the
set is fixed once written. One request per line: {"id", "method", "body"} (body: kante_client's dict view).
"""
import argparse, json, random, sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from kante_client import Engine, KanteError  # noqa: E402

DAY = 1796857200  # Thursday 2026-12-10 00:00 in Zürich (CET, UTC+1)
PROFILES = {'normal': {}, 'stepfree': {'stairs': 'never', 'escalators': False},
            'wheelchair': {'stairs': 'never', 'escalators': False, 'wheelchair': True}}
EVAL = Path(__file__).resolve().parents[3] / 'tools' / 'search-eval'


def pos(p):
    return {'lat': p['lat'], 'lon': p['lon']}


def place(p):
    """A sample point as a PlaceRef: a station by its id, anything else as a dropped pin."""
    return {'id': p['id']} if p.get('id') else {'pos': pos(p)}


def at(rng, lo=5, hi=23):
    """A time on the day, on the minute, between lo:00 and hi:59."""
    return DAY + rng.randint(lo, hi) * 3600 + rng.randint(0, 59) * 60


def options(i, hills=True):
    o = dict(PROFILES[list(PROFILES)[i % 3]])
    if hills and i % 7 == 3:
        o['hills'] = 'avoid'
    elif hills and i % 11 == 5:
        o['hills'] = 'ignore'
    return o


def km(a, b):
    from math import cos, radians
    dy = (a['lat'] - b['lat']) * 111.2
    dx = (a['lon'] - b['lon']) * 111.2 * cos(radians(a['lat']))
    return (dx * dx + dy * dy) ** 0.5


def load(name):
    with open(EVAL / name, encoding='utf-8') as f:
        return json.load(f)


def first(rng, S):
    out = []
    add = lambda method, body: out.append({'method': method, 'body': body})  # noqa: E731
    pts = S['points']
    stations = [p for p in pts if p.get('id')]
    station_pos = [p for p in pts if p['kind'] == 'station']

    # Search: the mixed suites of tools/search-eval, each case where its map was (`at`), some without a place
    cases = load('cases.json')
    groups = {}
    for c in cases:
        groups.setdefault(c['group'], []).append(c)
    picked = []
    for g in sorted(groups):
        picked += rng.sample(groups[g], min(len(groups[g]), max(10, round(len(groups[g]) * 260 / len(cases)))))
    picked += rng.sample(load('cases-li.json'), 50)
    for i, c in enumerate(picked):
        body = {'q': c['q']}
        if i % 5:
            body['near'] = {'lat': c['at'][1], 'lon': c['at'][0]}
        if i % 9 == 4:
            body['limit'] = 5
        add('Search', body)
    for i, c in enumerate(rng.sample(load('cases-kinds.json'), 60)):
        near = {'lat': c['at'][1], 'lon': c['at'][0]}
        body = {'q': c['query'], 'near': near}
        if i % 3 == 1:
            body['radiusM'] = 2000
        elif i % 3 == 2:
            d = 0.02
            body['within'] = {'southWest': {'lat': near['lat'] - d, 'lon': near['lon'] - d},
                              'northEast': {'lat': near['lat'] + d, 'lon': near['lon'] + d}}
        add('Search', body)

    # Reverse: the reverse suite, and sample points of every kind
    for c in rng.sample(load('cases-reverse.json'), 200):
        add('Reverse', {'pos': {'lat': c['at'][1], 'lon': c['at'][0]}})
    for p in rng.sample(pts, 100):
        add('Reverse', {'pos': pos(p)})

    # Plan: the sample's trips (a point to an address 3 - 60 km away), station to station, station to address, pin
    # to station; departing and arriving by, three profiles, some with hills
    ends = [(place(t['from']), {'pos': pos(t['to'])}) for t in rng.sample(S['trips'], 120)]
    ends += [(place(a), place(b)) for a, b in (rng.sample(stations, 2) for _ in range(60))]
    ends += [(place(rng.choice(stations)), {'pos': pos(rng.choice(S['trips'])['to'])}) for _ in range(60)]
    ends += [({'pos': pos(rng.choice(pts))}, place(rng.choice(stations))) for _ in range(60)]
    for i, (a, b) in enumerate(ends):
        body = {'from': a, 'to': b, 'time': at(rng), 'options': options(i)}
        if i % 3 == 2:
            body['arriveBy'] = True
        add('Plan', body)

    # PlanWalk: the sample's walks (100 m - 2.5 km), and pairs of points 1.5 - 3 km apart
    walks = [(w['from'], w['to']) for w in rng.sample(S['walks'], 250)]
    while len(walks) < 300:
        a = rng.choice(pts)
        near = [q for q in pts if 1.5 <= km(a, q) <= 3.0]
        if near:
            walks.append((a, rng.choice(near)))
    for i, (a, b) in enumerate(walks):
        body = {'from': place(a), 'to': {'pos': pos(b)}, 'time': at(rng, 0, 23), 'options': options(i)}
        if i % 13 == 6:
            body['limitS'] = 900.0
        add('PlanWalk', body)

    # Reach: points, three profiles, three limits
    for i, p in enumerate(rng.sample(pts, 200)):
        add('Reach', {'from': place(p), 'options': {**PROFILES[list(PROFILES)[i % 3]], 'maxWalkMin': [5, 10, 20][i // 3 % 3]}})

    # Departures: stations (the quays come later, from these answers)
    for i, p in enumerate(rng.sample(stations, 150)):
        body = {'station': p['id'], 'time': at(rng, 0, 23)}
        if i % 2:
            body['topUp'] = 6
        if i % 5 == 3:
            body['limit'] = 100
        add('Departures', body)

    # Due: stations and spots
    for i, p in enumerate(rng.sample(stations, 40)):
        body = {'station': p['id'], 't': at(rng)}
        if i % 4 == 1:
            body.update(before=300, after=1800, limit=60)
        add('Due', body)
    for i, p in enumerate(rng.sample(station_pos, 30)):
        body = {'near': pos(p), 't': at(rng)}
        if i % 2:
            body['radius'] = 300.0
        add('Due', body)

    # Vehicles: boxes of 1 - 10 km around points
    for p in rng.sample(pts, 50):
        h = rng.choice([0.005, 0.01, 0.02, 0.045])
        add('Vehicles', {'bbox': {'southWest': {'lat': p['lat'] - h, 'lon': p['lon'] - h * 1.5},
                                  'northEast': {'lat': p['lat'] + h, 'lon': p['lon'] + h * 1.5}}, 't': at(rng)})
    add('GetMeta', {})
    return out


def derived(rng, kante, reqs):
    """The requests made from answers: pages of plans, trips, quays, identified vehicles, matched rides."""
    out = []
    add = lambda method, body: out.append({'method': method, 'body': body})  # noqa: E731

    def ask(r):
        try:
            return kante.ask(r['method'], r['body'], 120)
        except KanteError:
            return None

    rides, quays = [], []
    plans = [r for r in reqs if r['method'] == 'Plan']
    for i, r in enumerate(plans):
        a = ask(r)
        if not a:
            continue
        for j in a.get('journeys', []):
            for leg in j['legs']:
                if leg['type'] == 'ride':
                    rides.append(leg)
        if i % 6 == 0:  # an earlier and a later page of 50 plans
            for k in ('earlier', 'later'):
                if a.get(k):
                    add('Plan', {**r['body'], 'page': a[k]})
    deps = []
    for r in reqs:
        if r['method'] == 'Departures':
            a = ask(r)
            if a:
                deps += a.get('departures', [])
                quays += [q['id'] for q in a.get('quays', [])]
    vehicles = []
    for r in reqs:
        if r['method'] == 'Vehicles':
            a = ask(r)
            if a:
                vehicles += [(r['body']['t'], v) for v in a.get('vehicles', [])]

    # Departures and Due at a quay
    for q in rng.sample(sorted(set(quays)), 50):
        add('Departures', {'quay': q, 'time': at(rng, 0, 23)})
    for q in rng.sample(sorted(set(quays)), 30):
        add('Due', {'quay': q, 't': at(rng)})
    # GetTrip: rides of plans and departures, at a moment before, during or after their run (`t` is always given:
    # without it the vehicle's position is now's)
    trips = {}
    for x in rides + deps:
        trips.setdefault((x['tripId'], x['serviceDate']), x)
    keys = sorted(trips)
    for tid, date in rng.sample(keys, min(150, len(keys))):
        x = trips[(tid, date)]
        dep = x['from']['dep'] if 'from' in x else x['dep']
        body = {'id': tid, 'date': date, 't': dep + rng.choice([-3600, -300, 60, 600, 1800, 7200])}
        add('GetTrip', body)
    # Match: rides of plans, by their station and times, line and number
    rides = [r for r in rides if r['from'].get('quay', {}).get('stationId') and 'dep' in r['from']]
    for r in rng.sample(rides, min(50, len(rides))):
        body = {'from': r['from']['quay']['stationId'], 'dep': r['from'].get('aimedDep', r['from']['dep']),
                'line': r['line'].get('name', ''), 'number': r.get('number', '')}
        if rng.random() < 0.7 and r['to'].get('quay', {}).get('stationId') and 'arr' in r['to']:
            body.update(to=r['to']['quay']['stationId'], arr=r['to'].get('aimedArr', r['to']['arr']))
        add('Match', body)
    # Identify: vehicles where they are at that moment, by their line and headsign (some without the headsign, some
    # with a heading)
    vehicles = [(t, v) for t, v in vehicles if v.get('point')]
    for i, (t, v) in enumerate(rng.sample(vehicles, min(50, len(vehicles)))):
        body = {'pos': v['point'], 't': t, 'line': v['line'].get('name', ''), 'headsign': v.get('headsign', '') if i % 4 else ''}
        if 'heading' in v and i % 3:
            body['bearing'] = v['heading']
        add('Identify', body)
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--samples', required=True, help='`compare sample <data dir> 1500 7` output')
    ap.add_argument('--engine', required=True, help='the engine whose answers give the trips, quays and vehicles')
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--out', required=True)
    args = ap.parse_args()
    rng = random.Random(args.seed)
    with open(args.samples, encoding='utf-8') as f:
        S = json.load(f)
    reqs = first(rng, S)
    reqs += derived(random.Random(args.seed + 1), Engine(args.engine), reqs)
    order = ['GetMeta', 'Search', 'Reverse', 'Plan', 'PlanWalk', 'Reach', 'Departures', 'Due', 'GetTrip', 'Vehicles', 'Identify', 'Match']
    reqs.sort(key=lambda r: order.index(r['method']))  # (stable: each method's in the order made)
    n = {}
    with open(args.out, 'w', encoding='utf-8', newline='\n') as f:
        for r in reqs:
            n[r['method']] = n.get(r['method'], 0) + 1
            f.write(json.dumps({'id': f"{r['method']}/{n[r['method']]:04d}", **r}, ensure_ascii=False) + '\n')
    print(json.dumps(n), file=sys.stderr)


if __name__ == '__main__':
    main()
