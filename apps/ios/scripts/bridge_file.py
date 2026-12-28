"""`bridges.bin`, written and read: "SNBR", the version, the length of what follows once unpacked, and that packed with raw deflate: the numbers of pieces and of bodies, then columns, each with its length before it.

Of the pieces: how many points; kind (+ 16: another goes on at its first end, + 32: at its last, + 64: no map calls it a bridge, + 128: and what goes through below it lies on the land, though the maps have it as a tunnel);
structure (+ 128: a funicular's, whose ends stay as high as they are); width (cm); half of the UUID; body + 1; then of all points longitude and latitude (quarters of a millionth of a degree) and height (cm), each as the step from the one before.
Of the bodies: how many points; structure (+ 16, + 32, + 128 as above); longitude, latitude, height, and how far to the left and to the right (cm).
Of the pieces again: metres (tenths) the slab reaches beyond the width to the left, to the right, and how wide the road is painted on the land where it goes on (0: as the deck).
What holds them (`Build`): how many, and of each the step from the one before of twice the number of a body, or of a piece and one more; + 1: measured, + 2: above the deck; depth of the truss or the beams (tenths); how many supports; and of these the kind
(0 pier, 1 foot of a great arch, 2 pylon; + 16: round), then in tenths of a metre: along the line, from the one before; to its right; how thick along it; how wide across; its turn (2 degrees, against the clock); and how high (`Support`)."""

import collections, math, struct, zlib
import numpy as np

VERSION = 3
PIER, FOOT, PYLON = range(3)
# `at` along the line, `beside` to its right, `long` along and `wide` across it (0: the usual), `turn` in radians against the clock, `high`: of a pylon over the deck, of an arch's foot under it (0: at the land). Metres.
Support = collections.namedtuple(
    "Support", "kind at beside long wide turn high round", defaults=(0.0, 0.0, 0.0, 0.0, 0.0, False)
)
Build = collections.namedtuple("Build", "measured above depth supports", defaults=(False, False, 0.0, ()))


def varints(values):
    out = bytearray()
    for v in values:
        while v > 127:
            out.append(v & 127 | 128)
            v >>= 7
        out.append(v)
    return bytes(out)


def signed(values):
    v = np.asarray(values, dtype=np.int64)
    return varints(((v << 1) ^ (v >> 63)).tolist())


def deltas(lists):
    return signed(np.diff(np.concatenate([[0], *lists]))) if lists else b""


def tenths(v):
    return int(round(v * 10))


def pack(n, m, cols):
    raw = struct.pack("<II", n, m) + b"".join(struct.pack("<I", len(c)) + c for c in cols)
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    return b"SNBR" + struct.pack("<II", VERSION, len(raw)) + c.compress(raw) + c.flush()


def held(margins, painted, builds):
    """The last columns.
    - Parameters margins, painted: of each piece; builds: {("body" | "piece", its number): Build}"""
    byte = lambda values: bytes(min(255, max(0, tenths(v))) for v in values)
    owned = sorted((2 * i + (what == "piece"), b) for (what, i), b in builds.items())
    of, all_ = [b for _, b in owned], [s for _, b in owned for s in b.supports]
    out = [byte(m[0] for m in margins), byte(m[1] for m in margins), byte(painted)]
    out += [
        varints([len(owned), *np.diff([-1] + [o for o, _ in owned]).tolist()]),
        bytes(b.measured | b.above << 1 for b in of),
        varints(tenths(b.depth) for b in of),
        varints(len(b.supports) for b in of),
    ]
    out += [
        bytes(s.kind | s.round << 4 for s in all_),
        varints(d for b in of for d in np.diff([0] + [tenths(s.at) for s in b.supports]).tolist()),
        signed([tenths(s.beside) for s in all_]),
    ]
    out += [
        varints(tenths(s.long) for s in all_),
        varints(tenths(s.wide) for s in all_),
        signed([int(round(math.degrees(s.turn) / 2)) for s in all_]),
        varints(tenths(s.high) for s in all_),
    ]
    return out


def numbers(c):
    b = np.frombuffer(c, np.uint8)
    ends = np.flatnonzero(b < 128)
    starts = np.concatenate([[0], ends[:-1] + 1])
    out = np.zeros(len(ends), np.int64)
    for k in range(int((ends - starts).max(initial=0)) + 1):
        on = starts + k <= ends
        out[on] |= (b[(starts + k)[on]] & 127).astype(np.int64) << (7 * k)
    return out


def unsigned(c):
    return (lambda v: (v >> 1) ^ -(v & 1))(numbers(c))


def columns(data):
    """Version, numbers of pieces and bodies, columns."""
    magic, version, size = data[:4], *struct.unpack("<II", data[4:12])
    raw = zlib.decompress(data[12:], -15)
    assert magic == b"SNBR" and len(raw) == size
    n, m = struct.unpack("<II", raw[:8])
    cols, at = [], 8
    while at < len(raw):
        (k,) = struct.unpack("<I", raw[at : at + 4])
        cols.append(raw[at + 4 : at + 4 + k])
        at += 4 + k
    assert at == len(raw)
    return version, n, m, cols


def read(data):
    """All of it as arrays. (Of a file of version 2, too, to compare with: it says nothing of what holds the bridges.)"""
    version, n, m, cols = columns(data)
    assert (version, len(cols)) in ((2, 16), (3, 30))
    steps = lambda c: np.cumsum(unsigned(c))
    byte = lambda c: np.frombuffer(c, np.uint8)
    counts, way = numbers(cols[0]), byte(cols[1])
    out = dict(
        counts=counts,
        way=way & 15,
        joined=way >> 4 & 3,
        cut=way >> 6 & 1,
        opens=way >> 7,
        structure=byte(cols[2]) & 127,
        climbs=byte(cols[2]) >> 7,
        width=numbers(cols[3]) / 100,
        id=np.frombuffer(cols[4], "<u4"),
        body=numbers(cols[5]) - 1,
        line=np.stack([steps(cols[6]) / 4e6, steps(cols[7]) / 4e6, steps(cols[8]) / 100], axis=1),
        bodies=numbers(cols[9]),
        body_structure=byte(cols[10]) & 15,
        body_climbs=byte(cols[10]) >> 7,
        spine=np.stack(
            [
                steps(cols[11]) / 4e6,
                steps(cols[12]) / 4e6,
                steps(cols[13]) / 100,
                steps(cols[14]) / 100,
                steps(cols[15]) / 100,
            ],
            axis=1,
        ),
    )
    assert (
        len(way) == len(out["structure"]) == len(out["width"]) == len(out["id"]) == len(out["body"]) == n
        and len(out["bodies"]) == m
    )
    assert not (byte(cols[10]) & 64).any()
    assert counts.sum() == len(out["line"]) and out["bodies"].sum() == len(out["spine"]) and out["body"].max() < m
    out["first"], out["builds"] = np.concatenate([[0], np.cumsum(counts)]), {}
    out["body_first"] = np.concatenate([[0], np.cumsum(out["bodies"])]).astype(int)
    if version == 2:
        return out | dict(margins=np.full((n, 2), 0.4), painted=np.zeros(n))
    out |= dict(margins=np.stack([byte(cols[16]), byte(cols[17])], 1) / 10, painted=byte(cols[18]) / 10)
    count, *by = numbers(cols[19]).tolist()
    owner, flags, depth, many = np.cumsum(by) - 1, byte(cols[20]), numbers(cols[21]) / 10, numbers(cols[22])
    kinds, along = byte(cols[23]), numbers(cols[24])
    beside, long, wide, turn, high = (
        f(c) for f, c in zip((unsigned, numbers, numbers, unsigned, numbers), cols[25:30])
    )
    assert (
        len(by) == len(flags) == len(depth) == len(many) == count
        and all(len(c) == many.sum() for c in (kinds, along, beside, long, wide, turn, high))
        and (np.array(by) > 0).all()
        and (flags < 4).all()
        and (kinds & 0b11101100 == 0).all()
    )
    k = 0
    for o, f, d, c in zip(owner.tolist(), flags.tolist(), depth.tolist(), many.tolist()):
        s = [
            Support(
                int(kinds[i]) & 3,
                a / 10,
                beside[i] / 10,
                long[i] / 10,
                wide[i] / 10,
                math.radians(2 * int(turn[i])),
                high[i] / 10,
                bool(kinds[i] & 16),
            )
            for i, a in zip(range(k, k + c), np.cumsum(along[k : k + c]).tolist())
        ]
        out["builds"]["piece" if o & 1 else "body", o >> 1] = Build(bool(f & 1), bool(f & 2), d, tuple(s))
        k += c
    assert all(i < (n if what == "piece" else m) for what, i in out["builds"])
    return out
