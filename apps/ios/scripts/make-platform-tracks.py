#!/usr/bin/env python3
"""Makes `Resources/Data/Map/platform-tracks.bin`: which track of `rails.bin` a train stands on at each platform, so that no two trains at two platforms stand in each other (`PlatformTracks`).

The boarding points of `platforms.bin` (atlas.app.sbb.ch) lie up to some ten metres from their track, sometimes nearer to the next one: platform 4 of Bern lies 1.6 m beside track 3. OpenStreetMap
(© OpenStreetMap contributors, ODbL, through the Overpass API) knows the tracks by their numbers (`railway:track_ref`, and the stop positions on them). Listed are
only the places where the nearest track is another one or not clearly the right one. Run it again after `make-rails.py` and whenever `platforms.bin` is another one.

The file: "SNPT", a version, how many points `rails.bin` has, how many places there are, the first four bytes of `platforms.bin`'s SHA-256; then packed with raw deflate four columns of numbers of four bytes: of the boarding points
longitude and latitude in hundred-thousandths of a degree, each as the difference to the one before, the numbers of their lines in `rails.bin`, and those of a second one (a point for two tracks:
"41/42"; −1: none).

Usage: python3 apps/ios/scripts/make-platform-tracks.py [tracks.json stops.json]       (some 10 s, and as long as the server takes)
"""

import collections, gzip, hashlib, json, math, re, struct, sys, time, urllib.error, urllib.parse, urllib.request, zlib
from itertools import accumulate
from pathlib import Path

DATA = Path(__file__).resolve().parents[1] / 'Santiago/Resources/Data'
FAR, ON, STEP, VERSION = 16, 4, 60, 2
UNDER, TRAM, FUNICULAR, INSIDE = 2, 8, 32, 4
# One boarding point for two tracks, one on each side: all there are in the timetable of 2027 (longitude and latitude in hundred-thousandths of a degree).
PAIRS = [
    (853876, 4737882, '41/42'),
    (853890, 4737905, '43/44'),
    (657757, 4653773, '61/62'),
    (854780, 4704868, '11/12'),
    (904047, 4746291, '11/12'),
    (750551, 4693432, '4/34'),
]
KY = 111_320
KX = KY * math.cos(math.radians(46.8))
BOX = '(45.80,5.90,47.85,10.55)'
TRACKS = f'[out:json][timeout:170];way["railway"~"^(rail|narrow_gauge|light_rail)$"]["service"!~"^(yard|spur)$"]{BOX};out tags geom qt;'
STOPS = f'[out:json][timeout:170];(node["public_transport"="stop_position"]["train"="yes"]{BOX};node["railway"="stop"]{BOX};);out tags geom qt;'


def asked(query):
    wait = 15
    while True:  # (the public server is often busy: asked again, later each time)
        try:
            r = urllib.request.Request(
                'https://overpass-api.de/api/interpreter',
                urllib.parse.urlencode({'data': query}).encode(),
                {'User-Agent': 'platform-tracks-build/1.0'},
            )
            return json.load(urllib.request.urlopen(r, timeout=200))
        except urllib.error.HTTPError as e:
            if wait > 240 or e.code not in (429, 502, 503, 504):
                raise
        time.sleep(wait)
        wait *= 2


def numbers(b, folded=True):
    v = s = 0
    for x in b:
        v |= (x & 127) << s
        s += 7
        if x < 128:
            yield (v >> 1 ^ -(v & 1)) if folded else v
            v = s = 0


def refs(text):
    """The tracks a name tells: "7", "7A-D" → 7; "41/42" → 41 and 42."""
    return re.findall(r'(?:^|[/;,+])\s*(?:Gleis\s*|Voie\s*|Binario\s*)?(\d+)', text or '', re.I)


def project(p, a, b):
    dx, dy = b[0] - a[0], b[1] - a[1]
    far = dx * dx + dy * dy
    t = min(1, max(0, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / far)) if far else 0
    q = (a[0] + t * dx, a[1] + t * dy)
    return math.dist(p, q), q


class Squares:
    """Pieces of lines by the squares they come through."""

    def __init__(self):
        self.cells = collections.defaultdict(list)

    def add(self, a, b, what):
        for i in range(int(min(a[0], b[0]) // STEP), int(max(a[0], b[0]) // STEP) + 1):
            for j in range(int(min(a[1], b[1]) // STEP), int(max(a[1], b[1]) // STEP) + 1):
                self.cells[i, j].append((a, b, what))

    def near(self, p, room):
        """The nearest place of each line within `room` metres, nearest first."""
        i, j, best = int(p[0] // STEP), int(p[1] // STEP), {}
        for k in (-1, 0, 1):
            for l in (-1, 0, 1):
                for a, b, what in self.cells.get((i + k, j + l), ()):
                    d, q = project(p, a, b)
                    if d <= room and d < best.get(what, (math.inf,))[0]:
                        best[what] = (d, q)
        return sorted((d, what, q) for what, (d, q) in best.items())


tracks, stops = (json.load(open(f)) for f in sys.argv[1:3]) if len(sys.argv) > 2 else (asked(TRACKS), asked(STOPS))
xy = lambda g: (g['lon'] * KX, g['lat'] * KY)
ways = [w for w in tracks['elements'] if w['type'] == 'way' and len(w.get('geometry', ())) > 1]
if len(ways) < 20_000:
    sys.exit(f'only {len(ways)} ways: not a whole answer')
osm, named = Squares(), {}
for n, w in enumerate(ways):
    named[n] = set(refs(w['tags'].get('railway:track_ref')))
    for a, b in zip(w['geometry'], w['geometry'][1:]):
        osm.add(xy(a), xy(b), n)
for s in stops['elements']:
    if s['type'] == 'node' and (names := refs(s['tags'].get('local_ref') or s['tags'].get('ref'))):
        for d, n, _ in osm.near(xy(s), 0.5):
            named[n] |= set(names[:1])

packed = (DATA / 'Map/rails.bin').read_bytes()
raw, at, columns = zlib.decompress(packed[12:], -15), 8, []
while at < len(raw):
    n = int.from_bytes(raw[at : at + 4], 'little')
    columns.append(raw[at + 4 : at + 4 + n])
    at += 4 + n
x, y = ([v / 1e6 * k for v in accumulate(numbers(c))] for c, k in zip(columns[2:4], (KX, KY)))
rails, kinds, i = Squares(), columns[1], 0
for l, n in enumerate(numbers(columns[0])):
    if not kinds[l] & (TRAM | FUNICULAR):
        for k in range(i, i + n - 1):
            rails.add((x[k], y[k]), (x[k + 1], y[k + 1]), l)
    i += n

stops_file = (DATA / 'Stops/platforms.bin').read_bytes()
pack = gzip.decompress(stops_file)
size = int.from_bytes(pack[4:8], 'little')
head, at, col = json.loads(pack[8 : 8 + size]), 8 + size, []
for n in head['sizes']:
    col.append(pack[at : at + n])
    at += n


def tracks_at(p, names):
    """The survey's lines that tracks of these numbers are beside a place; none if one is not known."""
    found = []
    for name in names[:2]:
        for d, n, q in osm.near(p, FAR):
            if name not in named[n]:
                continue
            t = ways[n]['tags']
            deep = t.get('tunnel', 'no') not in ('no', 'building_passage') or t.get('layer', '0').startswith('-')
            # (the survey's track there; one under others by what OpenStreetMap says of its height)
            l = [l for _, l, _ in rails.near(q, 12 if deep else ON) if bool(kinds[l] & (UNDER | INSIDE)) == deep] or [
                l for _, l, _ in rails.near(q, ON)
            ]
            if l:
                found.append(l[0])
            break
    return found if len(set(found)) == len(names[:2]) else []


out, known, trains = {}, 0, 0


def add(px, py, names):
    """Only where the nearest track is another one, or not clearly this one."""
    p = (px / 1e5 * KX, py / 1e5 * KY)
    found = tracks_at(p, names)
    if not found:
        return False
    near = rails.near(p, 30)
    own = min(d for d, l, _ in near if l in found) if any(l in found for _, l, _ in near) else 99
    if len(found) > 1 or own > 4.5 or any(l not in found and d < own + 2.2 for d, l, _ in near):
        out[round(px), round(py)] = found + [-1] * (2 - len(found))
    return True


counts, places = list(numbers(col[3], False)), numbers(col[4])
lx = ly = e = 0
for mode, count in zip(col[2], counts):
    px, py = lx, ly
    for k in range(count):
        px += next(places)
        py += next(places)
        if not k:
            lx, ly = px, py
        names = refs(head['refs'][col[5][e]])
        e += 1
        if not mode and names:
            trains += 1
            known += add(px, py, names)
# (a train that stands at some of a platform's sectors has the middle of their points as its boarding point)
for _, name, points in head['sectors'].values():
    for i in range(len(points)):
        for j in range(i, len(points)):
            if refs(name) and j - i + 1 < len(points) + 1:
                q = points[i : j + 1]
                add(sum(p[1] for p in q) / len(q), sum(p[2] for p in q) / len(q), refs(name))
for px, py, name in PAIRS:
    out.pop((px, py), None)
    add(px, py, refs(name))
columns = [list(c) for c in zip(*((*k, *v) for k, v in sorted(out.items())))]
for c in columns[:2]:
    c[1:] = [b - a for a, b in zip(c, c[1:])]
deflate = zlib.compressobj(9, zlib.DEFLATED, -15)
packed = deflate.compress(b''.join(struct.pack(f'<{len(c)}i', *c) for c in columns)) + deflate.flush()
(DATA / 'Map/platform-tracks.bin').write_bytes(
    b'SNPT' + struct.pack('<III', VERSION, len(x), len(out)) + hashlib.sha256(stops_file).digest()[:4] + packed
)
print(
    f'{known} of {trains} numbered platforms have a known track; {len(out)} places where the nearest one is another or not clearly it'
)
