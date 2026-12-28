#!/usr/bin/env python3
"""Makes `Resources/Data/Map/bridges.bin`: the deck of every bridge of Switzerland for the 3D map, for the app to have with it, so that roads, rails and
what runs on them cross a valley at their real height, without a connection too.

From swisstopo's swissTLM3D (3D tiles): of each piece the middle line with its height, its width, its kind and the first half of its UUID (by which a landmark says
that it stands for it, `replaces`). The tiles lack 3,000 bridges, and where the survey calls the road below an underpass it has none at all: both come from its own lines (`bridge_gaps.py`). How a bridge is built (`bridge:structure` of OpenStreetMap) comes from the web's `data/bridges/`, by the piece's number;
where that says nothing, a bridge that is of stone for Wikidata is one of arches.
Pieces that run side by side at one height (two tracks, a road and its pavements) lie on one body: its middle line, and how far it reaches to either side.

What holds them, piers above all, is the cadastral survey's where that is open, and OpenStreetMap's (`bridge_build.py`, `bridge_sources.py`).

The file: `bridge_file.py`; `BridgeFile` in the app reads it. Checked by `prove-bridges.py`.

Usage: python apps/ios/scripts/make-bridges.py --cache folder       (numpy, scipy, DracoPy; the first time 160 MB of tiles and, of 800 MB of lines, another 150 MB are put into the folder)
"""

import argparse, collections, functools, glob, inspect, json, math, pathlib, struct, sys, time, urllib.parse, zlib
from concurrent.futures import ProcessPoolExecutor, ThreadPoolExecutor

ROOT = pathlib.Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools"))
import numpy as np
import tool_lib

tool_lib.http_get = functools.partial(tool_lib.http_get, ua="MapClient/1.0")
import bridge_build, bridge_ends, bridge_file, bridge_gaps, bridge_sources, bridge_walls, bridge_widths, swiss_lines
from bridge_file import deltas, varints
from swiss_land import crossed, degrees, heading, land, metres, strip, surface, things
from build_bridges import (
    BASE,
    KEEP,
    TileFetch,
    deck_line,
    features,
    kind,
    local_proj,
    match_structure,
    nearest_on,
    simplify,
    structure,
    tile_leaves,
    top_surface,
    trim,
    width,
)

OUT = ROOT / "apps/ios/Santiago/Resources/Data/Map/bridges.bin"
BOX = (5.9, 45.8, 10.5, 47.9)
# (a dam is no bridge: a railway between two of them that the land's model has too low, `bridge_gaps.BETWEEN`; nor is a ramp, the way behind an abutment, `bridge_ends.py`)
STRUCTURES = [None, "beam", "arch", "truss", "suspension", "cable-stayed", "dam", "ramp"]
# What runs on a piece.
RAIL, NARROW, MOTORWAY, ROAD, LANE, PATH, STAIRS, TRAM = range(8)
# Metres a body reaches beyond what runs on it.
MARGIN = {RAIL: 0.8, NARROW: 0.6, MOTORWAY: 0.5, ROAD: 0.45, LANE: 0.35, PATH: 0.15, STAIRS: 0.1, TRAM: 0.3}
# A body is that far below what it carries at most, and never more than that above it (the least and the most of deck less body, metres).
LOW, HIGHEST = -0.3, 1.1
# Metres an end may hang over the land (`BridgeMesh.most`: up to there the app brings it down), and how far it is led on to where the land comes up to it.
HANGS, REACH = 2.5, 15
# Roads and rails do not dive to their bank: from here on (their last 9 m would fall by a tenth more) they are led on, too, where the land reaches their height within so many metres.
DIVES, SOON = 0.65, 8
# Metres a road's or a railway's new end may lie beside its way.
ASIDE = 1.0
# Metres of room a road or a railway below has at least, or it is taken for one that meets this one.
ROOM = 4.5
# Ends that stay as they are though nothing in the data says so, by the piece's first eight digits and its end (0, 1): looked at one by one, with one word why.
BY_EYE = {
    ("67F56A09", 0): "motorway",
    ("B7E8B95D", 0): "ramp",
    ("BDC97270", 0): "bend",
    ("CC3E829B", 1): "house",
    ("BEF355FC", 0): "roundabout",
    ("DFCAEC1E", 1): "bend",
}
# Ways without a marked bridge that are a part of a landmark: its model has them.
IN_A_MODEL = dict.fromkeys((0xC1A208F5, 0x2A2E1D0B, 0x15E98ED1, 0x6445EA93, 0xD3EF0EF5), "Stadelhofen's promenade")
# The bridges a landmark's model stands for keep the very line that model was laid on (`landmarks/kit/bridge.py` read it from the app's file of 25 December 2026), else its trains would run some decimetres over or beside its deck.
# (So do six measured for a model in the laser scan's points: the gangway of the old bridge at Reichenau, the hanging bridges at Randa and at the Trift glacier, and the Polybahn, three pieces.)
# (Not the walks of Grandfey and of the SBB's viaduct over the Sitter: the models have them as high as the laser scan.) Whoever makes a model anew on the lines of today takes its pieces out of the table.
MODELLED = {
    int(i, 16): np.array(l) for i, l in json.loads((ROOT / "apps/ios/scripts/bridge-marks.json").read_text()).items()
}
# What became of each hanging end the land comes up to: piece, end, its place in the survey (LV95), metres it is led on (0: left), and its kind or the word why not. `prove-bridges.py` reads it.
ENDS, KIND_NAMES = (
    ROOT / "apps/ios/scripts/bridge-ends.json",
    ["rail", "narrow", "motorway", "road", "lane", "path", "stairs", "tram"],
)
# The ways that hang over the land without a deck, and the word why: what they are, id, place (LV95), metres long and high at the most. `prove-bridges.py --gaps` reads it.
GAPS = ROOT / "apps/ios/scripts/bridge-gaps.json"
# What is published of how some three hundred of them are built (`make-known-bridges.py`).
KNOWN = ROOT / "apps/ios/scripts/bridges-known.json"
GAP, GAP_ON_DAM, STEP, HIGH, TURN = 3.0, 6.0, 4.0, 2.0, math.cos(math.radians(30))
# One that lies on a body stays on it over a slot of up to so many metres, and leaves it when it is further away for longer than so many.
LEAVES, AWAY = 5.0, 12


def what(a):
    if kind(a) == "rail":
        half = a.get("HalfBreite") or 1.5
        return TRAM if half < 0.8 else NARROW if half < 1.4 else RAIL
    if a["KUNSTBAUTE"] == 450:
        return STAIRS
    t = a["OBJEKTART"]
    return (
        MOTORWAY
        if t in (0, 1, 2, 21)
        else ROAD
        if t in (3, 4, 8, 9, 10, 12, 20, 23)
        else PATH
        if t in (15, 16, 17, 18, 19, 22)
        else LANE
    )


def read(url, cache):
    out = []
    for x in features(TileFetch(cache, BASE)(url)):
        a = x["attrs"]
        if a.get("KUNSTBAUTE") in KEEP and kind(a) != "other":
            out.append(
                (
                    a["UUID"],
                    int(a["OBJECTID"]),
                    what(a),
                    width(a),
                    a.get("SHAPE_Length"),
                    a.get("NAME"),
                    x["lonlath"],
                    x["faces"],
                )
            )
    return out


def is_tangled(line):
    """It turns back on itself: the survey has several lines in one mesh (tracks side by side with their points, a slip road that leaves), and one line was threaded through all."""
    m = np.column_stack(metres(line[:, 0], line[:, 1]))
    d = np.diff(m, axis=0)
    n = np.hypot(*d.T)
    d = d[n > 0.3] / n[n > 0.3][:, None]
    return bool(((d[1:] * d[:-1]).sum(1) < 0).any())


def unhooked(line, wide):
    """Without the short piece across a deck's end with which some lines begin or end."""
    for _ in range(2):
        while len(line) > 2:
            m = np.column_stack(metres(line[:3, 0], line[:3, 1]))
            a, b = m[1] - m[0], m[2] - m[1]
            if math.hypot(*a) > 1.2 * wide or a @ b > 0.35 * math.hypot(*a) * math.hypot(*b):
                break
            line = line[1:]
        line = line[::-1]
    return line


def strands(lonlath, faces, wide, run_on):
    """The lines of such a mesh: from each square end straight on between the edges, `wide` apart, to where it ends."""
    lon0, lat0 = lonlath[:, :2].mean(axis=0)
    kx, ky = local_proj(lon0, lat0)
    P, top = top_surface(
        np.stack([(lonlath[:, 0] - lon0) * kx, (lonlath[:, 1] - lat0) * ky, lonlath[:, 2]], axis=1), faces
    )
    if len(top) == 0:
        return []
    u, n = np.unique(
        np.sort(np.concatenate([top[:, [0, 1]], top[:, [1, 2]], top[:, [2, 0]]]), axis=1), axis=0, return_counts=True
    )
    rim, T, half = u[n == 1], P[top], wide / 2
    A, B = P[rim[:, 0], :2], P[rim[:, 1], :2]
    cross = lambda a, b: a[..., 0] * b[..., 1] - a[..., 1] * b[..., 0]

    def height(q):
        """None: beside it"""
        a, b, c = T[:, 0, :2], T[:, 1, :2], T[:, 2, :2]
        whole = cross(b - a, c - a)
        v, w = cross(q - a, c - a) / whole, cross(b - a, q - a) / whole
        k = int(np.argmin(np.maximum(np.maximum(-v, -w), v + w - 1)))
        return (
            None
            if max(-v[k], -w[k], v[k] + w[k] - 1) > 0.02
            else float(T[k, 0, 2] * (1 - v[k] - w[k]) + T[k, 1, 2] * v[k] + T[k, 2, 2] * w[k])
        )

    def room(q, d):
        """Metres to the edge in this direction."""
        e = B - A
        with np.errstate(divide="ignore", invalid="ignore"):
            t, s = cross(A - q, e) / cross(d, e), cross(A - q, d) / cross(d, e)
        t = t[(s >= -1e-6) & (s <= 1 + 1e-6) & (t > 1e-3)]
        return float(t.min()) if len(t) else math.inf

    beside = collections.defaultdict(list)
    for a, b in rim:
        beside[a].append(b)
        beside[b].append(a)
    lines = []
    for a, b in rim:
        e = P[b, :2] - P[a, :2]
        l = math.hypot(*e)
        if not 0.85 * wide < l < 1.15 * wide:
            continue
        sides = [P[v, :2] - P[at, :2] for at, other in ((a, b), (b, a)) for v in beside[at] if v != other]
        sides = [v / max(1e-9, math.hypot(*v)) for v in sides]
        if len(sides) != 2 or min(abs(cross(v, e / l)) for v in sides) < 0.85 or sides[0] @ sides[1] < 0.85:
            continue
        d = (sides[0] + sides[1]) / math.hypot(*(sides[0] + sides[1]))
        p = (P[a, :2] + P[b, :2]) / 2
        line, z = [np.array([*p, (P[a, 2] + P[b, 2]) / 2])], None
        while len(line) < 4000:
            q = p + d
            if (z := height(q)) is None:
                rest = room(p, d)
                if rest < 1.5:
                    line.append(np.array([*(p + d * rest), line[-1][2]]))
                break
            left = np.array([-d[1], d[0]])
            x, y = room(q, left), room(q, -left)
            by = (
                (x - y) / 2
                if abs(x + y - wide) < 0.15 * wide
                else min((v for v in (x - half, half - y) if abs(v) < 0.4), key=abs, default=0)
            )
            q = q + left * max(-0.3, min(0.3, by))
            d = d * 0.7 + (q - p) / math.hypot(*(q - p)) * 0.3
            d, p = d / math.hypot(*d), q
            line.append(np.array([*p, z]))
        if len(line) > 2:
            # (where another line joins, the edges jump a little: a track does not)
            line, k = np.array(line), min(8, len(line) // 3)
            smooth = np.stack(
                [
                    np.convolve(
                        np.pad(line[:, c], k, mode="reflect", reflect_type="odd"),
                        np.ones(2 * k + 1) / (2 * k + 1),
                        "valid",
                    )
                    for c in range(3)
                ],
                axis=1,
            )
            lines.append(np.concatenate([line[:1], smooth[1:-1], line[-1:]]))
    # Each once: of one that joins another only what is its own, and some metres more.
    lines.sort(key=lambda l: -len(l))
    kept = []
    for l in lines:
        own = np.array([all(math.hypot(*(nearest_on(p, k)[:2] - p[:2])) > 0.25 * wide for k in kept) for p in l])
        if own.sum() > max(3, 0.05 * len(l)):
            at = np.flatnonzero(own)
            kept.append(l[max(0, at[0] - 6) : at[-1] + 7])
    return [
        np.stack([lon0 + l[:, 0] / kx, lat0 + l[:, 1] / ky, l[:, 2]], axis=1)
        for l in (simplify(trim(l, run_on)) for l in kept)
        if len(l) > 1
    ]


def pieces(cache):
    """Every piece once: number, UUID, kind, width, name, line (longitude, latitude, height)."""
    by = [inspect.getsource(w) for w in (sys.modules["build_bridges"], read, strands, is_tangled, _pieces)]
    some = bridge_sources.kept(pathlib.Path(cache) / "pieces.pickle", (BOX, by), lambda: _pieces(cache))
    return [
        (n, u, TRAM if k == NARROW and w < 1.6 else k, w, name, l if k in (PATH, STAIRS) else unhooked(l, w))
        for n, u, k, w, name, l in some
    ]


def _pieces(cache):
    fetch = TileFetch(cache, BASE)
    urls = tile_leaves(fetch, BASE, [math.radians(v) for v in BOX])
    with ThreadPoolExecutor(4) as p:
        list(p.map(lambda u: len(fetch(u)), urls))
    parts = collections.defaultdict(list)
    with ProcessPoolExecutor(4) as p:
        for r in p.map(read, urls, [cache] * len(urls), chunksize=16):
            for x in r:
                parts[x[0]].append(x)
    out, tangled, lost = [], 0, 0
    for uuid, fs in parts.items():
        _, number, k, wide, length, name, _, _ = fs[0]
        at = np.cumsum([0] + [len(f[6]) for f in fs])
        mesh, run_on = (
            (np.concatenate([f[6] for f in fs]), np.concatenate([f[7] + o for f, o in zip(fs, at)])),
            (wide or 0) / 2 if k in (RAIL, NARROW, TRAM) else 0,
        )
        line, _ = deck_line(*mesh, length, wide, run_on)
        several = (
            strands(*mesh, wide, run_on)
            if wide and (line is None or k not in (PATH, STAIRS) and is_tangled(line))
            else []
        )
        tangled, lost = tangled + bool(several), lost + (line is None and not several)
        for l in several or ([] if line is None else [line]):
            out.append((number, uuid, k, wide or 2.5, name, l))
    print(f"{tangled} meshes with several lines in them, {lost} without any")
    out.sort(key=lambda x: (x[2] in (RAIL, NARROW, TRAM), x[0]))
    return out


def flat_all(lines):
    """Many lines (longitude, latitude, height) in LV95 at once: one by one it takes a minute."""
    lines = list(lines)
    p = np.concatenate(lines)
    return np.split(np.column_stack([*metres(p[:, 0], p[:, 1]), p[:, 2]]), np.cumsum([len(l) for l in lines])[:-1])


def lonlat(lines):
    """And back."""
    lines = list(lines)
    if not lines:
        return []
    p = np.concatenate(lines)
    return np.split(np.column_stack([*degrees(p[:, 0], p[:, 1]), p[:, 2]]), np.cumsum([len(l) for l in lines])[:-1])


def nearest(line, mesh):
    """Metres between the survey's line and a mesh's (in degrees) where they are nearest, by their points."""
    q = np.column_stack(metres(*np.asarray(mesh)[:, :2].T))
    return np.hypot(*(line[None, :, :2] - q[:, None]).transpose(2, 0, 1)).min()


def with_lines(found, rail, road):
    """The pieces on the survey's own lines, and those the tiles lack. A mesh gives the same line where it is a plain strip, to the millimetre; where several ways or tracks are in one, or its end is not square, the line threaded through it is metres beside, too short, or has a hook.
    (`bridge_gaps.survey` has moved each roadway of a road whose directions are apart to where the ground's picture has it.) A mesh's line stays only where the survey has none."""
    lines = {int(v): (l, i) for l in (road, rail) for i, v in enumerate(l.t["id"])}
    middle, out, done, own = np.column_stack(metres(*np.array([p[5][:, :2].mean(0) for p in found]).T)), [], set(), {}
    for p, m in zip(found, middle):
        l, i = lines.get(int(p[1].strip("{")[:8], 16), (None, 0))
        # (the same eight digits may be another thing somewhere else. But a long bridge the survey has in parts since then keeps the number for one of them, far from the middle of the whole: the mesh's line of all of it would lie on the other parts a second time.)
        if (
            l is not None
            and len(l[i]) > 1
            and (np.hypot(*(l[i][:, :2].mean(0) - m)) < 500 or nearest(l[i], p[5]) < 500)
        ):
            if p[1] in done:
                continue
            done.add(p[1])
            own[len(out)] = l[i]
        out.append(p)
    for n, q in zip(own, lonlat(own.values())):
        out[n] = (*out[n][:5], q)
    there = {int(p[1].strip("{")[:8], 16) for p in found}
    lacking = bridge_gaps.marked(rail, road, there)
    new = [
        (NEW + n, f"{{{i:08X}", k, w, None, q)
        for n, ((i, k, w, _), q) in enumerate(zip(lacking, lonlat(l[3] for l in lacking)))
    ]
    print(
        f"{len(own)} of {len(out)} have the survey's own line; {len(new)} the tiles lack: "
        + ", ".join(f"{n} {KIND_NAMES[k]}" for k, n in sorted(collections.Counter(p[2] for p in new).items()))
    )
    return [(*p[:5], MODELLED.get(int(p[1].strip("{")[:8], 16), p[5])) for p in out + new]


def of_osm(all_, known, cache):
    """`known`, and how those are built the web's `data/bridges/` do not have, as OpenStreetMap says (`bridge:structure`)."""
    ways = []
    for e in bridge_sources.kept(
        pathlib.Path(cache) / "osm.pickle",
        OSM,
        lambda: bridge_sources.ask(bridge_sources.OVERPASS, urllib.parse.urlencode({"data": OSM}).encode())["elements"],
    ):
        if (s := structure(e["tags"].get("bridge:structure"))) and len(e.get("geometry", [])) > 1:
            g = np.array([(p["lon"], p["lat"]) for p in e["geometry"] if p])
            ways.append(
                {
                    "s": s,
                    "kind": "area"
                    if e["tags"].get("man_made") == "bridge"
                    else "rail"
                    if "railway" in e["tags"]
                    else "road",
                    "pts": g,
                    "low": g.min(0) - 0.0002,
                    "high": g.max(0) + 0.0002,
                }
            )
    known, n = dict(known), 0
    for p in all_:
        if p[0] < NEW:
            continue
        low, high = p[5][:, :2].min(0), p[5][:, :2].max(0)
        s = match_structure(
            p[5],
            "rail" if p[2] in (RAIL, NARROW, TRAM) else "road",
            [w for w in ways if (w["low"] < high).all() and (w["high"] > low).all()],
        )
        if s:
            known[-p[0] if p[2] in (RAIL, NARROW, TRAM) else p[0]], n = STRUCTURES.index(s), n + 1
    print(f"OpenStreetMap has the structure of {n} of the new ones")
    return known


# (what the scripts want of OpenStreetMap: its railway bridges, which `prove-bridges.py` compares, and how bridges are built)
OSM = """[out:json][timeout:170];area["ISO3166-1"="CH"][admin_level=2]->.c;(way(area.c)["railway"~"^(rail|light_rail|subway|tram|narrow_gauge|funicular)$"]["bridge"]["bridge"!="no"];way(area.c)["bridge:structure"];);out geom;"""
# From this number on pieces are not from the tiles.
NEW = 100_000_000


def structures():
    out = {}
    for f in glob.glob(str(ROOT / "data/bridges/*-*-*.json")):
        for b in json.loads(pathlib.Path(f).read_bytes())["bridges"]:
            if "s" in b:
                out[b["i"]] = STRUCTURES.index(b["s"])
    return out


STONE = """SELECT DISTINCT ?bridge ?place ?length WHERE { ?bridge wdt:P17 wd:Q39; wdt:P625 ?place; wdt:P31/wdt:P279* wd:Q12280; wdt:P186 ?of. ?of rdfs:label ?name. OPTIONAL { ?bridge wdt:P2043 ?length }
  FILTER(LANG(?name) = "en" && ?name IN ("stone"@en, "masonry"@en, "natural stone"@en)) }"""


def of_stone(all_, known, cache):
    """`known`, and the bridges of stone: Wikidata's place (CC0) is on one of the pieces, and one as long as it says."""
    stone = bridge_sources.kept(
        pathlib.Path(cache) / "stone.pickle",
        STONE,
        lambda: bridge_sources.ask("https://query.wikidata.org/sparql?format=json&query=" + urllib.parse.quote(STONE))[
            "results"
        ]["bindings"],
    )
    known, n = dict(known), 0
    wide = [p for p in all_ if p[2] not in (PATH, STAIRS)]
    lines = [np.column_stack(metres(p[5][:, 0], p[5][:, 1])) for p in wide]
    longs = np.array([np.hypot(*np.diff(l, axis=0).T).sum() for l in lines])
    for b in stone:
        at = np.array(metres(*map(float, b["place"]["value"][6:-1].split())))
        given = float(b["length"]["value"]) if "length" in b else None
        best = None
        for p, l, long in zip(wide, lines, longs):
            if np.abs(l[0] - at).max() > long + 30 or given and not 0.5 < long / given < 2:
                continue
            v = np.diff(l, axis=0)
            t = np.clip(((at - l[:-1]) * v).sum(1) / np.maximum((v * v).sum(1), 1e-9), 0, 1)
            away = np.hypot(*(l[:-1] + t[:, None] * v - at).T).min()
            if away < max(6, 0.15 * long) and (best is None or away < best[0]):
                best = away, -p[0] if p[2] in (RAIL, NARROW, TRAM) else p[0]
        if best and best[1] not in known:
            known[best[1]] = STRUCTURES.index("arch")
            n += 1
    print(f"{n} more are of stone")
    return known


class Find:
    def __init__(self, n):
        self.up = list(range(n))

    def __call__(self, i):
        while self.up[i] != i:
            self.up[i] = i = self.up[self.up[i]]
        return i

    def join(self, a, b):
        self.up[self(a)] = self(b)


def along(line):
    return np.concatenate([[0], np.cumsum(np.hypot(*np.diff(line[:, :2], axis=0).T))])


def stations(line, step=STEP):
    """Places every few metres, and at the line's own points: x, y, height, direction."""
    s = along(line)
    at = np.unique(np.round(np.concatenate([s, np.linspace(0, s[-1], max(2, int(math.ceil(s[-1] / step)) + 1))]), 2))
    p = np.stack([np.interp(at, s, line[:, i]) for i in range(3)], axis=1)
    d = np.gradient(p[:, :2], axis=0) if len(p) > 1 else np.zeros((1, 2))
    return p, d / np.maximum(np.hypot(d[:, 0], d[:, 1]), 1e-9)[:, None], at


def over(points, body):
    """How far points (x, y, height) lie above a body (x, y, height, left, right); not a number beside it and beyond its ends."""
    a, b = body[:-1], body[1:]
    v, u = b[:, :2] - a[:, :2], points[:, None, :2] - a[None, :, :2]
    long = np.maximum(np.hypot(*v.T), 1e-9)
    t = (u * v).sum(2) / long**2
    k = np.clip(t, 0, 1)
    j = np.argmin(np.hypot(*np.moveaxis(u - k[:, :, None] * v, 2, 0)), axis=1)
    i = np.arange(len(points))
    at, side = k[i, j], (v[j, 0] * u[i, j, 1] - v[j, 1] * u[i, j, 0]) / long[j]  # (to the left)
    here = a[j] + (b[j] - a[j]) * at[:, None]
    beyond = np.abs(t[i, j] - at) * long[j]
    return np.where(
        (beyond < 0.5) & (side < here[:, 3] + 0.3) & (-side < here[:, 4] + 0.3), points[:, 2] - here[:, 2], np.nan
    )


def on_middle(points, line):
    """How far along a body's middle the place beside each point is: metres from its start."""
    a, v = line[:-1, :2], np.diff(line[:, :2], axis=0)
    t = np.clip(((points[:, None, :2] - a) * v).sum(2) / np.maximum((v**2).sum(1), 1e-9), 0, 1)
    j = np.hypot(*np.moveaxis(points[:, None, :2] - a - v * t[:, :, None], 2, 0)).argmin(1)
    return along(line)[j] + t[np.arange(len(points)), j] * np.hypot(*v[j].T)


def reaching(points, line, half):
    """Where a way is beside a body.
    - Parameters: points: along its middle; line: the body's stations; half: from its middle to its edge
    - Returns: the station before each point, how far it is on to the next one (0 to 1; not a number beside no part of the body), whether it is to the left, and how far its outer edge is from the body's middle"""
    a, v = line[:-1, :2], np.diff(line[:, :2], axis=0)
    long = np.maximum((v**2).sum(1), 1e-9)
    t = ((points[:, None, :2] - a) * v).sum(2) / long
    u = points[:, None, :2] - a - v * np.clip(t, 0, 1)[:, :, None]
    i, j = np.arange(len(points)), np.hypot(u[:, :, 0], u[:, :, 1]).argmin(1)
    side = (v[j, 0] * u[i, j, 1] - v[j, 1] * u[i, j, 0]) / np.sqrt(long[j])
    return (
        j,
        np.where(np.abs(t[i, j] - np.clip(t[i, j], 0, 1)) * np.sqrt(long[j]) < 0.05, np.clip(t[i, j], 0, 1), np.nan),
        side > 0,
        np.abs(side) + half,
    )


def off_slab(points, line, half, room):
    """How many of the points along a way are beside the body, but not on it, and so far away or so much higher or lower that it cannot be made wider for them; and those stations' edges that it has to have for the others: [(station, column, metres)]."""
    j, on, left, outer = reaching(points, line, half)
    col = np.where(left, 3, 4)
    edge = line[j, col] + (line[j + 1, col] - line[j, col]) * np.nan_to_num(on)
    high = points[:, 2] - line[j, 2] - (line[j + 1, 2] - line[j, 2]) * np.nan_to_num(on)
    out = np.isfinite(on) & (outer > edge + 0.05)
    away = out & ((outer - 2 * half > edge + room) | (high < LOW) | (high > HIGHEST)) & (outer > edge + 0.3)
    k = np.flatnonzero(out & ~away)
    return int(away.sum()), [
        (s, c, w) for q in k for s, c, w in ((j[q], col[q], outer[q]), (j[q] + 1, col[q], outer[q]))
    ]


def bodies(kinds, widths, lines, dams=()):
    """- Parameter dams: those that are no bridge but a bank: they lie on one with each other only
    - Returns: for each piece its body (or -1: its own), and the bodies: middle line (x, y, height, left, right), pieces."""
    from scipy.spatial import cKDTree

    P, D, of = [], [], []
    for i, l in enumerate(lines):
        p, d, _ = stations(l)
        P.append(p)
        D.append(d)
        of.append(np.full(len(p), i))
    P, D, of = np.concatenate(P), np.concatenate(D), np.concatenate(of)
    tree = cKDTree(P[:, :2])
    half = np.array([w / 2 + MARGIN[k] for k, w in zip(kinds, widths)])
    pairs = tree.query_pairs(16.0, output_type="ndarray")
    pairs = pairs[of[pairs[:, 0]] != of[pairs[:, 1]]]
    pairs = np.concatenate([pairs, pairs[:, ::-1]])
    a, b = pairs[:, 0], pairs[:, 1]
    # (a dam is closed between its tracks)
    dam = np.isin(np.arange(len(lines)), list(dams))
    gap = lambda i, j: np.where(dam[i] & dam[j], GAP_ON_DAM, GAP)
    d = P[b, :2] - P[a, :2]
    ahead, off = np.abs((d * D[a]).sum(1)), D[a][:, 0] * d[:, 1] - D[a][:, 1] * d[:, 0]
    ok = (
        (np.abs(P[a, 2] - P[b, 2]) <= HIGH)
        & (np.abs((D[a] * D[b]).sum(1)) >= TURN)
        & (ahead <= STEP * 0.75)
        & (np.abs(off) <= half[of[a]] + half[of[b]] + gap(of[a], of[b]))
        & (dam[of[a]] == dam[of[b]])
    )
    a, b, off = a[ok], b[ok], off[ok]
    # Which run side by side for long enough.
    count = np.bincount(of, minlength=len(lines))
    keys = np.unique(np.stack([of[a], of[b], a], axis=1), axis=0)
    pair, n = np.unique(keys[:, :2], axis=0, return_counts=True)
    find = Find(len(lines))
    for (i, j), m in zip(pair, n):
        if m >= min(30 / STEP, 0.5 * count[i]):
            find.join(int(i), int(j))
    groups = collections.defaultdict(list)
    for i in range(len(lines)):
        groups[find(i)].append(i)
    beside = collections.defaultdict(list)
    for x, y, o in zip(a.tolist(), b.tolist(), off.tolist()):
        beside[x].append((of[y], o, y))
    first = np.concatenate([[0], np.cumsum(count)])
    body, out, apart, left_it = [-1] * len(lines), [], 0, 0
    dense = functools.lru_cache(None)(lambda j: stations(lines[j], 1.0)[0])
    for members in groups.values():
        if len(members) == 1:
            continue
        left = set(members)
        while left:
            # (of two as long the first one: else it is another one whenever a piece comes to the list or goes)
            spine = max(left, key=lambda i: (count[i], -i))
            # (those it carries for most of their length need none of their own)
            on = collections.defaultdict(set)
            for x in range(first[spine], first[spine + 1]):
                for j, o, y in beside.get(x, ()):
                    on[j].add(y)
            mine = [spine] + [j for j in left if j != spine and len(on[j]) >= 0.5 * count[j]]
            while True:
                line, there = [], set(mine)
                for x in range(first[spine], first[spine + 1]):
                    spans = [(-half[spine], half[spine], P[x, 2])] + [
                        (o - half[j], o + half[j], P[y, 2]) for j, o, y in beside.get(x, ()) if j in there
                    ]
                    room = gap(spine, spine)
                    lo, hi, z = *spans[0][:2], P[x, 2]
                    for s, e, h in sorted(spans, key=lambda v: min(abs(v[0]), abs(v[1]))):
                        if s <= hi + room and e >= lo - room:
                            lo, hi, z = min(lo, s), max(hi, e), min(z, h)
                    # (under the lowest of them: the others stand on it; `off` counts to the left)
                    line.append((P[x, 0], P[x, 1], z, hi, -lo))
                line = np.array(line)
                for c in (3, 4):  # (a lane that comes or goes does so within some metres)
                    v = line[:, c]
                    line[:, c] = np.maximum(v, np.convolve(np.pad(v, 1, mode="edge"), np.ones(3) / 3, "valid"))
                # What it would hide or leave in the air somewhere has a slab of its own, and it is made again without: the worst one first.
                worst = [
                    (max(LOW - np.nanmin(d), np.nanmax(d) - HIGHEST) if np.isfinite(d).any() else 0, j)
                    for j in mine
                    for d in [over(dense(j), line)]
                ]
                bad = max(worst)
                if bad[0] <= 0 or len(mine) == 1:
                    # Nor does it carry one that leaves it: a carriageway that goes its own way from there, a ramp that climbs beside it.
                    leave = [off_slab(dense(j), line, half[j], max(LEAVES, gap(j, j))) for j in mine]
                    far = max((n, j) for (n, _), j in zip(leave, mine) if j != spine) if len(mine) > 1 else (0, 0)
                    if far[0] > AWAY:
                        mine.remove(far[1])
                        left_it += 1
                        continue
                    # (and what is a little beside it gets it under itself, to its outer edge: a parapet would stand on the lane)
                    for _, more in leave:
                        for s, c, w in more:
                            line[s, c] = max(line[s, c], w)
                    break
                if bad[1] == spine:  # (too high over one of the others: the lowest one goes)
                    lowest = min(
                        (P[y, 2] - P[x, 2], j)
                        for x in range(first[spine], first[spine + 1])
                        for j, _, y in beside.get(x, ())
                        if j in there and j != spine
                    )
                    bad = lowest
                mine.remove(bad[1])
                apart += 1
            if len(mine) > 1:
                for j in mine:
                    body[j] = len(out)
                out.append((line, mine))
            left -= set(mine)
    print(f"{apart} pieces beside others are too much higher or lower for one body, {left_it} leave it")
    # Two carriageways cut at different places: the one goes on beside the other, but on the next body, and there both would be as narrow as themselves, with a slot between them. So where each of two
    # bodies has what goes on from the other one's, one of them stays as wide as up to the other's edge. (Nothing else is widened: a gap between two bridges is one, and on a turntable dozens of tracks meet in one point.)
    tips = np.array([l[e, :3] for l in lines for e in (0, -1)])
    on = collections.defaultdict(set)
    for u, v in cKDTree(tips).query_pairs(1.0):
        if u // 2 != v // 2:
            on[u // 2].add(v // 2)
            on[v // 2].add(u // 2)
    wide = collections.defaultdict(dict)
    for n, (line, mine) in enumerate(out):
        there, spine = set(mine), mine[0]
        for q, x in enumerate(range(first[spine], first[spine + 1])):
            near = beside.get(x, ())
            for j, o, _ in near:
                if (
                    body[j] in (-1, n)
                    or len(on[j]) > 5
                    or not on[j] & there
                    or not any(
                        body[k] == body[j] for i in [spine] + [i for i, _, _ in near if i in there] for k in on[i]
                    )
                ):
                    continue
                side, edge = (3, o - half[j]) if o > 0 else (4, -o - half[j])
                if 0.15 < edge - line[q, side] <= gap(spine, j):
                    wide[n, body[j]][q, side] = edge
    # (one of the two is enough: the one that has more of the slot beside it)
    wide = {(n, m): at for (n, m), at in wide.items() if (len(at), -n) > (len(wide.get((m, n), ())), -m)}
    for (n, _), at in wide.items():
        for (q, side), edge in at.items():
            # (a little onto the other: `thin` may take away so much)
            out[n][0][q, side] = max(out[n][0][q, side], edge + 0.3)
    print(f"{len(wide)} bodies stay wide up to the next one, where their other half goes on")
    return body, out


def joins(kinds, widths, lines):
    """For each piece: 1 when another one goes on at its first end, 2 at its last, 3 at both. The others end on the land."""
    from scipy.spatial import cKDTree

    def looked(l):
        """Its places, and at both ends the way on and how it climbs."""
        ways = []
        for e, inner, q in ((l[0], l[1], l[::-1]), (l[-1], l[-2], l)):
            d = e[:2] - inner[:2]
            # (a funicular's goes on as steep as it is; how far off is measured across it)
            ways.append([*(d / max(1e-9, math.hypot(*d))), heading(q)[5]])
        return stations(l, 2.0)[0], ways

    each = [bridge_gaps.once("joins", looked, l) for l in lines]
    P, of = np.concatenate([p for p, _ in each]), np.repeat(np.arange(len(lines)), [len(p) for p, _ in each])
    half = np.array([w / 2 + MARGIN[k] for k, w in zip(kinds, widths)])
    ends, out = np.concatenate([l[[0, -1]] for l in lines]), np.array([w for _, ways in each for w in ways])
    found = np.zeros(len(lines), int)
    n, near = bridge_gaps.pairs(cKDTree(P[:, :2]), ends[:, :2], 8.0)
    other = of[near] != n // 2
    n, near = n[other], near[other]
    d, up, way = P[near, :2] - ends[n, :2], P[near, 2] - ends[n, 2], out[n]
    ahead, side = d[:, 0] * way[:, 0] + d[:, 1] * way[:, 1], np.abs(d[:, 0] * way[:, 1] - d[:, 1] * way[:, 0])
    on = (
        (ahead > 1)
        & (side < half[of[near]] + 0.3)
        & ((np.abs(up) < 1.2) | (np.abs(up - way[:, 2] * ahead) < 1.2 * np.hypot(1, way[:, 2])))
    )
    np.bitwise_or.at(found, n[on] // 2, 1 << (n[on] % 2))
    free = [(i, e) for i in range(len(lines)) for e in (0, 1) if not found[i] >> e & 1]
    for (i, e), there in zip(free, bridge_gaps.on_another(widths, lines, free)):
        found[i] |= int(there) << e
    return found.tolist()


def on(line, e, by):
    """A line with `by` metres more at its end `e`."""
    q = line if e else line[::-1]
    x, y, z, dx, dy, up, _ = heading(q)
    q = np.concatenate([q, [[x + dx * by, y + dy * by, z + up * by]]])
    return q if e else q[::-1]


def led_on(ids, kinds, widths, lines, joined, survey, cache):
    """The survey ends a bridge at its abutment, the land's model has a slope there: between them there is a hole of some metres. Ends that hang over the land are led on, as steep as they are, to where the land
    crosses their height; those of roads and rails already when they hang so little that the app would bring them down. When in doubt an end stays as it is: a short gap is better than a deck through a house. So do those the land does not come up to, and those with a word in `bridge-ends.json`.
    - Returns: by piece and end (0, 1), the metres, and the rows of `bridge-ends.json`"""
    from scipy.spatial import cKDTree

    ends = []
    for i, l in enumerate(lines):
        for e in (0, 1):
            if not joined[i] >> e & 1:
                ends.append((i, e, *heading(l if e else l[::-1])))
    ends = np.array(ends)
    over = ends[:, 4] - land(ends[:, 2:4])
    print(f"{len(ends)} ends meet the land, for {np.isnan(over).sum()} of them it has no height")
    # (the service answers in steps of 2 m: near the limit it is asked for what lies between them)
    near = np.flatnonzero(over > -1)
    over[near] = ends[near, 4] - surface(ends[near, 2:4])
    ways = np.array(kinds)[ends[:, 0].astype(int)]
    rides = (ways != PATH) & (ways != STAIRS)
    these = over > np.where(rides, DIVES, HANGS)
    hang, over, rides = ends[these], over[these], rides[these]
    t = np.arange(REACH + 1)
    under = surface((hang[:, None, 2:4] + hang[:, None, 5:7] * t[None, :, None]).reshape(-1, 2)).reshape(len(hang), -1)
    high = under - hang[:, 4:5] - hang[:, 7:8] * t

    # The metre at which each is led to the land, 0: none. Where it is all but level with them; or where it is 0.6 m lower, if that is not much further on.
    def first(low):
        c = high >= low
        c[:, 0] = False
        return np.where(c.any(1), c.argmax(1), 99)

    last, level = first(-0.6), first(-0.1)
    last = np.where(rides & (level <= np.maximum(SOON, last + 3)) & (level <= REACH), level, last)
    last[
        (last == 99)
        | (over <= HANGS) & ((last > SOON) | (high[np.arange(len(hang)), np.minimum(last, REACH)] < 0.5 - over))
    ] = 0
    P, of = [], []
    for i, l in enumerate(lines):
        p, _, _ = stations(l, 1.0)
        P.append(p)
        of.append(np.full(len(p), i))
    P, of = np.concatenate(P), np.concatenate(of)
    tree, wide = cKDTree(P[:, :2]), np.array(widths)

    # (what the maps have at a place stays the same from one time to the next)
    known = pathlib.Path(cache) / "things.json"
    asked = json.loads(known.read_text()) if known.exists() else {}

    def there(ring):
        k = " ".join(f"{v:.1f}" for v in np.ravel(ring))
        if k not in asked:
            asked[k] = things(ring)
        return asked[k]

    def why_not(h, u, by):
        i, e = int(h[0]), int(h[1])
        if (ids[i][:8], e) in BY_EYE:
            return BY_EYE[ids[i][:8], e]
        if kinds[i] == STAIRS:
            return "stairs"
        if abs(h[7]) > 0.2:
            return "steep"
        if kinds[i] == PATH and by > 5:
            return "long path"
        # (two that end at one switch are led on both: the one is no other bridge in the other's way)
        twins = {
            int(o[0])
            for o in ends[np.hypot(*(ends[:, 2:4] - h[2:4]).T) < 1]
            if o[0] != i and o[5:7] @ h[5:7] > 0.9 and abs(o[4] - h[4]) < 0.5
        }
        for a in np.arange(1, by + 1):
            q = h[2:4] + h[5:7] * a
            near = np.array([k for k in tree.query_ball_point(q, 8.0) if of[k] != i and of[k] not in twins], int)
            if (
                len(near)
                and (
                    (np.hypot(*(P[near, :2] - q).T) < wide[of[near]] / 2 + 0.3)
                    & (np.abs(P[near, 2] - h[4] - h[7] * a) < 1.5)
                ).any()
            ):
                return "bridge"
        # (and 30 cm to both sides of the new part)
        a, by = h[2:4] - h[5:7] * 0.3, by + 0.6
        ring = strip(a, h[5:7], by, widths[i])
        # (what runs across at the deck's own height is the road along the bank)
        for what, at in crossed(ring, a, a + h[5:7] * by, there(ring)):
            if what == "house" or what != "water" and -ROOM < np.interp(at - 0.3, t, u) < -2.5:
                return what

    up = np.flatnonzero(last)
    last = last[up]
    # (between two metres the land is not straight either: it is looked at every 5 cm, and the end is just before it, for at a cliff the 3 cm the file rounds by are half a metre of height)
    a = last[:, None] - 1 + np.arange(21) / 20
    fine = (
        surface((hang[up, None, 2:4] + hang[up, None, 5:7] * a[:, :, None]).reshape(-1, 2)).reshape(a.shape)
        - hang[up, 4:5]
        - hang[up, 7:8] * a
    )
    found = [
        (hang[n], high[n], a[j, max(0, (fine[j] > 0).argmax() - 2)] if (fine[j] > 0).any() else a[j, -1])
        for j, n in enumerate(up)
    ]
    with ThreadPoolExecutor(8) as p:
        words = list(p.map(lambda f: why_not(*f), found))
    known.write_text(json.dumps(asked))
    # Straight on is not where its way goes: it turns, or joins another road. That one gets what is missing along its own line (`bridge_gaps.onward`), or a ramp.
    new = np.array([[*(h[2:4] + h[5:7] * by), h[4] + h[7] * by] for h, _, by in found])
    beside = bridge_ends.off_its_way(
        new, np.isin([kinds[int(h[0])] for h, *_ in found], (RAIL, NARROW, TRAM)), *survey[:2]
    )
    words = [
        w or ("bend" if o > ASIDE and by > 2 and kinds[int(h[0])] not in (PATH, STAIRS) else None)
        for w, o, (h, _, by) in zip(words, beside, found)
    ]
    grows = collections.defaultdict(list)
    for (h, _, by), w in zip(found, words):
        if not w:
            grows[int(h[0])].append((by, int(h[1])))
    out, rows = {}, []
    for (h, _, by), w in zip(found, words):
        i, e = int(h[0]), int(h[1])
        # (one that would more than double: only its shorter end, if that alone is not too long either)
        if not w and sum(g[0] for g in grows[i]) > h[8] and (by > h[8] or (by, e) != min(grows[i])):
            w = "short"
        by = max(0.1, round(by, 2))
        if not w:
            out[i, e] = by
        rows.append(
            ((i, e), [ids[i][:8], e, round(h[2], 1), round(h[3], 1), 0 if w else by, w or KIND_NAMES[kinds[i]]])
        )
    print(
        f"{(over > HANGS).sum()} hang more than {HANGS} m over it, {(over <= HANGS).sum()} of roads and rails more than {DIVES}; to {len(found)} it comes up within {REACH} or {SOON} m; {len(out)} are led on, by {np.median(list(out.values())):.1f} m and at most {max(out.values()):.1f}; left: "
        + ", ".join(f"{n} {w}" for w, n in collections.Counter(r[5] for _, r in rows if not r[4]).most_common())
    )
    for (i, e), by in out.items():
        lines[i] = on(lines[i], e, by)
    return out, rows


def settle(kinds, widths, lines, room=1.2):
    """Rails in a road are as high as the road: measured for themselves they are some decimetres over or under it."""
    from scipy.spatial import cKDTree

    P, D, of = [], [], []
    for i, l in enumerate(lines):
        if MOTORWAY <= kinds[i] <= LANE:
            p, d, at = stations(l, 2.0)
            P.append(p)
            D.append(np.column_stack([d, np.gradient(p[:, 2], at) if len(at) > 1 else np.zeros(len(p))]))
            of.append(np.full(len(p), i))
    P, D, of = np.concatenate(P), np.concatenate(D), np.concatenate(of)
    tree, half, n = cKDTree(P[:, :2]), np.array(widths) / 2, 0
    for i, l in enumerate(lines):
        if kinds[i] != TRAM:
            continue
        for j in range(len(l)):
            best = None
            for q in tree.query_ball_point(l[j, :2], 9.0):
                d = l[j, :2] - P[q, :2]
                side, ahead = abs(d[0] * D[q, 1] - d[1] * D[q, 0]), d @ D[q, :2]
                if (
                    side < half[of[q]] + 0.5
                    and abs(ahead) < 2.5
                    and abs(P[q, 2] - l[j, 2]) < room
                    and (best is None or abs(ahead) < best[0])
                ):
                    best = abs(ahead), P[q, 2] + ahead * D[q, 2]
            if best:
                l[j, 2], n = best[1] + 0.05, n + 1
    return n


def thin(line, tol):
    """The points a line (any numbers after x and y) needs, each column within its tolerance."""
    keep, stack, s = {0, len(line) - 1}, [(0, len(line) - 1)], along(line)
    while stack:
        i, j = stack.pop()
        if j < i + 2:
            continue
        t = ((s[i + 1 : j] - s[i]) / max(1e-9, s[j] - s[i]))[:, None]
        e = (np.abs(line[i + 1 : j] - (line[i] + (line[j] - line[i]) * t)) / tol).max(1)
        k = int(np.argmax(e))
        if e[k] > 1:
            keep.add(i + 1 + k)
            stack += [(i, i + 1 + k), (i + 1 + k, j)]
    return sorted(keep)


def write(all_, body, joined, bods, struct_of, opens=(), climbs=(), margins=(), painted=(), builds={}):
    """The file (`bridge_file.py` says what is in it). - Parameters: margins, painted: of each piece, `bridge_file.held`; builds: what holds them, by ("body" | "piece", number)"""
    on = {body[i] for i in climbs if body[i] >= 0}
    cols = [
        varints([len(p[5]) for p in all_]),
        bytes(p[2] | j << 4 | (p[0] >= 2 * NEW) << 6 | (i in opens) << 7 for i, (p, j) in enumerate(zip(all_, joined))),
        bytes(
            struct_of.get(-p[0] if p[2] in (RAIL, NARROW, TRAM) else p[0], 0) | (i in climbs) << 7
            for i, p in enumerate(all_)
        ),
        varints([round(p[3] * 100) for p in all_]),
        b"".join(struct.pack("<I", int(p[1].strip("{")[:8], 16)) for p in all_),
        varints([b + 1 for b in body]),
    ]
    cols += [
        deltas([np.rint(p[5][:, i] * f).astype(np.int64) for p in all_]) for i, f in ((0, 4e6), (1, 4e6), (2, 100))
    ]
    cols += [varints([len(b[0]) for b in bods]), bytes(b[1] | (n in on) << 7 for n, b in enumerate(bods))]
    cols += [
        deltas([np.rint(b[0][:, i] * f).astype(np.int64) for b in bods])
        for i, f in ((0, 4e6), (1, 4e6), (2, 100), (3, 100), (4, 100))
    ]
    return bridge_file.pack(len(all_), len(bods), cols + bridge_file.held(margins, painted, builds))


def held(all_, body, joined, bods, struct_of, carriers, survey, cache):
    """What holds them: {("body" | "piece", number): `Build`}. (`struct_of` gets what the table of known bridges says.)"""
    of = lambda p: struct_of.get(-p[0] if p[2] in (RAIL, NARROW, TRAM) else p[0], 0)
    structure = [STRUCTURES[(bods[i][1] & 15) if what == "body" else of(all_[i])] for what, i in carriers.keys]
    on = collections.defaultdict(collections.Counter)
    for p, b in zip(all_, body):
        on[b][p[2]] += 1
    kinds = [on[i].most_common(1)[0][0] if what == "body" else all_[i][2] for what, i in carriers.keys]
    found, named, whole = bridge_build.builds(
        carriers,
        kinds,
        structure,
        survey,
        bridge_sources.pillars(cache),
        bridge_sources.osm(cache)["supports"],
        json.loads(KNOWN.read_text()),
        pathlib.Path(cache) / "carriers-land.npz",
    )
    for n, s in named.items():
        what, i = carriers.keys[n]
        if what == "body":
            bods[i] = bods[i][0], bods[i][1] & ~15 | STRUCTURES.index(s)
        else:
            struct_of[-all_[i][0] if all_[i][2] in (RAIL, NARROW, TRAM) else all_[i][0]] = STRUCTURES.index(s)
    return as_one(
        all_,
        body,
        joined,
        bods,
        carriers,
        whole,
        [named.get(n) or s for n, s in enumerate(structure)],
        {carriers.keys[n]: b for n, b in found.items()},
    )


def seam(a, b):
    """Two parts of a deck (longitude, latitude, height, left, right) that meet in one point, which has the wider one's width: the other one has its own again half a metre on, and not only at its far end.
    - Returns: both, with that point"""
    wide = np.maximum(a[-1, 3:], b[0, 3:])

    def own(line):
        long = float(np.hypot(*np.diff(np.column_stack(metres(line[:2, 0], line[:2, 1])), axis=0)[0]))
        return [line[0] + (line[1] - line[0]) * 0.5 / long] if (wide - line[0, 3:]).max() > 0.05 and long > 1 else []

    return np.array([*a[:-1], *own(a[::-1]), [*a[-1, :3], *wide]]), np.array([[*b[0, :3], *wide], *own(b), *b[1:]])


def as_one(all_, body, joined, bods, carriers, whole, words, builds):
    """One body for the parts the survey cuts a bridge into that has one great arch or hangs from ropes, so that it is built as the one it is. `body` and `bods` are changed.
    - Parameters: whole: {carrier: the parts one after the other, and whether each runs the other way}; words: the structure of each carrier; builds: what holds them, that of such a one under its first part's key
    - Returns: `builds`, by the new numbers of the bodies"""
    for n, parts in whole.items():
        lines, again, bits, word = [], [], [], next(words[m] for m, _ in parts if words[m])
        for m, back in parts:
            what, i = carriers.keys[m]
            u = carriers.first[m]
            if what == "body":
                line, bit, on = bods[i][0], bods[i][1] >> 4 & 3, [j for j, b in enumerate(body) if b == i]
            else:
                line, bit, on = (
                    np.column_stack(
                        [
                            all_[i][5],
                            np.full(len(all_[i][5]), carriers.left[u]),
                            np.full(len(all_[i][5]), carriers.right[u]),
                        ]
                    ),
                    joined[i],
                    [i],
                )
            if back:
                line, bit = line[::-1][:, [0, 1, 2, 4, 3]], bit >> 1 | (bit & 1) << 1
            # (they meet in one point)
            again.append(
                int(
                    bool(lines)
                    and bridge_gaps.run(np.column_stack(metres(*np.array([lines[-1][-1], line[0]])[:, :2].T)))[-1]
                    <= 0.3
                )
            )
            if again[-1]:
                lines[-1], line = seam(lines[-1], line)
            lines.append(line)
            bits.append(bit)
            for j in on:
                body[j] = len(bods)
        build = builds.pop(carriers.keys[parts[0][0]], None)
        if build:
            builds["body", len(bods)] = build
        bods.append(
            (
                np.concatenate([l[n:] for l, n in zip(lines, again)]),
                STRUCTURES.index(word) | (bits[0] & 1 | bits[-1] & 2) << 4,
            )
        )
    used = sorted({b for b in body if b >= 0})
    to = {b: n for n, b in enumerate(used)}
    body[:], bods[:] = [to.get(b, -1) for b in body], [bods[b] for b in used]
    return {(w, to[i] if w == "body" else i): b for (w, i), b in builds.items() if w == "piece" or i in to}


def without_deck(ids, kinds, widths, lines, survey, cache):
    """The parts of ways that hang over the land where no deck is, as pieces, and `bridge-gaps.json` with those that get none. One with an end in the air, where no other deck goes on either, is left out: rather none than one that floats."""
    rail, road, water = survey
    decks, out, left, dams = bridge_gaps.Decks(kinds, lines, ids), [], [], set()
    trains, cars = (bridge_gaps.Seen(bridge_sources.osm(cache)["ways"], rails) for rails in (True, False))
    for name, l, places, rides, kind, seen in (
        ("rail", rail, bridge_gaps.rail_places(rail, cache), True, bridge_gaps.rail_kind, trains),
        ("road", road, bridge_gaps.road_places(road, rail, water, cache, cars), False, bridge_gaps.road_kind, cars),
    ):
        new, no, some = bridge_gaps.cut(
            l, places, decks, rides, kind, pathlib.Path(cache) / f"{swiss_lines.EDITION}-{name}-cuts.npz", seen
        )
        out += new
        dams |= some
        for (i, a, b), w in no.items():
            j = a + int(np.nanargmax(places.over[a:b]))
            left.append(
                [
                    name,
                    f"{l.t['id'][i]:08X}",
                    round(places.p[j, 0], 1),
                    round(places.p[j, 1], 1),
                    round(places.s[b - 1] - places.s[a], 1),
                    round(float(places.over[j]), 1),
                    w,
                ]
            )
        print(
            f"{name}: {len(new)} parts of ways hang over the land without a bridge and get one ({sum(bridge_gaps.run(n[3])[-1] for n in new) / 1000:.1f} km); left: "
            + (", ".join(f"{n} {w}" for w, n in collections.Counter(no.values()).most_common()) or "none")
        )
    # (where a bridge was led on straight and its road turns, the road's own line is a little beside it)
    twice = {
        n - len(lines)
        for n, _, _ in bridge_gaps.doubles(
            [*kinds, *(n[1] for n in out)],
            [*widths, *(n[2] for n in out)],
            [*lines, *(n[3] for n in out)],
            [n >= len(lines) for n in range(len(lines) + len(out))],
        )
    }
    out = [o for n, o in enumerate(out) if n not in twice]
    print(f"{len(twice)} of them would lie on another deck and are left out")
    over = {}
    while True:
        joined = joins([*kinds, *(n[1] for n in out)], [*widths, *(n[2] for n in out)], [*lines, *(n[3] for n in out)])[
            len(lines) :
        ]
        ends = [(n, e) for n, j in enumerate(joined) for e in (0, 1) if not j >> e & 1]
        p = np.array([out[n][3][-e] for n, e in ends])
        ask = [k for k, q in enumerate(p) if tuple(q) not in over]
        for k, o in zip(ask, p[ask, 2] - surface(p[ask, :2]) if ask else ()):
            over[tuple(p[k])] = o
        beside = bridge_gaps.Beside([*lines, *(n[3] for n in out)], [*widths, *(n[2] for n in out)])
        air = {
            n
            for (n, _), q in zip(ends, p)
            if over[tuple(q)] > bridge_gaps.ends_at_most(out[n][1]) and not beside(len(lines) + n, q)
        }
        if not air:
            break
        for n in air:
            i, k, _, q = out[n]
            (x, y, _), long = q[len(q) // 2], bridge_gaps.run(q)[-1]
            left.append(
                [
                    "rail" if k in (RAIL, NARROW, TRAM) else "road",
                    f"{i:08X}",
                    round(x, 1),
                    round(y, 1),
                    round(long, 1),
                    round(float(max(over[tuple(v)] for v in (q[0], q[-1]) if tuple(v) in over)), 1),
                    "in the air",
                ]
            )
        out = [o for n, o in enumerate(out) if n not in air]
    print(f"{len(out)} of them, {sum(w[-1] == 'in the air' for w in left)} left out because an end would be in the air")
    every, flat = [*ids, *(n[0] for n in out)], [*lines, *(n[3] for n in out)]
    more = bridge_gaps.climbing(
        rail, every, flat, joins([*kinds, *(n[1] for n in out)], [*widths, *(n[2] for n in out)], flat)
    )
    out += bridge_gaps.single([m[2] for m in more])
    print(
        f"{len(more)} ends of funiculars go on along the track to the land, by {np.median([bridge_gaps.run(m[2][3])[-1] - bridge_gaps.ONTO for m in more]):.1f} m"
    )
    named = lambda: (
        [*ids, *(n[0] for n in out)],
        [*kinds, *(n[1] for n in out)],
        [*widths, *(n[2] for n in out)],
        [*lines, *(n[3] for n in out)],
    )
    links = []
    while more := bridge_gaps.linked(road, *(now := named()[1:]), joins(*now)):
        out, links = out + more, links + more
    more, no = bridge_gaps.onward(rail, road, *(now := named()), joins(*now[1:]), {(int(i, 16), e) for i, e in BY_EYE})
    out += (more := bridge_gaps.single(more))
    print(
        f"{len(links)} roads that ended in the air beside another one on a bridge are joined to it along the survey's link"
    )
    print(
        f"{len(more)} ends in the air go on along their way to the land, by {np.median([bridge_gaps.run(m[3])[-1] for m in more]):.1f} m; left: "
        + ", ".join(f"{n} {w}" for w, n in collections.Counter(m[5] for m in no).most_common())
    )
    left += [
        [
            "rail" if k in (RAIL, NARROW, TRAM) else "road",
            f"{i:08X}",
            round(float(q[0]), 1),
            round(float(q[1]), 1),
            long,
            round(over, 1),
            w,
        ]
        for i, k, q, long, over, w in no
    ]
    # (and what a landmark has in its own model)
    for i, k, _, q in out:
        if i in IN_A_MODEL:
            left.append(
                [
                    "road",
                    f"{i:08X}",
                    *(round(float(v), 1) for v in q[len(q) // 2, :2]),
                    round(float(bridge_gaps.run(q)[-1]), 1),
                    0,
                    IN_A_MODEL[i],
                ]
            )
    out = [n for n in out if n[0] not in IN_A_MODEL]
    GAPS.write_text("[\n" + ",\n".join(json.dumps(r) for r in sorted(left)) + "\n]\n")
    print(f"{len(dams)} tracks lie on a dam between two bridges")
    return out, {n[0] for n in links}, dams


def behind(all_, flat, kinds, widths, joined, struct_of, survey, cache):
    """What lies between a bridge and the land (`bridge_ends.py`): deck under the land is taken away, and where the way behind the abutment is over the land it gets a ramp. All lists are changed.
    - Returns: the numbers of the ramps, and {(piece, end): metres taken away}"""
    joined = fixed([p[1].strip("{") for p in all_], joined)
    away = bridge_ends.trimmed(kinds, flat, joined)
    cut = sorted({i for i, _ in away})
    for i, q in zip(cut, lonlat(flat[i] for i in cut)):
        all_[i] = (*all_[i][:5], q)
    print(
        f"{len(away)} ends lay under the land and are taken back to it, by {np.median(list(away.values()) or [0]):.1f} m"
    )
    found, words = bridge_ends.ramps(
        *survey, [int(p[1].strip("{")[:8], 16) for p in all_], kinds, widths, flat, joined, cache
    )
    found = [f for f in found if f[0] not in IN_A_MODEL]
    # (one that has lost what it led to, for that lies on another deck, would end in the air)
    while True:
        there = joins(
            [*kinds, *(f[1] for f in found)], [*widths, *(f[2] for f in found)], [*flat, *(f[3] for f in found)]
        )[len(flat) :]
        ends = [(n, f[3][-e]) for n, (f, j) in enumerate(zip(found, there)) for e in (0, 1) if not j >> e & 1]
        p = np.array([q for _, q in ends]).reshape(-1, 3)
        air = {n for (n, _), o in zip(ends, p[:, 2] - surface(p[:, :2])) if o > bridge_gaps.FALLS}
        if not air:
            break
        words["ends in the air"] += len(air)
        found = [f for n, f in enumerate(found) if n not in air]
    for n, ((i, k, w, q, how), there) in enumerate(zip(found, lonlat(f[3] for f in found))):
        all_.append((3 * NEW + n, f"{{{i:08X}", k, w, None, there))
        flat.append(q)
        kinds.append(k)
        widths.append(w)
        struct_of[-(3 * NEW + n) if k in (RAIL, NARROW, TRAM) else 3 * NEW + n] = STRUCTURES.index(how)
    print(
        f"{len(found)} ramps lead from a bridge to the land ({sum(bridge_gaps.run(f[3])[-1] for f in found) / 1000:.1f} km), {sum(f[4] == 'dam' for f in found)} of them between walls, for a slope would lie on a road, a track or a house; the ends: "
        + ", ".join(f"{n} {w}" for w, n in words.most_common())
    )
    return {3 * NEW + n for n in range(len(found))}, away


def sunk(bods, flat):
    """Takes the bodies down where something that runs on them lies in them, but not so far that something else on them would hang in the air. - Returns: how many"""
    n = 0
    for line, mine in bods:
        low, own = np.zeros(len(line)), along(line)
        for j in mine if len(mine) > 1 else ():
            p = stations(flat[j], 1.0)[0]
            d = over(p, line)
            # (what lies deeper is on its way down beside it: the body would sag for it, and hide it all the same)
            deep = (d < -0.2) & (d > 2 * LOW)
            for at, u in zip(on_middle(p[deep], line) if deep.any() else (), d[deep]):
                # (as much on both sides of it, and ever less further on: along the body's middle, for on a wide one the way is far from it)
                low = np.maximum(low, (-0.1 - u) * np.clip(2.5 - np.abs(own - at) / STEP, 0, 1))
        for j in mine if low.any() else ():
            p = stations(flat[j], 1.0)[0]
            d = over(p, line)
            for at, u in zip(on_middle(p, line)[d > 0], d[d > 0]):
                near = np.abs(own - at) <= STEP
                low[near] = np.minimum(low[near], max(0.0, HIGHEST + 0.1 - u))
        n += low.any()
        line[:, 2] -= low
    return n


def wide_as(all_, flat, body, bods, banks, cache):
    """The bridges as wide as they are (`bridge_widths.py`): the bodies' sides, what is beside the way of a piece on its own, and a body for one whose width changes. `body` and `bods` are changed.
    - Returns: the pieces (a path's bridge may be narrower than its class has it), metres beside each to the left and to the right, and the carriers"""
    given = [(("body", n), line[:, :3], line[:, 3], line[:, 4]) for n, (line, _) in enumerate(bods)]
    given += [(("piece", i), flat[i], *(p[3] / 2 + MARGIN[p[2]],) * 2) for i, p in enumerate(all_) if body[i] < 0]
    c, margins, all_ = bridge_build.Carriers(given), [[MARGIN[p[2]]] * 2 for p in all_], list(all_)
    L, R, source = bridge_widths.widened(
        c, [bridge_sources.outlines(cache), [r for _, r in bridge_sources.osm(cache)["areas"]]]
    )
    more, narrow = 0, 0
    for n, (what, i) in enumerate(c.keys):
        u, v = c.first[n], c.first[n + 1]
        if source[n] < 0 or i in banks and what == "piece" or what == "body" and bods[i][1][0] in banks:
            continue
        if what == "body":
            r = bridge_gaps.run(bods[i][0])
            # (what runs on it stays on it)
            for col, new in ((3, L), (4, R)):
                bods[i][0][:, col] = np.maximum(bods[i][0][:, col], np.interp(r, c.s[u:v], new[u:v]))
            c.left[u:v], c.right[u:v] = np.maximum(c.left[u:v], L[u:v]), np.maximum(c.right[u:v], R[u:v])
            continue
        p, l, r = all_[i], L[u:v], R[u:v]
        w, least, total = p[3], 0.15 if p[2] in (PATH, STAIRS) else 0.3, float(np.median(l + r))
        if total < w + 2 * least and p[2] not in (RAIL, NARROW, TRAM):
            w = round(max(0.6 * w, 0.8, total - 2 * least), 2)
            narrow += w < p[3]
            all_[i] = (*p[:3], w, *p[4:])
        if len(l) > 20 and np.ptp(np.percentile(l + r, [5, 95])) > 1.5:
            s = np.unique(
                np.concatenate([np.linspace(0, c.s[v - 1], int(c.s[v - 1] / STEP) + 2), bridge_gaps.run(flat[i])])
            )
            line = np.column_stack(
                [
                    bridge_gaps.at(flat[i], s),
                    np.maximum(np.interp(s, c.s[u:v], l), w / 2 + least),
                    np.maximum(np.interp(s, c.s[u:v], r), w / 2 + least),
                ]
            )
            body[i], more = len(bods), more + 1
            c.keys[n] = "body", len(bods)
            bods.append((line, [i]))
        else:
            margins[i] = [max(least, float(np.median(x)) - w / 2) for x in (l, r)]
            l = np.full(v - u, margins[i][0] + w / 2)
            r = np.full(v - u, margins[i][1] + w / 2)
        c.left[u:v], c.right[u:v] = l, r
    print(
        f"{(source == 0).sum()} of {len(source)} are as wide as the cadastral survey's outline, {(source == 1).sum()} as OpenStreetMap's; {more} get wider or narrower on the way, {narrow} are narrower than the class of their way"
    )
    return all_, margins, c


def indoors(all_, flat, bods, margins, c, survey, cache):
    """A covered bridge's deck ends at the walls of its house, not under the eaves (`bridge_walls.py`). `bods`, `margins` and `c`, the carriers, are changed.
    - Returns: the pieces, the ways narrower where they have to be, and which bodies are in a house"""
    roofed, all_ = bridge_walls.covered(survey), list(all_)
    its = [i for i, p in enumerate(all_) if int(p[1].strip("{")[:8], 16) in roofed]
    # (what lies on one body with a way in the open is left alone)
    one = [n for n, (what, i) in enumerate(c.keys) if set(bods[i][1] if what == "body" else [i]) <= set(its)]
    found, less, narrow, inside = bridge_walls.houses(cache, survey), 0, 0, set()
    for n in one:
        (what, i), u, v = c.keys[n], c.first[n], c.first[n + 1]
        if (r := bridge_walls.room(c.lines[n][:, :3], found)) is None:
            continue
        s, left, right = r[0], r[1] - bridge_walls.AIR, r[2] - bridge_walls.AIR
        was, alone = (c.left[u:v].copy(), c.right[u:v].copy()), what == "piece" or len(bods[i][1]) == 1
        # (a way alone goes on as wide as the narrowest place lets it, but for a corner or two)
        l, r = (float(np.quantile(x, 0.05)) for x in (left, right))
        w = 0
        if alone:
            j = i if what == "piece" else bods[i][1][0]
            p = all_[j]
            w = p[3] if p[2] in (RAIL, NARROW, TRAM) else min(p[3], round(max(0.8, 2 * min(l, r)), 2))
            narrow += w < p[3]
            all_[j] = (*p[:3], w, *p[4:])
        if what == "body":
            line = bods[i][0]
            at = bridge_gaps.run(line)
            inside.add(i)
            for col, new in ((3, left), (4, right)):
                line[:, col] = np.minimum(
                    line[:, col], np.maximum([new[np.abs(s - a) <= STEP].min(initial=np.inf) for a in at], w / 2)
                )
            c.left[u:v], c.right[u:v] = (np.interp(c.s[u:v], at, line[:, col]) for col in (3, 4))
        else:
            margins[i] = [
                math.floor(10 * max(0.0, min(x, m + p[3] / 2) - w / 2)) / 10 for x, m in zip((l, r), margins[i])
            ]
            c.left[u:v], c.right[u:v] = margins[i][0] + w / 2, margins[i][1] + w / 2
        less += (c.left[u:v] < was[0] - 0.05).any() or (c.right[u:v] < was[1] - 0.05).any()
    print(
        f"{len(its)} covered bridges, {len(found)} houses of theirs: {less} decks are narrower than they were, up to the walls, {narrow} ways with them"
    )
    return all_, inside


def fixed(ids, joined):
    """`joined`, as if other pieces went on at both ends of those that keep their line (`MODELLED`)."""
    return [j | 3 * (int(i[:8], 16) in MODELLED) for i, j in zip(ids, joined)]


def make(all_, struct_of, survey, cache):
    # (those of one place together: the steps between them are small)
    tile = lambda l: (int((l[0, 0] - 5.9) / 0.05), int((l[0, 1] - 45.8) / 0.035))
    all_ = sorted(all_, key=lambda p: (tile(p[5]), p[2] > 1, p[0]))
    flat = flat_all(p[5] for p in all_)
    kinds, widths = [p[2] for p in all_], [p[3] for p in all_]
    print(f"{settle(kinds, widths, flat)} points of rails lie in a road")
    joined = joins(kinds, widths, flat)
    # (this asks for every end's surroundings: the answer is kept for the next time, as long as the pieces and `led_on` are the same)
    ids, kept = [p[1].strip("{") for p in all_], pathlib.Path(cache) / "ends.json"
    of = zlib.crc32(
        repr((ids, kinds, widths, joined, BY_EYE, inspect.getsource(led_on))).encode()
        + np.concatenate(flat).round(2).tobytes()
    )
    if kept.exists() and (was := json.loads(kept.read_text()))["of"] == of:
        grown, rows = {(i, e): by for i, e, by in was["grown"]}, [(tuple(w), r) for w, r in was["rows"]]
        for (i, e), by in grown.items():
            flat[i] = on(flat[i], e, by)
    else:
        grown, rows = led_on(ids, kinds, widths, flat, fixed(ids, joined), survey, cache)
        kept.write_text(json.dumps({"of": of, "grown": [(i, e, by) for (i, e), by in grown.items()], "rows": rows}))

    def longer(i):
        """The survey's own, and a new end in the same direction."""
        p = all_[i][5][:, :2]
        k = np.array([math.cos(math.radians(p[0, 1])), 1]) * 111320
        for e in (0, 1):
            if (i, e) in grown:
                q = p if e else p[::-1]
                s = np.concatenate([[0], np.cumsum(np.hypot(*(np.diff(q, axis=0) * k).T))])
                d = (q[-1] - [np.interp(max(0, s[-1] - 6), s, q[:, c]) for c in (0, 1)]) * k
                q = np.concatenate([q, [q[-1] + d / math.hypot(*d) * grown[i, e] / k]])
                p = q if e else q[::-1]
        return p

    all_ = [(*p[:5], np.column_stack([longer(i), l[:, 2]])) for i, (p, l) in enumerate(zip(all_, flat))]
    new, links, dams = without_deck([int(p[1].strip("{")[:8], 16) for p in all_], kinds, widths, flat, survey, cache)
    own = {id(p): i for i, p in enumerate(all_)}
    flat = {id(p): l for p, l in zip(all_, flat)}
    for n, (i, k, w, q) in enumerate(new):
        all_.append((2 * NEW + n, f"{{{i:08X}", k, w, None, np.column_stack([*degrees(q[:, 0], q[:, 1]), q[:, 2]])))
        flat[id(all_[-1])] = q
    all_ = sorted(all_, key=lambda p: (tile(p[5]), p[2] > 1, p[0]))
    flat, kinds, widths = [flat[id(p)] for p in all_], [p[2] for p in all_], [p[3] for p in all_]
    joined = joins(kinds, widths, flat)

    def close(joined):
        """Where a deck stops a little before the next one it is led up to it."""
        shut = bridge_gaps.open_gaps(kinds, flat, joined)
        for i, e, q in shut:
            flat[i] = np.concatenate([flat[i], [q]] if e else [[q], flat[i]])
            p, new = all_[i], [[*degrees(q[0], q[1]), q[2]]]
            all_[i] = (*p[:5], np.concatenate([p[5], new] if e else [new, p[5]]))
            if id(p) in own:
                own[id(all_[i])] = own.pop(id(p))
        print(f"{len(shut)} open joints between two decks are closed")

    close(joined)

    # (a link is no deck of its own but the end of the road that comes along it)
    def bend(n, e, to):
        keep, new = bridge_gaps.led_round(flat[n], e, to)
        way, lonlat = lambda l: l if e else l[::-1], np.column_stack([*degrees(new[:, 0], new[:, 1]), new[:, 2]])
        flat[n], q = way(np.concatenate([way(flat[n])[:keep], new])), all_[n]
        all_[n] = (*q[:5], way(np.concatenate([way(q[5])[:keep], lonlat])))
        if id(q) in own:
            own[id(all_[n])] = own.pop(id(q))

    tips, gone = (
        {
            (tuple(l[-e].round(3)), w): (n, e)
            for n, (l, w, k) in enumerate(zip(flat, widths, kinds))
            for e in (0, 1)
            if k in (MOTORWAY, ROAD, LANE) and not (all_[n][0] >= 2 * NEW and int(all_[n][1].strip("{"), 16) in links)
        },
        set(),
    )
    for i, p in enumerate(all_):
        if (
            p[0] < 2 * NEW
            or int(p[1].strip("{"), 16) not in links
            or (it := tips.get((tuple(flat[i][0].round(3)), widths[i]))) is None
        ):
            continue
        bend(*it, flat[i][-1])
        gone.add(i)
    stay = [i for i in range(len(all_)) if i not in gone]
    all_, flat, kinds, widths = ([v[i] for i in stay] for v in (all_, flat, kinds, widths))
    joined, more = joins(kinds, widths, flat), 0
    # (where one of them lay another road may now end in the air, and has a link of its own)
    while more < 20 and (late := bridge_gaps.linked(survey[1], kinds, widths, flat, joined)):
        for i, k, w, q in late:
            n, e = next(
                (n, e)
                for n, l in enumerate(flat)
                for e in (0, 1)
                if kinds[n] == k and widths[n] == w and np.array_equal(l[-e], q[0])
            )
            bend(n, e, q[-1])
        joined, more = joins(kinds, widths, flat), more + len(late)
    print(f"{len(gone)} links, and {more} that were asked for then, are the end of their road, in one bend")
    whose = [own.get(id(p)) for p in all_]
    banks, away = behind(all_, flat, kinds, widths, joined, struct_of, survey, cache)
    own = {id(all_[i]): w for i, w in enumerate(whose) if w is not None}
    # (one that was led on, and too far, has its place in the list, too; one that was not is at the land now)
    away = {(whose[i], e): by for (i, e), by in away.items() if whose[i] is not None}
    rows = [(w, [*r[:4], round(r[4] - away.get(w, 0), 1), r[5]]) for w, r in rows if w not in away or r[4] > away[w]]
    stay = sorted(range(len(all_)), key=lambda i: (tile(all_[i][5]), all_[i][2] > 1, all_[i][0]))
    all_, flat, kinds, widths = ([v[i] for i in stay] for v in (all_, flat, kinds, widths))
    # (a ramp may lead to the deck of another way)
    close(joins(kinds, widths, flat))
    joined = joins(kinds, widths, flat)
    # (an end at which a new part goes on is none any more)
    met = {(own[id(p)], e) for p, j in zip(all_, joined) if id(p) in own for e in (0, 1) if j >> e & 1}
    ENDS.write_text(
        "[\n" + ",\n".join(json.dumps(r) for r in sorted(r for (i, e), r in rows if (i, e) not in met)) + "\n]\n"
    )
    steep = {int(v) for v in survey[0].t["id"][survey[0].kinds["STANDSEILB"] == "Wahr"]}
    # (a funicular goes on along its own viaduct: at Orselina the aerial picture has it at the stop, too)
    dams = [
        i
        for i, p in enumerate(all_)
        if 2 * NEW <= p[0] < 3 * NEW and p[2] in (RAIL, NARROW, TRAM) and int(p[1].strip("{"), 16) in dams - steep
    ]
    for i in dams:
        struct_of[-all_[i][0]] = STRUCTURES.index("dam")
    banks = {i for i, p in enumerate(all_) if p[0] in banks} | set(dams)
    body, bods = bodies(kinds, widths, flat, banks)
    all_, margins, carriers = wide_as(all_, flat, body, bods, banks, cache)
    all_, inside = indoors(all_, flat, bods, margins, carriers, survey, cache)
    print(f"{sunk(bods, flat)} bodies are taken down a little where, now wider, they would hide what runs on them")
    out = []
    for n, (line, mine) in enumerate(bods):
        spine = mine[0]
        s, own = along(flat[spine]), along(line)
        keep = thin(line, np.array([0.1, 0.1, 0.05, *([0.05 if n in inside else 0.25] * 2)]))
        at = own[keep] * s[-1] / max(own[-1], 1e-9)
        lonlat = np.stack([np.interp(at, s, all_[spine][5][:, i]) for i in (0, 1)], axis=1)
        votes = collections.Counter(
            filter(
                None, (struct_of.get(-all_[j][0] if all_[j][2] in (RAIL, NARROW, TRAM) else all_[j][0]) for j in mine)
            )
        )
        out.append(
            (
                np.concatenate([lonlat, line[keep][:, 2:]], axis=1),
                (votes.most_common(1)[0][0] if votes else 0) | joined[spine] << 4,
            )
        )
    cuts = [i for i, p in enumerate(all_) if 2 * NEW <= p[0] < 3 * NEW]
    opens = {cuts[i] for i in np.flatnonzero(bridge_gaps.open_below(*survey[:2], [flat[i] for i in cuts]))}
    print(f"below {len(opens)} of them a way goes through on the land")
    climbs = {i for i, p in enumerate(all_) if p[2] in (RAIL, NARROW, TRAM) and int(p[1].strip("{")[:8], 16) in steep}
    print(f"{len(climbs)} are of funiculars")
    return all_, body, joined, out, opens, climbs, margins, carriers


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--cache", required=True)
    a = p.parse_args()
    t = time.time()
    found = pieces(a.cache)
    if len(found) < 55_000:
        sys.exit(f"only {len(found)} bridges: nothing written")
    swiss_lines.fetch(a.cache)
    survey = bridge_gaps.survey(a.cache)
    found = with_lines(found, *survey[:2])
    built = of_stone(found, of_osm(found, structures(), a.cache), a.cache)
    all_, body, joined, bods, opens, climbs, margins, carriers = make(found, built, survey, a.cache)
    builds = held(all_, body, joined, bods, built, carriers, survey, a.cache)
    data = write(all_, body, joined, bods, built, opens, climbs, margins, bridge_gaps.painted(all_, survey[1]), builds)
    OUT.write_bytes(data)
    print(
        f"{len(all_)} pieces, {sum(b >= 0 for b in body)} of them on {len(bods)} bodies, {len(data) / 1e6:.2f} MB, {time.time() - t:.0f} s: {OUT}"
    )
