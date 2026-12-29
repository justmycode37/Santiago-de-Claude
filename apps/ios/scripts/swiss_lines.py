"""The lines of swisstopo's swissTLM3D (railways, roads, waters) as the survey has them, each point with its height, for the scripts that make and check the bridges.

The shapefiles are one archive of 3.6 GB: only the members needed are read, by ranges and as they come, and only what is near a crossing is kept in the cache folder (some 150 MB)."""

import io, pathlib, struct, urllib.request, zipfile
import numpy as np

EDITION = "swisstlm3d_2026-02"
ARCHIVE = f"https://data.geo.admin.ch/ch.swisstopo.swisstlm3d/{EDITION}/{EDITION}_2056_5728.shp.zip"
AGENT = {"User-Agent": "MapClient/1.0"}
# The members, and of each what is kept beside its lines: columns with few different words, and those of a number.
MEMBERS = {
    "rail": (
        "TLM_EISENBAHN",
        ("OBJEKTART", "KUNSTBAUTE", "VERKEHRSMI", "AUF_STRASS", "AUSSER_BET", "STANDSEILB", "MUSEUMSBAH"),
        ("STUFE", "ANZAHL_SPU"),
    ),
    "road": ("TLM_STRASSE", ("OBJEKTART", "KUNSTBAUTE", "RICHTUNGSG"), ("STUFE",)),
    "water": ("TLM_FLIESSGEWAESSER", ("OBJEKTART", "VERLAUF"), ("STUFE",)),
}
# Metres of the squares by which roads and waters are kept: those with a railway, a structure or something not at the ground's level in them or beside them, and those where a road or a path goes over a water more than `OVER` metres below it
# (a lane's bridge over a brook, which the survey marks as nothing).
CELL, OVER = 64, 2.0


def file(cache, name):
    return pathlib.Path(cache) / f"{EDITION}-{name}{'' if name == 'rail' else '-2'}.npz"


class Remote(io.RawIOBase):
    """A file on the web, read by ranges."""

    AT_ONCE = 8 << 20

    def __init__(self, url):
        self.url, self.at, self.kept = url, 0, (0, b"")
        with urllib.request.urlopen(urllib.request.Request(url, method="HEAD", headers=AGENT), timeout=60) as r:
            self.size = int(r.headers["Content-Length"])

    def seekable(self):
        return True

    def readable(self):
        return True

    def tell(self):
        return self.at

    def seek(self, to, whence=0):
        self.at = to + (0, self.at, self.size)[whence]
        return self.at

    def _get(self, a, b):
        for again in (3, 2, 1, 0):
            try:
                with urllib.request.urlopen(
                    urllib.request.Request(self.url, headers={**AGENT, "Range": f"bytes={a}-{b - 1}"}), timeout=120
                ) as r:
                    if r.status == 206 and len(d := r.read()) == b - a:
                        return d
            except OSError:
                if not again:
                    raise
        raise OSError(f"no answer for {self.url} from {a} to {b}")

    def readinto(self, out):
        n = min(len(out), self.size - self.at)
        if n <= 0:
            return 0
        a, d = self.kept
        if not a <= self.at < a + len(d):
            a, d = self.kept = self.at, self._get(self.at, min(self.size, self.at + self.AT_ONCE))
        n = min(n, a + len(d) - self.at)
        out[:n] = d[self.at - a : self.at - a + n]
        self.at += n
        return n


def _table(f, words, numbers):
    """The columns of a .dbf: the first eight digits of the UUID, the words as indices into their list, numbers."""
    head = f.read(32)
    count, start, long = struct.unpack("<IHH", head[4:12])
    fields, at = {}, 1
    d = f.read(start - 32)
    for i in range(0, len(d) - 1, 32):
        fields[d[i : i + 11].split(b"\0")[0].decode()] = at, d[i + 16]
        at += d[i + 16]
    out = (
        {"id": np.zeros(count, np.uint32)}
        | {k: np.zeros(count, np.uint8) for k in words}
        | {k: np.zeros(count, np.int8) for k in numbers}
    )
    known, n = {k: {} for k in words}, 0
    while n < count:
        rows = np.frombuffer(f.read(min(1 << 16, count - n) * long), np.uint8).reshape(-1, long)
        cut = lambda k, more=0, w=None: np.ascontiguousarray(
            rows[:, fields[k][0] + more : fields[k][0] + (w or fields[k][1])]
        ).view(f"S{(w or fields[k][1]) - more}")[:, 0]
        out["id"][n : n + len(rows)] = [int(v, 16) for v in cut("UUID", 1, 9)]
        for k in words:
            each, back = np.unique(cut(k), return_inverse=True)
            out[k][n : n + len(rows)] = np.array(
                [known[k].setdefault(v.strip().decode("latin1"), len(known[k])) for v in each]
            )[back.ravel()]
        for k in numbers:
            out[k][n : n + len(rows)] = [
                int(v) if v.strip().lstrip(b"-").isdigit() else 0 for v in cut(k)
            ]  # ("k_W": not known)
        n += len(rows)
    return out | {f"{k} words": np.array(list(known[k])) for k in words}


def _shapes(f):
    """The lines of a .shp (with heights): how many points each has, and all points in centimetres (east, north, height)."""
    f.read(100)
    counts, xy, zs, kept, at = [], [], [], b"", 0
    while True:
        more = f.read(4 << 20)
        kept, at = kept[at:] + more, 0
        flat, high = [], []
        while at + 8 <= len(kept):
            size = 2 * struct.unpack_from(">I", kept, at + 4)[0]
            if at + 8 + size > len(kept):
                break
            (kind,) = struct.unpack_from("<I", kept, at + 8)
            if kind == 0:
                counts.append(0)
            else:
                parts, points = struct.unpack_from("<II", kept, at + 44)
                a = at + 52 + 4 * parts
                # (the survey's lines are of one part each)
                counts.append(points)
                flat.append(kept[a : a + 16 * points])
                high.append(kept[a + 16 * points + 16 : a + 24 * points + 16])
            at += 8 + size
        if flat:
            xy.append(np.rint(np.frombuffer(b"".join(flat), "<f8").reshape(-1, 2) * 100).astype(np.int32))
            zs.append(np.rint(np.frombuffer(b"".join(high), "<f8") * 100).astype(np.int32))
        if not more:
            break
    return np.array(counts), np.column_stack([np.concatenate(xy), np.concatenate(zs)])


def _cells(points):
    c = points[:, :2] // (CELL * 100)
    return c[:, 0].astype(np.int64) << 32 | c[:, 1].astype(np.int64)


def _around(cells):
    return np.unique(np.concatenate([cells + (i << 32) + j for i in (-1, 0, 1) for j in (-1, 0, 1)]))


def _lifted(t):
    """Which are a structure, or not at the ground's level."""
    built = t["KUNSTBAUTE words"][t["KUNSTBAUTE"]] != "Keine" if "KUNSTBAUTE" in t else np.zeros(len(t["id"]), bool)
    return built | (t["STUFE"] != 0)


def _member(name, end):
    member, words, numbers = MEMBERS[name]
    z = zipfile.ZipFile(io.BufferedReader(Remote(ARCHIVE), 1 << 20))
    with z.open(next(i for i in z.infolist() if i.filename.endswith(f"swissTLM3D_{member}.{end}"))) as f:
        return _table(f, words, numbers) if end == "dbf" else _shapes(f)


def _some(t, counts, points, keep):
    of = np.repeat(np.arange(len(counts)), counts)
    return {k: v[keep] if len(v) == len(counts) and not k.endswith(" words") else v for k, v in t.items()} | {
        "counts": counts[keep],
        "points": points[keep[of]],
    }


def _whole(cache, name):
    """A member with all its lines: how each is, how many points it has, and the points. (What was read stays in the cache folder until `fetch` is through.)"""
    kept = pathlib.Path(cache) / f"{EDITION}-{name}-all.npz"
    if not kept.exists():
        t, (counts, points) = _member(name, "dbf"), _member(name, "shp")
        if len(t["id"]) != len(counts):
            raise ValueError(f"{name}: {len(t['id'])} rows and {len(counts)} lines")
        np.savez(kept, **t, counts=counts, points=points)
        print(f"{name}: read, {len(counts)} lines", flush=True)
    with np.load(kept) as f:
        t = {k: f[k] for k in f.files}
    return t, t.pop("counts"), t.pop("points")


def fetch(cache):
    """Loads what is not in the cache folder yet, one after the other: all roads are some 400 MB, and nothing else as large is in memory beside them."""
    if all(file(cache, n).exists() for n in MEMBERS):
        return

    def save(n, whole, keep):
        np.savez_compressed(file(cache, n), **_some(*whole, keep))
        print(f"{n}: {keep.sum()} of {len(keep)} lines kept, {file(cache, n).stat().st_size / 1e6:.0f} MB", flush=True)

    if not file(cache, "rail").exists():
        rail = _whole(cache, "rail")
        save("rail", rail, np.ones(len(rail[1]), bool))
    water, road = _whole(cache, "water"), _whole(cache, "road")
    up = _lifted(road[0])
    near = [
        np.unique(_cells(np.load(file(cache, "rail"))["points"])),
        np.unique(_cells(road[2][np.repeat(up, road[1])])),
        _over_water(road, water),
    ]
    near = _around(np.unique(np.concatenate(near)))
    for n, whole in (("road", road), ("water", water)):
        keep = np.zeros(len(whole[1]), bool)
        keep[np.repeat(np.arange(len(keep)), whole[1])[np.isin(_cells(whole[2]), near)]] = True
        save(n, whole, keep | up if n == "road" else keep)
    for n in MEMBERS:
        (pathlib.Path(cache) / f"{EDITION}-{n}-all.npz").unlink(missing_ok=True)


def _over_water(road, water, at_once=60_000):
    """The squares in which a road or a path crosses an open water that is more than `OVER` metres below it. (From west to east, some roads at a time with the waters there.)"""

    def lines(t, counts, points):
        out = Lines.__new__(Lines)
        out.t, out.points, out.first = t | {"counts": counts}, points, np.concatenate([[0], np.cumsum(counts)])
        some = np.flatnonzero(counts > 1)
        return (
            out,
            some,
            np.minimum.reduceat(points[:, 0], out.first[some]),
            np.maximum.reduceat(points[:, 0], out.first[some]),
        )

    (r, roads, west, _), (w, waters, low, high) = lines(*road), lines(*water)
    open_, found = ~np.char.startswith(w.word("VERLAUF").astype(str), "Unterirdisch")[waters], []
    order = np.argsort(west)
    for k in range(0, len(order), at_once):
        some = np.sort(roads[order[k : k + at_once]])
        a, b, on = r.pieces(some, 1600)
        i = open_ & (high > a[:, 0].min() - 2000) & (low < max(a[:, 0].max(), b[:, 0].max()) + 2000)
        if not i.any():
            continue
        c, d, of = w.pieces(waters[i], 1600)
        near = np.isin(_cells((a + b) / 2), _around(np.unique(_cells((c + d) / 2))))
        if not near.any():
            continue
        x = crossings((a[near] / 100, b[near] / 100, on[near]), (c / 100, d / 100, of))
        found.append(_cells(x[x[:, 4] - x[:, 5] > OVER, 2:4] * 100))
    found = np.unique(np.concatenate(found))
    print(f"a road or a path goes over an open water in {len(found)} squares", flush=True)
    return found


class Lines:
    """One kind of them: `x[i]` is a line's points (east, north, height in metres), `x.word(k)` a column's words, `x.t` the columns themselves. `fetch` first."""

    def __init__(self, cache, name):
        with np.load(file(cache, name)) as f:
            self.t = {k: f[k] for k in f.files}
        self.points = self.t.pop("points") / 100
        self.first = np.concatenate([[0], np.cumsum(self.t["counts"])])

    def __len__(self):
        return len(self.first) - 1

    def __getitem__(self, i):
        return self.points[self.first[i] : self.first[i + 1]]

    def change(self, new):
        """Other points for some of the lines: {line: points}."""
        if not new:
            return
        each = [new.get(i) for i in range(len(self))]
        self.t["counts"] = np.array([len(self[i]) if q is None else len(q) for i, q in enumerate(each)])
        self.points = np.concatenate([self[i] if q is None else q for i, q in enumerate(each)])
        self.first = np.concatenate([[0], np.cumsum(self.t["counts"])])

    def word(self, k):
        return self.t[f"{k} words"][self.t[k]]

    def pieces(self, some, most=16.0):
        """The segments of these lines, none longer than `most` metres: both ends (east, north, height), and the line of each."""
        some = np.asarray(some, int)
        n = self.t["counts"][some]
        at = np.repeat(self.first[some] - np.concatenate([[0], np.cumsum(n)[:-1]]), n) + np.arange(n.sum())
        of = np.repeat(some, n)
        same = np.flatnonzero(of[1:] == of[:-1])
        a, b, of = self.points[at[same]], self.points[at[same + 1]], of[same]
        k = np.maximum(1, np.ceil(np.hypot(*(b - a)[:, :2].T) / most)).astype(int)
        i = np.repeat(np.arange(len(k)), k)
        j = np.arange(len(i)) - np.repeat(np.concatenate([[0], np.cumsum(k)[:-1]]), k)
        d = (b - a)[i] / k[i][:, None]
        return a[i] + d * j[:, None], a[i] + d * (j[:, None] + 1), of[i]


def crossings(one, other, most=16.0):
    """Where segments (`Lines.pieces`) of two kinds cross, but not where they meet: line of the one, line of the other, place, height of each there, and the sine of the angle between them."""
    from scipy.spatial import cKDTree

    (a, b, i), (c, d, j) = one, other
    out, tree = [], cKDTree((c + d)[:, :2] / 2)
    for k in range(0, len(a), 100_000):
        near = tree.query_ball_point((a + b)[k : k + 100_000, :2] / 2, most, workers=4)
        n = np.fromiter(map(len, near), int, len(near))
        if not n.sum():
            continue
        x, y = np.repeat(np.arange(len(near)) + k, n), np.concatenate(near).astype(int)
        u, v, w = (b - a)[x], (d - c)[y], (c[y] - a[x])
        over = u[:, 0] * v[:, 1] - u[:, 1] * v[:, 0]
        with np.errstate(divide="ignore", invalid="ignore"):
            s, t = (w[:, 0] * v[:, 1] - w[:, 1] * v[:, 0]) / over, (w[:, 0] * u[:, 1] - w[:, 1] * u[:, 0]) / over
        ok = (s >= 0) & (s < 1) & (t >= 0) & (t < 1)
        x, y, s, t = x[ok], y[ok], s[ok, None], t[ok, None]
        p, q = a[x] + (b - a)[x] * s, c[y] + (d - c)[y] * t
        out.append(
            np.column_stack(
                [
                    i[x],
                    j[y],
                    p,
                    q[:, 2],
                    np.abs(over[ok]) / np.maximum(1e-9, np.hypot(*(b - a)[x, :2].T) * np.hypot(*(d - c)[y, :2].T)),
                ]
            )
        )
    return np.concatenate(out) if out else np.zeros((0, 7))


if __name__ == "__main__":
    import sys

    fetch(sys.argv[1])
