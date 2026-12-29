#!/usr/bin/env python3
"""Writes `Resources/Data/Map/bridge-mouths.txt`: where a way goes into a covered bridge and out of it (`BridgeMouths.swift`).

swissBUILDINGS3D has a covered bridge ("Bruecke gedeckt") as a closed box: its road ends at a wall. Here every road, path and railway of swissTLM3D is followed through the walls of those houses. Where one goes through there is an opening:
  - its place, its direction and its edges are the wall's own, from the house's triangles; its floor is the way's height there;
  - it is as wide as the way (the room between the walls, where `bridges.bin` has the piece), at most the wall less 0.3 m to each side;
  - its top is the usual clear height of such a way (that is not measured: `usual` in the table this prints), or 0.4 m under the wall's own top where that is lower. A gable is followed where the wall under it is too low for a level top;
  - where the way runs straight on to an opening at the other end the distance to that is written, too: one sees through.
The same for the few ordinary houses in `ALSO`. Left out: houses a landmark stands for, what goes on in a tunnel or lies at a tunnel's front (`tunnels.bin`), ways along a wall, and what `CLOSED` says.

Usage: python apps/ios/scripts/make-bridge-mouths.py [cache folder] [--table file]      (with the Python of `landmarks/`; a minute, or some more when the houses have to be fetched)
"""

import argparse, collections, inspect, json, math, pathlib, sys, time, urllib.error
from concurrent.futures import ThreadPoolExecutor
import numpy as np

HERE = pathlib.Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE / "landmarks")]
import bridge_file, bridge_sources, fetch, swiss_lines, tunnel_file
from kit import frame as fr
from swiss_land import degrees, metres

DATA = HERE.parent / "Santiago/Resources/Data/Map"
MARKS = HERE.parent / "Santiago/Resources/Landmarks/landmarks.json"
OUT = DATA / "bridge-mouths.txt"
COVERED = ("Bruecke gedeckt", "Brücke gedeckt")
# Metres: what stays of the wall at each side and over the opening; the least an opening is wide and high; and how far in front of a tunnel's front the tunnels' own part has the say.
SIDE, OVER, LEAST, FRONT = 0.3, 0.4, (0.7, 1.7), 8.0
# A path's line says 1 m where two people pass each other: an opening for it is so wide, if the wall is. And a house thinner than this is no house: a wall that is drawn from both sides.
WALK, THIN = 2.0, 1.5
# Where so little is left over a way that an opening would be lower than this, less of the wall stays over it.
LOW = 2.0
# Metres a way is wide that is no piece of ours, by the survey's class; and the usual clear height: people, cars and carts, a motorway, trains.
WIDE = {
    "1m Weg": 1.2,
    "2m Weg": 2.0,
    "1m Wegfragment": 1.2,
    "2m Wegfragment": 2.0,
    "3m Strasse": 3.0,
    "4m Strasse": 4.2,
    "6m Strasse": 6.2,
    "8m Strasse": 8.2,
    "10m Strasse": 10.2,
    "Autobahn": 10.5,
    "Autostrasse": 9.0,
    "Ausfahrt": 5.5,
    "Einfahrt": 5.5,
    "Normalspur": 4.0,
    "Schmalspur": 3.4,
    "Schmalspur mit Normalspur": 4.0,
}
CLEAR = {"path": 2.6, "road": 4.2, "motorway": 4.8, "rail": 5.2}
# Bridges, by the first eight digits of their house, whose end is closed today, and why.
CLOSED = {}
# Ordinary houses that a way on one of our decks goes into, and where (latitude, longitude). Found by a count of what stands on our decks, in 16 cities and in a sample of the rest; the others of it have no wall across the way. Not the Marzilibahn's upper station in Bern (A68A6228): the cableway's own station stands before that wall and hides it.
ALSO = {
    "CBFAB08D": (46.94846, 7.45700),  # Bern: the roof over stairs from the street down to the gardens
    "6510AB29": (46.52015, 6.63135),  # Lausanne: a lane through a house beside the Grand Pont
}


def usual(kind):
    if "Weg" in kind:
        return CLEAR["path"]
    if "spur" in kind:
        return CLEAR["rail"]
    return CLEAR["motorway"] if kind in ("Autobahn", "Autostrasse") else CLEAR["road"]


def tile(url):
    """The houses of a tile: (id, whether it is a covered bridge, triangles in Earth-centred metres)."""
    for again in range(5):
        try:
            parts, batch = fetch.b3dm(fetch.get(url))
            break
        except urllib.error.HTTPError as e:
            if e.code in (403, 404):
                return []
            if again == 4:
                raise
        time.sleep(2**again)
    out = []
    for p, t, b in parts:
        of = b[t[:, 0]]
        kind = batch.get("OBJEKTART", [])
        out += [
            (str(batch["gml:id"][i]), str(kind[i]) in COVERED, p[t[of == i]]) for i in np.unique(of) if i < len(kind)
        ]
    return out


def houses(cache, lines):
    """All covered bridges: {id: triangles in Earth-centred metres}. Some are filed as an ordinary house (the old bridge of Olten): so also each house that has most of a covered bridge's line in it."""
    p = np.concatenate(
        [
            np.column_stack([np.linspace(a[c], b[c], max(2, int(math.hypot(*(b - a)[:2]) / 20) + 2)) for c in (0, 1)])
            for l in lines
            for a, b in zip(l, l[1:])
        ]
    )
    lon, lat = map(np.radians, degrees(p[:, 0], p[:, 1]))
    tiles = sorted(
        {
            f"{base}{level}/{x + i}/{y + j}.b3dm"
            for _, base, (w, s, e, n, *_), level in fetch.datasets()
            for x, y in zip(
                ((lon - w) / (e - w) * 2**level).astype(int).tolist(),
                ((lat - s) / (n - s) * 2**level).astype(int).tolist(),
            )
            for i in (-1, 0, 1)
            for j in (-1, 0, 1)
        }
    )

    spots = np.radians(np.column_stack(degrees(p[:, 0], p[:, 1])))

    def holds(t):
        """Whether one of the lines runs in this house for the most part."""
        x, y, z = t.reshape(-1, 3).mean(0)
        lo, la = math.atan2(y, x), math.atan2(z, math.hypot(x, y) * (1 - fr.E2))
        long = math.dist(t.reshape(-1, 3).min(0), t.reshape(-1, 3).max(0))
        if not (np.hypot((spots[:, 0] - lo) * math.cos(la), spots[:, 1] - la) * 6.37e6 < long).any():
            return False
        F = fr.Frame(math.degrees(lo), math.degrees(la))
        q = F.from_ecef(t.reshape(-1, 3)).reshape(-1, 3, 3)
        low, high = q.min((0, 1)), q.max((0, 1))
        for l in lines:
            m = np.column_stack([*F.from_lonlat(*degrees(l[:, 0], l[:, 1])), l[:, 2]])
            if (m[:, :2].max(0) < low[:2]).any() or (m[:, :2].min(0) > high[:2]).any():
                continue
            r = np.r_[0, np.cumsum(np.hypot(*np.diff(m[:, :2], axis=0).T))]
            at = np.column_stack([np.interp(np.linspace(0, r[-1], 12)[1:-1], r, m[:, c]) for c in range(3)])
            if sum(inside(q, a[:2], a[2] + 1.0) for a in at) >= 6:
                return True
        return False

    def make():
        found = collections.defaultdict(list)
        with ThreadPoolExecutor(6) as pool:
            for some in pool.map(tile, tiles):
                for i, is_one, t in some:
                    found[i, is_one].append(t)
        found = {k: np.concatenate(t) for k, t in found.items()}
        return {i: t for (i, is_one), t in found.items() if is_one or holds(t)}

    return bridge_sources.kept(pathlib.Path(cache) / "covered-houses.pickle", (tiles, inspect.getsource(houses)), make)


def also(cache):
    """The houses of `ALSO`, as `houses` has them."""

    def make():
        urls = {
            f"{base}{level}/{int((lon - w) / (e - w) * 2**level) + i}/{int((lat - s) / (n - s) * 2**level) + j}.b3dm"
            for _, base, (w, s, e, n, *_), level in fetch.datasets()
            for lat, lon in np.radians(list(ALSO.values()))
            for i in (-1, 0, 1)
            for j in (-1, 0, 1)
        }
        found = collections.defaultdict(list)
        with ThreadPoolExecutor(6) as pool:
            for some in pool.map(tile, sorted(urls)):
                for i, _, t in some:
                    if i.replace("{", "")[3:11] in ALSO:
                        found[i].append(t)
        assert len(found) == len(ALSO), ALSO.keys() - {i.replace("{", "")[3:11] for i in found}
        return {i: np.concatenate(t) for i, t in found.items()}

    return bridge_sources.kept(pathlib.Path(cache) / "houses-with-ways.pickle", (ALSO, inspect.getsource(also)), make)


def union(spans, gap=0.05):
    out = []
    for a, b in sorted(map(tuple, spans)):
        if out and a <= out[-1][1] + gap:
            out[-1][1] = max(out[-1][1], b)
        else:
            out.append([a, b])
    return out


def section(v, w, at):
    """The spans of `w` that triangles (corners v, w) have on the line v = at."""
    lo, hi = v.min(1), v.max(1)
    v, w = v[(lo <= at) & (hi >= at)], w[(lo <= at) & (hi >= at)]
    out = []
    for a, b in zip(v, w):
        c = [
            b[i] + (b[j] - b[i]) * (at - a[i]) / (a[j] - a[i])
            for i, j in ((0, 1), (1, 2), (2, 0))
            if (a[i] - at) * (a[j] - at) <= 0 and a[i] != a[j]
        ]
        if c:
            out.append((min(c), max(c)))
    return union(out)


class Wall:
    """The upright triangles of a house that lie in one plane: `u` metres along it (to the right for who looks at `n`'s side from outside), z above the sea."""

    def __init__(self, n, off, tris):
        self.n, self.off, self.r = n, off, np.array([-n[1], n[0]])
        self.u, self.z = tris[..., :2] @ self.r, tris[..., 2]

    def crossed(self, a, b):
        """Where a way from a to b goes through its plane: metres along it and the way's height, or None."""
        s, t = a[:2] @ self.n - self.off, b[:2] @ self.n - self.off
        if s * t > 0 or s == t:
            return None
        k = s / (s - t)
        return float((a[:2] + (b[:2] - a[:2]) * k) @ self.r), float(a[2] + (b[2] - a[2]) * k)

    def top(self, u, z):
        """How high the wall goes at a place, up from z; None: there is none at that height."""
        return next((hi for lo, hi in section(self.u, self.z, u) if lo <= z <= hi), None)

    def wide(self, u, z):
        return next(((lo, hi) for lo, hi in section(self.z, self.u, z) if lo - 0.01 <= u <= hi + 0.01), None)

    def place(self, u):
        return self.n * self.off + self.r * u


def walls(t):
    across = np.cross(t[:, 1] - t[:, 0], t[:, 2] - t[:, 0])
    size = np.linalg.norm(across, axis=1)
    on = (size > 1e-3) & (np.abs(across[:, 2]) < 0.1 * size)
    t, n = t[on], across[on, :2]
    n /= np.linalg.norm(n, axis=1)[:, None]
    n[(n[:, 0] < -1e-6) | ((np.abs(n[:, 0]) <= 1e-6) & (n[:, 1] < 0))] *= -1
    off, left, out = (t[..., :2] @ n[..., None])[..., 0].mean(1), np.ones(len(t), bool), []
    size = size[on]
    while left.any():
        i = np.flatnonzero(left)[size[left].argmax()]
        k = left & (np.abs(n @ n[i]) > 0.9986) & (np.abs(t[..., :2] @ n[i] - off[i]).max(1) < 0.12)
        k[i] = True
        out.append(Wall(n[i], float(off[i]), t[k]))
        left &= ~k
    return out


def eaves(t, places, z):
    """The lowest thing of a house that lies over each place, from z up; inf: nothing."""
    across = np.cross(t[:, 1] - t[:, 0], t[:, 2] - t[:, 0])
    t = t[np.abs(across[:, 2]) > 0.02]
    out = np.full(len(places), np.inf)
    a, d1, d2 = t[:, 0], t[:, 1] - t[:, 0], t[:, 2] - t[:, 0]
    det = d1[:, 0] * d2[:, 1] - d1[:, 1] * d2[:, 0]
    for i, p in enumerate(places):
        v = p - a[:, :2]
        f, g = (v[:, 0] * d2[:, 1] - v[:, 1] * d2[:, 0]) / det, (d1[:, 0] * v[:, 1] - d1[:, 1] * v[:, 0]) / det
        h = (a[:, 2] + f * d1[:, 2] + g * d2[:, 2])[(f >= 0) & (g >= 0) & (f + g <= 1)]
        h = h[h > z]
        if len(h):
            out[i] = h.min()
    return out


def inside(t, p, z):
    """Whether a place is in the house at that height: rays to several sides, most of them have the say."""
    votes = 0
    for turn in (0.3, 1.7, 2.9, 4.1, 5.3):
        d = np.array([math.cos(turn), math.sin(turn)])
        a = t[..., :2] - p
        along, side = a @ d, a @ [-d[1], d[0]]
        hits = set()
        for i in np.flatnonzero(
            (t[..., 2].min(1) <= z)
            & (t[..., 2].max(1) >= z)
            & (side.min(1) <= 0)
            & (side.max(1) >= 0)
            & (along.max(1) > 0)
        ):
            q = []
            for j, k in ((0, 1), (1, 2), (2, 0)):
                za, zb = t[i, j, 2], t[i, k, 2]
                if (za - z) * (zb - z) <= 0 and za != zb:
                    f = (z - za) / (zb - za)
                    q.append(
                        (along[i, j] + (along[i, k] - along[i, j]) * f, side[i, j] + (side[i, k] - side[i, j]) * f)
                    )
            if len(q) > 1:
                (a0, s0), (a1, s1) = min(q, key=lambda v: v[1]), max(q, key=lambda v: v[1])
                if s0 <= 0 <= s1 and s1 > s0 and (x := a0 + (a1 - a0) * -s0 / (s1 - s0)) > 0:
                    hits.add(round(x, 1))
        hits = sorted(hits)
        votes += sum(1 for i, h in enumerate(hits) if i == 0 or h - hits[i - 1] > 0.15) % 2
    return votes >= 3


def main():
    ask = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ask.add_argument("cache", nargs="?", default=str(pathlib.Path.home() / "Library/Caches/santiago-bridges"))
    ask.add_argument("--table", help="also writes what is known of each opening, as JSON")
    ask = ask.parse_args()
    ways = []  # (points in LV95, class, structure, id)
    for name in ("road", "rail"):
        l = swiss_lines.Lines(ask.cache, name)
        first = np.r_[0, np.cumsum(l.t["counts"])]
        ways.append((l.points, first, l.word("OBJEKTART").astype(str), l.word("KUNSTBAUTE").astype(str), l.t["id"]))
    covered = [p[f[i] : f[i + 1]] for p, f, _, built, _ in ways for i in np.flatnonzero(built == "Gedeckte Bruecke")]
    all_ = houses(ask.cache, covered) | also(ask.cache)
    marks = {i[3:11] for l in json.loads(MARKS.read_text())["landmarks"] for i in l.get("replaces", [])}
    pieces = bridge_file.read((DATA / "bridges.bin").read_bytes())
    width = {int(i): float(w) for i, w in zip(pieces["id"], pieces["width"])}
    of = np.repeat(np.arange(len(pieces["first"]) - 1), np.diff(pieces["first"]))
    near = pieces["line"]
    fronts, _ = tunnel_file.read((DATA / "tunnels.bin").read_bytes())
    fronts = np.column_stack(metres(fronts["lon"] / 4e6, fronts["lat"] / 4e6))
    # (what a landmark stands for: houses, and the survey's lines of its bridge)
    marked = np.array(
        [
            p[(f[i] + f[i + 1]) // 2, :2]
            for p, f, _, _, ids in ways
            for i in np.flatnonzero(np.isin(ids, [int(m, 16) for m in marks]))
        ]
    )
    rows, left = [], []  # (left: why, which house, where)
    boxes = [(np.minimum.reduceat(p, f[:-1]), np.maximum.reduceat(p, f[:-1])) for p, f, *_ in ways]
    seen = []
    for id_, ecef in sorted(all_.items()):
        key = id_.replace("{", "")[3:11]
        x, y, z = ecef.reshape(-1, 3).mean(0)
        lon = math.degrees(math.atan2(y, x))
        lat = math.degrees(math.atan2(z, math.hypot(x, y) * (1 - fr.E2)))
        F = fr.Frame(lon, lat)
        t = F.from_ecef(ecef.reshape(-1, 3)).reshape(-1, 3, 3)
        low, high = t.min((0, 1)), t.max((0, 1))
        if key in marks:
            left.append(("a landmark's", key, lat, lon))
            continue
        corner = np.array(metres(*F.to_lonlat(low[0], low[1]))), np.array(metres(*F.to_lonlat(high[0], high[1])))
        if ((marked > corner[0]) & (marked < corner[1])).all(1).any():
            left.append(("a landmark's", key, lat, lon))
            continue
        # (a few are in both of the survey's sets)
        box = (lon, lat, *(high - low))
        if any(
            abs(box[0] - b[0]) < 2e-5
            and abs(box[1] - b[1]) < 2e-5
            and max(abs(p - q) for p, q in zip(box[2:], b[2:])) < 1
            for b in seen
        ):
            left.append(("twice in the survey", key, lat, lon))
            continue
        seen.append(box)
        mine = []
        W = walls(t)
        for (p, first, kind, built, ids), (lo, hi) in zip(ways, boxes):
            for i in np.flatnonzero(
                (lo[:, 0] < corner[1][0] + 2)
                & (hi[:, 0] > corner[0][0] - 2)
                & (lo[:, 1] < corner[1][1] + 2)
                & (hi[:, 1] > corner[0][1] - 2)
            ):
                q = p[first[i] : first[i + 1]]
                q = np.column_stack([*F.from_lonlat(*degrees(q[:, 0], q[:, 1])), q[:, 2]])
                for a, b in zip(q, q[1:]):
                    long = math.hypot(*(b - a)[:2])
                    if long < 0.01:
                        continue
                    d = (b - a)[:2] / long
                    for wall in W:
                        c = wall.crossed(a, b)
                        if c is None:
                            continue
                        u, floor = c
                        if wall.top(u, floor + 1.0) is None:
                            continue
                        at = wall.place(u)
                        no = lambda why: left.append((why, key, *map(float, F.to_lonlat(*at)[::-1])))
                        if abs(d @ wall.n) < 0.35:
                            no("along a wall")
                            continue
                        ins = [inside(t, at + d * s, floor + 1.0) for s in (-0.25, 0.25)]
                        if ins[0] == ins[1]:
                            no("indoors" if ins[0] else "a wall on its own")
                            continue
                        out = -d if ins[1] else d
                        if built[i] == "Tunnel":
                            no("goes on in a tunnel")
                            continue
                        mine.append(
                            dict(
                                wall=wall,
                                u=u,
                                floor=floor,
                                out=out,
                                kind=kind[i],
                                built=built[i],
                                id=int(ids[i]),
                                skew=abs(float(d @ wall.n)),
                            )
                        )
        done = []
        for m in mine:
            wall, u, floor = m["wall"], m["u"], m["floor"]
            at = wall.place(u)
            lon1, lat1 = map(float, F.to_lonlat(*at))
            room = wall.wide(u, floor + 1.0)
            no = lambda why: left.append((why, key, lat1, lon1))
            if room is None:
                no("no wall at that height")
                continue
            if len(fronts) and np.hypot(*(fronts - np.array(metres(lon1, lat1))).T).min() < FRONT:
                no("at a tunnel's front")
                continue
            # How wide: the piece of ours that runs there, else the nearest that ends there, else the class.
            wide, how = width.get(m["id"]), "piece"
            if wide is None:
                d = np.hypot((near[:, 0] - lon1) * 111320 * math.cos(math.radians(lat1)), (near[:, 1] - lat1) * 110540)
                k = int(d.argmin())
                wide, how = (
                    (float(pieces["width"][of[k]]), "next piece")
                    if d[k] < 5 and "Weg" not in m["kind"]
                    else (WIDE.get(m["kind"], 3.0), "class")
                )
            side = min(SIDE, 0.12 * (room[1] - room[0]))
            wide = max(wide, WIDE.get(m["kind"], 0) if "Weg" not in m["kind"] else WALK) / max(0.5, m["skew"])
            a, b = room[0] + side, room[1] - side
            # (a gable is open in its middle: the survey's line may lie some decimetres beside that)
            middle = (
                (a + b) / 2 if len({n["id"] for n in mine if n["wall"] is wall}) == 1 and (b - a) - wide < 2.5 else u
            )
            a, b = max(a, min(middle, b) - wide / 2), min(b, max(middle, a) + wide / 2)
            done.append(
                m | dict(a=a, b=b, how=how, wallWide=room[1] - room[0], n=wall.n if wall.n @ m["out"] > 0 else -wall.n)
            )
        # Two ways through one wall that touch share an opening.
        joined = []
        for m in sorted(done, key=lambda m: (id(m["wall"]), m["a"])):
            j = next(
                (
                    j
                    for j in joined
                    if j["wall"] is m["wall"]
                    and m["a"] < j["b"] + 0.5
                    and m["b"] > j["a"] - 0.5
                    and abs(j["floor"] - m["floor"]) < 1.2
                ),
                None,
            )
            if j is None:
                joined.append(dict(m))
                continue
            j["a"], j["b"], j["floor"] = min(j["a"], m["a"]), max(j["b"], m["b"]), min(j["floor"], m["floor"])
            j["kind"] = max(j["kind"], m["kind"], key=lambda k: (usual(k), k))
        for m in joined:
            wall, a, b, floor = m["wall"], m["a"], m["b"], m["floor"]
            if b - a < LEAST[0]:
                left.append(
                    (
                        f"too narrow: a wall of {m['wallWide']:.1f} m",
                        key,
                        *map(float, F.to_lonlat(*wall.place((a + b) / 2))[::-1]),
                    )
                )
                continue
            no = lambda why: left.append((why, key, *map(float, F.to_lonlat(*wall.place((a + b) / 2))[::-1])))
            clear = usual(m["kind"])
            at = np.linspace(a, b, max(9, int((b - a) / 0.1) + 1))
            up = np.array(
                [(v if (v := wall.top(float(u), floor + 1.0)) is not None else floor + 1.0) - floor for u in at]
            )
            free = np.where(up - OVER < LOW, np.minimum(up - OVER / 3, LOW), up - OVER)
            # What hangs over the way before the wall, the eaves or a gable's little roof, hides what is over it. (Nearer than some 0.4 m the opening would be seen through that: `BridgeShader`.)
            for far in (0.15, 0.3, 0.45):
                free = np.minimum(
                    free, eaves(t, [wall.place(float(u)) + m["n"] * far for u in at], floor + 1.0) - floor - 0.05
                )
            # As high as the wall lets it be over nearly all of its width: a corner that is cut off makes it a little narrower, not lower.
            best = (0.0, a, b)
            for h in np.arange(clear, LEAST[1] - 0.05, -0.1):
                on = free >= h - 1e-6
                k = int(np.abs(at - (a + b) / 2).argmin())
                if not on[k]:
                    continue
                i = j = k
                while i > 0 and on[i - 1]:
                    i -= 1
                while j < len(at) - 1 and on[j + 1]:
                    j += 1
                if at[j] - at[i] >= max(LEAST[0], 0.8 * (b - a)):
                    best = (float(h), float(at[i]), float(at[j]))
                    break
            level, capped = best[0], np.minimum(free, clear)
            heights, apex = (level,) * 3, 0.0
            # Else up to the gable, if there is one: level at its sides, and its highest place in the middle of where that is.
            if level < clear - 0.3 and capped.max() > level + 0.3 and min(capped[0], capped[-1]) > 1.2:
                heights = (float(capped[0]), float(capped.max()), float(capped[-1]))
                apex = float(at[capped > capped.max() - 0.05].mean())
            else:
                a, b = best[1:]
                apex = (a + b) / 2
            if max(heights) < LEAST[1]:
                no(f"too low: {free.max():.1f} m")
                continue
            if key in CLOSED:
                no("closed today")
                continue
            m |= dict(a=a, b=b)
            m |= dict(
                heights=heights,
                apex=apex,
                eaves=float(up.min()),
                ridge=float(up.max()),
                isUsual=level >= clear - 1e-6,
                middle=wall.place((a + b) / 2),
            )
            m["house"] = key
        joined = [m for m in joined if "heights" in m]
        # Through to the other end: straight in from the middle, within the other opening, and no wall between.
        for m in joined:
            m["through"], m["thick"] = 0.0, math.inf
            for o in joined:
                if o is m or abs(o["floor"] - m["floor"]) > 2.5 or m["out"] @ o["n"] > -0.5:
                    continue
                k = float(
                    (m["middle"] - o["middle"]) @ o["n"] / (m["out"] @ o["n"])
                )  # metres in, the way the road goes, to the other's plane
                if k < 0.02:
                    continue
                beside = abs((m["middle"] - m["out"] * k - o["middle"]) @ o["wall"].r)
                if beside > (o["b"] - o["a"]) / 2:
                    continue
                m["thick"] = min(m["thick"], k)
                a, b = (
                    np.r_[m["middle"] - m["out"] * s, z]
                    for s, z in ((0.3, m["floor"]), (max(0.31, k - 0.3), o["floor"]))
                )
                if k > 1 and all((c := w.crossed(a, b)) is None or w.top(c[0], c[1] + 1.0) is None for w in W):
                    m["through"] = k * m["skew"]
        for m in joined:
            if m["thick"] < THIN:
                left.append(("a thin wall", key, *map(float, F.to_lonlat(*m["middle"])[::-1])))
        joined = [m for m in joined if m["thick"] >= THIN]
        for m in joined:
            lon1, lat1 = map(float, F.to_lonlat(*m["middle"]))
            right = 1 if m["wall"].r @ np.array([-m["n"][1], m["n"][0]]) > 0 else -1
            h = m["heights"] if right > 0 else m["heights"][::-1]
            apex = (m["apex"] - (m["a"] + m["b"]) / 2) * right
            rows.append(
                dict(
                    lat=lat1,
                    lon=lon1,
                    floor=m["floor"],
                    turn=math.degrees(math.atan2(m["n"][0], m["n"][1])) % 360,
                    wide=m["b"] - m["a"],
                    left=h[0],
                    peak=h[1],
                    right=h[2],
                    apex=apex,
                    through=m["through"],
                    usual=m["isUsual"],
                    house=m["house"],
                    kind=m["kind"],
                    built=m["built"],
                    how=m["how"],
                    wall=m["wallWide"],
                    eaves=m["eaves"],
                    ridge=m["ridge"],
                    size=[round(float(v), 1) for v in high - low],
                )
            )
    rows.sort(key=lambda r: (r["house"], round(r["turn"]), r["lat"]))
    lines = [
        f'{r["lon"]:.7f} {r["lat"]:.7f} {r["floor"]:.2f} {r["turn"]:.1f} {r["wide"]:.2f} '
        + (
            f'{r["left"]:.2f}'
            if r["left"] == r["peak"] == r["right"]
            else f'{r["left"]:.2f},{r["peak"]:.2f},{r["right"]:.2f},{r["apex"]:.2f}'
        )
        + f' {r["through"]:.0f} {r["house"]}'
        for r in rows
    ]
    OUT.write_text("\n".join(lines) + "\n")
    if ask.table:
        pathlib.Path(ask.table).write_text(json.dumps(rows, default=float))
    print(
        f"{len(all_)} covered bridges and others; {len(rows)} openings at {len({r['house'] for r in rows})} of them, {OUT.stat().st_size} bytes; one sees through {sum(r['through'] > 0 for r in rows)}; "
        f"with a usual height {sum(r['usual'] for r in rows)}, up to a gable {sum(r['left'] != r['peak'] or r['right'] != r['peak'] for r in rows)}"
    )
    print("left out:", dict(collections.Counter(w.split(":")[0] for w, *_ in left)))
    if ask.table:
        pathlib.Path(ask.table).with_suffix(".left.json").write_text(json.dumps(left))
    none = sorted({i.replace("{", "")[3:11] for i in all_} - {r["house"] for r in rows} - marks)
    print("without one:", len(none), *none)


if __name__ == "__main__":
    main()
