#!/usr/bin/env python3
"""The operators of the Swiss timetable and how many trips each has, by kind of traffic: `operators.json`, which `make.py --fleet` checks the fleets against.
gtfs.py [lines.json]: also writes which lines each has ({kind: {operator: {"CATEGORY:line": trips}}}). Reads the open data of opentransportdata.swiss (three files out of the archive, some MB)."""

import collections, csv, io, json, struct, sys, urllib.request, zlib
from pathlib import Path

URL = 'https://data.opentransportdata.swiss/en/dataset/timetable-2027-gtfs2020/permalink'
AGENT = {'User-Agent': 'Mozilla/5.0 (timetable reader)'}


def ask(url, a, b=''):
    return urllib.request.urlopen(urllib.request.Request(url, headers={**AGENT, 'Range': f'bytes={a}-{b}'}), timeout=60)


def files():
    """The archive's parts, read without the rest of it."""
    url = ask(URL, 0, 0).url
    tail = ask(url, '', 65536).read()
    at = tail.index(b'PK\x01\x02')
    out = {}
    while tail[at : at + 4] == b'PK\x01\x02':
        (method,) = struct.unpack_from('<H', tail, at + 10)
        size, _, n, x, c = struct.unpack_from('<IIHHH', tail, at + 20)
        (off,) = struct.unpack_from('<I', tail, at + 42)
        out[tail[at + 46 : at + 46 + n].decode()] = (off, size, method)
        at += 46 + n + x + c

    def get(name):
        off, size, method = out[name]
        d = ask(url, off, off + 30 + 2048 + size).read()
        a, b = struct.unpack_from('<HH', d, 26)
        d = d[30 + a + b : 30 + a + b + size]
        return io.StringIO((zlib.decompress(d, -15) if method else d).decode('utf-8-sig'))

    return get


def kind(t):
    t = int(t)
    return (
        'boat'
        if t == 1000
        else 'cable'
        if t in (1300, 1303)
        else 'funicular'
        if t == 1400
        else 'tram'
        if t == 900
        else 'metro'
        if t in (400, 401)
        else 'bus'
        if 200 <= t < 300 or 700 <= t < 800 or t == 1500
        else 'rail'
    )


if __name__ == '__main__':
    get = files()
    names = {r['agency_id']: r['agency_name'] for r in csv.DictReader(get('agency.txt'))}
    trips = collections.Counter(r['route_id'] for r in csv.DictReader(get('trips.txt')))
    lines = collections.defaultdict(lambda: collections.defaultdict(collections.Counter))
    for r in csv.DictReader(get('routes.txt')):
        lines[kind(r['route_type'])][names[r['agency_id']]][f"{r.get('route_desc', '')}:{r['route_short_name']}"] += (
            trips[r['route_id']]
        )
    table = {
        k: dict(sorted(((o, sum(l.values())) for o, l in v.items()), key=lambda q: -q[1])) for k, v in lines.items()
    }
    (Path(__file__).resolve().parent / 'operators.json').write_text(
        json.dumps(table, ensure_ascii=False, indent=1) + '\n'
    )
    if len(sys.argv) > 1:
        Path(sys.argv[1]).write_text(json.dumps(lines, ensure_ascii=False))
