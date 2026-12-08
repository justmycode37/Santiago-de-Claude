"""Sample door-to-door trips in and between Swiss cities and ask a Kante engine for every journey it would offer, in
several ways, so the analysis (analyse.py) can compare the quickest choice with one that keeps you out of the cold.

    uv run --with protobuf python3 plan_sample.py --engine http://127.0.0.1:18093 --data DATA --trips 3000 \
        --days 2026-11-16,2026-11-17 --out candidates.jsonl.gz [--seed 1] [--workers 8]

Trips (from the official building address register, DATA/raw/register/adr.csv.zip): from a home (residential
address) to any address.
  - urban (60 %): both in one of eight cities' own municipality, at least 1.2 km apart in a straight line;
  - agglo (25 %): between a home 4–18 km from a city's main station (not in the city) and an address in the city,
    either way round;
  - intercity (15 %): between two of the cities.
Each at a random minute from 06:30 to 20:30 of one of the days.

Asked for each trip (depart at that minute): the engine's default answer and its next page; with the longest walk
to the first stop and from the last cut to 8 and to 5 minutes (journeys that ride closer to the door); and with two
minutes more at every change (journeys whose connections hold when a vehicle runs late), alone and with the 5-minute
walks. Every distinct journey is kept once, with the questions that found it.
"""
import argparse, concurrent.futures as cf, csv, datetime as dt, gzip, io, json, math, random, sys, unicodedata, zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from kante_client import Engine, KanteError  # noqa: E402

CITIES = {  # municipality (COM_NAME) → main station
    "Zürich": (47.3779, 8.5402), "Bern": (46.9490, 7.4391), "Basel": (47.5476, 7.5897), "Genève": (46.2102, 6.1424),
    "Lausanne": (46.5168, 6.6291), "Luzern": (47.0502, 8.3102), "Winterthur": (47.5003, 8.7237), "St. Gallen": (47.4233, 9.3696),
}
VARIANTS = {"default": {}, "walk8": {"maxWalkMin": 8}, "walk5": {"maxWalkMin": 5}, "margin2": {"transferMarginS": 120},
            "walk5margin2": {"maxWalkMin": 5, "transferMarginS": 120}}


def wgs84(e, n):
    """LV95 → WGS84 (swisstopo's approximate formulas, about 1 m)."""
    y, x = (e - 2600000) / 1e6, (n - 1200000) / 1e6
    lon = 2.6779094 + 4.728982 * y + 0.791484 * y * x + 0.1306 * y * x * x - 0.0436 * y ** 3
    lat = 16.9023892 + 3.238272 * x - 0.270978 * y * y - 0.002528 * x * x - 0.0447 * y * y * x - 0.0140 * x ** 3
    return lat * 100 / 36, lon * 100 / 36


def dist_km(a, b):
    la = math.radians((a[0] + b[0]) / 2)
    return math.hypot((a[0] - b[0]) * 111.2, (a[1] - b[1]) * 111.2 * math.cos(la))


def load_addresses(data):
    """{city: {"core": [(lat, lon, residential)], "agglo": [...]}}"""
    zf = zipfile.ZipFile(Path(data) / "raw/register/adr.csv.zip")
    name = next(n for n in zf.namelist() if n.endswith(".csv"))
    out = {c: {"core": [], "agglo": []} for c in CITIES}
    with zf.open(name) as f:
        r = csv.reader(io.TextIOWrapper(f, encoding="utf-8-sig"), delimiter=";")
        ix = {c: i for i, c in enumerate(next(r))}
        for row in r:
            if row[ix["ADR_STATUS"]] != "real" or not row[ix["ADR_EASTING"]]:
                continue
            p = wgs84(float(row[ix["ADR_EASTING"]]), float(row[ix["ADR_NORTHING"]]))
            res = row[ix["BDG_CATEGORY"]] == "residential"
            com = row[ix["COM_NAME"]]
            if com in CITIES:
                out[com]["core"].append((round(p[0], 6), round(p[1], 6), res))
                continue
            for c, hub in CITIES.items():
                if 4 <= dist_km(p, hub) <= 18:
                    out[c]["agglo"].append((round(p[0], 6), round(p[1], 6), res))
                    break
    return out


def sample_trips(addr, n, days, rng):
    cities = list(CITIES)
    home = {c: {k: [a for a in v if a[2]] for k, v in d.items()} for c, d in addr.items()}
    trips = []
    while len(trips) < n:
        u = rng.random()
        c = rng.choice(cities)
        if u < 0.60:
            kind = "urban"
            o = rng.choice(home[c]["core"])
            d = rng.choice(addr[c]["core"])
            if dist_km(o, d) < 1.2:
                continue
        elif u < 0.85:
            kind = "agglo"
            o = rng.choice(home[c]["agglo"])
            d = rng.choice(addr[c]["core"])
            if rng.random() < 0.5:
                o, d = d, o
        else:
            kind = "intercity"
            c2 = rng.choice([x for x in cities if x != c])
            o = rng.choice(home[c]["core"])
            d = rng.choice(addr[c2]["core"])
            c = f"{c}-{c2}"
        day = rng.choice(days)
        minute = rng.randint(6 * 60 + 30, 20 * 60 + 30)
        t = dt.datetime.fromisoformat(day).replace(hour=minute // 60, minute=minute % 60, tzinfo=dt.timezone(dt.timedelta(hours=1)))
        trips.append({"id": len(trips), "kind": kind, "city": c, "from": o[:2], "to": d[:2], "day": day,
                      "time": int(t.timestamp()), "km": round(dist_km(o, d), 2)})
    return trips


def walk_parts(w):
    """Metres of a walk by what is over it: open, roof (arcades, passages through buildings), underground (underpasses,
    floors below the street) and indoor; split from its geometry, its covered ranges and its floors."""
    pts, lv = w.get("geometry", []), w.get("levels", [])
    cover = {}
    for c in w.get("covered", []):
        for i in range(c["from"], c["to"]):
            cover[i] = c["kind"]
    parts = {"open": 0.0, "roof": 0.0, "under": 0.0, "indoor": 0.0}
    for i in range(len(pts) - 1):
        a, b = pts[i], pts[i + 1]
        m = dist_km((a["lat"], a["lon"]), (b["lat"], b["lon"])) * 1000
        k = cover.get(i)
        la = lv[i].get("level", 0) if i < len(lv) else 0
        lb = lv[i + 1].get("level", 0) if i + 1 < len(lv) else 0
        if k == "indoors":
            parts["indoor"] += m
        elif k == "underpass" or (la + lb) / 2 < 0:
            parts["under"] += m
        elif k in ("arcade", "passage"):
            parts["roof"] += m
        else:
            parts["open"] += m
    if w.get("approximate"):
        parts = {"open": sum(parts.values()) or w.get("distanceM", 0), "roof": 0.0, "under": 0.0, "indoor": 0.0}
    return {k: round(v) for k, v in parts.items()}


def call_of(c):
    q = c.get("quay", {})
    return {"quay": q.get("id", ""), "station": q.get("stationId", ""), "name": q.get("stationName", ""), "level": q.get("level"),
            "aimedArr": c.get("aimedArr"), "aimedDep": c.get("aimedDep"), "arr": c.get("arr"), "dep": c.get("dep")}


def journey_of(j):
    legs = []
    for l in j["legs"]:
        if l["type"] == "walk":
            legs.append({"t": "walk", "kind": l["kind"], "dep": l["dep"], "arr": l["arr"], "s": l["durationS"], "m": l["distanceM"],
                         "approx": l.get("approximate", False), "parts": walk_parts(l),
                         "to": (l["to"].get("quay") or {}).get("id")})
        else:
            legs.append({"t": "ride", "line": l["line"].get("name", ""), "cat": l["line"].get("category", ""), "mode": l["line"].get("mode", ""),
                         "trip": l["tripId"], "date": l["serviceDate"], "from": call_of(l["from"]), "to": call_of(l["to"]),
                         "seated": l.get("stayOnBoard", False), "headway": l.get("headwayS")})
    return {"dep": j["dep"], "arr": j["arr"], "transfers": j["transfers"], "walkS": j["walkS"], "legs": legs,
            "alerts": [a["kind"] for a in j.get("alerts", [])]}


def signature(j):
    return tuple((l["trip"], l["from"]["quay"], l["to"]["quay"]) if l["t"] == "ride" else (l["kind"], l["m"]) for l in j["legs"]) + (j["dep"],)


def plan_trip(engine, trip):
    found, order, errors = {}, [], []
    base = {"from": {"pos": {"lat": trip["from"][0], "lon": trip["from"][1]}}, "to": {"pos": {"lat": trip["to"][0], "lon": trip["to"][1]}},
            "time": trip["time"]}
    for name, opts in VARIANTS.items():
        req = dict(base, options=opts) if opts else dict(base)
        pages = [req]
        if name == "default":
            pages.append(None)
        res = None
        for i, p in enumerate(pages):
            if p is None:
                if not res or not res.get("later"):
                    break
                p = dict(req, page=res["later"])
            try:
                res = engine.ask("Plan", p, timeout=60)
            except KanteError as e:
                errors.append(f"{name}: {e}")
                break
            for j in res.get("journeys", []):
                jj = journey_of(j)
                sig = signature(jj)
                if sig not in found:
                    found[sig] = dict(jj, found=[])
                    order.append(sig)
                found[sig]["found"].append(name if i == 0 else f"{name}+later")
    return dict(trip, journeys=[found[s] for s in order], errors=errors)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--engine", default="http://127.0.0.1:18093")
    ap.add_argument("--data", required=True)
    ap.add_argument("--trips", type=int, default=3000)
    ap.add_argument("--days", required=True)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--workers", type=int, default=8)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    rng = random.Random(a.seed)
    cache = Path(a.out).with_suffix(".addresses.json.gz")
    if cache.exists():
        addr = json.load(gzip.open(cache, "rt"))
    else:
        addr = load_addresses(a.data)
        json.dump(addr, gzip.open(cache, "wt"))
    print({c: {k: len(v) for k, v in d.items()} for c, d in addr.items()}, file=sys.stderr)
    trips = sample_trips(addr, a.trips, a.days.split(","), rng)
    engine = Engine(a.engine)
    done = 0
    with gzip.open(a.out, "wt") as out, cf.ThreadPoolExecutor(a.workers) as ex:
        for rec in ex.map(lambda t: plan_trip(engine, t), trips):
            out.write(json.dumps(rec, separators=(",", ":")) + "\n")
            done += 1
            if done % 200 == 0:
                print(f"{done}/{len(trips)}", file=sys.stderr, flush=True)


if __name__ == "__main__":
    main()
