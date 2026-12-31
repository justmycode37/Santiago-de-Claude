#!/usr/bin/env python3
"""Makes `shared/open-tracks.txt` (then `node tools/shared.mts` for the app's copy): the tracks in the open that lie right over a railway's or a tram's tunnel, going its way, so that what runs on them is not drawn as if it
were in the tunnel (`RailTunnels`).

From `rails.bin` alone (`make-rails.py`, swisstopo's swissTLM3D): run it again after that one. A track counts where one under the ground, at least LOW metres below it, is within ROOM
metres of it and turned by less than TURN degrees; and AROUND metres before and after that.

The file: one encoded polyline (latitude first, precision 6) a line.

Usage: python3 apps/ios/scripts/make-open-tracks.py       (some 10 s)
"""

import collections, math, zlib
from itertools import accumulate
from pathlib import Path

MAP = Path(__file__).resolve().parents[1] / 'Santiago/Resources/Data/Map'
OUT = Path(__file__).resolve().parents[3] / 'shared/open-tracks.txt'
LOW, ROOM, TURN, STEP, AROUND = 3, 8, 35, 5, 30
UNDER, INSIDE, FUNICULAR = 2, 4, 32
KY = 111_320


def numbers(b):
    v = s = 0
    for x in b:
        v |= (x & 127) << s
        s += 7
        if x < 128:
            yield v >> 1 ^ -(v & 1)
            v = s = 0


def tracks():
    """The kind of each and its points: metres to the east and to the north (of 0 degrees, east as they are at 46.8), and above the sea."""
    raw, at, columns = zlib.decompress((MAP / 'rails.bin').read_bytes()[12:], -15), 8, []
    while at < len(raw):
        n = int.from_bytes(raw[at : at + 4], 'little')
        columns.append(raw[at + 4 : at + 4 + n])
        at += 4 + n
    x, y, z = (list(accumulate(numbers(c))) for c in columns[2:5])
    i = 0
    for n, kind in zip(numbers(columns[0]), columns[1]):
        yield kind, [(x[k] / 1e6, y[k] / 1e6, z[k] / 20) for k in range(i, i + n)]
        i += n


def walk(line):
    """Places every STEP metres: how far along, where, and the way it goes, a metre long."""
    done = 0
    for a, b in zip(line, line[1:]):
        kx = KY * math.cos(math.radians(a[1]))
        d = ((b[0] - a[0]) * kx, (b[1] - a[1]) * KY)
        far = math.hypot(*d)
        if far == 0:
            continue
        n = math.ceil(far / STEP)
        for i in range(n):
            yield done + far * i / n, [p + (q - p) * i / n for p, q in zip(a, b)], (d[0] / far, d[1] / far)
        done += far


def cut(line, a, b):
    out, done = [], 0
    for p, q in zip(line, line[1:]):
        far = math.hypot((q[0] - p[0]) * KY * math.cos(math.radians(p[1])), (q[1] - p[1]) * KY)
        s, e = max(0, a - done), min(far, b - done)
        if far > 0 and s < e:
            out += [[u + (v - u) * t / far for u, v in zip(p, q)] for t in ([s] if not out else []) + [e]]
        done += far
    return out


def encoded(line):
    out, last = '', (0, 0)
    for p in line:
        now = (round(p[1] * 1e6), round(p[0] * 1e6))
        for a, b in zip(now, last):
            n = (a - b) << 1
            n = ~n if n < 0 else n
            while n >= 32:
                out += chr((32 | n & 31) + 63)
                n >>= 5
            out += chr(n + 63)
        last = now
    return out


all_ = list(tracks())
cells = collections.defaultdict(list)
square = lambda p: (int(p[0] / 0.0002), int(p[1] / 0.00015))
for kind, line in all_:
    if kind & UNDER and not kind & FUNICULAR:
        for _, p, u in walk(line):
            cells[square(p)].append((p, u))


def is_over(p, u):
    kx, (x, y) = KY * math.cos(math.radians(p[1])), square(p)
    for i in (-1, 0, 1):
        for j in (-1, 0, 1):
            for q, v in cells.get((x + i, y + j), ()):
                d = ((q[0] - p[0]) * kx, (q[1] - p[1]) * KY)
                if (
                    p[2] - q[2] > LOW
                    and abs(d[0] * v[1] - d[1] * v[0]) <= ROOM
                    and abs(d[0] * v[0] + d[1] * v[1]) <= STEP
                    and abs(u[0] * v[0] + u[1] * v[1]) >= math.cos(math.radians(TURN))
                ):
                    return True


out, metres = [], 0
for kind, line in all_:
    if kind & (UNDER | INSIDE | FUNICULAR):
        continue
    parts = []
    for at, p, u in walk(line):
        if not is_over(p, u):
            continue
        if parts and at - AROUND <= parts[-1][1]:
            parts[-1][1] = at + AROUND
        else:
            parts.append([at - AROUND, at + AROUND])
    for a, b in parts:
        out.append(cut(line, a, b))
        metres += b - a
OUT.write_text('\n'.join(sorted(encoded(l) for l in out if len(l) > 1)) + '\n')
print(f'{len(out)} pieces of track over a tunnel, {metres / 1000:.1f} km')
