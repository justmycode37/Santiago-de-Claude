#!/usr/bin/env python3
"""Checks `Resources/Data/Map/tunnels.bin`, as `make-tunnels.py` has written it: that it reads back whole, that no front has what no tunnel can have, that known ones are at their place, and how many of the
mouths OpenStreetMap knows have a front. (OpenStreetMap is only looked at here; nothing of it is in the file.)

Usage: python ios/scripts/prove-tunnels.py [--osm] [--list n]        (numpy, scipy; with --osm some 10 MB of OpenStreetMap's tunnels are loaded once)
"""
import argparse, collections, json, math, pathlib, struct, urllib.parse, urllib.request, zlib
import numpy as np
from scipy.spatial import cKDTree

ROOT = pathlib.Path(__file__).resolve().parents[2]
FILE = ROOT / "ios/Santiago/Resources/Data/Map/tunnels.bin"
KEPT = pathlib.Path.home() / "Library/Caches/santiago-tunnels"
NAMES = ["lon", "lat", "z", "turn", "top", "left", "leftUp", "right", "rightUp", "fill", "parts", "wingAt", "wingUp", "kind", "wide", "high", "deep", "earth", "many", "before", "beforeUp", "tracks", "way", "wayUp",
         "rooflon", "rooflat", "roofz", "roofKind", "roofHigh", "roofMany", "roofWays", "cornerAt", "cornerFloor", "cornerWay", "cornerUp", "through", "throughAt", "throughUp"]
SIGNED = {"rooflon", "rooflat", "roofz", "roofWays", "cornerAt", "cornerFloor", "throughAt", "throughUp", "lon", "lat", "z", "wingAt", "wingUp", "before", "beforeUp", "tracks", "way", "wayUp"}
WAYS = ["rail", "narrow", "motorway", "road", "lane", "path"]
# Name, latitude, longitude, metres above the sea of the floor there, what goes in.
KNOWN = [("Gotthard, Göschenen", 46.6628, 8.5888, 1106, (0,)), ("Gotthard road, Göschenen", 46.6717, 8.5924, 1065, (2, 3)), ("Gotthard, Airolo", 46.5283, 8.6037, 1142, (0,)), ("Simplon, Brig", 46.3246, 8.0070, 682, (0,)),
         ("Lötschberg, Kandersteg", 46.4783, 7.6669, 1197, (0,)), ("Gotthard base tunnel, Erstfeld, east", 46.8360, 8.6468, 460, (0,)), ("Gotthard base tunnel, Erstfeld, west", 46.8360, 8.6464, 460, (0,)),
         ("Gotthard base tunnel, Bodio", 46.3727, 8.9252, 310, (0,))]
# Road tunnels one goes through: about where a mouth is, and how long it is, metres (as the Federal Roads Office has them).
THROUGH = [("Gotthard road", 46.6717, 8.5924, 16_900), ("Seelisberg", 46.961, 8.490, 9_280), ("San Bernardino", 46.465, 9.190, 6_600)]
OSM = """[out:json][timeout:170];area["ISO3166-1"="CH"][admin_level=2]->.c;(way(area.c)["railway"~"^(rail|light_rail|subway|tram|narrow_gauge)$"]["tunnel"]["tunnel"!="no"];
way(area.c)["highway"~"^(motorway|trunk|primary|secondary|tertiary|unclassified|residential|motorway_link|trunk_link|primary_link|secondary_link)$"]["tunnel"]["tunnel"!="no"];);out geom;"""


def read(data=None):
    """The columns by their name, and the numbers of fronts, wings, holes, tracks, points, galleries, their corners and more ways, passages and their places."""
    data = data or FILE.read_bytes()
    raw = zlib.decompress(data[12:], -15)
    assert data[:4] == b"SNTN" and struct.unpack("<II", data[4:12]) == (3, len(raw))
    n, at, col = struct.unpack("<10I", raw[:40]), 40, {}
    for k in NAMES:
        size, = struct.unpack("<I", raw[at:at + 4])
        b = np.frombuffer(raw[at + 4:at + 4 + size], np.uint8)
        at += 4 + size
        ends = np.flatnonzero(b < 128)
        starts = np.concatenate([[0], ends[:-1] + 1])
        v = np.zeros(len(ends), np.int64)
        for i in range(int((ends - starts).max(initial=0)) + 1):
            on = starts + i <= ends
            v[on] |= (b[starts[on] + i] & 127).astype(np.int64) << 7 * i
        col[k] = v >> 1 ^ -(v & 1) if k in SIGNED else v
    assert at == len(raw)
    for k in ("lon", "lat", "z", "rooflon", "rooflat", "roofz"): col[k] = np.cumsum(col[k])
    return col, n


def flat(lat, lon): return np.column_stack([np.asarray(lon) * 111_320 * math.cos(math.radians(46.8)), np.asarray(lat) * 111_195.0])


def main():
    a = argparse.ArgumentParser()
    a.add_argument("--osm", action="store_true")
    a.add_argument("--list", type=int, default=15)
    a.add_argument("--file", type=pathlib.Path, default=FILE)
    o = a.parse_args()
    c, (n, wings, holes, tracks, points, roofs, corners, ways, passages, places) = read(o.file.read_bytes())
    lon, lat, z = c["lon"] / 4e6, c["lat"] / 4e6, c["z"] / 100
    of, many = np.repeat(np.arange(n), c["parts"] >> 2), c["many"] >> 3
    assert [len(c[k]) for k in ("lon", "wingAt", "kind", "tracks", "way")] == [n, wings * 4, holes, tracks, points * 2]
    assert (c["parts"] & 3).sum() == wings and len(of) == holes and (c["many"] & 7).sum() == tracks and many.sum() == points
    way, sort = c["kind"] & 7, collections.Counter(WAYS[k] for k in c["kind"] & 7)
    print(f"{n} fronts, {wings} wings, {holes} openings ({dict(sort)}), {o.file.stat().st_size / 1e3:.0f} kB; round {(c['kind'] >> 3 & 1).sum()}, a bridge ends at {(c['kind'] >> 5 & 1).sum()}, "
          f"free for more than a metre {(c['deep'] > 10).sum()}, longer than one looks in {(c['deep'] > 360).sum()}, further in than the survey's mouth {(c['kind'] >> 6 & 1).sum()}")
    wrong = []
    # The floor of what goes in: begins at the front, climbs like a railway or a road.
    first = np.concatenate([[0], np.cumsum(many)[:-1]])
    for i in range(holes):
        q = np.cumsum(np.column_stack([c["way"].reshape(-1, 2), c["wayUp"]])[first[i]:first[i] + many[i]], 0) / 100
        run, k = np.hypot(*np.diff(q[:, :2], axis=0).T), of[i]
        if run.min() < 0.02: wrong.append(("stands still", k, run.min())); continue
        a_ = math.radians(c["turn"][k] / 100)
        inward = q[:, :2] @ np.array([-math.sin(a_), math.cos(a_)])
        if abs(inward[0]) > 0.3: wrong.append(("begins beside its front", k, inward[0]))
        lead = (inward[1] - inward[0]) / run[0]
        if lead < 0.42: wrong.append(("does not lead in", k, lead))
        climb = abs(q[-1, 2] - q[0, 2]) / run.sum()
        # (the railways up the Rigi have a quarter, the funicular of Stoos has 1.1)
        if climb > (1.15 if way[i] == 1 else 0.4 if way[i] == 5 else 0.27): wrong.append(("too steep", k, climb))
        if c["high"][i] > c["top"][k] + 5: wrong.append(("higher than its front", k, c["high"][i] / 100))
    # Nothing stands in an opening, and each lies on its front.
    turn = np.radians(c["turn"] / 100)
    right = np.column_stack([np.cos(turn), np.sin(turn)])
    lead = c["way"].reshape(-1, 2)[first + 1]
    middle = (c["way"].reshape(-1, 2)[first] * right[of]).sum(1) / 100
    reach = c["wide"] / 200 / np.maximum(0.3, (lead * np.column_stack([-right[of][:, 1], right[of][:, 0]])).sum(1) / np.hypot(*lead.T))
    for i in np.flatnonzero((middle - reach < -c["left"][of] / 100 - 1) | (middle + reach > c["right"][of] / 100 + 1)): wrong.append(("opening beyond the end of its front", of[i], middle[i]))
    side = np.repeat(np.arange(n), c["parts"] & 3)
    at_wall = (c["wingAt"].reshape(-1, 4)[:, :2] * right[side]).sum(1) / 100
    begin = np.concatenate([[0], np.cumsum(c["parts"] >> 2)])
    for w, k in enumerate(side):
        if (np.abs(at_wall[w] - middle[begin[k]:begin[k + 1]]) < reach[begin[k]:begin[k + 1]] - 0.3).any(): wrong.append(("wall in the opening", k, at_wall[w]))
    # What the app's reader refuses, and with it the whole file (`TunnelFile.read`).
    def limits(name, v, low, high, k=None):
        bad = np.flatnonzero((np.asarray(v) < low) | (np.asarray(v) > high))
        for i in bad: wrong.append((name + " beyond the app's limits", min(n - 1, int(k[i])) if k is not None else None, float(np.asarray(v).ravel()[i])))
    limits("longitude", c["lon"], 23e6, 43e6), limits("latitude", c["lat"], 182e6, 192e6), limits("height", c["z"], 1e4, 47e4), limits("direction", c["turn"], 0, 35999), limits("filling", c["fill"], 0, 399)
    for k in ("top", "leftUp", "rightUp"): limits(k, c[k], 50, 2500)
    for k in ("left", "right"): limits(k, c[k], 100, 6000)
    limits("track", c["tracks"], -1499, 1499), limits("width", c["wide"], 100, 3000, of), limits("room", c["high"], 150, 1500, of), limits("depth", c["deep"], 5, 2400, of), limits("earth", c["earth"], 0, 400, of)
    w = c["wingAt"].reshape(-1, 4) / 100
    limits("wall's length", np.hypot(*(w[:, 2:] - w[:, :2]).T), 0.11, 60, np.repeat(np.arange(n), c["parts"] & 3))
    many_, most = c["roofMany"] >> 3, 279
    at = np.concatenate([[0], np.cumsum(many_)])
    edge = np.concatenate([np.cumsum(c["cornerAt"].reshape(-1, 4)[at[i]:at[i + 1]], 0) for i in range(roofs)]) / 100
    wide = np.hypot(edge[:, 2] - edge[:, 0], edge[:, 3] - edge[:, 1])
    limits("gallery's edge", edge.ravel(), -most, most), limits("gallery's width", wide, 2, 45), limits("gallery's way", wide - c["cornerWay"] / 100, 0.01, 45), limits("gallery's roof", c["cornerUp"], 200, 4000), limits("gallery's ceiling", c["roofHigh"], 200, 1200)
    go = np.hypot(*np.diff((edge[:, :2] + edge[:, 2:]) / 2, axis=0).T)
    limits("gallery's step", np.delete(go, at[1:-1] - 1), 0.05, most), limits("gallery's corners", many_, 2, 1e5), limits("gallery's open side", c["roofKind"] >> 3 & 3, 1, 3)
    p = flat(lat, lon)
    missing = 0
    for name, y, x, high, kinds in KNOWN:
        off = np.hypot(*(p[of] - flat([y], [x])).T) + 1e6 * ~np.isin(way, kinds)
        i = int(off.argmin())
        good = off[i] < 30 and abs(z[of[i]] - high) < 6
        missing += not good
        print(f"  {'ok     ' if good else 'MISSING'} {name}: {off[i]:.0f} m off, {z[of[i]]:.0f} m above the sea")
    # Who goes through a tunnel goes on without a step, and no steeper than the steepest road, from one place in the country to another.
    q, ends_ = np.cumsum(np.column_stack([c["throughAt"].reshape(-1, 2), c["throughUp"]]), 0), np.cumsum(c["through"] >> 3)
    assert len(q) == places == ends_[-1] and len(ends_) == passages
    p_, long, steep = flat(q[:, 1] / 4e6, q[:, 0] / 4e6), [], []
    limits("longitude inside", q[:, 0], 23e6, 43e6), limits("latitude inside", q[:, 1], 182e6, 192e6), limits("height inside", q[:, 2], 1e4, 47e4), limits("places inside", c["through"] >> 3, 2, 1e5), limits("what goes through", c["through"] & 7, 2, 4)
    for a, b in zip([0, *ends_[:-1]], ends_):
        run = np.hypot(*np.diff(p_[a:b], axis=0).T)
        long.append(run.sum()); steep.append(np.max(np.abs(np.diff(q[a:b, 2])) / 100 / np.maximum(run, 3)))
        if steep[-1] > 0.28 or run.min() < 0.04: wrong.append((f"passage {steep[-1]:.2f} steep, {run.min():.2f} m at least, at {q[a, 1] / 4e6:.5f},{q[a, 0] / 4e6:.5f}", None, long[-1]))
    print(f"{passages} tunnels one goes through, {places} places, {sum(long) / 1000:.0f} km, the longest {max(long):.0f} m, half of them longer than {np.median(long):.0f} m, at most {max(steep):.3f} steep")
    for name, y, x, metres in THROUGH:
        off = np.minimum(*(np.hypot(*(p_[k] - flat([y], [x])).T) for k in (np.concatenate([[0], ends_[:-1]]), ends_ - 1))) + 1e6 * (np.abs(np.array(long) / metres - 1) > 0.03)
        i = int(off.argmin())
        missing += (bad := off[i] > 2000)
        print(f"  {'MISSING' if bad else 'ok     '} through {name}: {off[i]:.0f} m off, {long[i]:.0f} m long")
    for word, k, v in wrong[:o.list]: print(f"  {word}: {'' if k is None else f'{lat[k]:.5f},{lon[k]:.5f}'}  {v:.2f}")
    if o.osm:
        # (a gallery begins and ends without a front: the middles of its roof's ends are its mouths)
        at = np.concatenate([[0], np.cumsum(c["roofMany"] >> 3)])
        ends = np.array([(q[:2] + q[2:]) / 200 for i in range(roofs) for q in np.cumsum(c["cornerAt"].reshape(-1, 4)[at[i]:at[i + 1]], 0)[[0, -1]]])
        osm(np.concatenate([p[of], np.repeat(flat(c["rooflat"] / 4e6, c["rooflon"] / 4e6), 2, 0) + ends]), np.concatenate([way, np.repeat(c["roofKind"] & 7, 2)]), o.list)
    print(len(wrong), "wrong,", missing, "missing")
    if wrong or missing: raise SystemExit(1)


def osm(p, way, long):
    kept = KEPT / "osm-tunnels.json"
    if not kept.exists():
        with urllib.request.urlopen(urllib.request.Request("https://overpass-api.de/api/interpreter?data=" + urllib.parse.quote(OSM), headers={"User-Agent": "MapClient/1.0"}), timeout=200) as r: kept.write_bytes(r.read())
    ways = json.loads(kept.read_bytes())["elements"]
    for name, mine, theirs in (("railways", way < 2, [e for e in ways if "railway" in e["tags"]]), ("roads", (way > 1) & (way < 5), [e for e in ways if "highway" in e["tags"]])):
        # An end at which no other covered piece goes on is a mouth; (short ones are underpasses)
        at, run, end = collections.defaultdict(list), {}, {}
        for e in theirs:
            q = flat([g["lat"] for g in e["geometry"]], [g["lon"] for g in e["geometry"]])
            run[e["id"]] = np.hypot(*np.diff(q, axis=0).T).sum()
            for node, xy in ((e["nodes"][0], q[0]), (e["nodes"][-1], q[-1])): at[node].append(e); end[node] = xy
        for kind, some in (("tunnel=yes", ("yes", "covered")), ("avalanche_protector", ("avalanche_protector",)), ("building_passage, culvert…", None)):
            ends = [(k, v[0]) for k, v in at.items() if len(v) == 1 and run[v[0]["id"]] > 40 and (v[0]["tags"]["tunnel"] in some if some else v[0]["tags"]["tunnel"] not in ("yes", "covered", "avalanche_protector"))]
            if not ends: continue
            off = cKDTree(p[mine]).query(np.array([end[k] for k, _ in ends]))[0]
            print(f"  {name}, OpenStreetMap's {kind}: {len(ends)} mouths of ways longer than 40 m, a front or a gallery's end within 30 m at {(off < 30).sum()} ({(off < 30).mean():.0%}), median {np.median(off[off < 30]) if (off < 30).any() else 0:.1f} m off")
            if kind != "tunnel=yes": continue
            gone = sorted(((run[e["id"]], k, e, d) for (k, e), d in zip(ends, off) if d >= 30), key=lambda x: -x[0])
            for r, k, e, d in gone[:long]:
                y, x = end[k][1] / 111_195.0, end[k][0] / (111_320 * math.cos(math.radians(46.8)))
                print(f"    none at {y:.5f},{x:.5f} ({d:.0f} m to the next): {e['tags'].get('name', e['tags'].get('tunnel:name', '-'))}, {r:.0f} m, way {e['id']}, {e['tags'].get('service', '')} {e['tags'].get('layer', '')}")


if __name__ == "__main__": main()
