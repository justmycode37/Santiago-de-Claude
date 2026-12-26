"""What others have measured of Switzerland's bridges, for `make-bridges.py` and `prove-bridges.py`, each asked for once and kept in the cache folder (some 30 MB):

- `pillars`, `outlines`: the cadastral survey's (Amtliche Vermessung, single objects "Pfeiler" and "Bruecke_Passerelle"), to a few centimetres, from geodienste.ch. Free to use with the source named in the cantons of `FREE`;
  St. Gallen allows no passing on, and Jura, Luzern, Neuchâtel, Nidwalden, Obwalden and Vaud ask for a permission: what is there comes from OpenStreetMap or is worked out.
- `osm`: OpenStreetMap's ways with `bridge=*`, its outlines (`man_made=bridge`) and its piers and pylons (`bridge:support`). ODbL."""
import json, math, pathlib, pickle, time, urllib.parse, urllib.request
import numpy as np
from swiss_land import metres

AGENT = {"User-Agent": "MapClient/1.0"}
CADASTRE = "https://geodienste.ch/db/av_0/deu"
FREE = {"AG", "AI", "AR", "BE", "BL", "BS", "FR", "GE", "GL", "GR", "SH", "SO", "SZ", "TG", "TI", "UR", "VS", "ZG", "ZH", "FL"}
OVERPASS = "https://overpass-api.de/api/interpreter"
_IN = '[out:json][timeout:170];area["ISO3166-1"="CH"][admin_level=2]->.c;'
# (bare ways first: they are 31 MB; then what is an area or a point)
OSM = {"ways": _IN + 'way(area.c)["bridge"]["bridge"!="no"];out tags geom;', "areas": _IN + '(nwr(area.c)["man_made"="bridge"];nwr(area.c)["bridge:support"];);out tags geom;'}
TAGS = ("railway", "highway", "bridge", "layer", "name", "indoor", "location", "bridge:structure", "bridge:support", "man_made", "usage", "service")


def ask(url, data=None, timeout=200):
    for again in (20, 10, 5, 0):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, data=data, headers=AGENT), timeout=timeout) as r: return json.load(r)
        except (OSError, ValueError):
            if not again: raise
            time.sleep(25 - again)


def _kept(cache, name, make):
    f = pathlib.Path(cache) / name
    if not f.exists():
        out = make()
        f.write_bytes(pickle.dumps(out))
    return pickle.loads(f.read_bytes())


def _objects(what, at_once=10_000):
    """The outer rings (LV95) of all areas of one kind in the cadastral survey: those that stand, not those that are planned."""
    out, start = [], 0
    wants = f"<Filter><PropertyIsEqualTo><PropertyName>Art</PropertyName><Literal>{what}</Literal></PropertyIsEqualTo></Filter>"
    while True:
        q = dict(SERVICE="WFS", VERSION="2.0.0", REQUEST="GetFeature", TYPENAMES="ms:SOSF", COUNT=at_once, STARTINDEX=start, SRSNAME="urn:ogc:def:crs:EPSG::2056", OUTPUTFORMAT="application/json; subtype=geojson", FILTER=wants)
        some = ask(CADASTRE + "?" + urllib.parse.urlencode(q))["features"]
        out += [np.array(f["geometry"]["coordinates"][0], float) for f in some if f["properties"]["Kanton"] in FREE and f["properties"]["Gueltigkeit"] == "gueltig" and f["geometry"]]
        start += len(some)
        if len(some) < at_once: return [r for r in out if len(r) > 3]


def rectangle(ring):
    """The narrowest rectangle round an area: its middle, the direction of its longer side, how long that and the other one are, and whether it is round rather than square."""
    p = ring[:-1] if np.allclose(ring[0], ring[-1]) else ring
    e = np.diff(np.vstack([p, p[:1]]), axis=0)
    e = e[np.hypot(*e.T) > 0.01]
    best = None
    for d in e / np.hypot(*e.T)[:, None]:
        u, v = p @ d, p @ [-d[1], d[0]]
        a, b = np.ptp(u), np.ptp(v)
        if best is None or a * b < best[0]: best = a * b, d, (u.min() + u.max()) / 2, (v.min() + v.max()) / 2, a, b
    if best is None: return None
    _, d, u, v, a, b = best
    middle, n = d * u + np.array([-d[1], d[0]]) * v, np.array([-d[1], d[0]])
    q = p - p[0]
    area = abs((q[:, 0] * np.roll(q[:, 1], -1) - np.roll(q[:, 0], -1) * q[:, 1]).sum()) / 2
    is_round = len(p) > 5 and 0.7 < a / max(b, 0.01) < 1.4 and 0.66 < area / max(a * b, 1e-6) < 0.9
    return (*middle, *(d if a >= b else n), max(a, b), min(a, b), float(is_round))


def pillars(cache):
    """Pillars of the cadastral survey, each (east, north, direction of its longer side, how long that and the other one, round or not)."""
    def make(): return np.array([r for r in map(rectangle, _objects("Pfeiler")) if r and r[4] < 60 and r[4] * r[5] > 0.01])
    return _kept(cache, "cadastre-pillars.pickle", make)


def outlines(cache): return _kept(cache, "cadastre-bridges.pickle", lambda: _objects("Bruecke_Passerelle"))


def osm(cache):
    """`ways`: [(id, tags, line in LV95)], `areas`: [(tags, ring in LV95)], `supports`: like `pillars`, with "pier" or "pylon" at the end."""
    def flat(points):
        g = np.array([(p["lon"], p["lat"]) for p in points if p], float)
        return np.column_stack(metres(g[:, 0], g[:, 1])) if len(g) else g

    def make():
        got = {k: ask(OVERPASS, urllib.parse.urlencode({"data": q}).encode())["elements"] for k, q in OSM.items()}
        few = lambda e: {k: e["tags"][k] for k in TAGS if k in e["tags"]}
        out = dict(ways=[(e["id"], few(e), flat(e["geometry"])) for e in got["ways"] if len(e.get("geometry", [])) > 1], areas=[], supports=[])
        for e in got["areas"]:
            t = few(e)
            kind = {"pier": "pier", "pillar": "pier", "yes": "pier", "pylon": "pylon"}.get(t.get("bridge:support"))
            rings = [flat(e["geometry"])] if "geometry" in e else [flat(m["geometry"]) for m in e.get("members", []) if m.get("role") == "outer" and "geometry" in m]
            rings = [r for r in rings if len(r) > 3 and np.allclose(r[0], r[-1])]
            if t.get("man_made") == "bridge": out["areas"] += [(t, r) for r in rings]
            elif kind and e["type"] == "node": out["supports"].append((*flat([e])[0], 1.0, 0.0, 0.0, 0.0, 0.0, kind))
            elif kind: out["supports"] += [(*v, kind) for r in rings if (v := rectangle(r)) and v[4] < 60]
        return out
    return _kept(cache, "osm-bridges.pickle", make)


if __name__ == "__main__":
    import sys
    p, o, m = pillars(sys.argv[1]), outlines(sys.argv[1]), osm(sys.argv[1])
    print(f"{len(p)} pillars and {len(o)} outlines of the cadastral survey; of OpenStreetMap {len(m['ways'])} ways, {len(m['areas'])} outlines, {len(m['supports'])} supports")
