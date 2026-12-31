"""The file of all stations, `stations.bin`: written here, read by the map engine (`engine/rust/crates/map`). The format is in `apps/ios/docs/world-stations.md`."""

import math, struct, zlib
import numpy as np
import mapbox_earcut
from catalogue import to_lonlat

EQUATOR, STEP, VERSION = 40_075_016.685578488, 0.02, 2


class Frame:
    """Metres round a place as the world's `LocalFrame` has them: Mercator's, x to the east, y to the north."""

    def __init__(self, e, n):
        self.lon, self.lat = to_lonlat(e, n)
        self.metre = 1 / (EQUATOR * math.cos(math.radians(self.lat)))
        self.x, self.y = self._m(self.lon, self.lat)
        self.e, self.n = e, n
        a = self.at(np.array([[e, n], [e + 100, n]]))
        self.turn = math.atan2(*(a[1] - a[0])[::-1])  # (the national grid is turned a little against north)

    @staticmethod
    def _m(lon, lat):
        s = np.sin(np.radians(lat))
        return (np.asarray(lon) + 180) / 360, 0.5 - np.log((1 + s) / (1 - s)) / (4 * math.pi)

    def at(self, p):
        p = np.asarray(p, float)
        lon, lat = to_lonlat(p[..., 0], p[..., 1])
        x, y = self._m(lon, lat)
        return np.stack([(x - self.x) / self.metre, (self.y - y) / self.metre], -1)


class Out:
    """Whole numbers one after the other, small ones in one byte, signed ones folded (0, −1, 1, −2 …)."""

    def __init__(self):
        self.b = bytearray()

    def n(self, v):
        v = int(v)
        assert v >= 0
        while v > 127:
            self.b.append(v & 127 | 128)
            v >>= 7
        self.b.append(v)

    def z(self, v):
        v = int(v)
        self.n(v * 2 if v >= 0 else -v * 2 - 1)

    def text(self, t):
        r = t.encode()
        self.n(len(r))
        self.b += r

    def points(self, xyz, level):
        """The number of them, then each as its difference to the one before, in steps of 2 cm."""
        q = np.round((np.asarray(xyz, float) - (0, 0, level)) / STEP).astype(np.int64).reshape(-1, 3)
        assert np.abs(q).max(initial=0) < 32767 * 4, 'too far from the middle'
        self.n(len(q))
        self.more(q)

    def more(self, q):
        for r in np.diff(q, axis=0, prepend=np.zeros((1, 3), np.int64)):
            for v in r:
                self.z(v)

    def corners(self, t):
        t = np.asarray(t, np.int64).reshape(-1)
        self.n(len(t) // 3)
        for v in np.diff(t, prepend=0):
            self.z(v)


BODIES = {'roof': 0, 'hall': 1, 'house': 2, 'glass': 3, 'skylight': 4}
FLIGHTS = {'stairs': 0, 'escalator': 1, 'ramp': 2}
KINDS = {'Bruecke': 1, 'Gedeckte Bruecke': 1, 'in/auf Gebaeude': 2, 'Galerie': 2, 'Unterfuehrung': 2}


def key_of(name):
    """The first 48 bits of "ID_XXXXXXXX-XXXX-…" as `BuildingMesh.key` makes them (Landquart's begin with "{"); 0: none."""
    p = name.removeprefix('ID_').removeprefix('{').split('-')
    try:
        return int(p[0] + p[1][:4], 16) if len(p) > 1 and len(p[0]) == 8 and len(p[1]) >= 4 else 0
    except ValueError:
        return 0


def pack(s, f, level):
    """One station: `s` in LV95, `f` its frame, heights counted from `level`."""
    o = Out()
    at = lambda xyz: np.column_stack([f.at(np.asarray(xyz, float)[:, :2]), np.asarray(xyz, float)[:, 2]])
    turn = lambda a: int(round((a + f.turn) % (2 * math.pi) / (2 * math.pi) * 1024)) % 1024
    cm = lambda v: max(0, int(round(v * 100)))
    o.text(s['name'])
    o.n(len(s['tracks']))
    for t in s['tracks']:
        o.n(cm(t['gauge']))
        o.n(
            KINDS.get(t['kind'], 0)
            | t['dual'] << 2
            | t['rack'] << 3
            | t['funicular'] << 4
            | t['street'] << 5
            | t['fades'][0] << 6
            | t['fades'][1] << 7
            | t['wire'] << 8
        )
        o.points(at(t['xyz']), level)
        # (where its wire hangs: metres along it)
        if t['wire']:
            o.n(len(t['sky']))
            [(o.n(round(a * 10)), o.n(round((b - a) * 10))) for a, b in t['sky']]
    o.n(len(s['platforms']))
    for p in s['platforms']:
        rings = [at(r) for r in p['rings']]
        o.n(cm(max(0, p['over'])))
        o.n(cm(p['deep']))
        o.n(len(rings))
        [o.points(r, level) for r in rings]
        flags = np.concatenate(p['edges'])
        runs = np.flatnonzero(np.diff(np.concatenate([[False], flags, [False]])))
        o.n(len(runs))  # (edges beside a track: where runs of them begin and end)
        for v in np.diff(runs, prepend=0):
            o.n(v)
        every = np.concatenate(rings)[:, :2]
        o.corners(mapbox_earcut.triangulate_float64(every, np.cumsum([len(r) for r in rings]).astype(np.uint32)))
    o.n(len(s['bodies']))
    for b in s['bodies']:
        o.n(BODIES[b['kind']])
        o.n(key_of(b['id']))
        v, t = b['mesh']
        q = np.lexsort((v[:, 2], v[:, 1], v[:, 0]))
        back = np.empty(len(q), int)
        back[q] = np.arange(len(q))
        t = back[t]
        first = t.argmin(1)
        t = np.stack([np.take_along_axis(t, ((first + i) % 3)[:, None], 1)[:, 0] for i in range(3)], 1)
        t = t[np.lexsort((t[:, 2], t[:, 1], t[:, 0]))]
        o.points(at(v[q]), level)
        o.corners(t)
        k = b['columns']
        o.n(len(k))
        low = at(k[:, :3]) if len(k) else np.zeros((0, 3))
        o.more(np.round((low - (0, 0, level)) / STEP).astype(np.int64).reshape(-1, 3))
        [o.n(round((c[3] - c[2]) / STEP)) for c in k]
    o.n(len(s['flights']))
    for q in s['flights']:
        o.n(FLIGHTS[q['kind']] | q['well'] << 2)
        o.n(cm(q['width']))
        o.n(q['steps'])
        o.points(at(q['xyz']), level)
    o.n(len(s['lifts']))
    for l in s['lifts']:
        o.points(at([[*l['xy'], l['z']]]), level)
        o.n(cm(l['up']))
        o.n(turn(l['turn']))
    o.n(len(s['decks']))
    for d in s['decks']:
        o.n(cm(d['width']))
        o.n(d['covered'])
        o.points(at(d['xyz']), level)
    o.n(len(s['masts']))
    if s['masts']:
        o.points(at([m[:3] for m in s['masts']]), level)
        for m in s['masts']:
            o.n(turn(m[3]))
            o.n(cm(m[4]))
            o.n(cm(m[5]))
    words = sorted({t[5] for t in s['things']})
    o.n(len(words))
    [o.text(w) for w in words]
    o.n(len(s['things']))
    if s['things']:
        o.points(at([t[1:4] for t in s['things']]), level)
        for t in s['things']:
            o.n(t[0])
            o.n(turn(t[4]))
            o.n(words.index(t[5]))
            o.n(cm(t[6]))
    o.n(len(s['beds']))
    for v, t in s['beds']:
        o.points(at(v), level)
        o.corners(t)
    o.n(len(s['piers']))
    if s['piers']:
        o.points(at([q[:3] for q in s['piers']]), level)
        for q in s['piers']:
            o.n(cm(q[3]))
            o.n(turn(q[4]))
            o.n(cm(q[5]))
    return bytes(o.b)


HEAD, ROW = 32, 64


def write(path, rows, hidden, day):
    """`rows`: [(number, lon, lat, level, reach, low, high, bytes)]; `hidden`: [(key, row)] of the surveyed buildings the stations have themselves."""
    rows = sorted(rows, key=lambda r: r[0])
    table, data = b'', b''
    at = HEAD + ROW * len(rows) + 10 * len(hidden)
    for u, lon, lat, level, reach, low, high, raw in rows:
        c = zlib.compressobj(9, zlib.DEFLATED, -15)
        p = c.compress(raw) + c.flush()
        table += struct.pack(
            '<ddffffIIIIQQ', lon, lat, level, reach, low, high, at + len(data), len(p), len(raw), u, 0, 0
        )
        data += p
    ids = b''.join(struct.pack('<Q', k)[:6] + struct.pack('<I', i) for k, i in sorted(hidden))
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(
        struct.pack('<4sIIIIfII', b'SST1', VERSION, len(rows), len(hidden), day, STEP, 0, 0) + table + ids + data
    )
    return len(data)
