"""How high swisstopo's land is at many places at once, for the scripts that make and check the bridges."""

import json, math, time, urllib.parse, urllib.request
import numpy as np

PROFILE = "https://api3.geo.admin.ch/rest/services/profile.json?distinct_points=true&nb_points=2&sr=2056"


# Switzerland's own grid (LV95), as swisstopo's "Formeln und Konstanten" has it: Bessel's ellipsoid, the oblique cylinder through Bern, and the way from there to WGS84.
_A, _E2, _WA, _WE2 = 6377397.155, 0.006674372230614, 6378137.0, 0.00669437999014
_E, _SHIFT = math.sqrt(_E2), np.array([674.374, 15.056, 405.346])
_B0, _L0 = math.radians(46 + 57 / 60 + 8.66 / 3600), math.radians(7 + 26 / 60 + 22.5 / 3600)
_R, _TURN = (
    _A * math.sqrt(1 - _E2) / (1 - _E2 * math.sin(_B0) ** 2),
    math.sqrt(1 + _E2 / (1 - _E2) * math.cos(_B0) ** 4),
)
_b0 = math.asin(math.sin(_B0) / _TURN)
_iso = lambda b: np.log(np.tan(np.pi / 4 + b / 2))
_K = float(_iso(_b0) - _TURN * _iso(_B0) + _TURN * _E * math.atanh(_E * math.sin(_B0)))


def _space(lon, lat, h, a, e2):
    n = a / np.sqrt(1 - e2 * np.sin(lat) ** 2)
    return np.stack(
        [(n + h) * np.cos(lat) * np.cos(lon), (n + h) * np.cos(lat) * np.sin(lon), (n * (1 - e2) + h) * np.sin(lat)], -1
    )


def _angles(x, a, e2):
    p = np.hypot(x[..., 0], x[..., 1])
    lat = np.arctan2(x[..., 2], p * (1 - e2))
    for _ in range(5):
        lat = np.arctan2(x[..., 2] + e2 * a / np.sqrt(1 - e2 * np.sin(lat) ** 2) * np.sin(lat), p)
    return np.arctan2(x[..., 1], x[..., 0]), lat


def metres(lon, lat):
    """LV95, to the millimetre: a metre in the plan is a metre there. (The height in between is that of the middle of the country: it moves nothing.)"""
    l, b = _angles(
        _space(np.radians(np.asarray(lon, float)), np.radians(np.asarray(lat, float)), 550.0, _WA, _WE2) - _SHIFT,
        _A,
        _E2,
    )
    b, l = (
        2 * (np.arctan(np.exp(_TURN * _iso(b) - _TURN * _E * np.arctanh(_E * np.sin(b)) + _K)) - np.pi / 4),
        _TURN * (l - _L0),
    )
    y = np.arctan2(np.sin(l), math.sin(_b0) * np.tan(b) + math.cos(_b0) * np.cos(l))
    x = np.arctanh(math.cos(_b0) * np.sin(b) - math.sin(_b0) * np.cos(b) * np.cos(l))
    return 2600000 + _R * y, 1200000 + _R * x


def degrees(e, n):
    """Longitude and latitude (WGS84) of places in LV95."""
    l, b = (
        (np.asarray(e, float) - 2600000) / _R,
        2 * (np.arctan(np.exp((np.asarray(n, float) - 1200000) / _R)) - np.pi / 4),
    )
    s = np.arcsin(math.cos(_b0) * np.sin(b) + math.sin(_b0) * np.cos(b) * np.cos(l))
    lon, lat = _L0 + np.arctan2(np.sin(l), math.cos(_b0) * np.cos(l) - math.sin(_b0) * np.tan(b)) / _TURN, s
    for _ in range(8):
        lat = 2 * np.arctan(np.exp((_iso(s) - _K) / _TURN + _E * np.arctanh(_E * np.sin(lat)))) - np.pi / 2
    lon, lat = _angles(_space(lon, lat, 500.0, _A, _E2) + _SHIFT, _WA, _WE2)
    return np.degrees(lon), np.degrees(lat)


def land(places, at_once=2000):
    """Metres above the sea at places in LV95, by the height service's profiles: a line through 2,000 of them is one question. nan: beyond the border."""
    out = []
    for i in range(0, len(places), at_once):
        asked = np.round(places[i : i + at_once], 1).tolist()
        line = asked if len(asked) > 1 else asked + [[asked[0][0] + 1, asked[0][1]]]
        r = urllib.request.Request(
            PROFILE,
            data=json.dumps({"type": "LineString", "coordinates": line}).encode(),
            headers={"User-Agent": "MapClient/1.0", "Content-Type": "application/json"},
        )
        got = {
            (round(p["easting"], 1), round(p["northing"], 1)): p["alts"]["COMB"]
            for p in json.load(urllib.request.urlopen(r, timeout=60))
        }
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


IDENTIFY, LAYERS = (
    "https://api3.geo.admin.ch/rest/services/ech/MapServer/identify",
    {
        "ch.swisstopo.vec25-gebaeude": "house",
        "ch.swisstopo.swisstlm3d-strassen": "road",
        "ch.swisstopo.swisstlm3d-eisenbahnnetz": "rail",
        "ch.swisstopo.swisstlm3d-gewaessernetz": "water",
    },
)


def things(ring):
    """What the maps have on an area (its corners in LV95): [("house" | "road" | "rail" | "water", its lines, none for a house)]. The houses are those of the older map, the rest is swissTLM3D."""
    (w, s), (e, n) = np.min(ring, 0), np.max(ring, 0)
    ask = dict(
        geometryType="esriGeometryPolygon",
        geometry=json.dumps({"rings": [np.round([*ring, ring[0]], 2).tolist()]}),
        layers="all:" + ",".join(LAYERS),
        tolerance=0,
        sr=2056,
        geometryFormat="geojson",
        mapExtent=f"{w:.1f},{s:.1f},{e:.1f},{n:.1f}",
        imageDisplay="100,100,96",
        returnGeometry="true",
        lang="en",
        limit=50,
    )
    r = urllib.request.Request(IDENTIFY + "?" + urllib.parse.urlencode(ask), headers={"User-Agent": "MapClient/1.0"})
    for again in (1, 1, 0):
        try:
            found = json.load(urllib.request.urlopen(r, timeout=30))["results"]
            break
        except Exception:
            if not again:
                raise
            time.sleep(2)
    out = []
    for f in found:
        g, what = f["geometry"], LAYERS[f["layerBodId"]]
        out.append((what, [] if what == "house" else list(parts(g["coordinates"]))))
    return out


def parts(c):
    """The lines in a geometry's coordinates, however deep they lie."""
    if c and not isinstance(c[0][0], list):
        yield [q[:2] for q in c]
    else:
        for l in c:
            yield from parts(l)


def crossed(ring, a, b, found):
    """On the way from a to b: "house", or what runs across it and how many metres from a."""
    a, b = np.asarray(a, float), np.asarray(b, float)
    d, out = b - a, []
    for what, lines in found:
        if what == "house":
            out.append((what, 0.0))
        for l in lines:
            p = np.array(l)
            q = np.diff(p, axis=0)
            over = d[0] * q[:, 1] - d[1] * q[:, 0]
            long = np.maximum(1e-9, np.hypot(*q.T)) * math.hypot(*d)
            with np.errstate(divide="ignore", invalid="ignore"):
                t, u = (
                    ((p[:-1, 0] - a[0]) * q[:, 1] - (p[:-1, 1] - a[1]) * q[:, 0]) / over,
                    ((p[:-1, 0] - a[0]) * d[1] - (p[:-1, 1] - a[1]) * d[0]) / over,
                )
            # (what goes along with it, less than 25 degrees off, is its own road)
            for k in np.flatnonzero((np.abs(over) / long > 0.42) & (t >= 0) & (t <= 1) & (u >= 0) & (u <= 1)):
                out.append((what, float(t[k]) * math.hypot(*d)))
    return out
