#!/usr/bin/env python3
"""Makes `Resources/Data/Map/cableway-halls.txt`: halls for the stations of cableways that swissBUILDINGS3D does not have yet (docs/cableways.md, "Halls"). `CablewayHall` in the app reads it.

A station of a line of the timetable gets one where no house of the survey is within 6 m of the rope's end and OpenStreetMap has the outline of a building there; what of it the survey has already is left out.
Once the survey has the house the hall is gone with the next run; `prove-cableways.py` fails until then.
The outline is measured by OpenStreetMap's people, the land is swisstopo's, the rope is the file's; how far the roof is above the rope nobody measured: it is as usual at the stations the survey has.

Usage: ~/Library/Caches/santiago-stations/venv/bin/python apps/ios/scripts/make-cableway-halls.py      (numpy, shapely, pyproj, DracoPy)"""

import json, math, sys, urllib.parse
from concurrent.futures import ThreadPoolExecutor
import numpy as np, shapely
from shapely import affinity
import cableway_file, cableway_sources as src

sys.path.insert(0, str(src.ROOT / "apps/ios/scripts/world-stations"))
import buildings as survey

DATA = src.ROOT / "apps/ios/Santiago/Resources/Data/Map"
TRAM, GONDOLA, CHAIR, MIXED, FUNITEL = range(5)
AWAY, NEAR, LEAST, LARGE = (
    6.0,
    3.5,
    60.0,
    250.0,
)  # metres to a house, metres to the outline, m²: of an outline that counts, and of a large one
# Metres from the rope to the highest point of the house round its end, in the middle of the 568 such stations of the timetable (150 cable cars' small ones: 2.8 to 6.2 at half of them; 214 gondolas' large ones: 1.9 to 4.6).
ROOF = {(TRAM, 0): 4.3, (TRAM, 1): 5.7, (GONDOLA, 0): 2.1, (GONDOLA, 1): 3.5}
PASSES = {TRAM: 8.5, GONDOLA: 7.0}  # metres below the rope that an opening goes down
CLEAR = {TRAM: 2.8, GONDOLA: 2.2}  # metres to both sides of each direction's rope that what hangs on it needs
OVER = 0.03  # metres that each strip of a roof reaches into the next
EARTH = 40075016.685578488


def key(kind, large):
    return (TRAM if kind in (TRAM, FUNITEL) else GONDOLA, int(large))


def outlines(places):
    def ask():
        lon, lat = survey.to_lonlat(*np.array(places).T)
        q = (
            "[out:json][timeout:60];("
            + "".join(
                f'way["building"](around:30,{b:.5f},{a:.5f});way["aerialway"="station"](around:30,{b:.5f},{a:.5f});'
                for a, b in zip(lon, lat)
            )
            + ");out tags geom;"
        )
        for host in src.OVERPASS:
            try:
                return src._get(host, urllib.parse.urlencode({"data": q}).encode(), 90)
            except OSError:
                pass
        raise SystemExit("Overpass does not answer")

    ways = json.loads(src._kept("halls-osm.json", ask).read_text())["elements"]
    out = [
        (w["id"], w.get("tags", {}), shapely.Polygon([survey.to_lv95(g["lon"], g["lat"]) for g in w["geometry"]]))
        for w in ways
        if len(w.get("geometry", [])) > 3
    ]
    return [w for w in out if w[2].area > LEAST and w[2].is_valid]


def houses(places, room):
    """The footprints of swissBUILDINGS3D round places. (A house is in the tile of its middle: a large one's may be the next but one.)"""
    tiles = set()
    for e, n in places:
        lon, lat = survey.to_lonlat(np.array([e - room, e + room]), np.array([n - room, n + room]))
        for name, base, box, count in survey.sets():
            w, s, o, t = np.degrees(box[:4])
            x, y = [((lon - w) / (o - w) * count).astype(int), ((lat - s) / (t - s) * count).astype(int)]
            tiles |= {
                f"{base}{survey.SETS[name]}/{i}/{k}.b3dm" for i in range(x[0], x[1] + 1) for k in range(y[0], y[1] + 1)
            }

    def one(url):
        out = []
        data = survey.fetch(url)
        for _, _, t in survey.b3dm(data) if data else []:
            q = shapely.polygons(survey.lv95(t.reshape(-1, 3)).reshape(-1, 3, 3)[:, :, :2])
            out.append(shapely.union_all(shapely.buffer(q[shapely.area(q) > 0.01], 0.01)))
        return out

    with ThreadPoolExecutor(8) as pool:
        return [f for l in pool.map(one, sorted(tiles)) for f in l]


def strips(area):
    """An area, with its holes, as level bars at most 10 m wide: (from, to, width)."""
    long = area.minimum_rotated_rectangle.exterior.coords
    a, b = max(zip(long[:-1], long[1:]), key=lambda s: math.dist(*s))
    turn, middle = math.degrees(math.atan2(b[1] - a[1], b[0] - a[0])), area.centroid
    flat = affinity.rotate(area, -turn, origin=middle)
    xs = sorted({round(float(x), 2) for x, _ in shapely.get_coordinates(flat)})
    cuts = [xs[0]]
    for x in xs[1:]:
        if x - cuts[-1] > 0.6:
            cuts.append(x)
    cuts[-1] = xs[-1]

    def spans(x):
        got = flat.intersection(shapely.LineString([(x, -1e7), (x, 1e7)]))
        return [(g.bounds[1], g.bounds[3]) for g in getattr(got, "geoms", [got]) if g.length > 0.3]

    slabs = []
    for x0, x1 in zip(cuts, cuts[1:]):
        # (a slanted side goes in steps no wider than the wall that hides them)
        ends = [spans(x0 + 0.05), spans(x1 - 0.05)]
        n = (
            math.ceil((x1 - x0) / 0.8)
            if len(ends[0]) != len(ends[1])
            else max(
                1,
                math.ceil(max([max(abs(p[0] - q[0]), abs(p[1] - q[1])) for p, q in zip(*ends)], default=0) / 0.4 - 0.2),
            )
        )
        for k in range(n):
            u, v = x0 + (x1 - x0) * k / n, x0 + (x1 - x0) * (k + 1) / n
            for lo, hi in spans((u + v) / 2):
                for s in slabs:
                    if abs(s[1] - u) < 1e-6 and abs(s[2] - lo) < 0.06 and abs(s[3] - hi) < 0.06:
                        s[1] = v
                        break
                else:
                    slabs.append([u, v, lo, hi])
    out = []
    for u, v, lo, hi in slabs:
        if v - u >= hi - lo:
            n = math.ceil((hi - lo) / 10)
            w = (hi - lo) / n
            out += [((u, lo + w * (k + 0.5)), (v, lo + w * (k + 0.5)), w) for k in range(n)]
        else:
            n = math.ceil((v - u) / 10)
            w = (v - u) / n
            out += [((u + w * (k + 0.5), lo), (u + w * (k + 0.5), hi), w) for k in range(n)]

    def back(p, q, over):
        far = over / math.dist(p, q)
        return affinity.rotate(
            shapely.Point(p[0] + (p[0] - q[0]) * far, p[1] + (p[1] - q[1]) * far), turn, origin=middle
        ).coords[0]

    # (each reaches a little into its neighbours: the file keeps whole centimetres, and between two that only touch the light showed through)
    return [(back(a, b, OVER), back(b, a, OVER), w + 2 * OVER) for a, b, w in out]


def together(gates):
    """Openings of one wall that touch are one, as low as the lowest."""
    out = []
    for s, e, low in sorted(gates):
        if out and s < out[-1][1] + 1.0:
            out[-1] = (out[-1][0], max(e, out[-1][1]), min(low, out[-1][2]))
        else:
            out.append((s, e, low))
    return out


def way(line, end, step, most=150.0):
    """Both ropes of a line from one of its stations on, over its next supports: points every quarter of a metre (x, y, height), as `CablewayRope` has them."""
    p = line["spots"][end:] if step > 0 else line["spots"][end::-1]
    d = np.diff(p[:, :2], axis=0)
    d = d / np.maximum(1e-9, np.hypot(*d.T))[:, None]
    out = [[], []]
    for i in range(len(p)):
        a, b = d[max(0, i - 1)], d[min(len(d) - 1, i)]
        m = (a + b) / np.hypot(*(a + b)) if np.hypot(*(a + b)) > 0.2 else b
        right = np.array([m[1], -m[0]]) / max(0.7, m @ b)
        for side, o in zip((-1, 1), out):
            o.append(p[i, :2] + right * side * line["gauge"] / 2)
    ropes = []
    for o in out:
        points, gone = [], 0.0
        for i, (a, b) in enumerate(zip(o, o[1:])):
            far = math.dist(a, b)
            t = np.arange(0, 1, 0.25 / max(0.25, far))[:, None]
            sag = p[i, 5] if step > 0 else p[i + 1, 5]
            points.append(np.hstack([a + (b - a) * t, p[i, 3] + (p[i + 1, 3] - p[i, 3]) * t - 4 * sag * t * (1 - t)]))
            gone += far
            if gone > most:
                break
        ropes.append(np.concatenate(points)[: int(most * 4)])
    return ropes


def posts(ring, ropes):
    """Where a roof without walls stands on posts: at its corners, and none in a cabin's way: beside that instead."""
    line = shapely.LineString(ring)
    at = np.unique(
        np.concatenate(
            [np.arange(0, line.length, 0.1), corners := np.cumsum([0, *np.hypot(*np.diff(ring, axis=0).T)])[:-1]]
        )
    )
    free = np.all([shapely.distance(shapely.line_interpolate_point(line, at), rope) > room for rope, room in ropes], 0)
    edge = free & ~(np.roll(free, 1) & np.roll(free, -1))
    out = []
    for s in at[free & (edge | np.isin(at, corners))]:
        p = line.interpolate(s).coords[0]
        if all(math.dist(p, q) > 1.5 for q in out):
            out.append(p)
    return out


def hall(area, ropes, open_, large):
    """The bars of one: (from, to, half of its width, half of its thickness, tone), in LV95.
    ropes: of each that ends there its kind, its height there and its `way`"""
    ring = np.array(shapely.simplify(area, 0.15).exterior.coords)
    ground = src.land([tuple(p) for p in np.round(ring[:-1], 1)])
    if not np.isfinite(ground).all():
        raise SystemExit(f"No land is known under the hall at {ring[0]}: it lies beyond the border")
    floor, roof, bars = (
        float(ground.min()) - 2,
        max(max(r[1] + ROOF[key(r[0], large)] for r in ropes), float(ground.max()) + 3.5),
        [],
    )
    # Where a wall is open: every 10 cm of it that a cabin would touch on its way out, or an end that lies before its house has behind itself.
    gates, holes = {}, []
    for kind, _, both in ropes:
        k = key(kind, 0)[0]

        def cut(rope):
            rope, found = rope[rope[:, 2] - PASSES[k] < roof], False
            if not len(rope):
                return False
            for i, (a, b) in enumerate(zip(ring, ring[1:])):
                at = np.linspace(0, math.dist(a, b), max(2, int(math.dist(a, b) / 0.1)))
                away = np.hypot(*np.moveaxis((a + (b - a) * (at / at[-1])[:, None])[:, None] - rope[None, :, :2], 2, 0))
                low = np.where(away < CLEAR[k], rope[:, 2], np.inf).min(1) - PASSES[k]
                hit = np.flatnonzero(np.isfinite(low))
                for run in np.split(hit, np.flatnonzero(np.diff(hit) > 1) + 1):
                    if len(run) > 1:
                        gates.setdefault(i, []).append((at[run[0]], at[run[-1]], float(low[run].min())))
                        found = True
            return found

        for rope in both:
            # (a steep rope leaves through the roof, and the cabin after it)
            i = np.flatnonzero((rope[:, 2] > roof - 1) & (rope[:, 2] - PASSES[k] < roof + 0.5))
            # (a metre more to begin with, and to both sides what a slanted side's steps take away again)
            out = rope[max(0, i[0] - 4) : i[-1] + 1] if len(i) > 1 else []
            if len(out) > 1:
                holes.append(shapely.LineString(out[:, :2]).buffer(CLEAR[k] + 0.4, cap_style="flat"))
            if cut(rope) or len(out) > 1 or area.contains(shapely.Point(rope[0])):
                continue
            # (its end lies before the house: the wall right behind that is open, and no other)
            back = (
                rope[0]
                - np.append((rope[1] - rope[0])[:2] / math.dist(rope[0, :2], rope[1, :2]), 0)
                * np.arange(0, NEAR + CLEAR[k], 0.25)[:, None]
            )
            into = np.flatnonzero(shapely.contains_xy(area, *back[:, :2].T))
            if len(into):
                cut(back[: into[0] + 1])

    def wall(a, b, low, high):
        if math.dist(a, b) < 0.4 or high - low < 0.4:
            return
        n = math.ceil((high - low) / 10)
        for i in range(n):
            z, h = low + (high - low) * (i + 0.5) / n, (high - low) / n
            bars.append(((*a, z), (*b, z), 0.2, h / 2, 1))

    for k, (a, b) in enumerate(zip(ring, ring[1:])):
        long = math.dist(a, b)
        place = lambda s: tuple(a + (b - a) * s / long)
        if open_:
            continue
        at = 0.0
        for s, e, low in together(gates.get(k, [])):
            wall(place(at), place(s), floor, roof)
            wall(place(s), place(e), floor, low if low > ground.min() + 1.5 else floor)
            at = e
        wall(place(at), place(long), floor, roof)
    if open_:
        bars += [
            ((*p, floor), (*p, roof), 0.2, 0.2, 0)
            for p in posts(
                ring,
                [
                    (shapely.LineString(rope[:, :2]), CLEAR[key(kind, 0)[0]] + 0.3)
                    for kind, _, both in ropes
                    for rope in both
                ],
            )
        ]
    bars += [
        ((*a, roof), (*b, roof), w / 2, 0.25, 1)
        for a, b, w in strips(area.difference(shapely.union_all(holes)) if holes else area)
    ]
    return bars, floor, roof, sum(len(together(g)) for g in gates.values())


def problems():
    """What is wrong with the halls of the file: one that stands in a house of the survey, or over a rope's end the survey has a house for by now."""
    lines, halls, out = cableway_file.read((DATA / "cableways.bin").read_bytes()), [], []
    for t in (DATA / "cableway-halls.txt").read_text().splitlines():
        v = t.split(" ")
        if v[0] == "hall":
            halls.append((" ".join(v[6:]), float(v[1]), float(v[2]), []))
            high = float(v[5])
        # (its roof: level bars at its full height)
        elif v[0] != "#" and v[2] == v[5] and abs(float(v[2]) - high) < 0.06:
            halls[-1][3].append([float(x) for x in v[:8]])
    ends = np.array(
        [
            s[:2]
            for l in lines
            if l["kind"] in (TRAM, GONDOLA, MIXED, FUNITEL) and any(l["stops"])
            for s in l["spots"]
            if int(s[4]) == 0
        ]
    )
    areas = []
    for name, lon, lat, roofs in halls:
        if not roofs:
            raise SystemExit(f"{name} has no roof")
        k, y = EARTH * math.cos(math.radians(lat)), math.asinh(math.tan(math.radians(lat))) / (2 * math.pi)
        there = lambda e, n: survey.to_lv95(
            lon + e / k * 360, math.degrees(math.atan(math.sinh((y + n / k) * 2 * math.pi)))
        )
        areas.append(
            shapely.union_all(
                [shapely.LineString([there(*r[:2]), there(*r[3:5])]).buffer(r[6], cap_style="flat") for r in roofs]
            )
        )
    near = shapely.STRtree(found := houses([(a.centroid.x, a.centroid.y) for a in areas], 130))
    for (name, *_), a in zip(halls, areas):
        inside = sum(found[k].intersection(a).area for k in near.query(a, "intersects"))
        if inside > max(5, 0.03 * a.area):
            out.append(f"{name}: {inside:.0f} of {a.area:.0f} m² are in a house of the survey")
        own = [p for p in ends if a.distance(shapely.Point(p)) < NEAR + 1]
        if not own:
            out.append(f"{name}: no rope ends there")
        out += [
            f"{name}: the survey has a house for {p[0]:.0f} {p[1]:.0f}"
            for p in own
            if len(near.query(shapely.Point(p), "dwithin", AWAY - 0.1))
        ]
    return len(halls), out


def main():
    lines = cableway_file.read((DATA / "cableways.bin").read_bytes())
    ends = [
        (l, j)
        for l in lines
        if l["kind"] in (TRAM, GONDOLA, MIXED, FUNITEL) and any(l["stops"])
        for j in range(len(l["spots"]))
        if int(l["spots"][j][4]) == 0
    ]
    places = [tuple(l["spots"][j][:2]) for l, j in ends]
    near = shapely.STRtree(found := houses(sorted({(round(e, -1), round(n, -1)) for e, n in places}), 60))
    lone = [i for i, p in enumerate(places) if not len(near.query(shapely.Point(p), "dwithin", AWAY))]
    # (a large house's tile may lie further off: once more, wider, for the few that are left)
    near = shapely.STRtree(found := houses([places[i] for i in lone], 130))
    lone = [i for i in lone if not len(near.query(shapely.Point(places[i]), "dwithin", AWAY))]
    print(
        f"{len(places)} stations of the timetable's lines, {len(lone)} of them without a house of the survey within {AWAY:.0f} m"
    )
    ways, own, out = outlines([places[i] for i in lone]), {}, []
    for i in lone:
        best = min(ways, key=lambda w: w[2].distance(shapely.Point(places[i])))
        if best[2].distance(shapely.Point(places[i])) < NEAR:
            own.setdefault(best[0], (best, []))[1].append(i)
        else:
            print(f"  no outline: {ends[i][0]['name']}, {places[i][0]:.0f} {places[i][1]:.0f}")
    for (id_, tags, area), who in own.values():
        there = [found[k] for k in near.query(area, "intersects")]
        if there:
            area = (
                area.difference(shapely.union_all(there).buffer(0.3, join_style="mitre"))
                .buffer(-0.6, join_style="mitre")
                .buffer(0.6, join_style="mitre")
            )
        parts = [
            p
            for p in getattr(area, "geoms", [area])
            if p.area > LEAST and min(p.distance(shapely.Point(places[i])) for i in who) < NEAR
        ]
        if not parts:
            print(f"  the survey has it: {ends[who[0]][0]['name']}")
            continue
        ropes = []
        for i in who:
            l, j = ends[i]
            for n in (j - 1, j + 1):
                if 0 <= n < len(l["spots"]):
                    ropes.append((l["kind"], l["spots"][j][3], way(l, j, n - j)))
        part = max(parts, key=lambda p: p.area)
        part = shapely.Polygon(part.exterior)
        bars, floor, roof, gates = hall(part, ropes, tags.get("building") == "roof", part.area > LARGE)
        name = ends[who[0]][0]["name"]
        out.append((name, id_, part, bars, floor, roof))
        print(
            f"{name}: way {id_}, {part.area:.0f} m², {len(bars)} bars, roof {roof:.1f} ({roof - ropes[0][1]:.1f} over the rope), floor {floor:.1f}, {gates} openings"
        )
    text = [
        "# Halls of cableway stations that swissBUILDINGS3D does not have, made by scripts/make-cableway-halls.py (docs/cableways.md). Outlines: © OpenStreetMap contributors (ODbL); land: © swisstopo.",
        "# hall: longitude, latitude, metres above the sea, metres it reaches from there, its height, name. Then its bars: from and to in metres east, north and up from there, half of the width, half of the height, tone.",
    ]
    for name, id_, part, bars, floor, roof in sorted(out, key=lambda h: (h[0], h[2].centroid.x, h[2].centroid.y)):
        lon, lat = survey.to_lonlat(part.centroid.x, part.centroid.y)
        merc = lambda b: math.asinh(math.tan(math.radians(b))) / (2 * math.pi)
        k = EARTH * math.cos(math.radians(lat))

        def at(p):
            o, n = survey.to_lonlat(p[0], p[1])
            return (o - lon) / 360 * k, (merc(n) - merc(lat)) * k, p[2] - floor

        rows = [(*at(a), *at(b), w, h, tone) for a, b, w, h, tone in bars]
        text.append(
            f"hall {lon:.7f} {lat:.7f} {floor:.2f} {max(math.hypot(*r[i : i + 2]) for r in rows for i in (0, 3)) + 5:.0f} {roof - floor:.1f} {name}"
        )
        text += [" ".join(f"{v:.2f}".rstrip("0").rstrip(".") if v else "0" for v in r[:8]) + f" {r[8]}" for r in rows]
    (DATA / "cableway-halls.txt").write_text("\n".join(text) + "\n")
    print(f"{len(out)} halls, {sum(len(h[3]) for h in out)} bars, {(DATA / 'cableway-halls.txt').stat().st_size} bytes")


if __name__ == "__main__":
    main()
