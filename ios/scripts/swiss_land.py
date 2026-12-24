"""How high swisstopo's land is at many places at once, for the scripts that make and check the bridges."""
import json, math, urllib.request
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
