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
NAMES = ["lon", "lat", "z", "turn", "top", "left", "leftUp", "right", "rightUp", "fill", "parts", "wingAt", "wingUp", "kind", "wide", "high", "deep", "many", "before", "beforeUp", "tracks", "way", "wayUp",
         "rooflon", "rooflat", "roofz", "roofKind", "roofHigh", "roofMany", "roofWays", "cornerAt", "cornerFloor", "cornerWay", "cornerUp"]
SIGNED = {"rooflon", "rooflat", "roofz", "roofWays", "cornerAt", "cornerFloor", "lon", "lat", "z", "wingAt", "wingUp", "before", "beforeUp", "tracks", "way", "wayUp"}
WAYS = ["rail", "narrow", "motorway", "road", "lane", "path"]
# Name, latitude, longitude, metres above the sea of the floor there, what goes in.
KNOWN = [("Gotthard, Göschenen", 46.6628, 8.5888, 1106, (0,)), ("Gotthard road, Göschenen", 46.6682, 8.5916, 1081, (2, 3)), ("Gotthard, Airolo", 46.5283, 8.6037, 1142, (0,)), ("Simplon, Brig", 46.3246, 8.0070, 682, (0,)),
         ("Lötschberg, Kandersteg", 46.4783, 7.6669, 1197, (0,)), ("Gotthard base tunnel, Erstfeld, east", 46.8360, 8.6468, 460, (0,)), ("Gotthard base tunnel, Erstfeld, west", 46.8360, 8.6464, 460, (0,)),
         ("Gotthard base tunnel, Bodio", 46.3727, 8.9252, 310, (0,))]
OSM = """[out:json][timeout:170];area["ISO3166-1"="CH"][admin_level=2]->.c;(way(area.c)["railway"~"^(rail|light_rail|subway|tram|narrow_gauge)$"]["tunnel"]["tunnel"!="no"];
way(area.c)["highway"~"^(motorway|trunk|primary|secondary|tertiary|unclassified|residential|motorway_link|trunk_link|primary_link|secondary_link)$"]["tunnel"]["tunnel"!="no"];);out geom;"""


def read(data=None):
    """The columns by their name, and the numbers of fronts, wings, holes, tracks, points, galleries, their corners and more ways."""
    data = data or FILE.read_bytes()
    raw = zlib.decompress(data[12:], -15)
    assert data[:4] == b"SNTN" and struct.unpack("<II", data[4:12]) == (2, len(raw))
    n, at, col = struct.unpack("<8I", raw[:32]), 32, {}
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
    c, (n, wings, holes, tracks, points, roofs, corners, ways) = read(o.file.read_bytes())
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
        if abs(inward[0]) > 10: wrong.append(("begins beside its front", k, inward[0]))
        lead = (inward[1] - inward[0]) / run[0]
        if lead < 0.42: wrong.append(("does not lead in", k, lead))
        climb = abs(q[-1, 2] - q[0, 2]) / run.sum()
        # (the railways up the Rigi have a quarter, the funicular of Stoos has 1.1)
        if climb > (1.15 if way[i] == 1 else 0.4 if way[i] == 5 else 0.27): wrong.append(("too steep", k, climb))
        if c["high"][i] > c["top"][k] + 5: wrong.append(("higher than its front", k, c["high"][i] / 100))
    for word, k, v in wrong[:o.list]: print(f"  {word}: {lat[k]:.5f},{lon[k]:.5f}  {v:.2f}")
    p = flat(lat, lon)
    missing = 0
    for name, y, x, high, kinds in KNOWN:
        off = np.hypot(*(p[of] - flat([y], [x])).T) + 1e6 * ~np.isin(way, kinds)
        i = int(off.argmin())
        good = off[i] < 30 and abs(z[of[i]] - high) < 6
        missing += not good
        print(f"  {'ok     ' if good else 'MISSING'} {name}: {off[i]:.0f} m off, {z[of[i]]:.0f} m above the sea")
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
