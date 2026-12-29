#!/usr/bin/env python3
"""Makes `Resources/Data/Map/rails.bin`: the middle line of every track of Switzerland with its height above the sea, on bridges and in tunnels too, so that trains, trams and
funiculars run at one height from end to end (`RailTracks`, `RideProfile`).

From swisstopo's swissTLM3D (TLM_EISENBAHN), as `world-stations/sources.py tlm` leaves it. Pieces of one kind that lead on into each other are one line; points are left out where the
line stays within SIDE and HIGH of where it was.

The file: "SNRL", a version, how long it is unpacked, then packed with raw deflate: the numbers of lines and of points, and columns of numbers (each folded, small ones in one byte):
points of each line, its kind (a byte: 1 bridge, 2 under the ground, 4 in or under a building, 8 a tram's, 16 with a rack, 32 a funicular), then of all points longitude and latitude in
millionths of a degree and the height in steps of 5 cm, each as the difference to the one before.

Usage: "$(world-stations/setup.sh)" apps/ios/scripts/make-rails.py       (some 20 s)
"""

import collections, struct, sys, zlib
from pathlib import Path
import numpy as np

sys.path.insert(0, str(Path(__file__).parent / 'world-stations'))
import pyogrio, shapely
from catalogue import to_lonlat, layer

OUT = Path(__file__).resolve().parents[1] / 'Santiago/Resources/Data/Map/rails.bin'
SIDE, HIGH, VERSION = 0.4, 0.2, 1
BRIDGE, UNDER, INSIDE, TRAM, RACK, FUNICULAR = 1, 2, 4, 8, 16, 32


def simplify(q):
    keep, todo = np.zeros(len(q), bool), [(0, len(q) - 1)]
    keep[[0, -1]] = True
    while todo:
        a, b = todo.pop()
        if b - a < 2:
            continue
        v, w = q[b] - q[a], q[a + 1 : b] - q[a]
        l = v[:2] @ v[:2]
        t = np.clip(w[:, :2] @ v[:2] / max(l, 1e-9), 0, 1)
        r = w - t[:, None] * v
        e = np.maximum(np.hypot(r[:, 0], r[:, 1]) / SIDE, np.abs(r[:, 2]) / HIGH)
        k = int(e.argmax())
        if e[k] > 1:
            keep[a + 1 + k] = True
            todo += [(a, a + 1 + k), (a + 1 + k, b)]
    return q[keep]


def folded(v):
    out = bytearray()
    for x in v:
        x = int(x)
        x = x * 2 if x >= 0 else -x * 2 - 1
        while x > 127:
            out.append(x & 127 | 128)
            x >>= 7
        out.append(x)
    return bytes(out)


g, f = layer('TLM_EISENBAHN')
yes = lambda k: f[k] == 'Wahr'
keep = ~yes('AUSSER_BET') | yes('MUSEUMSBAH')
g, f = g[keep], {k: v[keep] for k, v in f.items()}
built, level = f['KUNSTBAUTE'], f['STUFE'].astype(int)
under = (built == 'Tunnel') | (level < 0) & ~np.isin(built, ['Unterfuehrung', 'in/auf Gebaeude'])
kinds = (
    np.isin(built, ['Bruecke', 'Gedeckte Bruecke']) * BRIDGE
    | under * UNDER
    | np.isin(built, ['in/auf Gebaeude', 'Galerie', 'Unterfuehrung']) * INSIDE
    | (f['VERKEHRSMI'] == 'Tram') * TRAM
    | yes('ZAHNRADBAH') * RACK
    | yes('STANDSEILB') * FUNICULAR
)
lines = [shapely.get_coordinates(l, include_z=True) for l in g]
name = lambda p: (round(p[0], 1), round(p[1], 1), round(p[2]))
at = collections.defaultdict(list)
for i, q in enumerate(lines):
    at[name(q[0])].append(i)
    at[name(q[-1])].append(i)


def goes_on(i, p):
    """The one line of the same kind that leads on from an end where just two meet."""
    j = [k for k in at[name(p)] if k != i]
    return j[0] if len(at[name(p)]) == 2 and len(j) == 1 and kinds[j[0]] == kinds[i] else None


used, whole = np.zeros(len(lines), bool), []
for i in range(len(lines)):
    if used[i]:
        continue
    used[i] = True
    q, first, last = lines[i], i, i
    for end in (0, 1):
        here = last if end else first
        while (j := goes_on(here, q[-1] if end else q[0])) is not None and not used[j]:
            used[j] = True
            r, p = lines[j], q[-1] if end else q[0]
            if (name(r[0]) == name(p)) != bool(end):
                r = r[::-1]
            q = np.concatenate([q, r[1:]]) if end else np.concatenate([r[:-1], q])
            here = j
        if end == 0:
            first = here
    whole.append((kinds[i], simplify(q)))


def curve(p):
    """Where it is on a line through all squares, so that neighbours come one after the other."""
    x, y = int((p[0] - 2.48e6) / 100), int((p[1] - 1.07e6) / 100)
    return sum((x >> b & 1) << 2 * b | (y >> b & 1) << 2 * b + 1 for b in range(14))


whole.sort(key=lambda l: curve(l[1][0]))
points = np.concatenate([q for _, q in whole])
lon, lat = to_lonlat(points[:, 0], points[:, 1])
columns = [folded([len(q) for _, q in whole]), bytes(int(k) for k, _ in whole)] + [
    folded(np.diff(np.round(v).astype(np.int64), prepend=0))
    for v in (np.asarray(lon) * 1e6, np.asarray(lat) * 1e6, points[:, 2] * 20)
]
raw = struct.pack('<II', len(whole), len(points)) + b''.join(struct.pack('<I', len(c)) + c for c in columns)
pack = zlib.compressobj(9, zlib.DEFLATED, -15)
packed = pack.compress(raw) + pack.flush()
assert len(whole) > 10_000 and len(points) > 100_000, 'not all of the survey'
OUT.write_bytes(b'SNRL' + struct.pack('<II', VERSION, len(raw)) + packed)
print(len(g), 'pieces ->', len(whole), 'lines,', len(points), 'points,', OUT.stat().st_size, 'bytes')
