"""How high swisstopo's land is at many places at once, for the scripts that make and check the bridges."""
import json, math, time, urllib.parse, urllib.request
import numpy as np

PROFILE = "https://api3.geo.admin.ch/rest/services/profile.json?distinct_points=true&nb_points=2&sr=2056"


def metres(lon, lat):
    """LV95, by swisstopo's formula: a metre in the plan is a metre there."""
    p, l = (np.asarray(lat) * 3600 - 169028.66) / 10000, (np.asarray(lon) * 3600 - 26782.5) / 10000
    e = 2600072.37 + 211455.93 * l - 10938.51 * l * p - 0.36 * l * p * p - 44.54 * l ** 3
    n = 1200147.07 + 308807.95 * p + 3745.25 * l * l + 76.63 * p * p - 194.56 * l * l * p + 119.79 * p ** 3
    return e, n


def land(places, at_once=2000):
    """Metres above the sea at places in LV95, by the height service's profiles: a line through 2,000 of them is one question. nan: beyond the border."""
    out = []
    for i in range(0, len(places), at_once):
        asked = np.round(places[i:i + at_once], 1).tolist()
        line = asked if len(asked) > 1 else asked + [[asked[0][0] + 1, asked[0][1]]]
        r = urllib.request.Request(PROFILE, data=json.dumps({"type": "LineString", "coordinates": line}).encode(), headers={"User-Agent": "MapClient/1.0", "Content-Type": "application/json"})
        got = {(round(p["easting"], 1), round(p["northing"], 1)): p["alts"]["COMB"] for p in json.load(urllib.request.urlopen(r, timeout=60))}
        out += [got.get(tuple(p), math.nan) for p in asked]
    return np.array(out, float)


def surface(places):
    """The same without the service's steps: it answers with the nearest point of a grid of 2 m (the odd metres), here it goes evenly from one to the next, as a mesh does."""
    p = np.asarray(places, float)
    low = np.floor((p - 1) / 2) * 2 + 1
    corners = np.stack([low + (x, y) for y in (0, 2) for x in (0, 2)], 1).reshape(-1, 2)
    each, back = np.unique(corners.astype(int), axis=0, return_inverse=True)
    a, b, c, d = land(each)[back.ravel()].reshape(-1, 4).T
    x, y = ((p - low) / 2).T
    return (a * (1 - x) + b * x) * (1 - y) + (c * (1 - x) + d * x) * y


def heading(line):
    """The last point of a line (x, y, height), the way on from there and how it climbs (both of its last 6 m), and how long it is."""
    s = np.concatenate([[0], np.cumsum(np.hypot(*np.diff(line[:, :2], axis=0).T))])
    d = line[-1] - [np.interp(max(0, s[-1] - 6), s, line[:, c]) for c in range(3)]
    run = max(1e-6, math.hypot(*d[:2]))
    return *line[-1], *d[:2] / run, d[2] / run, s[-1]


def strip(p, d, long, wide):
    """The corners of a deck from p on in the direction d."""
    p, d = np.asarray(p, float), np.asarray(d, float)
    side = np.array([d[1], -d[0]]) * wide / 2
    return [p - side, p + side, p + side + d * long, p - side + d * long]


IDENTIFY, LAYERS = "https://api3.geo.admin.ch/rest/services/ech/MapServer/identify", {"ch.swisstopo.vec25-gebaeude": "house", "ch.swisstopo.swisstlm3d-strassen": "road", "ch.swisstopo.swisstlm3d-eisenbahnnetz": "rail", "ch.swisstopo.swisstlm3d-gewaessernetz": "water"}


def things(ring):
    """What the maps have on an area (its corners in LV95): [("house" | "road" | "rail" | "water", its lines, none for a house)]. The houses are those of the older map, the rest is swissTLM3D."""
    (w, s), (e, n) = np.min(ring, 0), np.max(ring, 0)
    ask = dict(geometryType="esriGeometryPolygon", geometry=json.dumps({"rings": [np.round([*ring, ring[0]], 2).tolist()]}), layers="all:" + ",".join(LAYERS), tolerance=0, sr=2056, geometryFormat="geojson",
               mapExtent=f"{w:.1f},{s:.1f},{e:.1f},{n:.1f}", imageDisplay="100,100,96", returnGeometry="true", lang="en", limit=50)
    r = urllib.request.Request(IDENTIFY + "?" + urllib.parse.urlencode(ask), headers={"User-Agent": "MapClient/1.0"})
    for again in (1, 1, 0):
        try:
            found = json.load(urllib.request.urlopen(r, timeout=30))["results"]
            break
        except Exception:
            if not again: raise
            time.sleep(2)
    out = []
    for f in found:
        g, what = f["geometry"], LAYERS[f["layerBodId"]]
        out.append((what, [] if what == "house" else list(parts(g["coordinates"]))))
    return out


def parts(c):
    """The lines in a geometry's coordinates, however deep they lie."""
    if c and not isinstance(c[0][0], list): yield [q[:2] for q in c]
    else:
        for l in c: yield from parts(l)


def crossed(ring, a, b, found):
    """On the way from a to b: "house", or what runs across it and how many metres from a."""
    a, b = np.asarray(a, float), np.asarray(b, float)
    d, out = b - a, []
    for what, lines in found:
        if what == "house": out.append((what, 0.0))
        for l in lines:
            p = np.array(l)
            q = np.diff(p, axis=0)
            over = d[0] * q[:, 1] - d[1] * q[:, 0]
            long = np.maximum(1e-9, np.hypot(*q.T)) * math.hypot(*d)
            with np.errstate(divide="ignore", invalid="ignore"):
                t, u = ((p[:-1, 0] - a[0]) * q[:, 1] - (p[:-1, 1] - a[1]) * q[:, 0]) / over, ((p[:-1, 0] - a[0]) * d[1] - (p[:-1, 1] - a[1]) * d[0]) / over
            # (what goes along with it, less than 25 degrees off, is its own road)
            for k in np.flatnonzero((np.abs(over) / long > 0.42) & (t >= 0) & (t <= 1) & (u >= 0) & (u <= 1)): out.append((what, float(t[k]) * math.hypot(*d)))
    return out
