"""`cableways.bin`, written and read: the twin of `CablewayFile.swift`, with which it has to agree to the last bit. For `make-cableways.py` and `prove-cableways.py`.

"SNCW", a version, how long the rest is, then all of it packed with xz (LZMA): the numbers of lines and of spots, and columns, each with its length before it (u32). A number is a varint, one that may be below 0 a zigzag one.
- For each line: how many spots; kind (+ 128: measured); id (u32); lower and upper stop; gauge (cm); ropes; vehicles; persons; the rope's weight for each metre over its pull (1e-7/m); the names, a line of text each; the lower station's place
  (E, N, land) as the step from the one of the line before, and the upper station's as the step from the lower one's.
- For each spot between the two stations: metres-like units along the straight line from station to station since the spot before; the same across it, to the left; the land over the straight line from the spot before to the upper station.
- For each spot: kind; the rope over the land; and what cannot be calculated from the rest: how much deeper the rope hangs than its weight and pull say, how much higher the land is where the mast's foot is, how much more the mast leans than is usual.
Places count in 2 millionths of a degree (22 cm to the north), heights in decimetres."""

import lzma, math, struct
import numpy as np
from swiss_land import degrees, metres

VERSION = 2
STATION, TUBE, LATTICE, PORTAL = 0, 1, 2, 3
DRAG = 5
UNIT = 5e5  # to a degree
ACROSS = 0.6845  # a degree to the east for one to the north, in the middle of the country
METRES = 0.22239  # of a unit to the north
LEAN = 0.55  # how much masts lean, of the rope's slope on them
half = lambda v: math.floor(v + 0.5)


def varints(values):
    out = bytearray()
    for v in values:
        v = int(v)
        assert v >= 0
        while v > 127:
            out.append(v & 127 | 128)
            v >>= 7
        out.append(v)
    return bytes(out)


def signed(values):
    return varints((int(v) << 1) ^ (int(v) >> 63) for v in values)


def numbers(column, sign=False):
    out, v, shift = [], 0, 0
    for b in column:
        v |= (b & 127) << shift
        shift += 7
        if b < 128:
            out.append((v >> 1) ^ -(v & 1) if sign else v)
            v = shift = 0
    return out


def way(first, last):
    """From station to station in units: the direction, and how far."""
    x, y = (last[0] - first[0]) * ACROSS, float(last[1] - first[1])
    long = max(1.0, math.sqrt(x * x + y * y))
    return x / long, y / long, long


def on_the_way(land, last, along, long):
    """The land where it would be straight from the spot before to the upper station."""
    return land + half((last - land) * along / max(1.0, long))


def sagging(a, b, pull):
    """What the rope hangs between two spots (x, y, rope) by its weight and pull."""
    x, y, z = (b[0] - a[0]) * ACROSS * METRES, (b[1] - a[1]) * METRES, (b[2] - a[2]) / 10
    return half(pull * 1e-7 * (x * x + y * y + z * z) / 8 * 10)


def leaning(a, s, b, foot):
    """How far the foot of a mast at the spot s usually is from its head: 0.55 of the rope's slope in the middle, for its height."""

    def slope(p, q):
        x, y = (q[0] - p[0]) * ACROSS * METRES, (q[1] - p[1]) * METRES
        return (q[2] - p[2]) / 10 / max(1.0, math.sqrt(x * x + y * y))

    m, n = slope(a, s), slope(s, b)
    p, q = math.sqrt(1 + m * m), math.sqrt(1 + n * n)
    return half(LEAN * (m * q + n * p) / (p + q) * (s[2] - foot))


def leans(kind, spot):
    return kind < DRAG and spot in (TUBE, LATTICE, PORTAL)


def pack(lines):
    """Lines: dicts with kind, measured, id, stops, gauge (m), ropes, cabins, seats, pull, name; spots (east, north, land, rope, kind); for each spot sags, feet (how far the foot is from the head) and below (the land there), in metres."""
    ends, inner, spots, before = [[] for _ in range(6)], [[] for _ in range(3)], [[] for _ in range(5)], (0, 0, 0)
    pulls = [min(100_000, half(l["pull"] * 1e7)) for l in lines]
    for l, pull in zip(lines, pulls):
        lon, lat = degrees([s[0] for s in l["spots"]], [s[1] for s in l["spots"]])
        x, y, z = [half(v * UNIT) for v in lon], [half(v * UNIT) for v in lat], [half(s[2] * 10) for s in l["spots"]]
        first, last = (x[0], y[0], z[0]), (x[-1], y[-1], z[-1])
        for i, (v, w, b) in enumerate(zip(last, first, before)):
            ends[i].append(w - b)
            ends[i + 3].append(v - w)
        before = first
        e, n, long = way(first, last)
        a = c = 0
        for i in range(1, len(x) - 1):
            p, q = (lon[i] * UNIT - x[0]) * ACROSS, lat[i] * UNIT - y[0]
            along, across = half(p * e + q * n), half(q * e - p * n)
            inner[0].append(along - a)
            inner[1].append(across - c)
            inner[2].append(z[i] - on_the_way(z[i - 1], z[-1], along - a, long - a))
            a, c = along, across
            x[i], y[i] = place(first, e, n, a, c)
        rope = [half(s[3] * 10) for s in l["spots"]]
        at = list(zip(x, y, rope))
        for i, s in enumerate(l["spots"]):
            foot, end = half(l["below"][i] * 10), i in (0, len(x) - 1)
            spots[0].append(s[4])
            spots[1].append(rope[i] - z[i])
            spots[2].append(0 if i == len(x) - 1 else half(l["sags"][i] * 10) - sagging(at[i], at[i + 1], pull))
            spots[3].append(foot - z[i])
            spots[4].append(
                half(l["feet"][i] * 10)
                - (leaning(at[i - 1], at[i], at[i + 1], foot) if not end and leans(l["kind"], s[4]) else 0)
            )
    cols = [
        varints(len(l["spots"]) for l in lines),
        bytes(l["kind"] | l["measured"] << 7 for l in lines),
        b"".join(struct.pack("<I", l["id"]) for l in lines),
        varints(l["stops"][0] for l in lines),
        varints(l["stops"][1] for l in lines),
        varints(half(l["gauge"] * 100) for l in lines),
        bytes(l["ropes"] for l in lines),
        varints(l["cabins"] for l in lines),
        varints(l["seats"] for l in lines),
        varints(pulls),
        "\n".join(l["name"].replace("\n", " ") for l in lines).encode(),
        *map(signed, ends),
        *map(signed, inner),
        bytes(spots[0]),
        *map(signed, spots[1:]),
    ]
    raw = struct.pack("<II", len(lines), len(spots[0])) + b"".join(struct.pack("<I", len(c)) + c for c in cols)
    # (lc 1: what a byte is depends on whether the number goes on from the one before; an eighth smaller than deflate)
    return (
        b"SNCW"
        + struct.pack("<II", VERSION, len(raw))
        + lzma.compress(
            raw,
            lzma.FORMAT_XZ,
            lzma.CHECK_CRC32,
            filters=[dict(id=lzma.FILTER_LZMA2, preset=9 | lzma.PRESET_EXTREME, dict_size=1 << 20, lc=1, lp=0, pb=0)],
        )
    )


def place(first, e, n, along, across):
    return first[0] + half((e * along - n * across) / ACROSS), first[1] + half(n * along + e * across)


def read(data):
    """The file's lines; spots: (east, north, land, rope, kind, sag, how far the foot is from the head, land there), in LV95 and metres. `units` has them as the file counts."""
    version, size = struct.unpack("<II", data[4:12])
    raw = lzma.decompress(data[12:], lzma.FORMAT_XZ)
    assert data[:4] == b"SNCW" and version == VERSION and len(raw) == size
    (n, m), at, cols = struct.unpack("<II", raw[:8]), 8, []
    while at < len(raw):
        (k,) = struct.unpack("<I", raw[at : at + 4])
        cols.append(raw[at + 4 : at + 4 + k])
        at += 4 + k
    assert at == len(raw) and len(cols) == 25, len(cols)
    count, low, high, gauge, cabins, seats, pulls = (numbers(cols[i]) for i in (0, 3, 4, 5, 7, 8, 9))
    names, ends, inner, what = (
        cols[10].decode().split("\n"),
        [numbers(c, True) for c in cols[11:17]],
        [numbers(c, True) for c in cols[17:20]],
        cols[20],
    )
    over, sags, feet, more = (numbers(c, True) for c in cols[21:])
    assert (
        len(count) == n == len(names) == len(pulls)
        and sum(count) == m
        and all(len(c) == m for c in (what, over, sags, feet, more))
        and all(len(c) == m - 2 * n for c in inner)
    )
    out, first, start, mid = [], (0, 0, 0), 0, 0
    for i in range(n):
        first = tuple(first[k] + ends[k][i] for k in range(3))
        last = tuple(first[k] + ends[k + 3][i] for k in range(3))
        e, u, long = way(first, last)
        p, a, c = [first], 0, 0
        for k in range(mid, mid + count[i] - 2):
            z = inner[2][k] + on_the_way(p[-1][2], last[2], inner[0][k], long - a)
            a, c = a + inner[0][k], c + inner[1][k]
            p.append((*place(first, e, u, a, c), z))
        p.append(last)
        s = range(start, start + count[i])
        at = [(x, y, z + over[k]) for (x, y, z), k in zip(p, s)]
        units = []
        for j, k in enumerate(s):
            end, foot = j in (0, count[i] - 1), p[j][2] + feet[k]
            units.append(
                (
                    *p[j],
                    at[j][2],
                    what[k],
                    0 if j == count[i] - 1 else sags[k] + sagging(at[j], at[j + 1], pulls[i]),
                    more[k]
                    + (
                        leaning(at[j - 1], at[j], at[j + 1], foot)
                        if not end and leans(cols[1][i] & 127, what[k])
                        else 0
                    ),
                    foot,
                )
            )
        units = np.array(units)
        east, north = metres(units[:, 0] / UNIT, units[:, 1] / UNIT)
        out.append(
            dict(
                kind=cols[1][i] & 127,
                measured=cols[1][i] > 127,
                id=struct.unpack_from("<I", cols[2], 4 * i)[0],
                stops=(low[i], high[i]),
                gauge=gauge[i] / 100,
                ropes=cols[6][i],
                cabins=cabins[i],
                seats=seats[i],
                name=names[i],
                units=units,
                spots=np.column_stack([east, north, units[:, 2:4] / 10, units[:, 4], units[:, 5:] / 10]),
            )
        )
        start += count[i]
        mid += count[i] - 2
    return out
