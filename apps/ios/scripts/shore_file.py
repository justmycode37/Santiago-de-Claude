"""`shores.bin` as `make-shores.py` writes it: its columns, how to read it, and what the app's reader (`ShoreFile`) refuses.

"SNSH", a version and how long the rest is unpacked, then packed with raw deflate: how many walls and points, then the columns, each with its length before it. Numbers are seven bits a byte, the lowest first; those of a point are folded
(the sign is the lowest bit) and the difference to the point before, also from one wall to the next.
A wall: how many points, and in the lowest bit whether it goes round an island. The land is on the right.
A point of its foot: longitude and latitude (halves of a millionth of a degree), the water's level (5 cm above the sea), how high the wall is (5 cm), and how far behind it the land and before it the water (0.5 m) are put right."""

import struct, zlib
import numpy as np

VERSION = 1
NAMES = ["many", "lon", "lat", "level", "high", "land", "water"]
UNIT, UP, LAND, WATER = 2_000_000, 20, 2, 2
WEST, EAST, SOUTH, NORTH, LOW, HIGH = 11_500_000, 21_500_000, 91_000_000, 96_000_000, 100 * UP, 4700 * UP


def numbers(v):
    v = np.asarray(v, np.int64)
    if (v < 0).any():
        raise ValueError("less than nothing")
    size = np.maximum(1, np.ceil(np.log2(v + 1) / 7 - 1e-12).astype(int)) if len(v) else np.zeros(0, int)
    size = np.where(v >> 7 * np.minimum(size, 8) > 0, size + 1, size)
    out, at = np.zeros(size.sum(), np.uint8), np.concatenate([[0], np.cumsum(size)[:-1]]).astype(int)
    for i in range(int(size.max(initial=0))):
        on = size > i
        out[at[on] + i] = (v[on] >> 7 * i & 127) | np.where(size[on] > i + 1, 128, 0)
    return out.tobytes()


def fold(v):
    return np.where(v >= 0, v * 2, -v * 2 - 1)


def pack(walls):
    """`walls`: (closed, whole numbers of its points: lon, lat, level, high, land, water)."""
    p = np.concatenate([w[1] for w in walls]).astype(np.int64)
    d = fold(np.diff(p, axis=0, prepend=0))
    cols = [numbers([len(w[1]) << 1 | bool(w[0]) for w in walls])] + [numbers(d[:, k]) for k in range(6)]
    raw = struct.pack("<2I", len(walls), len(p)) + b"".join(struct.pack("<I", len(c)) + c for c in cols)
    z = zlib.compressobj(9, zlib.DEFLATED, -15)
    return b"SNSH" + struct.pack("<2I", VERSION, len(raw)) + z.compress(raw) + z.flush()


def read(data):
    """The walls, as `pack` takes them."""
    raw = zlib.decompress(data[12:], -15)
    if data[:4] != b"SNSH" or struct.unpack("<II", data[4:12]) != (VERSION, len(raw)):
        raise ValueError("another version")
    n, at, col = struct.unpack("<2I", raw[:8]), 8, []
    for _ in NAMES:
        (size,) = struct.unpack("<I", raw[at : at + 4])
        b = np.frombuffer(raw[at + 4 : at + 4 + size], np.uint8)
        at += 4 + size
        ends = np.flatnonzero(b < 128)
        starts = np.concatenate([[0], ends[:-1] + 1])
        v = np.zeros(len(ends), np.int64)
        for i in range(int((ends - starts).max(initial=0)) + 1):
            on = starts + i <= ends
            v[on] |= (b[starts[on] + i] & 127).astype(np.int64) << 7 * i
        col.append(v)
    if at != len(raw) or len(col[0]) != n[0] or any(len(c) != n[1] for c in col[1:]):
        raise ValueError("more or less than its columns")
    p = np.cumsum(np.column_stack([c >> 1 ^ -(c & 1) for c in col[1:]]), axis=0)
    ends = np.cumsum(col[0] >> 1)
    if ends[-1] != n[1]:
        raise ValueError("other points than its walls have")
    return [(bool(m & 1), q) for m, q in zip(col[0], np.split(p, ends[:-1]))]


def refused(walls):
    """What the app's reader would not take."""
    out = []
    for i, (_, p) in enumerate(walls):
        lon, lat, level, high, land, water = p.T
        bad = [
            ("points", len(p) < 2 or len(p) >= 1 << 16),
            ("place", ((lon < WEST) | (lon > EAST) | (lat < SOUTH) | (lat > NORTH)).any()),
            ("level", ((level < LOW) | (level > HIGH)).any()),
            ("height", ((high < 4) | (high > 30 * UP)).any()),
            ("land", ((land < 1) | (land > 6 * LAND)).any()),
            ("water", ((water < 1) | (water > 8 * WATER)).any()),
            ("twice", (np.abs(np.diff(p[:, :2], axis=0)).sum(1) == 0).any()),
        ]
        out += [(name, i) for name, on in bad if on]
    return out
