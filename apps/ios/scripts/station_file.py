"""What stands on the ground at the stations of the 3D map, out of the app's own `stations.bin` (`world-stations/sst.py` writes it): platforms, stairs, lifts and footbridges, in LV95."""

import math, struct, zlib
import numpy as np
from swiss_land import metres

EQUATOR, HEAD, ROW = 40_075_016.685578488, 32, 64


class In:
    """Whole numbers one after the other, as `sst.Out` puts them."""

    def __init__(self, b):
        self.b, self.at = b, 0

    def n(self):
        v = s = 0
        while True:
            c = self.b[self.at]
            self.at += 1
            v |= (c & 127) << s
            s += 7
            if c < 128:
                return v

    def z(self):
        v = self.n()
        return v >> 1 ^ -(v & 1)

    def skip(self, k):
        for _ in range(k):
            self.n()

    def points(self, n=None):
        return np.cumsum(
            np.array([[self.z() for _ in range(3)] for _ in range(self.n() if n is None else n)], np.int64).reshape(
                -1, 3
            ),
            axis=0,
        )

    def corners(self):
        self.skip(3 * self.n())


def station(raw, place):
    """`place`: makes points of the file such of LV95, with metres above the sea."""
    r = In(raw)
    size = r.n()
    name = raw[r.at : r.at + size].decode()
    r.at += size
    for _ in range(r.n()):
        r.n()
        kind = r.n()
        r.points()
        if kind >> 8 & 1:
            r.skip(2 * r.n())
    platforms, flights, lifts, decks = [], [], [], []
    for _ in range(r.n()):
        r.skip(2)
        platforms.append([place(r.points()) for _ in range(r.n())])
        r.skip(r.n())
        r.corners()
    for _ in range(r.n()):
        r.skip(2)
        r.points()
        r.corners()
        k = r.n()
        r.points(k)
        r.skip(k)
    for _ in range(r.n()):
        kind, width, _ = r.n(), r.n() / 100, r.n()
        flights.append((kind & 3, bool(kind >> 2), width, place(r.points())))
    for _ in range(r.n()):
        lifts.append(place(r.points())[0])
        r.skip(2)
    for _ in range(r.n()):
        width, _ = r.n() / 100, r.n()
        decks.append((width, place(r.points())))
    return dict(name=name, platforms=platforms, flights=flights, lifts=lifts, decks=decks)


def read(data, box):
    """The stations of `data` with their middle in the box (LV95, metres)."""
    magic, version, rows, hidden, _, step, _, _ = struct.unpack("<4sIIIIfII", data[:HEAD])
    if magic != b"SST1" or version != 2:
        raise ValueError("another version")
    out = []
    for i in range(rows):
        lon, lat, level, reach, _, _, at, size, whole, _, _, _ = struct.unpack(
            "<ddffffIIIIQQ", data[HEAD + i * ROW : HEAD + (i + 1) * ROW]
        )
        e, n = (float(v) for v in metres(lon, lat))
        if not (box[0] - reach < e < box[2] + reach and box[1] - reach < n < box[3] + reach):
            continue
        metre, x, s = 1 / (EQUATOR * math.cos(math.radians(lat))), (lon + 180) / 360, math.sin(math.radians(lat))
        y = 0.5 - math.log((1 + s) / (1 - s)) / (4 * math.pi)

        def place(q):
            q = q * step
            return np.column_stack(
                [
                    *metres(
                        (x + q[:, 0] * metre) * 360 - 180,
                        np.degrees(np.arctan(np.sinh(math.pi * (1 - 2 * (y - q[:, 1] * metre))))),
                    ),
                    q[:, 2] + level,
                ]
            )

        raw = zlib.decompress(data[at : at + size], -15)
        if len(raw) != whole:
            raise ValueError("another length")
        out.append(station(raw, place))
    return out
