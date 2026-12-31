#!/usr/bin/env python3
"""Makes `Resources/Data/Map/rail-speeds.bin`: how fast trains may go on each track, so that they are where they really are between two stops (`RailSpeeds`; engine/rust/crates/rules, `vehicle_map/run.rs`).

From OpenStreetMap's `maxspeed` (© OpenStreetMap contributors, ODbL) through the Overpass API, laid on the tracks of `rails.bin` (`make-rails.py`): run it again after that one. Each piece
between two points of a track has the speed of the way of OpenStreetMap that is nearest to its middle, within ROOM metres and going its way.

The file: "SNRV", a version, how many points `rails.bin` has, how long it is unpacked, then packed with raw deflate: a byte for each point, the speed from there to the next one in steps
of 5 km/h; 0: not known.

Usage: python3 apps/ios/scripts/make-rail-speeds.py [overpass-answer.json]       (some 20 s, and as long as the server takes)
"""

import collections, json, math, struct, sys, time, urllib.error, urllib.parse, urllib.request, zlib
from itertools import accumulate
from pathlib import Path

MAP = Path(__file__).resolve().parents[1] / 'Santiago/Resources/Data/Map'
ROOM, TURN, STEP, VERSION, TRAM = 8, 0.9, 60, 1, 8
KY = 111_320
QUERY = '''[out:json][timeout:170];
way["railway"~"^(rail|narrow_gauge|light_rail)$"]["service"!~"^(yard|spur)$"](45.80,5.90,47.85,10.55);
out tags geom qt;'''


def asked():
    wait = 15
    while True:  # (the public server is often busy: asked again, later each time)
        try:
            r = urllib.request.Request(
                'https://overpass-api.de/api/interpreter',
                urllib.parse.urlencode({'data': QUERY}).encode(),
                {'User-Agent': 'rail-speeds-build/1.0'},
            )
            return json.load(urllib.request.urlopen(r, timeout=200))
        except urllib.error.HTTPError as e:
            if wait > 240 or e.code not in (429, 502, 503, 504):
                raise
        time.sleep(wait)
        wait *= 2


def speed(tags):
    """In both directions the same, or the first that is told."""
    for k in ('maxspeed', 'maxspeed:forward', 'maxspeed:backward'):
        try:
            return float(tags[k].split(';')[0].split()[0])
        except (KeyError, ValueError, IndexError):
            pass


def numbers(b):
    v = s = 0
    for x in b:
        v |= (x & 127) << s
        s += 7
        if x < 128:
            yield v >> 1 ^ -(v & 1)
            v = s = 0


answer = json.load(open(sys.argv[1])) if len(sys.argv) > 1 else asked()
ways = [w for w in answer['elements'] if w['type'] == 'way' and len(w.get('geometry', ())) > 1]
if len(ways) < 20_000:
    sys.exit(f'only {len(ways)} ways: not a whole answer')

raw, at, columns = zlib.decompress((MAP / 'rails.bin').read_bytes()[12:], -15), 8, []
while at < len(raw):
    n = int.from_bytes(raw[at : at + 4], 'little')
    columns.append(raw[at + 4 : at + 4 + n])
    at += 4 + n
KX = KY * math.cos(math.radians(46.8))
x, y = ([v / 1e6 * k for v in accumulate(numbers(c))] for c, k in zip(columns[2:4], (KX, KY)))

cells = collections.defaultdict(list)
for w in ways:
    v = speed(w['tags'])
    for a, b in zip(w['geometry'], w['geometry'][1:]):
        p, q = (a['lon'] * KX, a['lat'] * KY), (b['lon'] * KX, b['lat'] * KY)
        for i in range(int(min(p[0], q[0]) // STEP), int(max(p[0], q[0]) // STEP) + 1):
            for j in range(int(min(p[1], q[1]) // STEP), int(max(p[1], q[1]) // STEP) + 1):
                cells[i, j].append((*p, *q, v))


def limit(p, u):
    best, i, j = (ROOM**2, None), int(p[0] // STEP), int(p[1] // STEP)
    for c in ((i + k, j + l) for k in (-1, 0, 1) for l in (-1, 0, 1)):
        for ax, ay, bx, by, v in cells.get(c, ()):
            dx, dy = bx - ax, by - ay
            far = dx * dx + dy * dy
            if not far or abs(dx * u[0] + dy * u[1]) < TURN * math.sqrt(far):
                continue
            t = min(1, max(0, ((p[0] - ax) * dx + (p[1] - ay) * dy) / far))
            d = (p[0] - ax - t * dx) ** 2 + (p[1] - ay - t * dy) ** 2
            if d < best[0]:
                best = d, v
    return best[1]


out, i, known, whole = bytearray(len(x)), 0, 0, 0
for n, kind in zip(numbers(columns[0]), columns[1]):
    for k in range(i, i + n - 1):
        dx, dy = x[k + 1] - x[k], y[k + 1] - y[k]
        far = math.hypot(dx, dy)
        if kind & TRAM or not far:
            continue
        v = limit(((x[k] + x[k + 1]) / 2, (y[k] + y[k + 1]) / 2), (dx / far, dy / far))
        whole += far
        if v:
            out[k] = min(255, max(1, round(v / 5)))
            known += far
    i += n
pack = zlib.compressobj(9, zlib.DEFLATED, -15)
packed = pack.compress(bytes(out)) + pack.flush()
(MAP / 'rail-speeds.bin').write_bytes(b'SNRV' + struct.pack('<III', VERSION, len(out), len(out)) + packed)
print(f'{known / whole:.0%} of {whole / 1000:.0f} km of track, {len(packed) / 1000:.0f} kB')
