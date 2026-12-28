#!/usr/bin/env python3
"""Checks `Resources/Data/Map/tunnels.bin`, as `make-tunnels.py` has written it: that it reads back whole, that no front has what no tunnel can have, that known ones are at their place, and how many of the
mouths OpenStreetMap knows have a front. (OpenStreetMap is only looked at here; nothing of it is in the file.)

Usage: python apps/ios/scripts/prove-tunnels.py [--osm] [--list n]        (numpy, scipy; with --osm some 10 MB of OpenStreetMap's tunnels are loaded once)
"""

import argparse, collections, json, math, pathlib, urllib.parse, urllib.request
import numpy as np
from scipy.spatial import cKDTree
import tunnel_file

ROOT = pathlib.Path(__file__).resolve().parents[3]
FILE = ROOT / "apps/ios/Santiago/Resources/Data/Map/tunnels.bin"
KEPT = pathlib.Path.home() / "Library/Caches/santiago-tunnels"
WAYS = ["rail", "narrow", "motorway", "road", "lane", "path"]
# Name, latitude, longitude, metres above the sea of the floor there, what goes in.
KNOWN = [
    ("Gotthard, Göschenen", 46.6628, 8.5888, 1106, (0,)),
    ("Gotthard road, Göschenen", 46.6717, 8.5924, 1065, (2, 3)),
    ("Gotthard, Airolo", 46.5283, 8.6037, 1142, (0,)),
    ("Simplon, Brig", 46.3246, 8.0070, 682, (0,)),
    ("Lötschberg, Kandersteg", 46.4783, 7.6669, 1197, (0,)),
    ("Gotthard base tunnel, Erstfeld, east", 46.8360, 8.6468, 460, (0,)),
    ("Gotthard base tunnel, Erstfeld, west", 46.8360, 8.6464, 460, (0,)),
    ("Gotthard base tunnel, Bodio", 46.3727, 8.9252, 310, (0,)),
]
# Road tunnels one goes through: about where a mouth is, and how long it is, metres (as the Federal Roads Office has them).
THROUGH = [
    ("Gotthard road", 46.6717, 8.5924, 16_900),
    ("Seelisberg", 46.963, 8.513, 9_280),
    ("San Bernardino", 46.465, 9.186, 6_600),
]
OSM = """[out:json][timeout:170];area["ISO3166-1"="CH"][admin_level=2]->.c;(way(area.c)["railway"~"^(rail|light_rail|subway|tram|narrow_gauge)$"]["tunnel"]["tunnel"!="no"];
way(area.c)["highway"~"^(motorway|trunk|primary|secondary|tertiary|unclassified|residential|motorway_link|trunk_link|primary_link|secondary_link)$"]["tunnel"]["tunnel"!="no"];);out geom;"""


def flat(lat, lon):
    return np.column_stack([np.asarray(lon) * 111_320 * math.cos(math.radians(46.8)), np.asarray(lat) * 111_195.0])


def through(c, of, first, many, lat, lon, z):
    """The ways in that go through the tube of another front, below its ceiling: how many metres of each, for some metres (0.3 are the least there are) take the land off that. By opening."""
    k = 40_075_016.7 / 360
    lines = [
        np.cumsum(np.column_stack([c["way"].reshape(-1, 2), c["wayUp"]])[a : a + m], 0) / 100
        for a, m in zip(first, many)
    ]
    before, out = np.column_stack([c["before"].reshape(-1, 2), c["beforeUp"]]) / 100, []
    tree = cKDTree(flat(lat, lon)[of])
    for i, near in enumerate(tree.query_ball_point(tree.data, 62)):
        a, b = lines[i][0], before[i]
        long = math.hypot(*(b - a)[:2])
        if long < 0.5:
            continue
        t = np.arange(0.4, long, 0.25)
        across, half = np.array([(b - a)[1], (a - b)[0]]) / long, max(0.3, c["wide"][i] / 200 - 0.6)
        p, up = a[:2] + (b - a)[:2] * (t / long)[:, None], a[2] + (b - a)[2] * t / long
        p, bad = p[:, None] + across * np.array([-half, 0, half])[None, :, None], np.zeros(len(t), bool)
        for j in near:
            if of[j] == of[i]:
                continue
            off = np.array(
                [(lon[of[i]] - lon[of[j]]) * k * math.cos(math.radians(lat[of[i]])), (lat[of[i]] - lat[of[j]]) * k]
            )
            for n, (q, r) in enumerate(zip(lines[j], lines[j][1:])):
                e = (r - q)[:2]
                l = math.hypot(*e)
                s = (p + off - q[:2]) @ e / l
                x = np.abs((p + off - q[:2]) @ np.array([e[1], -e[0]])) / l
                floor = z[of[j]] - z[of[i]] + q[2] + (r - q)[2] * s / l
                bad |= (
                    (s > (0.5 if n == 0 else 0))
                    & (s < l)
                    & (x < c["wide"][j] / 200 - 0.3)
                    & (up[:, None] < floor + c["high"][j] / 100 - 0.5)
                ).any(1)
        if bad.any():
            out.append((i, float(bad.sum()) / 4))
    return out


def main():
    a = argparse.ArgumentParser()
    a.add_argument("--osm", action="store_true")
    a.add_argument("--list", type=int, default=15)
    a.add_argument("--file", type=pathlib.Path, default=FILE)
    o = a.parse_args()
    c, numbers = tunnel_file.read(o.file.read_bytes())
    # What the app's reader refuses, and with it the whole file.
    wrong = tunnel_file.refused(c, numbers)
    if any(k is None for _, k, _ in wrong):
        raise SystemExit(f"the app would not read it: {wrong[: o.list]}")
    n, wings, holes, tracks, points, roofs, corners, ways, passages, places, overs, _ = numbers
    lon, lat, z = c["lon"] / 4e6, c["lat"] / 4e6, c["z"] / 100
    of, many = np.repeat(np.arange(n), c["parts"] >> 2), c["many"] >> 3
    way, sort = c["kind"] & 7, collections.Counter(WAYS[k] for k in c["kind"] & 7)
    print(
        f"{n} fronts, {wings} wings, {holes} openings ({dict(sort)}), {o.file.stat().st_size / 1e3:.0f} kB; round {(c['kind'] >> 3 & 1).sum()}, a bridge ends at {(c['kind'] >> 5 & 1).sum()}, "
        f"free for more than a metre {(c['deep'] > 10).sum()}, longer than one looks in {(c['deep'] > 360).sum()}, further in than the survey's mouth {(c['kind'] >> 6 & 1).sum()}"
    )
    # The floor of what goes in: begins at the front, climbs like a railway or a road.
    first = np.concatenate([[0], np.cumsum(many)[:-1]])
    for i in range(holes):
        q = np.cumsum(np.column_stack([c["way"].reshape(-1, 2), c["wayUp"]])[first[i] : first[i] + many[i]], 0) / 100
        run, k = np.hypot(*np.diff(q[:, :2], axis=0).T), of[i]
        a_ = math.radians(c["turn"][k] / 100)
        inward = q[:, :2] @ np.array([-math.sin(a_), math.cos(a_)])
        if abs(inward[0]) > 0.3:
            wrong.append(("begins beside its front", k, inward[0]))
        lead = (inward[1] - inward[0]) / run[0]
        if lead < 0.42:
            wrong.append(("does not lead in", k, lead))
        climb = abs(q[-1, 2] - q[0, 2]) / run.sum()
        # (the railways up the Rigi have a quarter, the funicular of Stoos has 1.1)
        if climb > (1.15 if way[i] == 1 else 0.4 if way[i] == 5 else 0.27):
            wrong.append(("too steep", k, climb))
        # (the app draws a coping of 0.38 m along its top: no opening reaches into that)
        room = c["top"][k] / 100 - q[0, 2] - c["high"][i] / 100
        if room < 0.38:
            wrong.append(("opening up into the coping of its front", k, room))
    # Nothing stands in an opening, and each lies on its front.
    turn = np.radians(c["turn"] / 100)
    right = np.column_stack([np.cos(turn), np.sin(turn)])
    lead = c["way"].reshape(-1, 2)[first + 1]
    middle = (c["way"].reshape(-1, 2)[first] * right[of]).sum(1) / 100
    reach = (
        c["wide"]
        / 200
        / np.maximum(0.3, (lead * np.column_stack([-right[of][:, 1], right[of][:, 0]])).sum(1) / np.hypot(*lead.T))
    )
    beyond = np.maximum(-c["left"][of] / 100 - (middle - reach), middle + reach - c["right"][of] / 100)
    for i in np.flatnonzero(beyond > 0):
        wrong.append(("opening beyond the end of its front", of[i], beyond[i]))
    side = np.repeat(np.arange(n), c["parts"] & 3)
    at_wall = (c["wingAt"].reshape(-1, 4)[:, :2] * right[side]).sum(1) / 100
    begin = np.concatenate([[0], np.cumsum(c["parts"] >> 2)])
    for w, k in enumerate(side):
        if (np.abs(at_wall[w] - middle[begin[k] : begin[k + 1]]) < reach[begin[k] : begin[k + 1]] - 0.3).any():
            wrong.append(("wall in the opening", k, at_wall[w]))
    for i, long in through(c, of, first, many, lat, lon, z):
        wrong.append(("way in through another's tube", of[i], long))
    p = flat(lat, lon)
    missing = 0
    for name, y, x, high, kinds in KNOWN:
        off = np.hypot(*(p[of] - flat([y], [x])).T) + 1e6 * ~np.isin(way, kinds)
        i = int(off.argmin())
        good = off[i] < 30 and abs(z[of[i]] - high) < 6
        missing += not good
        print(f"  {'ok     ' if good else 'MISSING'} {name}: {off[i]:.0f} m off, {z[of[i]]:.0f} m above the sea")
    # Who goes through a tunnel goes on without a step, and no steeper than the steepest road, from one place in the country to another.
    q, ends_ = (
        np.cumsum(np.column_stack([c["throughAt"].reshape(-1, 2), c["throughUp"]]), 0),
        np.cumsum(c["through"] >> 3),
    )
    p_, long, steep = flat(q[:, 1] / 4e6, q[:, 0] / 4e6), [], []
    for a, b in zip([0, *ends_[:-1]], ends_):
        run = np.hypot(*np.diff(p_[a:b], axis=0).T)
        long.append(run.sum())
        steep.append(np.max(np.abs(np.diff(q[a:b, 2])) / 100 / np.maximum(run, 3)))
        if steep[-1] > 0.28 or run.min() < 0.04:
            wrong.append(
                (
                    f"passage {steep[-1]:.2f} steep, {run.min():.2f} m at least, at {q[a, 1] / 4e6:.5f},{q[a, 0] / 4e6:.5f}",
                    None,
                    long[-1],
                )
            )
    print(
        f"{passages} tunnels one goes through, {places} places, {sum(long) / 1000:.0f} km, the longest {max(long):.0f} m, half of them longer than {np.median(long):.0f} m, at most {max(steep):.3f} steep"
    )
    for name, y, x, metres in THROUGH:
        off = np.minimum(
            *(np.hypot(*(p_[k] - flat([y], [x])).T) for k in (np.concatenate([[0], ends_[:-1]]), ends_ - 1))
        ) + 1e6 * (np.abs(np.array(long) / metres - 1) > 0.03)
        i = int(off.argmin())
        missing += (bad := off[i] > 500)
        print(f"  {'MISSING' if bad else 'ok     '} through {name}: {off[i]:.0f} m off, {long[i]:.0f} m long")
    print(f"{overs} ways over a floor nearly along it, {(c['over'] & 7 < 2).sum()} of them railways")
    for word, k, v in wrong[: o.list]:
        print(f"  {word}: {'' if k is None else f'{lat[k]:.5f},{lon[k]:.5f}'}  {v:.2f}")
    if o.osm:
        # (a gallery begins and ends without a front: the middles of its roof's ends are its mouths)
        at = np.concatenate([[0], np.cumsum(c["roofMany"] >> 3)])
        ends = np.array(
            [
                (q[:2] + q[2:]) / 200
                for i in range(roofs)
                for q in np.cumsum(c["cornerAt"].reshape(-1, 4)[at[i] : at[i + 1]], 0)[[0, -1]]
            ]
        )
        d = c["way"].reshape(-1, 2)[first + 1] / 100.0
        a = way == 2
        beside(p[of][a] + c["way"].reshape(-1, 2)[first][a] / 100, (d / np.hypot(*d.T)[:, None])[a])
        osm(
            np.concatenate([p[of], np.repeat(flat(c["rooflat"] / 4e6, c["rooflon"] / 4e6), 2, 0) + ends]),
            np.concatenate([way, np.repeat(c["roofKind"] & 7, 2)]),
            o.list,
        )
    print(len(wrong), "wrong,", missing, "missing")
    if wrong or missing:
        raise SystemExit(1)


def beside(at, inward):
    """How far the openings of motorways lie beside OpenStreetMap's tunnels of motorways, metres: that has each carriageway's line in its middle."""
    q, d = [], []
    for e in json.loads((KEPT / "osm-tunnels.json").read_bytes())["elements"]:
        if e["tags"].get("highway") not in ("motorway", "trunk"):
            continue
        x = flat([g["lat"] for g in e["geometry"]], [g["lon"] for g in e["geometry"]])
        long = np.hypot(*np.diff(x, axis=0).T)
        s = np.arange(0, long.sum(), 1.0)
        q.append(np.column_stack([np.interp(s, np.concatenate([[0], np.cumsum(long)]), x[:, c]) for c in (0, 1)]))
    q = np.concatenate(q)
    # (six metres in; and only what goes along there, as much in as out)
    here = at + inward * 6
    off, i = cKDTree(q).query(here)
    v = q[i] - here
    good = (off < 12) & (np.abs((v * inward).sum(1)) < 1.5)
    x = np.abs(v[:, 0] * inward[:, 1] - v[:, 1] * inward[:, 0])[good]
    print(
        f"  openings of motorways beside the middle of OpenStreetMap's carriageway: {good.sum()} of {len(at)}, median {np.median(x):.1f} m, nine in ten within {np.percentile(x, 90):.1f} m"
    )


def osm(p, way, long):
    kept = KEPT / "osm-tunnels.json"
    if not kept.exists():
        with urllib.request.urlopen(
            urllib.request.Request(
                "https://overpass-api.de/api/interpreter?data=" + urllib.parse.quote(OSM),
                headers={"User-Agent": "MapClient/1.0"},
            ),
            timeout=200,
        ) as r:
            kept.write_bytes(r.read())
    ways = json.loads(kept.read_bytes())["elements"]
    for name, mine, theirs in (
        ("railways", way < 2, [e for e in ways if "railway" in e["tags"]]),
        ("roads", (way > 1) & (way < 5), [e for e in ways if "highway" in e["tags"]]),
    ):
        # An end at which no other covered piece goes on is a mouth; (short ones are underpasses)
        at, run, end = collections.defaultdict(list), {}, {}
        for e in theirs:
            q = flat([g["lat"] for g in e["geometry"]], [g["lon"] for g in e["geometry"]])
            run[e["id"]] = np.hypot(*np.diff(q, axis=0).T).sum()
            for node, xy in ((e["nodes"][0], q[0]), (e["nodes"][-1], q[-1])):
                at[node].append(e)
                end[node] = xy
        for kind, some in (
            ("tunnel=yes", ("yes", "covered")),
            ("avalanche_protector", ("avalanche_protector",)),
            ("building_passage, culvert…", None),
        ):
            ends = [
                (k, v[0])
                for k, v in at.items()
                if len(v) == 1
                and run[v[0]["id"]] > 40
                and (
                    v[0]["tags"]["tunnel"] in some
                    if some
                    else v[0]["tags"]["tunnel"] not in ("yes", "covered", "avalanche_protector")
                )
            ]
            if not ends:
                continue
            off = cKDTree(p[mine]).query(np.array([end[k] for k, _ in ends]))[0]
            print(
                f"  {name}, OpenStreetMap's {kind}: {len(ends)} mouths of ways longer than 40 m, a front or a gallery's end within 30 m at {(off < 30).sum()} ({(off < 30).mean():.0%}), median {np.median(off[off < 30]) if (off < 30).any() else 0:.1f} m off"
            )
            if kind != "tunnel=yes":
                continue
            gone = sorted(((run[e["id"]], k, e, d) for (k, e), d in zip(ends, off) if d >= 30), key=lambda x: -x[0])
            for r, k, e, d in gone[:long]:
                y, x = end[k][1] / 111_195.0, end[k][0] / (111_320 * math.cos(math.radians(46.8)))
                print(
                    f"    none at {y:.5f},{x:.5f} ({d:.0f} m to the next): {e['tags'].get('name', e['tags'].get('tunnel:name', '-'))}, {r:.0f} m, way {e['id']}, {e['tags'].get('service', '')} {e['tags'].get('layer', '')}"
                )


if __name__ == "__main__":
    main()
