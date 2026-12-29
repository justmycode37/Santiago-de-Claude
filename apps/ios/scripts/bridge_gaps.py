"""The bridges the 3D tiles do not have, from the survey's own lines (`swiss_lines.py`), for `make-bridges.py`; and where a way hangs over the land and has none, for both it and `prove-bridges.py`.

- `marked`: what the survey calls a bridge.
- `cut`: where it marks the road below as an underpass instead (Feldstrasse in Zug), or nothing at all, the way itself has no bridge: it just goes on, metres over the land. There the deck is a part of the way's own line, from where
  the land falls away to where it is up again, if that is a crossing and no embankment (`WIDE`).
A way is looked at wherever the land is far below it: railways and trams all along, every 4 m; roads and paths where they cross something deeper."""

import collections, pathlib, time, zlib
from concurrent.futures import ThreadPoolExecutor
import numpy as np
import bridge_scan
from swiss_land import heading, land, strip, surface, things
from swiss_lines import EDITION, Lines, crossings

RAIL, NARROW, MOTORWAY, ROAD, LANE, PATH, STAIRS, TRAM = range(8)
BRIDGES = {"Bruecke", "Gedeckte Bruecke", "Bruecke mit Galerie", "Bruecke mit Treppe"}
# (a staircase goes down to the land by itself, a tunnel is under it; what is beside or on a dam lies on that)
NOT_ON_LAND = {"Tunnel", "Galerie", "Treppe", "Unterfuehrung mit Treppe", "Staumauer, Wehr", "Staudamm", "Furt"}
# Kind and metres of width of each class of road, as the tiles have them; those without are no roads (ferries, links that only join two lines, climbing routes).
ROADS = {
    "Autobahn": (MOTORWAY, 8.8),
    "Autostrasse": (MOTORWAY, 8.1),
    "Einfahrt": (MOTORWAY, 6.3),
    "Ausfahrt": (MOTORWAY, 6.3),
    "10m Strasse": (ROAD, 8.0),
    "8m Strasse": (ROAD, 6.6),
    "6m Strasse": (ROAD, 5.8),
    "4m Strasse": (ROAD, 5.0),
    "Raststaette": (ROAD, 6.3),
    "Zufahrt": (LANE, 8.1),
    "Dienstzufahrt": (LANE, 3.7),
    "3m Strasse": (LANE, 3.7),
    "2m Weg": (PATH, 2.5),
    "2m Wegfragment": (PATH, 2.5),
    "1m Weg": (PATH, 1.2),
    "1m Wegfragment": (PATH, 1.5),
}
# Where the directions of a road are apart the survey's line is the edge between them. So many metres to the right of it the ground's picture (swisstopo's vector tiles, measured on 300 of them) has the road, and a deck has to begin where that ends.
APART = {
    "Autobahn": 4.0,
    "Autostrasse": 4.0,
    "Einfahrt": 2.0,
    "Ausfahrt": 2.0,
    "10m Strasse": 5.0,
    "8m Strasse": 4.0,
    "6m Strasse": 3.5,
    "4m Strasse": 2.0,
    "3m Strasse": 1.6,
    "Zufahrt": 1.5,
    "Dienstzufahrt": 1.3,
    "2m Weg": 0.9,
}
# … and how wide it paints it, near (tiles of level 14, looked at from level 17 on).
PAINTED = {
    "Autobahn": 7.0,
    "Autostrasse": 8.2,
    "Einfahrt": 6.0,
    "Ausfahrt": 6.0,
    "10m Strasse": 6.7,
    "8m Strasse": 6.7,
    "6m Strasse": 6.0,
    "4m Strasse": 5.5,
    "3m Strasse": 5.2,
    "Raststaette": 5.2,
    "Zufahrt": 6.0,
    "Dienstzufahrt": 5.2,
}
STAIRS_WIDE = {
    "1m Weg": 0.8,
    "1m Wegfragment": 1.2,
    "2m Weg": 1.4,
    "3m Strasse": 2.8,
    "4m Strasse": 4.0,
    "6m Strasse": 4.8,
    "8m Strasse": 5.6,
}
# Metres: from here on a way over the land wants a bridge (`WANTS`, in making a little less than in checking), it begins and ends where it is that near to the land (`MEETS`), and what is that near to a deck is on it.
WANTS, MEETS, CHECKED = 1.5, 0.25, 2.5
BESIDE, OFF = 1.6, 1.5
# (the two directions of a road are not drawn that exactly; and a bridge of the survey's has its own deck, however the tiles have its middle)
APART_BESIDE, OWN = 5.0, 15.0
# What is lower than the way for longer than so many metres is no crossing: an embankment or a ramp the land's model does not have, or a line that is newer than it. The survey marks bridges of that length itself (looked at on aerial
# pictures, 24 December 2026: of the 74 places with rails and more than 90 m one was a bridge, a tram's on a motorway's).
WIDE = 70
# Between two bridges of a railway its track goes on: where that is no longer than this and more than `CHECKED` metres over the land all along, there is a dam that the land's model lacks (Zug, 47.17280, 8.51278: 70 m, 6 m high),
# and a train would go down to the street and up again. It gets a deck too, which the app closes down to the land. Longer ones come nearer to the land in between.
BETWEEN = 100
# Metres over the land up to which its end may be: the app brings it down to it, a road not too steeply; of rails there are few, and without a deck they fall into the underpass.
HANGS, FALLS = 2.5, 1.5


def ends_at_most(kind):
    return FALLS if kind in (MOTORWAY, ROAD, LANE) else HANGS


DAM, NEAR = 40, 0.8
# Two lines whose ends are that near to each other are one way.
MEET = 1.0
# From so many metres of width on it is a road for cars: tracks and paths beside each other are ways of their own.
ROADWAY = 4.5
# A deck that lies on another one for longer than this is a second one of the same way.
TWICE = 8
# A link that joins two roads on a bridge is no longer than this.
LINK = 30
# And so near to the end of a deck it begins: each roadway is moved from the survey's line, up to 5 m, and the end was led on.
LINK_BESIDE = 7.5
# … and how far from the link's other end the middle of the deck it leads to may be: with 5 m the centimetres decided (8D2B59B8: 4.999), from 5.5 to 7 it is the same ones.
LINK_TO = 6.0
# A road that lies on another deck with a corner only, and whose middle ends further than this before that one's edge, has not reached it: one sees through between the two.
SHORT_OF = 2.0
# How far a deck reaches onto the one that goes on at its end.
ONTO = 3.0
# As steep as this a way may be, metres for each metre, for a deck no map has to go along it: what is steeper is a lift, a ladder or a step in the survey's line. (Railways have their own steepest ones, and funiculars go as they go.)
STEEPEST = {RAIL: 0.5, NARROW: 0.5, MOTORWAY: 0.2, ROAD: 0.2, LANE: 0.25, PATH: 0.6, STAIRS: 1.0, TRAM: 0.2}
# A funicular's deck that ends so many metres over the land goes on along the track, if that is on the land within so many metres.
CLIMBS, ALONG = 0.65, 20
# What goes through below a deck and is no deeper than this below the land is no tunnel but lies on the land, as the deck is not in the land's model. (Of 952 such places 890 are within 2 m, the rest 2 to 470 m deep.)
# What the survey calls an underpass may be deeper: the land is asked for at one point, which may be the edge of the cutting (the A13 near Splügen, 1A39F711).
SHALLOW, UNDERPASS = 2.0, 5.0


def rail_kind(rail, i):
    c = rail.kinds
    return (
        (TRAM, 1.0)
        if c["AUF_STRASS"][i] == "Wahr"
        else (NARROW, 2.6)
        if c["OBJEKTART"][i] != "Normalspur"
        else (RAIL, 3.0)
    )


def road_kind(road, i):
    c = road.kinds
    art = c["OBJEKTART"][i]
    if c["KUNSTBAUTE"][i] == "Bruecke mit Treppe":
        return STAIRS, STAIRS_WIDE.get(art, 1.4)
    return ROADS.get(art)


def painted(all_, road):
    """How wide the ground's picture has the road each piece is a part of; 0: a track or a path."""
    art = dict(zip(road.t["id"].tolist(), road.kinds["OBJEKTART"].tolist()))
    return [
        PAINTED.get(art.get(int(p[1].strip("{")[:8], 16)), 0.0) if p[2] in (MOTORWAY, ROAD, LANE) else 0.0 for p in all_
    ]


def survey(cache, by_scan=True):
    """Rails, roads and waters, with their words; the heights of bridges that are off corrected by the laser scan (`bridge_scan.py`)."""
    out = [Lines(cache, n) for n in ("rail", "road", "water")]
    for l in out:
        l.kinds = {k[:-6]: l.word(k[:-6]) for k in l.t if k.endswith(" words")}
    # (where the survey has their ends: roads of two classes that go on into each other are moved by different metres)
    for l in out:
        l.tips = l.points[l.first[:-1], :2].copy(), l.points[l.first[1:] - 1, :2].copy()
    road = out[1]
    for art, by in APART.items():
        for i in np.flatnonzero((road.kinds["OBJEKTART"] == art) & (road.kinds["RICHTUNGSG"] == "Wahr")):
            road[i][:, :2] += beside(road[i], by)
    if by_scan:
        bridge_scan.apply(out)
    return out


def beside(line, by):
    """What moves each point of a line so many metres to its right."""
    d = np.diff(line[:, :2], axis=0)
    d /= np.maximum(np.hypot(*d.T), 1e-9)[:, None]
    a, b = np.vstack([d[:1], d]), np.vstack([d, d[-1:]])
    m = a + b
    m /= np.maximum(np.hypot(*m.T), 1e-9)[:, None]
    # (as wide in a bend as before it)
    return np.column_stack([m[:, 1], -m[:, 0]]) * by / np.maximum(0.6, (m * b).sum(1))[:, None]


def marked(rail, road, there):
    """What the survey calls a bridge and is not among those already `there` (the first eight digits of their ids): [(id, kind, width, line in LV95)]."""
    out = []
    for lines, kind in ((rail, rail_kind), (road, road_kind)):
        for i in np.flatnonzero(
            np.isin(lines.kinds["KUNSTBAUTE"], list(BRIDGES))
            & ~np.isin(lines.t["id"], np.fromiter(there, np.uint32, len(there)))
        ):
            if (k := kind(lines, i)) and len(lines[i]) > 1:
                out.append((int(lines.t["id"][i]), *k, lines[i]))
    return out


def run(line):
    return np.concatenate([[0], np.cumsum(np.hypot(*np.diff(line[:, :2], axis=0).T))])


def at(line, s):
    r = run(line)
    return np.column_stack([np.interp(s, r, line[:, c]) for c in range(3)])


def apart(mesh, line, winds=False):
    """How much higher or lower than the survey's line the mesh's is anywhere: where bridges cross, the top of the upper one was taken for the lower one's, or the other way round.
    `winds`: a ramp that turns over itself is compared with its own winding, the nearest in height of those at the place; and from the mesh's side, which may be a part of the way only, with another of its windings beside it."""
    if winds:
        mesh, line = line, mesh
    q = at(line, np.linspace(0, r := run(line)[-1], max(5, int(r / 3)))[1:-1])
    w = at(mesh, np.linspace(0, r := run(mesh)[-1], max(9, int(r))))
    d = np.hypot(q[:, None, 0] - w[None, :, 0], q[:, None, 1] - w[None, :, 1])
    j = (
        np.where(d < d.min(1)[:, None] + 1, np.abs(w[None, :, 2] - q[:, None, 2]), np.inf).argmin(1)
        if winds
        else d.argmin(1)
    )
    # (what is beyond one of its ends is not on it)
    return np.abs(w[j, 2] - q[:, 2])[(d[np.arange(len(q)), j] < 6) & (j > 0) & (j < len(w) - 1)].max(initial=0)


def across(mesh, line):
    """Whether the mesh's line lies across the survey's: of a bridge that is wider than long the longer side was taken for its middle line, and its ends were the sides of the road."""
    a, b = mesh[-1, :2] - mesh[0, :2], line[-1, :2] - line[0, :2]
    long = np.hypot(*b)
    return long > 0.8 * run(line)[-1] and abs(a @ b) < 0.7 * long * np.hypot(*a)


def _turns(line, short=0.3, cos=0.0):
    """The points at which a line turns by more than a right angle (the cosine of the angle is less than `cos`), between parts that are not as short as that."""
    d = np.diff(line[:, :2], axis=0)
    r = np.hypot(*d.T)
    n = np.flatnonzero(r > short)
    d = d[n] / r[n][:, None]
    return n[1:][(d[1:] * d[:-1]).sum(1) < cos]


def turns_back(line, short=0.3, cos=0.0):
    return len(_turns(line, short, cos)) > 0


def _heights(places, ask, name=None):
    """Asked for at most once: what is known is in the cache folder."""
    of = zlib.crc32(np.round(places[:, :2], 1).tobytes())
    if name and name.exists():
        with np.load(name) as f:
            if int(f["of"]) == of:
                return f["land"].astype(float)

    def some(j):
        for again in (3, 2, 1, 0):
            try:
                return ask(places[j : j + 2000, :2])
            except OSError:
                if not again:
                    raise
                time.sleep(3)

    # (as they are kept, or what lies on a limit comes out otherwise the next time)
    with ThreadPoolExecutor(5) as p:
        out = np.concatenate([np.zeros(0), *p.map(some, range(0, len(places), 2000))]).astype(np.float32)
    if name:
        np.savez_compressed(name, land=out, of=of)
    return out.astype(float)


class Places:
    """Places along ways: `of` which line, `s` metres along it, `p` (east, north, height), `over` metres over the land. `own`: a drop there wants a deck by itself; at the others only one that goes on from another deck."""

    def __init__(self, of, s, p, over, own=None):
        self.of, self.s, self.p, self.over, self.own = of, s, p, over, np.ones(len(of), bool) if own is None else own

    def themselves(self):
        return Places(self.of[self.own], self.s[self.own], self.p[self.own], self.over[self.own])


def on_land(lines, which, under):
    """Whether what crosses below (`which` of these lines), so many metres `under` the land, lies on that."""
    built = lines.kinds.get("KUNSTBAUTE")
    return under < (
        SHALLOW
        if built is None
        else np.where(np.char.startswith(built.astype(str)[which], "Unterfuehrung"), UNDERPASS, SHALLOW)
    )


def rail_places(rail, cache, step=4.0):
    of, s, p = [], [], []
    for i in np.flatnonzero(~np.isin(rail.kinds["KUNSTBAUTE"], ["Tunnel", "Galerie"])):
        long = run(rail[i])[-1]
        v = np.linspace(0, long, max(2, int(np.ceil(long / step)) + 1))
        of.append(np.full(len(v), i))
        s.append(v)
        p.append(at(rail[i], v))
    of, s, p = map(np.concatenate, (of, s, p))
    return Places(of, s, p, p[:, 2] - _heights(p, land, pathlib.Path(cache) / f"{EDITION}-rail-land.npz"))


class Seen:
    """OpenStreetMap's ways with `bridge=*`, as a witness: where a way of the survey's that is marked as nothing hangs over the land beside one of them, it is a bridge."""

    def __init__(self, ways, rails, step=4.0):
        from scipy.spatial import cKDTree

        P, D = [], []
        for _, tags, l in ways:
            if ("railway" in tags) != rails or tags.get("indoor") == "yes" or len(l) < 2:
                continue
            r = run(l)
            s = np.linspace(0, r[-1], max(2, int(np.ceil(r[-1] / step)) + 1))
            p = np.column_stack([np.interp(s, r, l[:, c]) for c in (0, 1)])
            d = np.gradient(p, axis=0)
            P.append(p)
            D.append(d / np.maximum(np.hypot(*d.T), 1e-9)[:, None])
        self.p, self.d = np.concatenate(P), np.concatenate(D)
        self.tree = cKDTree(self.p)

    def __call__(self, p, d, off=6.0):
        """Whether one goes along with places (east, north) that go in these directions."""
        far, k = self.tree.query(p[:, :2], 4)
        return ((far < off) & (np.abs((self.d[np.minimum(k, len(self.p) - 1)] * d[:, None, :2]).sum(2)) > 0.9)).any(1)

    def on(self, lines, of, p, off=6.0):
        """The same for places one after the other on lines (`of`: which)."""
        d = np.gradient(p[:, :2], axis=0)
        same = np.r_[False, of[1:] == of[:-1]]
        d[1:][~same[1:]] = 0
        return self(p, d / np.maximum(np.hypot(*d.T), 1e-9)[:, None], off)

    def met(self, road):
        """The roads and paths marked as nothing beside which they are: line, place."""
        from scipy.spatial import cKDTree

        art, built = road.kinds["OBJEKTART"], road.kinds["KUNSTBAUTE"]
        a, b, of = road.pieces(np.flatnonzero(np.isin(art, list(ROADS))), 6.0)
        near, d = cKDTree(((a + b) / 2)[:, :2]), (b - a)[:, :2] / np.maximum(np.hypot(*(b - a)[:, :2].T), 1e-9)[:, None]
        far, k = near.query(self.p, 6)
        k = np.minimum(k, len(a) - 1)
        far = np.where(np.abs((d[k] * self.d[:, None]).sum(2)) > 0.9, far, np.inf)
        j = far.argmin(1)
        i, far = k[np.arange(len(k)), j], far[np.arange(len(k)), j]
        # (the nearest one is meant: a pavement beside a marked bridge is no other bridge; a road along a weir is one)
        ok = (far < 6) & np.isin(built[of[i]], ["Keine", "Staumauer, Wehr"])
        return np.unique(np.column_stack([of[i[ok]], ((a + b) / 2)[i[ok], :2], np.ones(ok.sum())]), axis=0)


def road_places(road, rail, water, cache, seen=None, reach=60.0, step=3.0):
    """Roads and paths that are not marked as a bridge, round where they cross a road, a railway or a water that lies deeper by more than 2 m, and on the land there: over a tunnel 500 m down, or a brook in a pipe, there is no bridge.
    (What is marked as underground may still lie on the land: the survey cuts a road or a brook where something crosses it.)
    Round the others, and where a marked bridge ends over the land, a deck may only go on from one there is (`Places.own`): six motorways' bridges ended in the air without that."""
    from scipy.spatial import cKDTree

    art, built = road.kinds["OBJEKTART"], road.kinds["KUNSTBAUTE"]
    mine = np.flatnonzero(np.isin(art, list(ROADS)) & ~np.isin(built, list(NOT_ON_LAND)))
    kept = pathlib.Path(cache) / f"{EDITION}-crossings-3.npz"
    if kept.exists():
        with np.load(kept) as f:
            met = f["met"]
    else:
        one, met = road.pieces(mine), []
        for other, some in (
            (road, np.flatnonzero(np.isin(art, list(ROADS)))),
            (rail, np.arange(len(rail))),
            (water, np.arange(len(water))),
        ):
            c = crossings(one, other.pieces(some))
            c = c[c[:, 4] - c[:, 5] > 2]
            met.append(
                np.column_stack([c[:, 0], c[:, 2:4], on_land(other, c[:, 1].astype(int), surface(c[:, 2:4]) - c[:, 5])])
            )
        # (the ends of marked bridges that hang over the land, on the ways that go on there)
        bridges = np.flatnonzero(np.isin(art, list(ROADS)) & np.isin(built, list(BRIDGES)))
        ends = np.concatenate([road.points[road.first[bridges]], road.points[road.first[bridges + 1] - 1]])
        hang = cKDTree(ends[ends[:, 2] - surface(ends[:, :2]) > WANTS])
        for e in (road.first[mine], road.first[mine + 1] - 1):
            i = hang.query(road.points[e], distance_upper_bound=MEET)[0] < MEET
            met.append(np.column_stack([mine[i], road.points[e[i], :2], np.zeros(i.sum())]))
        met = np.concatenate(met)
        np.savez_compressed(kept, met=met)
    if seen:
        met = np.concatenate([met, seen.met(road)])
    spans = collections.defaultdict(list)
    for i, x, y, own in met:
        l, i = road[int(i)], int(i)
        r, d = run(l), l[1:, :2] - l[:-1, :2]
        t = np.clip((((x, y) - l[:-1, :2]) * d).sum(1) / np.maximum((d * d).sum(1), 1e-9), 0, 1)
        k = int(np.argmin(np.hypot(*(l[:-1, :2] + d * t[:, None] - (x, y)).T)))
        spans[i].append((r[k] + (r[k + 1] - r[k]) * t[k], own))
    of, s, p, own = [], [], [], []
    for i, where in sorted(spans.items()):
        long = run(road[i])[-1]
        v = np.unique(
            np.concatenate([np.clip(np.arange(-reach, reach + 1, step) + w, 0, long) for w, _ in where]).round(2)
        )
        of.append(np.full(len(v), i))
        s.append(v)
        p.append(at(road[i], v))
        own.append(np.any([np.abs(v - w) < reach + 0.1 for w, o in where if o] or [np.zeros(len(v), bool)], axis=0))
    of, s, p, own = map(np.concatenate, (of, s, p, own))
    return Places(of, s, p, p[:, 2] - _heights(p, land, pathlib.Path(cache) / f"{EDITION}-road-land.npz"), own)


_known = {}


def once(what, of, line):
    """What a line is worked out to, kept: most lines stay the same from one step to the next."""
    key = what, line.shape, line.tobytes()
    if key not in _known:
        _known[key] = of(line)
    return _known[key]


def pairs(tree, places, reach):
    """Which points of the tree lie within reach of which place, as two lists of numbers."""
    near = tree.query_ball_point(places, reach, workers=4)
    n = np.fromiter(map(len, near), int, len(near))
    return np.repeat(np.arange(len(near)), n), np.fromiter((v for row in near for v in row), int, int(n.sum()))


class Decks:
    """The decks there are: lines in LV95 with what runs on them."""

    def __init__(self, kinds, lines, ids=None):
        a, b, n = [l[:-1] for l in lines], [l[1:] for l in lines], [len(l) - 1 for l in lines]
        a, b, k, ids = (
            np.concatenate(a),
            np.concatenate(b),
            np.repeat(kinds, n),
            np.repeat(np.zeros(len(n), int) if ids is None else np.asarray(ids, int), n),
        )
        n = np.maximum(1, np.ceil(np.hypot(*(b - a)[:, :2].T) / 8)).astype(int)
        i = np.repeat(np.arange(len(n)), n)
        j = (np.arange(len(i)) - np.repeat(np.concatenate([[0], np.cumsum(n)[:-1]]), n))[:, None]
        d = (b - a)[i] / n[i][:, None]
        self.a, self.d, self.kind, self.id = a[i] + d * j, d, k[i], ids[i]
        from scipy.spatial import cKDTree

        self.tree = cKDTree((self.a + self.d / 2)[:, :2])

    def carry(self, p, rails, beside=BESIDE, off=OFF, own=None):
        """Which places (east, north, height) are on a deck of their kind: not more than `beside` metres away and `off` higher or lower; or near the one with their `own` id (0: they have none)."""
        out, beside = np.zeros(len(p), bool), np.broadcast_to(np.asarray(beside, float), len(p))
        own = np.zeros(len(p), int) if own is None else own
        near = self.tree.query_ball_point(p[:, :2], 4.1 + np.where(own > 0, OWN, beside), workers=4)
        n = np.fromiter(map(len, near), int, len(near))
        if not n.sum():
            return out
        x, y = np.repeat(np.arange(len(p)), n), np.concatenate([np.asarray(v, int) for v in near if len(v)])
        its = (own[x] > 0) & (self.id[y] == own[x])
        same = its | (np.isin(self.kind[y], (RAIL, NARROW, TRAM)) == rails)
        x, y, its = x[same], y[same], its[same]
        a, d = self.a[y], self.d[y]
        long = np.maximum(np.hypot(d[:, 0], d[:, 1]), 1e-6)
        far = ((p[x] - a)[:, :2] * d[:, :2]).sum(1) / long
        t = np.clip(far, 0, long)
        q, past = a + d * (t / long)[:, None] - p[x], np.abs(far - t)
        # (its own may be shorter than the survey's line)
        out[
            x[
                (np.hypot(q[:, 0], q[:, 1]) < np.where(its, OWN, beside[x]))
                & (np.abs(q[:, 2]) < np.where(its, 2, off))
                & (~its | (past < ONTO))
            ]
        ] = True
        return out

    def carried(self, lines, of, p, rails):
        """The same for places on lines of the survey's (`of`: which)."""
        apart = np.zeros(len(p), bool) if rails else (lines.kinds["RICHTUNGSG"] == "Wahr")[of]
        return self.carry(
            p,
            rails,
            np.where(apart, APART_BESIDE, BESIDE),
            own=np.where(np.isin(lines.kinds["KUNSTBAUTE"], list(BRIDGES))[of], lines.t["id"][of].astype(int), 0),
        )


class Beside:
    """Whether a deck's end lies on another deck at its height, whichever way that one goes (tracks that meet on a bridge, a tram on a motorway's): then it is not in the air."""

    def __init__(self, lines, widths):
        self.lines, self.widths = lines, widths
        self.low, self.high = np.array([l[:, :2].min(0) for l in lines]), np.array([l[:, :2].max(0) for l in lines])

    def __call__(self, i, p):
        """The end `p` of line `i`."""
        for j in np.flatnonzero(((self.low < p[:2] + 6) & (self.high > p[:2] - 6)).all(1)):
            if j == i:
                continue
            l = self.lines[j]
            v = np.arange(0, run(l)[-1] + 0.5, 0.5)
            q = at(l, v) - p
            if ((np.hypot(q[:, 0], q[:, 1]) < self.widths[j] / 2 + 1.5) & (np.abs(q[:, 2]) < OFF)).any():
                return True
        return False


def on_another(widths, lines, ends):
    """Whether ends of decks lie on another deck, at its height: at a junction in the middle of a bridge, or where one ends and another begins at the very same point. Not where two that come the same way only end together, as at a switch: nothing goes on there.
    - Parameter ends: (line, 0 or 1)
    - Returns: for each end yes or no"""
    from scipy.spatial import cKDTree

    def dense(l):
        s = np.append(np.arange(0, (long := run(l)[-1]), 0.5), long)
        return at(l, s), np.where(s < 0.6, 0, np.where(s > long - 0.6, 1, -1))

    each = [once("dense", dense, l) for l in lines]
    P, of, last = (
        np.concatenate([p for p, _ in each]),
        np.repeat(np.arange(len(lines)), [len(p) for p, _ in each]),
        np.concatenate([v for _, v in each]),
    )
    widths = np.asarray(widths)

    def ways_in(l):
        """From each end the direction of its first 6 m."""
        out = []
        for q in (l, l[::-1]):
            d = at(q, [min(6, run(q)[-1])])[0, :2] - q[0, :2]
            out.append(d / max(1e-9, np.hypot(*d)))
        return out

    inward = lambda n, e: np.array(
        [once("inward", ways_in, lines[i])[k] for i, k in zip(n.tolist(), e.tolist())]
    ).reshape(-1, 2)
    half, out = widths / 2, np.zeros(len(ends), bool)
    if not len(ends):
        return out
    mine, side = np.array(ends, int).T
    tips = np.array([lines[n][-e] for n, e in ends])
    k, near = pairs(cKDTree(P[:, :2]), tips[:, :2], float(1.5 * half.max()))
    d = np.hypot(*(P[near, :2] - tips[k, :2]).T)
    # (only those that lie on the other's deck, or a quarter of their own on it; and of each other the nearest place)
    some = (of[near] != mine[k]) & (np.abs(P[near, 2] - tips[k, 2]) < 1) & (d < half[of[near]] + half[mine[k]] / 2)
    k, near, d = k[some], near[some], d[some]
    order = np.lexsort((d, of[near], k))
    order = order[np.flatnonzero(np.diff(k[order] * len(lines) + of[near[order]], prepend=-1))]
    k, m, f, d = k[order], of[near[order]], last[near[order]], d[order]
    within = d < half[m]
    out[k[within & (f < 0)]] = True
    # Where the directions of a road part on a bridge, or one road meets another, each lies beside the middle of the other: a quarter of its width is on that one.
    parts = np.zeros(len(k), bool)
    ask = np.flatnonzero((f >= 0) & ~out[k])
    parts[ask] = (inward(mine[k[ask]], side[k[ask]]) * inward(m[ask], f[ask])).sum(1) < 0.8
    both = np.zeros(len(ends), bool)
    both[k[within & parts]] = True
    both[k[(widths[mine[k]] > ROADWAY) & (widths[m] > ROADWAY) & ((f < 0) | parts)]] = True
    both &= ~out
    # (two that only have their end in common may both come down to the land there: joined only where that is not at it)
    both = np.flatnonzero(both)
    if len(both):
        q = np.array([lines[n][-e] for n, e in (ends[i] for i in both)])
        out[both] = q[:, 2] - surface(q[:, :2]) > 1
    return out


def hanging(places, carried, high):
    """Runs of places one after the other on one line that no deck carries and that hang over the land, at least `high` metres somewhere: [(first, last + 1)]."""
    over = np.nan_to_num(places.over)
    up = (over > MEETS) & ~carried
    same = places.of[1:] == places.of[:-1]
    # (round a crossing only a part of a road is looked at: two of them are not one)
    same &= np.diff(places.s) < 4.5
    first = np.flatnonzero(up & ~np.r_[False, up[:-1] & same])
    last = np.flatnonzero(up & ~np.r_[up[1:] & same, False]) + 1
    return [(a, b) for a, b in zip(first, last) if over[a:b].max() > high]


def steepest(line, over=2.0):
    """Metres for each metre, over so many of them (or all it has)."""
    r = run(line)
    s = np.arange(0, max(r[-1] - over, 0) + 0.01, 0.5)
    return float(
        np.abs(np.interp(np.minimum(s + over, r[-1]), r, line[:, 2]) - np.interp(s, r, line[:, 2])).max()
        / max(min(over, r[-1]), 0.1)
    )


def go_on(lines, some, reach):
    """For each of some lines the way it is a part of: itself, and at both ends up to `reach` metres of what goes straight on there. A lift is no way, nor is what else the survey has only to join two lines (`Verbindung`), a ferry or a climbing route: of roads only `ROADS` go on.
    - Returns: {line: (points, metres before its own first point, for each point the line it is of)}"""
    no_way = (
        np.zeros(len(lines.first) - 1, bool)
        if "RICHTUNGSG" not in lines.kinds
        else ~np.isin(lines.kinds["OBJEKTART"], list(ROADS))
    )
    from scipy.spatial import cKDTree

    ends = collections.defaultdict(list)
    first, last = lines.tips
    for e, p in ((0, first), (1, last)):
        for i, k in enumerate(map(tuple, np.round(p * 10).astype(int).tolist())):
            ends[k].append((i, e))
    tree, many = cKDTree(np.concatenate([first, last])), len(first)

    def there(p):
        found = ends[tuple(np.round(p * 10).astype(int).tolist())]
        return found if len(found) > 1 else [(int(k) % many, int(k) // many) for k in tree.query_ball_point(p, MEET)]

    def beyond(i, e):
        """The points after the end `e` of line `i`."""
        out, whose, long, seen = [], [], 0.0, {i}
        l, tip = lines[i] if e else lines[i][::-1], lines.tips[e][i]
        while long < reach:
            d, best = l[-1, :2] - l[-2, :2], None
            for j, f in there(tip):
                if j in seen or no_way[j] or len(lines[j]) < 2:
                    continue
                m = lines[j] if f == 0 else lines[j][::-1]
                if abs(m[0, 2] - l[-1, 2]) > 0.5:
                    continue
                v = m[1, :2] - m[0, :2]
                cos = d @ v / max(1e-9, np.hypot(*d) * np.hypot(*v))
                if cos > 0.8 and (best is None or cos > best[0]):
                    best = cos, j, m, lines.tips[1 - f][j]
            if best is None:
                break
            seen.add(best[1])
            l, tip = best[2:]
            r = run(l)
            keep = min(len(l), int(np.searchsorted(r, reach - long)) + 1)
            out.append(l[1:keep] if r[-1] > reach - long else l[1:])
            whose.append(np.full(len(out[-1]), best[1]))
            long += r[-1]
        return (np.concatenate(out), np.concatenate(whose)) if out else (np.zeros((0, 3)), np.zeros(0, int))

    out = {}
    for i in some:
        (a, of_a), (b, of_b) = beyond(i, 0), beyond(i, 1)
        w = np.concatenate([a[::-1], lines[i], b])
        out[i] = w, run(w)[len(a)], np.concatenate([of_a[::-1], np.full(len(lines[i]), i), of_b])
    return out


def lines_at(way, before, whose, s):
    """Which line of the survey's a way (`go_on`) is of at `s` metres of it."""
    r = run(way)
    k = np.clip(np.searchsorted(r, s, side="right"), 1, len(way) - 1)
    # (seen from its own line: before that a point has the line that goes on from it, after it the one that leads to it)
    return np.where(r[k] <= before + 1e-6, whose[k - 1], whose[k])


def lasting(v, n):
    """What of a row of heights is there for n places on end: narrow peaks go."""
    from scipy.ndimage import grey_opening

    return grey_opening(np.pad(v, n, mode="edge"), n)[n:-n]


def between(on):
    """The places of a way without a deck, from one deck to the next: [(first, last + 1)]."""
    end = np.flatnonzero(np.diff(np.r_[True, on, True].astype(int)))
    return [(a, b) for a, b in zip(end[::2], end[1::2]) if a and b < len(on)]


def single(decks):
    """Of two at one place at the same height, as where a line's last step onto the next one is all the other one has, or in a set of points, the longer one."""
    longest, there, gone = sorted(range(len(decks)), key=lambda n: -run(decks[n][3])[-1]), [], set()
    for n in longest:
        q = at(decks[n][3], np.arange(0, run(decks[n][3])[-1] + 0.25, 0.5))
        lo, hi = q.min(0) - 1, q.max(0) + 1
        near = [o for a, b, o in there if (a < hi).all() and (b > lo).all()]
        if near:
            off = [np.abs(q[:, None] - o[None]) for o in near]
            if (
                sum((d < (0.4, 0.4, 0.3)).all(2).any(1).mean() for d in off) > 0.6
                or max(((np.hypot(d[..., 0], d[..., 1]) < 0.7) & (d[..., 2] < 0.3)).any(1).mean() for d in off) > 0.9
            ):
                gone.add(n)
                continue
        there.append((lo, hi, q))
    return [d for n, d in enumerate(decks) if n not in gone]


def cut(lines, places, decks, rails, kind, name, seen=None):
    """A deck for each part of a way over which the land falls away and comes back: from where it leaves the way to where it is up again.
    - Parameter name: a file for the heights that are asked for
    - Returns: [(id, kind, width, line)], the runs with something left without one: {(line, first, last): word}, and the ids of those that are a dam"""
    STEP, dams = 2.0, set()
    runs, left, out, beyond = hanging(places, decks.carried(lines, places.of, places.p, rails), WANTS), {}, [], []
    some = sorted({int(places.of[a]) for a, b in runs})
    ways, spans = go_on(lines, some, WIDE + 10), collections.defaultdict(list)
    for a, b in runs:
        spans[int(places.of[a])].append(
            (a, b, np.flatnonzero(places.own[a:b] & (np.nan_to_num(places.over[a:b]) > MEETS)) + a)
        )
    rows, P, of = [], [], []
    for i in some:
        way, before, whose = ways[i]
        r, long = run(way), run(lines[i])[-1]
        # (runs near each other are looked at together)
        parts = []
        for a, b, own in spans[i]:
            lo, hi = max(0, places.s[a] + before - WIDE - 10), min(r[-1], places.s[b - 1] + before + WIDE + 10)
            if parts and lo < parts[-1][1]:
                parts[-1][1:] = [hi, parts[-1][2] + [(a, b, own)]]
            else:
                parts.append([lo, hi, [(a, b, own)]])
        for lo, hi, mine in parts:
            s = np.linspace(lo, hi, max(2, int(np.ceil((hi - lo) / STEP)) + 1))
            rows.append((i, before, long, s - before, mine))
            P.append(np.column_stack([np.interp(s, r, way[:, c]) for c in range(3)]))
            of.append(lines_at(way, before, whose, s))
    if not rows:
        return out, left, dams
    at_, p = np.concatenate([[0], np.cumsum([len(q) for q in P])]), np.concatenate(P)
    over = np.nan_to_num(p[:, 2] - _heights(p, surface, name))
    # (each place with the line it is on, not the one the way began with: the next line's bridge is its own)
    carried = decks.carried(lines, np.concatenate(of), p, rails)
    over[carried] = 0
    # (rails in a road's bridge, which the survey marks for the road only)
    shared = decks.carry(p, not rails, beside=6) if rails else np.zeros(len(p), bool)
    # (and what OpenStreetMap has as a bridge is one however long it is)
    if seen:
        shared |= seen.on(lines, np.repeat(np.arange(len(P)), [len(q) for q in P]), p)
    for (i, before, long, s, mine), u, v in zip(rows, at_[:-1], at_[1:]):
        o, step, on, way = np.maximum(over[u:v], 0), s[1] - s[0], carried[u:v], ways[i][0]
        k = kind(lines, i)
        base = lasting(o, int(WIDE / step) | 1)
        base[shared[u:v]] = 0
        for a, b in between(on) if rails else ():
            if (b - a) * step > BETWEEN or o[a:b].min() < CHECKED:
                continue
            base[a:b] = 0
            if s[a] < long and s[b - 1] > 0:
                dams.add(int(lines.t["id"][i]))
        deep = o - base
        up = deep > MEETS
        done, steep = np.zeros(len(s), bool), []
        alone = [
            (places.s[own[0]] - WIDE - 10, places.s[own[-1]] + WIDE + 10)
            for a, b, own in mine
            if len(own) and np.nanmax(places.over[own]) > WANTS
        ]
        for a in np.flatnonzero(up & ~np.r_[False, up[:-1]]):
            b = a + int(np.argmin(np.r_[up[a:], False]))
            if not k or done[a] or deep[a:b].max() < WANTS:
                continue
            # (rails on a dam the land's model has too low: the deck goes on to where they are near it, if that is not far)
            c, d, most = a, b, int(DAM / step) if rails else 0
            while a and not on[a - 1] and not done[a - 1] and o[a - 1] > NEAR and c - a < most:
                a -= 1
            while b < len(s) and not on[b] and o[b] > NEAR and b - d < most:
                b += 1
            # (a dam longer than that: the deck ends where the land falls away, and the app brings it down)
            if a and not on[a - 1] and not done[a - 1] and o[a - 1] > FALLS:
                a = c
            if b < len(s) and not on[b] and o[b] > FALLS:
                b = d
            on = on | done
            if not (a and on[a - 1] or b < len(s) and on[b] or any(s[a] < v and s[b - 1] > u for u, v in alone)):
                continue
            # (one that would end in the air is a part of something longer)
            free = [o[max(0, a - 1)]] * (not (a and on[a - 1])) + [o[min(b, len(s) - 1)]] * (not (b < len(s) and on[b]))
            if max(free, default=0) > ends_at_most(k[0]):
                continue
            # From the last place on the land to the first; where another deck goes on it reaches onto that one, as `joins` wants it: else both would come down to the land there.
            lo, hi = s[max(0, a - 1)], s[min(b, len(s) - 1)]
            if a and on[a - 1]:
                lo -= ONTO
            if b < len(s) and on[b]:
                hi += ONTO
            if hi - lo < 4:
                lo, hi = (lo + hi) / 2 - 2, (lo + hi) / 2 + 2
            r = run(way) - before
            if (
                not rails
                and steepest(at(way, before + np.clip(np.arange(lo, hi + 0.5, 0.5), r[0], r[-1]))) > STEEPEST[k[0]]
            ):
                steep.append((s[a], s[b - 1]))
                continue
            done[a:b] = True
            # (a last step onto the next line is no part of its own)
            first, last = (lo if -2 < lo < 0 else 0), (hi if long < hi < long + 2 else long)
            for c, d, own in (
                (max(first, lo), min(last, hi), True),
                (lo, min(first, hi), False),
                (max(last, lo), hi, False),
            ):
                c, d = max(c, r[0]), min(d, r[-1])
                if d - c >= 0.5:
                    (out if own else beyond).append(
                        (
                            int(lines.t["id"][i]),
                            *k,
                            at(way, before + np.concatenate([[c], r[(r > c + 0.3) & (r < d - 0.3)], [d]])),
                        )
                    )
        for a, b, own in mine:
            if not len(own):
                continue
            here = (s >= places.s[a]) & (s <= places.s[b - 1]) & ~done | (np.abs(s - places.s[a]) < step) & ~done
            if (
                (o[here] > WANTS).any()
                or done[(s >= places.s[a]) & (s <= places.s[b - 1])].any()
                and base[(s >= places.s[a]) & (s <= places.s[b - 1])].max() > 1
            ):
                left[i, a, b] = (
                    "no way"
                    if not k
                    else "steep"
                    if any(places.s[a] < v + step and places.s[b - 1] > u - step for u, v in steep)
                    else "wide"
                )
    out = single(out)
    # What goes on beyond the line's end is that line's own part, if it was looked at itself: of a road only the surroundings of its crossings are.
    if beyond:
        middle = np.array([at(b[3], [run(b[3])[-1] / 2])[0] for b in beyond])
        # (two lines may end where the same one goes on; and it is not the deck itself that goes on there: a last piece of 3 m is nearer to that than two directions of a road are to each other)
        wide, its = APART_BESIDE if not rails else BESIDE, np.zeros(len(beyond), bool)
        boxes = np.array([[*o[3][:, :2].min(0), *o[3][:, :2].max(0)] for o in out]).reshape(-1, 4)
        # (nor what reaches onto a deck there is, so that the two are joined)
        its |= decks.carry(middle, rails, BESIDE)
        for n, m in enumerate(middle):
            if its[n]:
                continue
            near = [
                out[j]
                for j in np.flatnonzero((boxes[:, :2] < m[:2] + wide).all(1) & (boxes[:, 2:] > m[:2] - wide).all(1))
                if out[j][0] != beyond[n][0]
            ]
            its[n] = bool(near) and bool(
                Decks([o[1] for o in near], [o[3] for o in near]).carry(m[None], rails, wide)[0]
            )
        taken = []
        for n in np.argsort([-run(b[3])[-1] for b in beyond]):
            if its[n] or any(np.hypot(*(middle[n] - q)[:2]) < 5 and abs(middle[n, 2] - q[2]) < 2 for q in taken):
                continue
            taken.append(middle[n])
            out.append(beyond[n])
    return single(out), left, dams


def climbing(rail, ids, lines, joined, high=CLIMBS):
    """The ends of funiculars' decks that hang over the land where the survey's own track comes to it a little further on: they are too steep to be led on by their direction, and the app would bring the deck down there while the
    cars stay on the track.
    - Parameters ids, lines, joined: of all decks; which ends meet another deck
    - Returns: for each such end its deck, which end, and what is missing there: id, kind, width, line (from `ONTO` metres before the end)"""
    where = {
        int(v): i for i, v in enumerate(rail.t["id"]) if rail.kinds["STANDSEILB"][i] == "Wahr" and len(rail[i]) > 1
    }
    free = [(n, e) for n, v in enumerate(ids) if int(v) in where for e in (0, 1) if not joined[n] >> e & 1]
    if not free:
        return []
    end = np.array([lines[n][-e] for n, e in free])
    free = [(f, q) for f, q, o in zip(free, end, end[:, 2] - surface(end[:, :2])) if o > high]
    # (one that lies on another deck, before that ends, goes on with it)
    on = [
        (n, at(lines[n], np.arange(0.4, run(lines[n])[-1] - 0.3, 0.2)))
        for n, v in enumerate(ids)
        if int(v) in where and run(lines[n])[-1] > 1
    ]
    on = np.concatenate([np.column_stack([p, np.full(len(p), n)]) for n, p in on])
    free = [((n, e), q) for (n, e), q in free if not ((np.abs(on[:, :3] - q) < 0.3).all(1) & (on[:, 3] != n)).any()]
    if not free:
        return []
    ways, found = go_on(rail, sorted({where[int(ids[n])] for (n, _), _ in free}), ALONG + 10), []
    for (n, e), q in free:
        way = ways[where[int(ids[n])]][0]
        s = np.arange(0, run(way)[-1], 0.5)
        p, l = at(way, s), lines[n] if e else lines[n][::-1]
        j, d = int(np.hypot(*(p[:, :2] - q[:2]).T).argmin()), l[-1, :2] - at(l, [max(0, run(l)[-1] - 3)])[0, :2]
        if np.hypot(*(p[j, :2] - q[:2])) > 1 or abs(p[j, 2] - q[2]) > 1:
            continue
        on = (p[min(len(p) - 1, j + 4), :2] - p[max(0, j - 4), :2]) @ d > 0
        found.append(
            (
                n,
                e,
                way,
                s,
                j,
                1 if on else -1,
                p[j : j + 2 * ALONG + 1] if on else p[max(0, j - 2 * ALONG) : j + 1][::-1],
            )
        )
    if not found:
        return []
    over = np.split(
        (a := np.concatenate([f[-1] for f in found]))[:, 2] - surface(a[:, :2]),
        np.cumsum([len(f[-1]) for f in found])[:-1],
    )
    out, middle = (
        [],
        [np.array([(l[0] + l[-1])[:2] / 2 for l in (rail[i] for i in where.values())]), list(where.values())],
    )
    for (n, e, way, s, j, to, p), o in zip(found, over):
        k = int((o < MEETS).argmax())
        # (or to where the land is nearest to it: it may be a little lower than the track all along, 46.45693, 6.93925)
        if not k and o.min() < CLIMBS:
            k = int((o < o.min() + 0.1).argmax())
        if not k:
            continue
        # (2 m at least: `joins` looks a little beyond the end)
        a, b = sorted((s[j] - to * ONTO, s[j] + to * max(k / 2, 2)))
        r = run(way)
        # (or the survey's track ends there itself, at a station's wall)
        if not -0.01 <= s[j] + to * max(k / 2, 2) <= r[-1] + 0.01:
            continue
        a, b = max(a, 0), min(b, r[-1])
        line, half = at(way, np.concatenate([[a], r[(r > a + 0.3) & (r < b - 0.3)], [b]])), p[k // 2]
        # (the track it is a part of is mostly the next one)
        near = np.argsort(np.hypot(*(middle[0] - half[:2]).T))[:40]
        i = min(
            (middle[1][m] for m in near),
            key=lambda i: np.hypot(*(at(rail[i], np.arange(0, run(rail[i])[-1], 0.5))[:, :2] - half[:2]).T).min(),
        )
        out.append((n, e, (int(rail.t["id"][i]), *rail_kind(rail, i), line)))
    return out


def in_the_air(rail, road, ids, kinds, widths, lines, joined, high=CHECKED):
    """Ends that hang more than `high` metres over the land though the survey's own way goes straight on there and is on the land, or on another deck, within `WIDE` metres: a deck is missing.
    - Returns: for each its deck, which end, metres over the land, how far on the way is on it, the way from the end to there, metre by metre, and the line each of its points is of"""
    where = [{int(v): i for i, v in enumerate(l.t["id"]) if len(l[i]) > 1} for l in (road, rail)]
    free = [
        (n, e)
        for n, v in enumerate(ids)
        for e in (0, 1)
        if not joined[n] >> e & 1 and int(v) in where[int(kinds[n] in (RAIL, NARROW, TRAM))]
    ]
    end = np.array([lines[n][-e] for n, e in free])
    beside = Beside(lines, widths)
    free = [
        (f, q, o) for f, q, o in zip(free, end, end[:, 2] - surface(end[:, :2])) if o > high and not beside(f[0], q)
    ]
    found = []
    for rides, l in ((0, road), (1, rail)):
        some = [((n, e), q, o) for (n, e), q, o in free if int(kinds[n] in (RAIL, NARROW, TRAM)) == rides]
        ways = go_on(l, sorted({where[rides][int(ids[n])] for (n, _), _, _ in some}), WIDE + 10)
        for (n, e), q, o in some:
            i = where[rides][int(ids[n])]
            way, before, whose = ways[i]
            s = np.arange(0, run(way)[-1], 1.0)
            whose = lines_at(way, before, whose, s)
            p, m = at(way, s), lines[n] if e else lines[n][::-1]
            # (the survey's line of a road whose directions are apart is the edge between them, moved by what is usual)
            near = APART_BESIDE if not rides and l.kinds["RICHTUNGSG"][i] == "Wahr" else 3
            # (which way it goes on: away from where the deck comes from, 10 m before its end or half of it, for the last metres of a mesh's line may be a hook)
            from_ = at(m, [run(m)[-1] - min(10, run(m)[-1] / 2)])[0]
            j, i = (int(np.hypot(np.hypot(*(p[:, :2] - v[:2]).T), 3 * (p[:, 2] - v[2])).argmin()) for v in (q, from_))
            if np.hypot(*(p[j, :2] - q[:2])) > near or abs(p[j, 2] - q[2]) > 1.5 or i == j:
                continue
            on = i < j
            found.append(
                (n, e, o, *(v[j : j + WIDE + 1] if on else v[max(0, j - WIDE) : j + 1][::-1] for v in (p, whose)))
            )
    if not found:
        return []
    over = np.split(
        (a := np.concatenate([f[3] for f in found]))[:, 2] - surface(a[:, :2]),
        np.cumsum([len(f[3]) for f in found])[:-1],
    )
    out = []
    for (n, e, o, p, whose), u in zip(found, over):
        # (or to another deck, on which it goes on: a staircase to its footbridge. One that lies on it from the beginning on is not in the air)
        there = [
            u[k] < MEETS or beside(n, q)
            for k, q in enumerate(p[: int((u < MEETS).argmax()) + 1 if (u < MEETS).any() else len(p)])
        ]
        if any(there) and (k := there.index(True)) > 0:
            out.append((n, e, o, k, p, whose))
    return out


def loose(rail, road, ids, kinds, widths, lines, joined, high=CHECKED):
    """Every end that hangs more than `high` metres over the land where no deck goes on, and what the survey has there: what `in_the_air` does not ask about, for it follows only ways that go straight on.
    - Returns: [(deck, which end, metres over the land, the word)]"""
    from scipy.spatial import cKDTree

    where = [{int(v): i for i, v in enumerate(l.t["id"]) if len(l[i]) > 1} for l in (road, rail)]
    free = [(n, e) for n in range(len(lines)) for e in (0, 1) if not joined[n] >> e & 1]
    end = np.array([lines[n][-e] for n, e in free])
    over = end[:, 2] - land(end[:, :2])
    near = np.flatnonzero(over > high - 1)
    over[near] = end[near, 2] - surface(end[near, :2])
    beside, out, open_, on = Beside(lines, widths), [], [], []
    starts = [np.concatenate([l.points[l.first[:-1]], l.points[l.first[1:] - 1]]) for l in (road, rail)]
    trees = [cKDTree(s[:, :2]) for s in starts]
    for k in np.flatnonzero(over > high):
        (n, e), q = free[k], end[k]
        rides = int(kinds[n] in (RAIL, NARROW, TRAM))
        l, own = (road, rail)[rides], where[rides].get(int(ids[n]))
        there = {
            int(m) % len(l) for m in trees[rides].query_ball_point(q[:2], 5.0) if abs(starts[rides][m][2] - q[2]) < 1.5
        } - {own}
        built = {l.kinds["KUNSTBAUTE"][m] for m in there}
        word = None
        if beside(n, q):
            word = "at another deck"
        elif not rides and any(l.kinds["OBJEKTART"][m] == "Verbindung" for m in there):
            word = "at a lift, or a link that only joins two lines"
        elif built & {"Treppe", "Unterfuehrung mit Treppe"}:
            word = "stairs go on"
        elif built & {"Tunnel", "Galerie", "in/auf Gebaeude", "Staumauer, Wehr", "Staudamm"}:
            word = "a tunnel, a gallery, a building or a dam goes on"
        elif there:
            on.append((n, e, float(over[k]), rides, own if own is not None else min(there)))
            continue
        elif int(kinds[n]) == STAIRS:
            word = "a staircase's end"
        if word:
            out.append((n, e, float(over[k]), word))
        else:
            open_.append((n, e, float(over[k]), "not a line of the survey" if own is None else "the way ends there"))

    def at_house(o):
        x, y, _, dx, dy, *_ = heading(lines[o[0]] if o[1] else lines[o[0]][::-1])
        found = {
            w
            for w, _ in things(
                strip(np.array([x, y]) - 1 * np.array([dx, dy]), np.array([dx, dy]), 6, max(3, widths[o[0]]))
            )
        }
        return (*o[:3], "at a house" if "house" in found else "over water" if "water" in found else o[3])

    with ThreadPoolExecutor(4) as p:
        out += p.map(at_house, open_)
    # How high the way there is over the land, every 2 m: only a stretch longer than `WIDE` is none of a bridge.
    for rides, l in ((0, road), (1, rail)):
        some, ways = [], go_on(l, sorted({o[4] for o in on if o[3] == rides}), WIDE + 10)
        for n, e, o, r, own in on:
            if r != rides:
                continue
            way, m = ways[own][0], lines[n] if e else lines[n][::-1]
            p = at(way, np.arange(0, run(way)[-1], 2.0))
            j, i = (
                int(np.hypot(*(p[:, :2] - v[:2]).T).argmin())
                for v in (m[-1], at(m, [run(m)[-1] - min(10, run(m)[-1] / 2)])[0])
            )
            some.append((n, e, o, p[j : j + WIDE // 2 + 1] if i <= j else p[max(0, j - WIDE // 2) : j + 1][::-1]))
        if not some:
            continue
        up = np.split(
            (a := np.concatenate([s[3] for s in some]))[:, 2] - surface(a[:, :2]),
            np.cumsum([len(s[3]) for s in some])[:-1],
        )
        out += [
            (
                n,
                e,
                o,
                "its way is on the land soon"
                if (u < 1).any()
                else f"its way stays over the land for {WIDE} m, or to its end: an embankment, or newer than the land's model",
            )
            for (n, e, o, _), u in zip(some, up)
        ]
    return out


def corners(p):
    """Those of a row of points a line through them needs, within 0.1 m to either side."""
    out = [0]
    for i in range(1, len(p)):
        a, d = p[out[-1], :2], p[i, :2] - p[out[-1], :2]
        v = p[out[-1] : i + 1, :2] - a
        if (np.abs(v[:, 0] * d[1] - v[:, 1] * d[0]) / max(1e-6, np.hypot(*d))).max() > 0.2:
            out.append(i - 1)
    return p[[*out, len(p) - 1]]


def onward(rail, road, ids, kinds, widths, lines, joined, leave=()):
    """For the ends `in_the_air` decks along the survey's own way, to where that is on the land: led on straight (`led_on`) they would be too long, or miss it. Each is of the kind and width of the way there: a road's bridge may go on as stairs.
    - Parameter leave: ends looked at and left as they are, (id, 0 or 1)
    - Returns: such decks (id, kind, width, line), and those which get none: (id, kind, their end, how far, metres over the land, the word why)"""
    out, left, beside = [], [], Beside(lines, widths)
    for n, e, o, m, p, whose in in_the_air(rail, road, ids, kinds, widths, lines, joined, CHECKED - 0.1):
        if (int(ids[n]), e) in leave:
            continue
        # (2 m at least: `joins` looks a little beyond the end)
        q, k = lines[n][-e], max(m, 2)
        # (one that has been led here from the other side of the gap is enough)
        if k >= len(p) or out and Beside([d[3] for d in out], [d[2] for d in out])(-1, q):
            continue
        way = p[: k + 1] + (*(q - p[0])[:2], 0)
        way[:, 2] += (q - p[0])[2] * (1 - np.arange(k + 1) / k)
        # (back over the bridge itself: a staircase that turns below it, or a line drawn twice)
        l = at(lines[n], np.arange(0, run(lines[n])[-1] + 0.5, 0.5))
        l = l if e else l[::-1]
        off = np.hypot(*(way[2:, None, :2] - l[None, :, :2]).transpose(2, 0, 1))
        # (what is nearest to the end itself is ahead of it, however wide the bridge)
        back = (off.min(1) < widths[n] / 2) & (off.argmin(1) < len(l) - 3)
        rides = int(kinds[n]) in (RAIL, NARROW, TRAM)
        its = [
            (int(kinds[n]), widths[n])
            if rides
            else (STAIRS, STAIRS_WIDE.get(road.kinds["OBJEKTART"][i], 1.4))
            if road.kinds["KUNSTBAUTE"][i] == "Treppe"
            else road_kind(road, i)
            for i in whose[1 : k + 1]
        ]
        parts, a = [], 0
        for b in range(1, k + 1):
            if b == k or its[b] != its[a]:
                parts.append((int((rail if rides else road).t["id"][whose[a + 1]]), *its[a], corners(way[a : b + 1])))
                a = b
        # (its middle, for it is where the survey has it: in an old town the edge of a bridge touches the houses beside it)
        house = False
        for _, _, wide, c in parts:
            for u, v in zip(c[:-1], c[1:]):
                long = np.hypot(*(v - u)[:2])
                if long > 0.1:
                    house |= any(
                        what == "house" for what, _ in things(strip(u[:2], (v - u)[:2] / long, long, min(1.0, wide)))
                    )
        # (a narrow crest: 2 m on it is over the land again)
        air = surface(way[-1:, :2])[0] < way[-1, 2] - ends_at_most(parts[-1][1]) and not beside(n, way[-1])
        word = (
            "steep"
            if any(steepest(c) > STEEPEST[kind] for _, kind, _, c in parts)
            else "back over it"
            if back.mean() > 0.3
            else "house"
            if house
            else "in the air"
            if air
            else None
        )
        if word:
            left.append((int(ids[n]), kinds[n], q, float(m), float(o), word))
        else:
            out += parts
    return out, left


def linked(road, kinds, widths, lines, joined):
    """Where a road for cars joins another in the middle of a bridge the survey ends its line beside it, and has a short link from there to the other's: without a deck along that the road would end in the air, above a wall, or with a corner on the other one and a gap beside it (`SHORT_OF`). (A lift is a link, too: this one is level.)
    - Returns: such decks (id, kind, width, line)"""
    from scipy.spatial import cKDTree

    some = np.array(
        [
            i
            for i in np.flatnonzero(road.kinds["OBJEKTART"] == "Verbindung")
            if len(road[i]) > 1 and run(road[i])[-1] < LINK
        ]
    )
    ends = np.concatenate([road.points[road.first[some]], road.points[road.first[some + 1] - 1]])
    cars = (np.asarray(widths) > ROADWAY) & np.isin(kinds, (MOTORWAY, ROAD, LANE))
    low, top = np.array([l[:, :2].min(0) for l in lines]), np.array([l[:, :2].max(0) for l in lines])

    def short_of(n, q):
        there = np.flatnonzero(((low < q[:2] + 15) & (top > q[:2] - 15)).all(1))
        gaps = [
            np.hypot(*(p - q)[k, :2].T).min() - widths[j] / 2
            for j in there
            if j != n
            for p in [at(lines[j], np.append(np.arange(0, run(lines[j])[-1], 0.5), run(lines[j])[-1]))]
            for k in [np.abs(p[:, 2] - q[2]) < 1.5]
            if k.any()
        ]
        return min(gaps, default=np.inf) > SHORT_OF

    free = [(n, e) for n in np.flatnonzero(cars).tolist() for e in (0, 1)]
    tip = np.array([lines[n][-e] for n, e in free])
    near, out = cKDTree(ends[:, :2]).query_ball_point(tip[:, :2], LINK_BESIDE), []
    asked = [k for k, m in enumerate(near) if len(m)]
    high = np.zeros(len(free))
    high[asked] = tip[asked, 2] - surface(tip[asked, :2])
    for (n, e), q, near, over in zip(free, tip, near, high):
        if over < CHECKED or joined[n] >> e & 1 and not short_of(n, q):
            continue
        for m in sorted(near, key=lambda m: np.hypot(*(ends[m] - q)[:2])):
            link = road[some[m % len(some)]]
            to, best = link[-1] if m < len(some) else link[0], None
            if abs(ends[m][2] - q[2]) > 1.5:
                continue
            # (to the middle of the nearest deck for cars there: a roadway of its own lies beside the survey's line)
            for j in np.flatnonzero(cars & ((low < to[:2] + LINK_TO) & (top > to[:2] - LINK_TO)).all(1)):
                if j == n:
                    continue
                p = at(lines[j], np.append(np.arange(0, run(lines[j])[-1], 0.5), run(lines[j])[-1]))
                d = np.where(np.abs(p[:, 2] - to[2]) < 1, np.hypot(*(p - to)[:, :2].T), np.inf)
                if d.min() < LINK_TO and (best is None or d.min() < best[0]):
                    best = d.min(), p[d.argmin()]
            if best is None:
                continue
            long = np.hypot(*(best[1] - q)[:2])
            if long < 2 or abs(best[1][2] - q[2]) > 0.1 * long:
                continue
            out.append((int(road.t["id"][some[m % len(some)]]), int(kinds[n]), widths[n], np.array([q, best[1]])))
            break
    return out


def led_round(line, e, to):
    """A road's line that ends beside a bridge, led on to it in one bend: the survey's link has a corner there, a road has none.
    - Returns: how many of its points stay as they are, and the new ones after them (seen from its other end)"""
    l = line if e else line[::-1]
    s, whole = np.append(0, np.cumsum(np.hypot(*np.diff(l[:, :2], axis=0).T))), run(l)[-1]
    back = min(1.5 * np.hypot(*(to - l[-1])[:2]), 14, whole / 2)
    a, q, keep = at(l, [whole - back])[0], l[-1], int((s < whole - back - 0.3).sum())
    t = np.linspace(0, 1, 7)[:, None]
    return keep, a * (1 - t) ** 2 + q * 2 * t * (1 - t) + to * t**2


def doubles(kinds, widths, lines, cut):
    """Decks no map has that lie on another one for more than half of their length and more than `TWICE` metres: the same way at the same height, and drawn twice, a little to the side. (A deck reaches onto the next one by `ONTO`; and two tracks come that near to each other before a switch, each with its own deck.)
    - Parameter cut: for each deck whether it is one of those
    - Returns: [(deck, the other one, metres)]"""
    from scipy.spatial import cKDTree

    def metre_by_metre(l):
        long = run(l)[-1]
        s = np.arange(0.5, max(long, 1), 1.0)
        a, b = at(l, np.maximum(s - 0.5, 0)), at(l, np.minimum(s + 0.5, long))
        return (a + b) / 2, (b - a)[:, :2] / np.maximum(np.hypot(*(b - a)[:, :2].T), 1e-9)[:, None]

    each = [once("doubles", metre_by_metre, l) for l in lines]
    P, D, long = (
        np.concatenate([p for p, _ in each]),
        np.concatenate([d for _, d in each]),
        np.array([len(p) for p, _ in each]),
    )
    of, rides, half, cut = (
        np.repeat(np.arange(len(lines)), long),
        np.isin(kinds, (RAIL, NARROW, TRAM)),
        np.asarray(widths) / 2,
        np.asarray(cut, bool),
    )
    mine = np.flatnonzero(cut[of])
    if not len(mine):
        return []
    k, near = pairs(cKDTree(P[:, :2]), P[mine, :2], 6.0)
    k = mine[k]
    n, m = of[k], of[near]
    # (three quarters of the way to where they would lie side by side)
    on = (
        (m != n)
        & (rides[m] == rides[n])
        & (~cut[m] | (m < n) & ~rides[n])
        & (np.abs(P[near, 2] - P[k, 2]) < 0.7)
        & (np.abs((D[near] * D[k]).sum(1)) > 0.95)
        & (np.hypot(*(P[near] - P[k])[:, :2].T) < 0.75 * (half[m] + half[n]))
    )
    # (how many metres of each lie on each other one, and of these the most)
    places = np.unique(np.column_stack([n[on], m[on], k[on]]), axis=0)
    both, metres_ = np.unique(places[:, :2], axis=0, return_counts=True)
    out = {}
    for (n, m), much in zip(both.tolist(), metres_.tolist()):
        if much > max(long[n] / 2, TWICE) and much > out.get(n, (0, 0))[1]:
            out[n] = m, much
    return [(n, m, much) for n, (m, much) in sorted(out.items())]


def open_gaps(kinds, lines, joined, least=0.5):
    """Joints that are open: two decks go on into each other, but the one ends some metres before the other begins (a mesh from the tiles may be shorter than its bridge), and between them there is the land, far below.
    - Returns: [(line, which end, the end of the other)], each joint once"""
    from scipy.spatial import cKDTree

    ends = np.array([l[-e] for l in lines for e in (0, 1)])
    out = np.array([q[-1, :2] - at(q, [max(0, run(q)[-1] - 6)])[0, :2] for l in lines for q in (l[::-1], l)])
    out /= np.maximum(1e-9, np.hypot(*out.T))[:, None]
    rides = np.isin(kinds, (RAIL, NARROW, TRAM))
    found = []
    for n, near in enumerate(cKDTree(ends[:, :2]).query_ball_point(ends[:, :2], 8.0)):
        i, e = divmod(n, 2)
        if not joined[i] >> e & 1:
            continue
        near = np.array(
            [m for m in near if m // 2 != i and joined[m // 2] >> m % 2 & 1 and rides[m // 2] == rides[i]], int
        )
        if not len(near):
            continue
        d = ends[near] - ends[n]
        ahead, side = d[:, :2] @ out[n], np.abs(d[:, 0] * out[n, 1] - d[:, 1] * out[n, 0])
        # (where one begins at the end already, or a little before it, there is no gap)
        faces = (out[near] @ out[n] < -0.9) & (side < 1) & (np.abs(d[:, 2]) < 1.2)
        if not faces.any() or ahead[faces].min() <= least:
            continue
        m = near[faces][ahead[faces].argmin()]
        found.append((i, e, ends[m], int(m)))
    seen, once = set(), []
    for i, e, p, m in found:
        if m not in seen:
            once.append((i, e, p))
        seen.add(2 * i + e)
    if not once:
        return []
    middle = np.array([(lines[i][-e] + p) / 2 for i, e, p in once])
    return [o for o, over in zip(once, middle[:, 2] - surface(middle[:, :2])) if over > MEETS]


def open_below(rail, road, lines):
    """Below which of these decks a way that the survey has as a tunnel or an underpass lies on the land."""
    decks = Lines.__new__(Lines)
    decks.points, decks.t = np.concatenate(lines), {"counts": np.array([len(l) for l in lines])}
    decks.first = np.concatenate([[0], np.cumsum(decks.t["counts"])])
    top, out = decks.pieces(np.arange(len(lines))), np.zeros(len(lines), bool)
    for l in (rail, road):
        x = crossings(
            top,
            l.pieces(
                np.flatnonzero(
                    (l.t["STUFE"] < 0)
                    | np.isin(l.kinds["KUNSTBAUTE"], ["Tunnel", "Unterfuehrung", "Unterfuehrung mit Treppe"])
                )
            ),
        )
        x = x[x[:, 4] - x[:, 5] > 1]
        out[x[on_land(l, x[:, 1].astype(int), surface(x[:, 2:4]) - x[:, 5]), 0].astype(int)] = True
    return out
