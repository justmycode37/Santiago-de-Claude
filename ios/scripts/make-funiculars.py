#!/usr/bin/env python3
"""Makes Santiago/Resources/Data/Map/funiculars.txt: where both cars of a funicular really go, so that they pass each other in the loop half way (`FunicularTracks`).

From the app's own `rails.bin` (swisstopo's swissTLM3D, see make-rails.py; run this after it). A line of the file is a funicular with one loop, from one end to the other: the track up to the loop, the
loop's right track, its left one, and the track after it, as encoded polylines (precision 6) with spaces between.

Usage: python3 ios/scripts/make-funiculars.py       (a second)
"""
import math, struct, zlib
from collections import defaultdict
from itertools import accumulate
from pathlib import Path

DATA = Path(__file__).resolve().parents[1] / 'Santiago/Resources/Data/Map'
FUNICULAR = 32


def numbers(b):
    out, v, s = [], 0, 0
    for x in b:
        v |= (x & 127) << s; s += 7
        if x < 128: out.append(v >> 1 ^ -(v & 1)); v = s = 0
    return out


def funiculars():
    raw = zlib.decompress((DATA / 'rails.bin').read_bytes()[12:], -15); at, block = 8, []
    while at < len(raw): n, = struct.unpack_from('<I', raw, at); block.append(raw[at + 4:at + 4 + n]); at += 4 + n
    x, y = (list(accumulate(numbers(block[k]))) for k in (2, 3)); i = 0
    for n, kind in zip(numbers(block[0]), block[1]):
        if kind & FUNICULAR: yield list(zip(y[i:i + n], x[i:i + n]))
        i += n


def metres(a, b): return (b[1] - a[1]) * .11132 * math.cos(math.radians(a[0] / 1e6)), (b[0] - a[0]) * .11132
def length(q): return sum(math.hypot(*metres(a, b)) for a, b in zip(q, q[1:]))


def encoded(q):
    out, last = '', (0, 0)
    for p in q:
        for v in (p[0] - last[0], p[1] - last[1]):
            v = ~(v << 1) if v < 0 else v << 1
            while v >= 32: out += chr((v & 31 | 32) + 63); v >>= 5
            out += chr(v + 63)
        last = p
    return out


lines = list(funiculars()); ends = defaultdict(list)
for n, l in enumerate(lines): ends[l[0]].append((n, l)); ends[l[-1]].append((n, l[::-1]))


def follow(p, came):
    """From a point to the next fork or the end; `came`: the lines that are not gone back on."""
    out, used = [p], set(came)
    while True:
        on = [(n, l) for n, l in ends[out[-1]] if n not in used]
        if len(on) != 1 or len(out) > 1 and len(ends[out[-1]]) > 2: return out, used
        used.add(on[0][0]); out += on[0][1][1:]


out, done = [], set()
for p in sorted(ends):
    if len(ends[p]) != 1 or p in done: continue
    head, used = follow(p, ()); fork = head[-1]; arcs = [(n, l) for n, l in ends[fork] if n not in used]
    if len(arcs) != 2: continue
    both = [follow(l[-1], used | {m for m, _ in arcs}) if len(ends[l[-1]]) == 2 else ([l[-1]], used) for _, l in arcs]
    both = [(l + rest[0][1:]) for (_, l), rest in zip(arcs, both)]
    if both[0][-1] != both[1][-1]: continue
    taken = used | {n for n, l in enumerate(lines) if any({l[0], l[-1]} <= set(b) for b in both)}
    tail, _ = follow(both[0][-1], taken); done |= {p, tail[-1]}
    if len(tail) < 2 or not 20 < length(both[0]) < 400: continue
    a, b = both[0][0], both[0][-1]; w = metres(a, b)
    # how far to the right of the straight line between the two forks each goes
    side = [sum((m[0] * w[1] - m[1] * w[0]) for m in (metres(a, q) for q in l)) / len(l) for l in both]
    right, left = (both[0], both[1]) if side[0] > side[1] else (both[1], both[0])
    out.append(' '.join(map(encoded, (head, right, left, tail))))
    print('%.4f %.4f  %5.0f m, loop %3.0f m at %.2f' % (p[0] / 1e6, p[1] / 1e6, length(head) + length(right) + length(tail), length(right), (length(head) + length(right) / 2) / (length(head) + length(right) + length(tail))))
(DATA / 'funiculars.txt').write_text('\n'.join(out) + '\n'); print(len(out), 'funiculars,', (DATA / 'funiculars.txt').stat().st_size, 'bytes')
