#!/usr/bin/env python3
"""Makes `Resources/Data/Map/works.bin` of `bridges.bin`, `tunnels.bin`, `shores.bin` and `walls.bin`: the same by regions, so that the map's engine (`engine/rust/crates/map/src/ways.rs`) asks only for what is near.
To be run after any of the four is made anew. One of the engine's tests says when that was forgotten.

A region is a tile of zoom 10, some 27 km wide. The file: a sum (CRC-32) of the four files one after the other, then for each region, row by row from the north, where its part ends; then the parts. (None: nothing is built there.)
A part: of each of the four its length, and the file as it would be if that were all of the country: what reaches into the region or is near anything that does.

Usage: uv run --with numpy apps/ios/scripts/make-works.py"""

import math, pathlib, struct, zlib
import numpy as np
import bridge_file, shore_file, tunnel_file

MAP = pathlib.Path(__file__).resolve().parents[1] / "Santiago/Resources/Data/Map"
FILES = ["bridges.bin", "tunnels.bin", "shores.bin", "walls.bin"]
# The first region and how many there are, to the east and to the south (as in ways.rs).
ZOOM, FIRST, SIZE = 10, (528, 356), (14, 10)
# Metres round what reaches into a region: more than the engine asks round a square (`Index::region`).
ROOM = 600


class Table:
    """The rows of some columns that belong together."""

    def __init__(self, count):
        self.count, self.owner = count, None

    def of(self, owner, many):
        """Each row of `owner` has so many of these."""
        self.owner = owner, np.repeat(np.arange(owner.count), many)
        self.starts, self.many = np.concatenate([[0], np.cumsum(many)[:-1]]).astype(int), many
        assert len(self.owner[1]) == self.count
        return self

    def rows(self, owners):
        """Those of these rows of its owner, one after the other."""
        many = self.many[owners]
        return np.repeat(self.starts[owners] - np.cumsum(many) + many, many) + np.arange(many.sum())


class File:
    """Its columns: (table, how many numbers a row has, how they are written, the numbers): "byte", "word" (4 bytes), "number", or "step": from the row before, with a sign."""

    def __init__(self, data, head):
        raw = zlib.decompress(data[12:], -15)
        self.name, self.counts, at, self.raw, self.columns = (
            data[:8],
            struct.unpack_from(f"<{head}I", raw),
            4 * head,
            [],
            [],
        )
        while at < len(raw):
            (size,) = struct.unpack_from("<I", raw, at)
            self.raw.append(raw[at + 4 : at + 4 + size])
            at += 4 + size

    def add(self, table, how="number", per=1):
        raw = self.raw[len(self.columns)]
        read = {
            "byte": lambda: np.frombuffer(raw, np.uint8),
            "word": lambda: np.frombuffer(raw, "<u4"),
            "number": lambda: bridge_file.numbers(raw),
            "step": lambda: np.cumsum(bridge_file.unsigned(raw).reshape(-1, per), 0),
        }
        values = read[how]().reshape(-1, per)
        if table:
            assert len(values) == table.count
        self.columns.append((table, how, values))
        return values[:, 0] if per == 1 else values

    def cut(self, keep, tables, other={}):
        """The file with the rows kept of these tables, by their numbers (`tables`: in the order of its head), and all that belongs to them.
        - Parameter other: columns that are not simply the rows left, by their number"""
        for t in tables:
            if t.owner:
                keep[t] = t.rows(keep[t.owner[0]])
        raw = struct.pack(f"<{len(self.counts)}I", *(len(keep[t]) for t in tables[: len(self.counts)]))
        for i, (table, how, values) in enumerate(self.columns):
            v = other[i] if i in other else values[keep[table]]
            if how == "step":
                v = shore_file.fold(np.diff(v, axis=0, prepend=0))
            c = shore_file.numbers(v.ravel()) if how in ("number", "step") else v.tobytes()
            raw += struct.pack("<I", len(c)) + c
        z = zlib.compressobj(9, zlib.DEFLATED, -15)
        return self.name + struct.pack("<I", len(raw)) + z.compress(raw) + z.flush()


def reaches(places, of, count):
    """The least and the most of the places of each of so many things, and what tells which of them reach into a rectangle (west, south, east, north)."""
    low, high = np.full((count, 2), np.inf), np.full((count, 2), -np.inf)
    np.minimum.at(low, of, places)
    np.maximum.at(high, of, places)
    return low, high, lambda r: (low <= r[2:]).all(1) & (high >= r[:2]).all(1)


def wider(rect, metres):
    d = np.array([metres / 111_320 / math.cos(math.radians(rect[1])), metres / 111_320])
    return np.concatenate([rect[:2] - d, rect[2:] + d])


class Bridges(File):
    def __init__(self, data):
        super().__init__(data, 2)
        n, m = self.counts
        piece, body = self.piece, self.body = Table(n), Table(m)
        many = self.add(piece)
        for how in ("byte", "byte", "number", "word"):
            self.add(piece, how)
        self.on = self.add(piece) - 1
        point = Table(many.sum()).of(piece, many)
        line = np.column_stack([self.add(point, "step") for _ in range(3)])
        many = self.add(body)
        self.add(body, "byte")
        spine = Table(many.sum()).of(body, many)
        for _ in range(5):
            self.add(spine, "step")
        for _ in range(3):
            self.add(piece, "byte")
        by = self.add(None)
        # Twice the number of a body, or of a piece and one more.
        self.owner = np.cumsum(by[1:]) - 1
        build = self.build = Table(len(self.owner))
        self.add(build, "byte")
        self.add(build)
        many = self.add(build)
        support = Table(many.sum()).of(build, many)
        self.add(support, "byte")
        for _ in range(6):
            self.add(support)
        assert len(self.columns) == len(self.raw)
        self.tables = [piece, body, point, spine, build, support]
        self.low, self.high, self.reach = reaches(line[:, :2] / 4e6, point.owner[1], n)

    def region(self, rect):
        own = self.whole(self.reach(rect))
        low, high = np.vstack([rect[:2], self.low[own]]).min(0), np.vstack([rect[2:], self.high[own]]).max(0)
        piece = self.whole(self.reach(wider(np.concatenate([low, high]), ROOM)))
        if not piece.any():
            return b""
        body = np.zeros(self.body.count, bool)
        body[self.on[piece & (self.on >= 0)]] = True
        # (their new numbers)
        pieces, bodies = np.cumsum(piece) - 1, np.cumsum(body) - 1
        i, is_piece = self.owner >> 1, (self.owner & 1).astype(bool)
        build = np.where(is_piece, piece[i], body[np.minimum(i, len(body) - 1)])
        new = np.where(is_piece, pieces[i] * 2 + 1, bodies[np.minimum(i, len(body) - 1)] * 2)
        build = np.flatnonzero(build)
        build = build[np.argsort(new[build])]
        on = self.on[piece]
        other = {
            5: np.where(on >= 0, bodies[on] + 1, 0),
            19: np.concatenate([[len(build)], np.diff(new[build], prepend=-1)]),
        }
        keep = {self.piece: np.flatnonzero(piece), self.body: np.flatnonzero(body), self.build: build}
        return self.cut(keep, self.tables, other)

    def whole(self, piece):
        """With all that lies on the same bodies."""
        body = np.zeros(self.body.count + 1, bool)
        body[self.on[piece]] = True
        body[-1] = False
        return piece | body[self.on]


class Tunnels(File):
    def __init__(self, data):
        super().__init__(data, 12)
        n = self.counts
        front, wing, hole, track, point, roof, corner, way, passage, place, over, end = self.tables = [
            Table(k) for k in n
        ]
        rows = dict(
            wingAt=(wing, 4), wingUp=(wing, 2), before=(hole, 2), beforeUp=(hole, 1), tracks=(track, 1), way=(point, 2)
        )
        rows |= dict(
            wayUp=(point, 1), wayLow=(point, 1), roofWays=(way, 1), cornerAt=(corner, 4), cornerFloor=(corner, 1)
        )
        rows |= dict(
            cornerWay=(corner, 1), cornerUp=(corner, 2), cornerBeside=(corner, 2), through=(passage, 1), over=(over, 1)
        )
        rows |= dict(throughAt=(place, 2), throughUp=(place, 1), overAt=(end, 2))
        rows |= {k: (hole, 1) for k in ("kind", "wide", "high", "deep", "earth", "many")}
        from_before = {"lon", "lat", "z", "rooflon", "rooflat", "roofz", "throughAt", "throughUp", "overAt"}
        c = {}
        for k in tunnel_file.NAMES:
            table, per = rows.get(k, (roof if k.startswith("roof") else front, 1))
            c[k] = self.add(table, "step" if k in from_before else "number", per)
        assert len(self.columns) == len(self.raw)
        wing.of(front, c["parts"] & 3)
        hole.of(front, c["parts"] >> 2)
        track.of(hole, c["many"] & 7)
        point.of(hole, c["many"] >> 3)
        corner.of(roof, c["roofMany"] >> 3)
        way.of(roof, c["roofMany"] & 7)
        place.of(passage, c["through"] >> 3)
        end.of(over, c["over"] >> 3)
        self.reach = {}
        for t, x, y in ((front, c["lon"], c["lat"]), (roof, c["rooflon"], c["rooflat"])):
            self.reach[t] = reaches(np.column_stack([x, y]) / 4e6, np.arange(t.count), t.count)[2]
        for t, rows, places in ((passage, place, c["throughAt"]), (over, end, c["overAt"])):
            self.reach[t] = reaches(places / 4e6, rows.owner[1], t.count)[2]

    def region(self, rect):
        keep = {t: np.flatnonzero(reach(wider(rect, ROOM))) for t, reach in self.reach.items()}
        return self.cut(keep, self.tables) if any(len(k) for k in keep.values()) else b""


class Walls(File):
    def __init__(self, data):
        super().__init__(data, 2)
        wall, point = self.tables = [Table(k) for k in self.counts]
        many = self.add(wall) >> 1
        point.of(wall, many)
        places = np.column_stack([self.add(point, "step") for _ in range(6)])[:, :2]
        self.reach = reaches(places / 2e6, point.owner[1], wall.count)[2]

    def region(self, rect):
        keep = np.flatnonzero(self.reach(wider(rect, ROOM)))
        return self.cut({self.tables[0]: keep}, self.tables) if len(keep) else b""


def corner(x, y):
    n = 2**ZOOM
    return x / n * 360 - 180, math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * y / n))))


def main():
    data = [(MAP / f).read_bytes() for f in FILES]
    all_ = [kind(d) for kind, d in zip((Bridges, Tunnels, Walls, Walls), data)]
    head, parts = struct.pack("<I", zlib.crc32(b"".join(data))), b""
    first = 4 + 4 * SIZE[0] * SIZE[1]
    for y in range(FIRST[1], FIRST[1] + SIZE[1]):
        for x in range(FIRST[0], FIRST[0] + SIZE[0]):
            (west, north), (east, south) = corner(x, y), corner(x + 1, y + 1)
            some = [f.region(np.array([west, south, east, north])) for f in all_]
            if any(some):
                parts += b"".join(struct.pack("<I", len(s)) + s for s in some)
            head += struct.pack("<I", first + len(parts))
    (MAP / "works.bin").write_bytes(head + parts)
    print(f"{len(head + parts) / 1e6:.2f} MB, of {sum(map(len, data)) / 1e6:.2f}")


if __name__ == "__main__":
    main()
