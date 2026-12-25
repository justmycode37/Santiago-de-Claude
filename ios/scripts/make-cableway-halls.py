#!/usr/bin/env python3
"""Makes `Resources/Data/Map/cableway-halls.txt`: halls for the stations of cableways that swissBUILDINGS3D does not have yet (docs/cableways.md, "Halls"). `CablewayHall` in the app reads it.

A station of a line of the timetable gets one where no house of the survey is within 6 m of the rope's end and OpenStreetMap has the outline of a building there; what of it the survey has already is left out.
Once the survey has the house the hall is gone with the next run; `prove-cableways.py` fails until then.
The outline is measured by OpenStreetMap's people, the land is swisstopo's, the rope is the file's; how far the roof is above the rope nobody measured: it is as usual at the stations the survey has.

Usage: ~/Library/Caches/santiago-stations/venv/bin/python ios/scripts/make-cableway-halls.py      (numpy, shapely, pyproj, DracoPy)"""
import json, math, sys, urllib.parse
from concurrent.futures import ThreadPoolExecutor
import numpy as np, shapely
from shapely import affinity
import cableway_file, cableway_sources as src
sys.path.insert(0, str(src.ROOT / "ios/scripts/world-stations"))
import buildings as survey

DATA = src.ROOT / "ios/Santiago/Resources/Data/Map"
TRAM, GONDOLA, CHAIR, MIXED, FUNITEL = range(5)
AWAY, NEAR, LEAST, LARGE = 6.0, 3.5, 60.0, 250.0  # metres to a house, metres to the outline, m²: of an outline that counts, and of a large one
# Metres from the rope to the highest point of the house round its end, in the middle of the 568 such stations of the timetable (150 cable cars' small ones: 2.8 to 6.2 at half of them; 214 gondolas' large ones: 1.9 to 4.6).
ROOF = {(TRAM, 0): 4.3, (TRAM, 1): 5.7, (GONDOLA, 0): 2.1, (GONDOLA, 1): 3.5}
PASSES = {TRAM: 8.5, GONDOLA: 7.0}  # metres below the rope that an opening goes down
EARTH = 40075016.685578488


def key(kind, large): return (TRAM if kind in (TRAM, FUNITEL) else GONDOLA, int(large))


def outlines(places):
    def ask():
        lon, lat = survey.to_lonlat(*np.array(places).T)
        q = "[out:json][timeout:60];(" + "".join(f'way["building"](around:30,{b:.5f},{a:.5f});way["aerialway"="station"](around:30,{b:.5f},{a:.5f});' for a, b in zip(lon, lat)) + ");out tags geom;"
        for host in src.OVERPASS:
            try: return src._get(host, urllib.parse.urlencode({"data": q}).encode(), 90)
            except OSError: pass
        raise SystemExit("Overpass does not answer")
    ways = json.loads(src._kept("halls-osm.json", ask).read_text())["elements"]
    out = [(w["id"], w.get("tags", {}), shapely.Polygon([survey.to_lv95(g["lon"], g["lat"]) for g in w["geometry"]])) for w in ways if len(w.get("geometry", [])) > 3]
    return [w for w in out if w[2].area > LEAST and w[2].is_valid]


def houses(places, room):
    """The footprints of swissBUILDINGS3D round places. (A house is in the tile of its middle: a large one's may be the next but one.)"""
    tiles = set()
    for e, n in places:
        lon, lat = survey.to_lonlat(np.array([e - room, e + room]), np.array([n - room, n + room]))
        for name, base, box, count in survey.sets():
            w, s, o, t = np.degrees(box[:4])
            x, y = [((lon - w) / (o - w) * count).astype(int), ((lat - s) / (t - s) * count).astype(int)]
            tiles |= {f"{base}{survey.SETS[name]}/{i}/{k}.b3dm" for i in range(x[0], x[1] + 1) for k in range(y[0], y[1] + 1)}
    def one(url):
        out = []
        data = survey.fetch(url)
        for _, _, t in survey.b3dm(data) if data else []:
            q = shapely.polygons(survey.lv95(t.reshape(-1, 3)).reshape(-1, 3, 3)[:, :, :2])
            out.append(shapely.union_all(shapely.buffer(q[shapely.area(q) > 0.01], 0.01)))
        return out
    with ThreadPoolExecutor(8) as pool: return [f for l in pool.map(one, sorted(tiles)) for f in l]


def strips(area):
    """An area as level bars at most 10 m wide: (from, to, width), true for right angles and to half a metre for others."""
    long = area.minimum_rotated_rectangle.exterior.coords
    a, b = max(zip(long[:-1], long[1:]), key=lambda s: math.dist(*s))
    turn, middle = math.degrees(math.atan2(b[1] - a[1], b[0] - a[0])), area.centroid
    flat = affinity.rotate(area, -turn, origin=middle)
    xs = sorted({round(x, 2) for x, _ in flat.exterior.coords})
    cuts = [xs[0]]
    for x in xs[1:]:
        if x - cuts[-1] > 0.6: cuts.append(x)
    cuts[-1] = xs[-1]
    def spans(x):
        got = flat.intersection(shapely.LineString([(x, -1e7), (x, 1e7)]))
        return [(g.bounds[1], g.bounds[3]) for g in getattr(got, "geoms", [got]) if g.length > 0.3]
    slabs = []
    for x0, x1 in zip(cuts, cuts[1:]):
        # (a slanted side goes in steps)
        ends = [spans(x0 + 0.05), spans(x1 - 0.05)]
        slant = 0 if len(ends[0]) == len(ends[1]) and all(max(abs(p[0] - q[0]), abs(p[1] - q[1])) < 0.6 for p, q in zip(*ends)) else 1
        n = max(1, math.ceil((x1 - x0) / 1.5)) if slant else 1
        for k in range(n):
            u, v = x0 + (x1 - x0) * k / n, x0 + (x1 - x0) * (k + 1) / n
            for lo, hi in spans((u + v) / 2):
                for s in slabs:
                    if abs(s[1] - u) < 1e-6 and abs(s[2] - lo) < 0.3 and abs(s[3] - hi) < 0.3: s[1] = v; break
                else: slabs.append([u, v, lo, hi])
    out = []
    for u, v, lo, hi in slabs:
        if v - u >= hi - lo:
            n = math.ceil((hi - lo) / 10); w = (hi - lo) / n
            out += [((u, lo + w * (k + 0.5)), (v, lo + w * (k + 0.5)), w) for k in range(n)]
        else:
            n = math.ceil((v - u) / 10); w = (v - u) / n
            out += [((u + w * (k + 0.5), lo), (u + w * (k + 0.5), hi), w) for k in range(n)]
    back = lambda p: affinity.rotate(shapely.Point(p), turn, origin=middle).coords[0]
    return [(back(a), back(b), w) for a, b, w in out]


def hall(area, ropes, open_, large):
    """The bars of one: (from, to, half of its width, half of its thickness, tone), in LV95.
    ropes: of each that ends there (kind, its end, its next support, metres between its directions), both with the rope's height."""
    ring = np.array(shapely.simplify(area, 0.15).exterior.coords)
    ground = src.land([tuple(p) for p in np.round(ring[:-1], 1)])
    floor, roof, bars = float(np.nanmin(ground)) - 2, max(max(r[1][2] + ROOF[key(r[0], large)] for r in ropes), float(np.nanmax(ground)) + 3.5), []
    gates = []
    for kind, end, on, gauge in ropes:
        d = (on[:2] - end[:2]) / np.hypot(*(on[:2] - end[:2]))
        hits = []
        for k, (a, b) in enumerate(zip(ring, ring[1:])):
            m = np.column_stack([d, a - b])
            if abs(np.linalg.det(m)) < 1e-6: continue
            t, u = np.linalg.solve(m, a - end[:2])
            # (outward first; an end that lies before its house goes in behind itself)
            if 0 <= u <= 1 and -30 < t < 120: hits.append((t if t >= 0 else 1000 - t, k, u * math.dist(a, b), t))
        if hits:
            _, k, at, t = min(hits)
            z = end[2] + (on[2] - end[2]) * max(0, t) / np.hypot(*(on[:2] - end[:2]))
            gates.append((k, at, gauge / 2 + 2.5, z - PASSES[key(kind, 0)[0]]))
    def wall(a, b, low, high):
        if math.dist(a, b) < 0.4 or high - low < 0.4: return
        n = math.ceil((high - low) / 10)
        for i in range(n):
            z, h = low + (high - low) * (i + 0.5) / n, (high - low) / n
            bars.append(((*a, z), (*b, z), 0.2, h / 2, 1))
    for k, (a, b) in enumerate(zip(ring, ring[1:])):
        long = math.dist(a, b)
        place = lambda s: tuple(a + (b - a) * s / long)
        if open_:
            bars.append(((*a, floor), (*a, roof), 0.2, 0.2, 0))
            continue
        at = 0.0
        for _, s, half, low in sorted(g for g in gates if g[0] == k):
            wall(place(at), place(max(at, s - half)), floor, roof)
            wall(place(max(at, s - half)), place(min(long, s + half)), floor, low if low > np.nanmin(ground) + 1.5 else floor)
            at = max(at, min(long, s + half))
        wall(place(at), place(long), floor, roof)
    bars += [((*a, roof), (*b, roof), w / 2, 0.25, 1) for a, b, w in strips(area)]
    return bars, floor, roof, len(gates)


def problems():
    """What is wrong with the halls of the file: one that stands in a house of the survey, or over a rope's end the survey has a house for by now."""
    lines, halls, out = cableway_file.read((DATA / "cableways.bin").read_bytes()), [], []
    for t in (DATA / "cableway-halls.txt").read_text().splitlines():
        v = t.split(" ")
        if v[0] == "hall": halls.append((" ".join(v[6:]), float(v[1]), float(v[2]), []))
        elif v[0] != "#" and v[7] == "0.25": halls[-1][3].append([float(x) for x in v[:8]])
    ends = np.array([s[:2] for l in lines if l["kind"] in (TRAM, GONDOLA, MIXED, FUNITEL) and any(l["stops"]) for s in l["spots"] if int(s[4]) == 0])
    areas = []
    for name, lon, lat, roofs in halls:
        k, y = EARTH * math.cos(math.radians(lat)), math.asinh(math.tan(math.radians(lat))) / (2 * math.pi)
        there = lambda e, n: survey.to_lv95(lon + e / k * 360, math.degrees(math.atan(math.sinh((y + n / k) * 2 * math.pi))))
        areas.append(shapely.union_all([shapely.LineString([there(*r[:2]), there(*r[3:5])]).buffer(r[6], cap_style="flat") for r in roofs]))
    near = shapely.STRtree(found := houses([(a.centroid.x, a.centroid.y) for a in areas], 130))
    for (name, *_), a in zip(halls, areas):
        inside = sum(found[k].intersection(a).area for k in near.query(a, "intersects"))
        if inside > max(5, 0.03 * a.area): out.append(f"{name}: {inside:.0f} of {a.area:.0f} m² are in a house of the survey")
        own = [p for p in ends if a.distance(shapely.Point(p)) < NEAR + 1]
        if not own: out.append(f"{name}: no rope ends there")
        out += [f"{name}: the survey has a house for {p[0]:.0f} {p[1]:.0f}" for p in own if len(near.query(shapely.Point(p), "dwithin", AWAY - 0.1))]
    return len(halls), out


def main():
    lines = cableway_file.read((DATA / "cableways.bin").read_bytes())
    ends = [(l, j) for l in lines if l["kind"] in (TRAM, GONDOLA, MIXED, FUNITEL) and any(l["stops"]) for j in range(len(l["spots"])) if int(l["spots"][j][4]) == 0]
    places = [tuple(l["spots"][j][:2]) for l, j in ends]
    near = shapely.STRtree(found := houses(sorted({(round(e, -1), round(n, -1)) for e, n in places}), 60))
    lone = [i for i, p in enumerate(places) if not len(near.query(shapely.Point(p), "dwithin", AWAY))]
    # (a large house's tile may lie further off: once more, wider, for the few that are left)
    near = shapely.STRtree(found := houses([places[i] for i in lone], 130))
    lone = [i for i in lone if not len(near.query(shapely.Point(places[i]), "dwithin", AWAY))]
    print(f"{len(places)} stations of the timetable's lines, {len(lone)} of them without a house of the survey within {AWAY:.0f} m")
    ways, own, out = outlines([places[i] for i in lone]), {}, []
    for i in lone:
        best = min(ways, key=lambda w: w[2].distance(shapely.Point(places[i])))
        if best[2].distance(shapely.Point(places[i])) < NEAR: own.setdefault(best[0], (best, []))[1].append(i)
        else: print(f"  no outline: {ends[i][0]['name']}, {places[i][0]:.0f} {places[i][1]:.0f}")
    for (id_, tags, area), who in own.values():
        there = [found[k] for k in near.query(area, "intersects")]
        if there: area = area.difference(shapely.union_all(there).buffer(0.3, join_style="mitre")).buffer(-0.6, join_style="mitre").buffer(0.6, join_style="mitre")
        parts = [p for p in getattr(area, "geoms", [area]) if p.area > LEAST and min(p.distance(shapely.Point(places[i])) for i in who) < NEAR]
        if not parts: print(f"  the survey has it: {ends[who[0]][0]['name']}"); continue
        ropes = []
        for i in who:
            l, j = ends[i]
            for n in (j - 1, j + 1):
                if 0 <= n < len(l["spots"]): ropes.append((l["kind"], l["spots"][j][[0, 1, 3]], l["spots"][n][[0, 1, 3]], l["gauge"]))
        part = max(parts, key=lambda p: p.area)
        part = shapely.Polygon(part.exterior)
        bars, floor, roof, gates = hall(part, ropes, tags.get("building") == "roof", part.area > LARGE)
        name = ends[who[0]][0]["name"]
        out.append((name, id_, part, bars, floor, roof))
        print(f"{name}: way {id_}, {part.area:.0f} m², {len(bars)} bars, roof {roof:.1f} ({roof - ropes[0][1][2]:.1f} over the rope), floor {floor:.1f}, {gates} openings")
    text = ["# Halls of cableway stations that swissBUILDINGS3D does not have, made by scripts/make-cableway-halls.py (docs/cableways.md). Outlines: © OpenStreetMap contributors (ODbL); land: © swisstopo.",
            "# hall: longitude, latitude, metres above the sea, metres it reaches from there, its height, name. Then its bars: from and to in metres east, north and up from there, half of the width, half of the height, tone."]
    for name, id_, part, bars, floor, roof in sorted(out, key=lambda h: h[0]):
        lon, lat = survey.to_lonlat(part.centroid.x, part.centroid.y)
        merc = lambda b: math.asinh(math.tan(math.radians(b))) / (2 * math.pi)
        k = EARTH * math.cos(math.radians(lat))
        def at(p):
            o, n = survey.to_lonlat(p[0], p[1])
            return (o - lon) / 360 * k, (merc(n) - merc(lat)) * k, p[2] - floor
        rows = [(*at(a), *at(b), w, h, tone) for a, b, w, h, tone in bars]
        text.append(f"hall {lon:.7f} {lat:.7f} {floor:.2f} {max(math.hypot(*r[i:i + 2]) for r in rows for i in (0, 3)) + 5:.0f} {roof - floor:.1f} {name}")
        text += [" ".join(f"{v:.2f}".rstrip("0").rstrip(".") if v else "0" for v in r[:8]) + f" {r[8]}" for r in rows]
    (DATA / "cableway-halls.txt").write_text("\n".join(text) + "\n")
    print(f"{len(out)} halls, {sum(len(h[3]) for h in out)} bars, {(DATA / 'cableway-halls.txt').stat().st_size} bytes")


if __name__ == "__main__": main()
