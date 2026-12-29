"""`tunnels.bin` as `make-tunnels.py` writes it: its columns, how to read it, and what the app's reader (`TunnelFile`) refuses. One bad number there means no tunnels at all, so nothing it refuses is written."""

import struct, zlib
import numpy as np

VERSION = 6
NAMES = [
    "lon",
    "lat",
    "z",
    "turn",
    "top",
    "left",
    "leftUp",
    "right",
    "rightUp",
    "fill",
    "parts",
    "wingAt",
    "wingUp",
    "kind",
    "wide",
    "high",
    "deep",
    "earth",
    "many",
    "before",
    "beforeUp",
    "tracks",
    "way",
    "wayUp",
    "wayLow",
    "rooflon",
    "rooflat",
    "roofz",
    "roofKind",
    "roofHigh",
    "roofMany",
    "roofWays",
    "cornerAt",
    "cornerFloor",
    "cornerWay",
    "cornerUp",
    "cornerBeside",
    "through",
    "throughAt",
    "throughUp",
    "over",
    "overAt",
]
# Those with a sign.
SIGNED = {
    "rooflon",
    "rooflat",
    "roofz",
    "roofWays",
    "cornerAt",
    "cornerFloor",
    "throughAt",
    "throughUp",
    "overAt",
    "lon",
    "lat",
    "z",
    "wingAt",
    "wingUp",
    "before",
    "beforeUp",
    "tracks",
    "way",
    "wayUp",
}
# Quarters of a millionth of a degree and centimetres: the country.
WEST, EAST, SOUTH, NORTH, LOW, HIGH = 23_000_000, 43_000_000, 182_000_000, 192_000_000, 10_000, 470_000


def read(data):
    """The columns by their name, and the numbers of fronts, wings, holes, tracks, points, galleries, their corners and more ways, passages and their places, upper ways and theirs."""
    raw = zlib.decompress(data[12:], -15)
    if data[:4] != b"SNTN" or struct.unpack("<II", data[4:12]) != (VERSION, len(raw)):
        raise ValueError("another version")
    n, at, col = struct.unpack("<12I", raw[:48]), 48, {}
    for k in NAMES:
        (size,) = struct.unpack("<I", raw[at : at + 4])
        b = np.frombuffer(raw[at + 4 : at + 4 + size], np.uint8)
        at += 4 + size
        ends = np.flatnonzero(b < 128)
        starts = np.concatenate([[0], ends[:-1] + 1])
        v = np.zeros(len(ends), np.int64)
        for i in range(int((ends - starts).max(initial=0)) + 1):
            on = starts + i <= ends
            v[on] |= (b[starts[on] + i] & 127).astype(np.int64) << 7 * i
        col[k] = v >> 1 ^ -(v & 1) if k in SIGNED else v
    if at != len(raw):
        raise ValueError("more than its columns")
    for k in ("lon", "lat", "z", "rooflon", "rooflat", "roofz"):
        col[k] = np.cumsum(col[k])
    return col, n


def summed(steps, many):
    """Places that are written as the step from the one before, anew for each of the groups of so many."""
    all_ = np.cumsum(steps, 0)
    first = np.concatenate([[0], np.cumsum(many)[:-1]]).astype(int)
    return all_ - np.repeat(all_[first] - steps[first], many, 0) if len(many) else all_


def refused(c, n):
    """What the app's reader would not take, all of it: what it is, the front (or None), and the value. Its limits are here a little closer than there, never wider."""
    fronts, wings, holes, tracks, points, roofs, corners, ways, passages, places, overs, ends = n
    out = []

    def limits(name, v, low, high, front=None):
        v = np.asarray(v, float).ravel()
        for i in np.flatnonzero(~((v >= low) & (v <= high))):
            out.append((name + " beyond the app's limits", int(front[i]) if front is not None else None, float(v[i])))

    for k, many in {
        "lon": fronts,
        "lat": fronts,
        "z": fronts,
        "turn": fronts,
        "top": fronts,
        "left": fronts,
        "leftUp": fronts,
        "right": fronts,
        "rightUp": fronts,
        "fill": fronts,
        "parts": fronts,
        "wingAt": wings * 4,
        "wingUp": wings * 2,
        "kind": holes,
        "wide": holes,
        "high": holes,
        "deep": holes,
        "earth": holes,
        "many": holes,
        "before": holes * 2,
        "beforeUp": holes,
        "tracks": tracks,
        "way": points * 2,
        "wayUp": points,
        "wayLow": points,
        "rooflon": roofs,
        "rooflat": roofs,
        "roofz": roofs,
        "roofKind": roofs,
        "roofHigh": roofs,
        "roofMany": roofs,
        "roofWays": ways,
        "cornerAt": corners * 4,
        "cornerFloor": corners,
        "cornerWay": corners,
        "cornerUp": corners * 2,
        "cornerBeside": corners * 2,
        "through": passages,
        "throughAt": places * 2,
        "throughUp": places,
        "over": overs,
        "overAt": ends * 2,
    }.items():
        if len(c[k]) != many:
            out.append((f"{len(c[k])} numbers in {k} instead of", None, many))
    sums = [
        ("wings", (c["parts"] & 3).sum(), wings),
        ("openings", (c["parts"] >> 2).sum(), holes),
        ("tracks", (c["many"] & 7).sum(), tracks),
        ("points", (c["many"] >> 3).sum(), points),
        ("corners", (c["roofMany"] >> 3).sum(), corners),
        ("ways", (c["roofMany"] & 7).sum(), ways),
        ("places", (c["through"] >> 3).sum(), places),
        ("ends of upper ways", (c["over"] >> 3).sum(), ends),
    ]
    out += [(f"{int(a)} {name} instead of", None, b) for name, a, b in sums if a != b]
    if out:
        return out
    if not 0 < fronts or max(n) >= 1 << 20:
        return [("how many there are", None, max(n))]

    def country(name, x, y, z=None):
        limits(name + "'s longitude", x, WEST, EAST)
        limits(name + "'s latitude", y, SOUTH, NORTH)
        if z is not None:
            limits(name + "'s height", z, LOW, HIGH)

    # The fronts and their walls.
    all_, near = np.arange(fronts), 279.0
    country("a front", c["lon"], c["lat"], c["z"])
    limits("direction", c["turn"], 0, 35_999, all_)
    limits("filling", c["fill"], 0, 399, all_)
    limits("openings of one front", c["parts"] >> 2, 1, 1 << 20, all_)
    for k in ("top", "leftUp", "rightUp"):
        limits(k, c[k], 50, 2500, all_)
    for k in ("left", "right"):
        limits(k, c[k], 100, 6000, all_)
    of = np.repeat(all_, c["parts"] & 3)
    w = np.column_stack([c["wingAt"].reshape(-1, 4), c["wingUp"].reshape(-1, 2)]) / 100
    limits("a wall's end", np.abs(w).max(1, initial=0), 0, near, of)
    limits("a wall's length", np.hypot(w[:, 2] - w[:, 0], w[:, 3] - w[:, 1]), 0.11, 60, of)
    # The openings and what goes in.
    of, many = np.repeat(all_, c["parts"] >> 2), c["many"] >> 3
    limits("what goes in", c["kind"] & 7, 0, 5, of)
    limits("the word of an opening", c["kind"], 0, 255, of)
    limits("width", c["wide"], 100, 3000, of)
    limits("height", c["high"], 150, 1500, of)
    limits("depth", c["deep"], 5, 2400, of)
    limits("earth", c["earth"], 0, 400, of)
    limits("points of a floor", many, 2, 1 << 20, of)
    limits("track", c["tracks"], -1499, 1499)
    limits(
        "the place before",
        np.abs(np.column_stack([c["before"].reshape(-1, 2), c["beforeUp"]])).max(1) / 100,
        0,
        near,
        of,
    )
    step = np.column_stack([c["way"].reshape(-1, 2), c["wayUp"]]) / 100
    limits("a point of a floor", np.abs(summed(step, many)).max(1), 0, near, np.repeat(of, many))
    turns(limits, "a floor", step[:, :2], many, 0.03, of)
    limits("a ceiling", np.repeat(c["high"], many) - c["wayLow"], 140, 1500, np.repeat(of, many))
    # The galleries.
    kind, many = c["roofKind"], c["roofMany"] >> 3
    country("a gallery", c["rooflon"], c["rooflat"], c["roofz"])
    limits("what goes through a gallery", kind & 7, 0, 5)
    limits("a gallery's word", kind, 0, 511)
    limits("a gallery's open side", kind >> 3 & 3, 1, 3)
    limits("a gallery's first end", kind >> 5 & 3, 0, 2)
    limits("a gallery's last end", kind >> 7, 0, 2)
    limits("a gallery's ceiling", c["roofHigh"], 200, 1200)
    limits("a gallery's corners", many, 2, 1 << 20)
    limits("a gallery's ways", c["roofWays"], -1999, 1999)
    limits("a gallery's roof", c["cornerUp"], 200, 4000)
    limits("a way beside a gallery", c["cornerBeside"], 0, 255)
    if len(many) and many.min() > 0:
        q, floor = summed(c["cornerAt"].reshape(-1, 4) / 100, many), summed(c["cornerFloor"][:, None] / 100, many)[:, 0]
        across = q[:, 2:] - q[:, :2]
        wide, middle = np.hypot(*across.T), (q[:, :2] + q[:, 2:]) / 2
        limits("a gallery's corner", np.abs(q).max(1), 0, near)
        limits("a gallery's floor", floor, -99, 99)
        limits("a gallery's width", wide, 2, 45)
        limits("a gallery's way", wide - c["cornerWay"] / 100, 0.01, 45)
        inner = np.ones(len(q), bool)
        inner[np.concatenate([[0], np.cumsum(many)[:-1]])] = False
        i = np.flatnonzero(inner)
        go = middle[i] - middle[i - 1]
        long = np.hypot(*go.T)
        limits("a gallery's step", long, 0.06, near)
        # (its edges go on, too, and it is no slit: what is built of it needs a direction everywhere)
        for name, e in (("left", q[:, :2]), ("right", q[:, 2:])):
            limits(f"a gallery's step on the {name}", np.hypot(*(e[i] - e[i - 1]).T), 0.007, near)
        limits(
            "how a gallery's corner lies to the one before",
            (across[i] * across[i - 1]).sum(1) / np.maximum(1e-9, wide[i] * wide[i - 1]),
            0.02,
            1.01,
        )
        for k in (i, i - 1):
            limits(
                "how straight a gallery goes across",
                np.abs(go[:, 0] * across[k, 1] - go[:, 1] * across[k, 0]) / np.maximum(1e-9, long * wide[k]),
                0.25,
                1.01,
            )
        turns(limits, "a gallery", np.where(inner[:, None], middle - np.roll(middle, 1, 0), 0), many, 0.06)
    # Who goes through, and who goes over it.
    q = np.cumsum(np.column_stack([c["throughAt"].reshape(-1, 2), c["throughUp"]]), 0)
    country("a passage", *q.T)
    limits("what goes through", c["through"] & 7, 2, 4)
    limits("places of a passage", c["through"] >> 3, 2, 1 << 20)
    country("an upper way", *np.cumsum(c["overAt"].reshape(-1, 2), 0).T)
    limits("what goes over", c["over"] & 7, 0, 5)
    limits("places of an upper way", c["over"] >> 3, 2, 1 << 20)
    return out


def turns(limits, name, steps, many, least, of=None):
    """No line stands still or doubles back. (`steps`: the first of each group is where it begins.)"""
    group, run = np.repeat(np.arange(len(many)), many), np.hypot(*steps.T)
    inner = np.concatenate([[False], group[1:] == group[:-1]])
    limits(f"a step of {name}", run[inner], least, 1e9, None if of is None else of[group[inner]])
    i = np.flatnonzero(inner[1:] & inner[:-1]) + 1
    limits(
        f"how straight {name} goes on",
        (steps[i] * steps[i - 1]).sum(1) / np.maximum(1e-9, run[i] * run[i - 1]),
        0.05,
        1.01,
        None if of is None else of[group[i]],
    )
