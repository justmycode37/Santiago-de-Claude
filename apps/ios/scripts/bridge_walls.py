"""How much room there is between the walls of a covered bridge, for `make-bridges.py` and `prove-bridges.py`: an outline on a map is that of its roof, which reaches a metre over them, and a deck as wide as that sticks out of the house.
The walls are those of the houses the app draws (swissBUILDINGS3D, "Bruecke gedeckt")."""

import inspect, json, math, pathlib, re, sys
from concurrent.futures import ThreadPoolExecutor
import numpy as np
import bridge_sources
from swiss_land import degrees, metres

sys.path.append(str(pathlib.Path(__file__).resolve().parents[3] / "tools"))
import tool_lib
from build_bridges import features

HOUSES = "https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/"
LEVEL = {"sb3_0": 11, "sb2_0": 9}
# Metres between a deck and the wall; how far from its way a wall may be; metres over the deck at which they are looked for; and the least room of a house its way goes through: with less it goes along beside one.
AIR, FAR, AT, LEAST = 0.1, 8.0, (0.8, 0.3, 1.4), 1.6
# How much of a way has to lie between two walls.
SHARE = 0.4


def covered(survey):
    """The numbers of the survey's covered bridges."""
    return {int(v) for l in survey[:2] for v in l.t["id"][l.kinds["KUNSTBAUTE"] == "Gedeckte Bruecke"]}


def _sets():
    ask = lambda url: json.loads(tool_lib.http_get(url, ua="MapClient/1.0"))
    out = []
    for c in ask(HOUSES + "tileset.json")["root"]["children"]:
        if (m := re.search(r"([\w-]+)/tileset\.json$", c["content"]["uri"])) and m[1] in LEVEL:
            url = HOUSES + c["content"]["uri"]
            out.append((url[: -len("tileset.json")], LEVEL[m[1]], ask(url)["root"]["boundingVolume"]["region"][:4]))
    return sorted(out)


def houses(cache, survey):
    """The upright faces of all covered bridges (LV95): [(least corner, greatest corner, triangles)]"""
    sets, lines = (
        _sets(),
        [l[int(i)] for l in survey[:2] for i in np.flatnonzero(l.kinds["KUNSTBAUTE"] == "Gedeckte Bruecke")],
    )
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
            f"{base}{level}/{x}/{y}.b3dm"
            for base, level, (w, s, e, n) in sets
            for x, y in zip(
                ((lon - w) / (e - w) * 2**level).astype(int).tolist(),
                ((lat - s) / (n - s) * 2**level).astype(int).tolist(),
            )
        }
    )

    def make():
        def one(url):
            out = []
            for h in features(tool_lib.http_get(url, ua="MapClient/1.0", allow_404=True)):
                if h["attrs"].get("OBJEKTART") not in ("Bruecke gedeckt", "Brücke gedeckt"):
                    continue
                e, n = metres(h["lonlath"][:, 0], h["lonlath"][:, 1])
                t = np.column_stack([e, n, h["lonlath"][:, 2]])[h["faces"]]
                across = np.cross(t[:, 1] - t[:, 0], t[:, 2] - t[:, 0])
                t = t[np.abs(across[:, 2]) < 0.25 * np.linalg.norm(across, axis=1)]
                if len(t):
                    out.append((t.min((0, 1)), t.max((0, 1)), t.round(3)))
            return out

        with ThreadPoolExecutor(4) as pool:
            return [h for some in pool.map(one, tiles) for h in some]

    return bridge_sources.kept(pathlib.Path(cache) / "covered-bridges.pickle", (tiles, inspect.getsource(houses)), make)


def between(p, d, tris):
    """- Returns: metres to the nearest wall on the left and on the right of a place on a deck, not a number where there is none at one height on both sides"""
    q = tris[..., :2] - p[:2]
    ahead, right, up = q @ d, q @ [d[1], -d[0]], tris[..., 2]
    # (where each of the three edges goes through the plane across the way)
    cut = [((ahead[:, i] < 0) != (ahead[:, j] < 0), i, j) for i, j in ((0, 1), (1, 2), (2, 0))]
    ends = np.full((len(tris), 3, 2), np.nan)
    for k, (on, i, j) in enumerate(cut):
        t = ahead[on, i] / (ahead[on, i] - ahead[on, j])
        ends[on, k] = np.column_stack([v[on, i] + t * (v[on, j] - v[on, i]) for v in (right, up)])
    ends = ends[np.isfinite(ends[..., 0]).sum(1) == 2]
    if not len(ends):
        return np.nan, np.nan
    e = np.array([r[np.isfinite(r[:, 0])] for r in ends])
    low, high = e[..., 1].min(1), e[..., 1].max(1)
    for z in AT:
        on = (low <= p[2] + z) & (high >= p[2] + z)
        t = (p[2] + z - e[on, 0, 1]) / np.where(e[on, 1, 1] == e[on, 0, 1], 1, e[on, 1, 1] - e[on, 0, 1])
        x = e[on, 0, 0] + t * (e[on, 1, 0] - e[on, 0, 0])
        x = x[(np.abs(x) > 0.3) & (np.abs(x) < FAR)]
        if (x < 0).any() and (x > 0).any():
            return -x[x < 0].max(), x[x > 0].min()
    return np.nan, np.nan


def room(line, found, step=1.0):
    """- Returns: metres along a line, and those to the walls on its left and on its right there; None where it does not go through a house"""
    r = np.concatenate([[0], np.cumsum(np.hypot(*np.diff(line[:, :2], axis=0).T))])
    near = [
        t
        for low, high, t in found
        if (low[:2] < line[:, :2].max(0) + 3).all() and (high[:2] > line[:, :2].min(0) - 3).all()
    ]
    if not near or r[-1] < 1:
        return None
    s, tris = np.arange(0.5, r[-1], step), np.concatenate(near)
    at = lambda s: np.column_stack([np.interp(s, r, line[:, c]) for c in range(3)])
    d = at(np.minimum(s + 0.3, r[-1])) - at(np.maximum(s - 0.3, 0))
    d = d[:, :2] / np.maximum(np.hypot(d[:, 0], d[:, 1]), 1e-9)[:, None]
    w = np.array([between(p, u, tris) for p, u in zip(at(s), d)])
    known = np.isfinite(w[:, 0])
    if known.mean() < SHARE or np.median(w[known].sum(1)) < LEAST:
        return None
    return s[known], w[known, 0], w[known, 1]
