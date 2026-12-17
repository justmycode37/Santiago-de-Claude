"""Less-time-outside experiment tooling: download Ist-Daten, sample candidate trips, and evaluate policies.

  outside.py istdaten CACHE YYYY-MM-DD [...]
  outside.py sample   --data DATA --days D1,D2 --out candidates.jsonl.gz [--engine URL] [--trips 3000] [--seed 1] [--workers 8]
  outside.py analyse  --candidates C.jsonl.gz --shelter shelter.csv --istdaten DIR --out DIR [--weights cold] [--engine URL]
"""
import argparse
import bisect
import collections
import concurrent.futures as cf
import csv
import datetime as dt
import gzip
import importlib.util
import io
import json
import math
from multiprocessing import Pool
import os
from pathlib import Path
import random
import statistics
import sys
import unicodedata
import zipfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

CITIES = {
    "Zürich": (47.3779, 8.5402), "Bern": (46.9490, 7.4391), "Basel": (47.5476, 7.5897), "Genève": (46.2102, 6.1424),
    "Lausanne": (46.5168, 6.6291), "Luzern": (47.0502, 8.3102), "Winterthur": (47.5003, 8.7237), "St. Gallen": (47.4233, 9.3696),
}
VARIANTS = {
    "default": {}, "walk8": {"maxWalkMin": 8}, "walk5": {"maxWalkMin": 5},
    "margin2": {"transferMarginS": 120}, "walk5margin2": {"maxWalkMin": 5, "transferMarginS": 120},
}
WEIGHTS = {
    "cold": {"open": 1.0, "roof": 0.5, "under": 0.25, "indoor": 0.0},
    "rain": {"open": 1.0, "roof": 0.1, "under": 0.0, "indoor": 0.0},
    "open-only": {"open": 1.0, "roof": 1.0, "under": 1.0, "indoor": 0.0},
}
CLASS_PART = {"open": "open", "roof": "roof", "underground": "under", "indoor": "indoor"}
REFUGE_MARGIN_S, LIVE_BUFFER_S, MISSED_WAIT_MAX_S, CATCH_S = 60, 90, 3600, 10
SLACK_BUCKETS = (0, 30, 60, 120, 240, 480)


def norm_line(s):
    s = unicodedata.normalize("NFKD", s or "").encode("ascii", "ignore").decode().lower()
    return "".join(c for c in s if c.isalnum())


def station_uic(sloid, fallback=None):
    p = (sloid or "").split("sloid:")
    if len(p) == 2 and p[1].split(":")[0].isdigit():
        return str(8500000 + int(p[1].split(":")[0]))
    return fallback


def wgs84(e, n):
    y, x = (e - 2600000) / 1e6, (n - 1200000) / 1e6
    lon = 2.6779094 + 4.728982 * y + 0.791484 * y * x + 0.1306 * y * x * x - 0.0436 * y ** 3
    lat = 16.9023892 + 3.238272 * x - 0.270978 * y * y - 0.002528 * x * x - 0.0447 * y * y * x - 0.0140 * x ** 3
    return lat * 100 / 36, lon * 100 / 36


def dist_km(a, b):
    la = math.radians((a[0] + b[0]) / 2)
    return math.hypot((a[0] - b[0]) * 111.2, (a[1] - b[1]) * 111.2 * math.cos(la))


def _hops():
    spec = importlib.util.spec_from_file_location("ist_daten_hops", HERE.parents[2] / "livemap/measure/ist_daten_hops.py")
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


# ---------------------------------------------------------------- istdaten

def _swiss_unix(s):
    s = s.strip()
    if not s:
        return ""
    t = dt.datetime.strptime(s, "%d.%m.%Y %H:%M:%S" if s.count(":") == 2 else "%d.%m.%Y %H:%M")
    def last_sunday(y, m):
        d = dt.date(y, m + 1, 1) - dt.timedelta(days=1)
        return d - dt.timedelta(days=(d.weekday() + 1) % 7)
    summer = dt.datetime.combine(last_sunday(t.year, 3), dt.time(2)) <= t < dt.datetime.combine(last_sunday(t.year, 10), dt.time(3))
    return str(int((t - dt.timedelta(hours=2 if summer else 1)).replace(tzinfo=dt.timezone.utc).timestamp()))


def reduce_day(args):
    cache, day, url = args
    out = Path(cache) / f"{day}.csv.gz"
    if out.exists():
        return day, "cached"
    raw = Path(cache) / f"{day}_istdaten.csv"
    if not raw.exists():
        _hops().download(url, str(raw))
    n, tmp = 0, str(out) + ".part"
    with open(raw, encoding="utf-8-sig", newline="") as f, gzip.open(tmp, "wt", newline="") as g:
        r = csv.reader(f, delimiter=";")
        ix = {c: i for i, c in enumerate(next(r))}
        w = csv.writer(g)
        w.writerow(["fahrt", "station", "line", "product", "sched_arr", "arr", "arr_real", "sched_dep", "dep", "dep_real", "cancelled", "extra"])
        for row in r:
            bp = row[ix["BPUIC"]]
            if not bp.startswith("85") or row[ix["DURCHFAHRT_TF"]] == "true":
                continue
            w.writerow([
                row[ix["FAHRT_BEZEICHNER"]], station_uic(row[ix["SLOID"]], bp[:7]), norm_line(row[ix["LINIEN_TEXT"]]), row[ix["PRODUKT_ID"]].strip(),
                _swiss_unix(row[ix["ANKUNFTSZEIT"]]), _swiss_unix(row[ix["AN_PROGNOSE"]]), int(row[ix["AN_PROGNOSE_STATUS"]] == "REAL"),
                _swiss_unix(row[ix["ABFAHRTSZEIT"]]), _swiss_unix(row[ix["AB_PROGNOSE"]]), int(row[ix["AB_PROGNOSE_STATUS"]] == "REAL"),
                int(row[ix["FAELLT_AUS_TF"]] == "true"), int(row[ix["ZUSATZFAHRT_TF"]] == "true"),
            ])
            n += 1
    os.replace(tmp, out)
    raw.unlink()
    return day, n


def cmd_istdaten(a):
    os.makedirs(a.cache, exist_ok=True)
    links = _hops().discover_links()
    missing = [d for d in a.days if d not in links]
    if missing:
        raise SystemExit(f"not published: {missing}")
    with Pool(min(len(a.days), 8)) as p:
        for day, n in p.imap_unordered(reduce_day, [(a.cache, d, links[d]) for d in a.days]):
            print(day, n, flush=True)


# ---------------------------------------------------------------- sample

def load_addresses(data):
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
            item = (round(p[0], 6), round(p[1], 6), row[ix["BDG_CATEGORY"]] == "residential")
            com = row[ix["COM_NAME"]]
            if com in CITIES:
                out[com]["core"].append(item)
                continue
            for c, hub in CITIES.items():
                if 4 <= dist_km(p, hub) <= 18:
                    out[c]["agglo"].append(item)
                    break
    return out


def sample_trips(addr, n, days, rng):
    cities = list(CITIES)
    home = {c: {k: [a for a in v if a[2]] for k, v in d.items()} for c, d in addr.items()}
    trips = []
    while len(trips) < n:
        u, c = rng.random(), rng.choice(cities)
        if u < 0.60:
            kind, o, d = "urban", rng.choice(home[c]["core"]), rng.choice(addr[c]["core"])
            if dist_km(o, d) < 1.2:
                continue
        elif u < 0.85:
            kind, o, d = "agglo", rng.choice(home[c]["agglo"]), rng.choice(addr[c]["core"])
            if rng.random() < 0.5:
                o, d = d, o
        else:
            c2 = rng.choice([x for x in cities if x != c])
            kind, o, d, c = "intercity", rng.choice(home[c]["core"]), rng.choice(addr[c2]["core"]), f"{c}-{c2}"
        day, minute = rng.choice(days), rng.randint(6 * 60 + 30, 20 * 60 + 30)
        t = dt.datetime.fromisoformat(day).replace(hour=minute // 60, minute=minute % 60, tzinfo=dt.timezone(dt.timedelta(hours=1)))
        trips.append({"id": len(trips), "kind": kind, "city": c, "from": o[:2], "to": d[:2], "day": day, "time": int(t.timestamp()), "km": round(dist_km(o, d), 2)})
    return trips


def walk_parts(w):
    pts, lv = w.get("geometry", []), w.get("levels", [])
    cover = {i: c["kind"] for c in w.get("covered", []) for i in range(c["from"], c["to"])}
    parts = {"open": 0.0, "roof": 0.0, "under": 0.0, "indoor": 0.0}
    for i in range(len(pts) - 1):
        m = dist_km((pts[i]["lat"], pts[i]["lon"]), (pts[i + 1]["lat"], pts[i + 1]["lon"])) * 1000
        k = cover.get(i)
        la = lv[i].get("level", 0) if i < len(lv) else 0
        lb = lv[i + 1].get("level", 0) if i + 1 < len(lv) else 0
        key = "indoor" if k == "indoors" else "under" if (k == "underpass" or (la + lb) / 2 < 0) else "roof" if k in ("arcade", "passage") else "open"
        parts[key] += m
    if w.get("approximate"):
        parts = {"open": sum(parts.values()) or w.get("distanceM", 0), "roof": 0.0, "under": 0.0, "indoor": 0.0}
    return {k: round(v) for k, v in parts.items()}


def journey_of(j):
    def call_of(c):
        q = c.get("quay", {})
        return {"quay": q.get("id", ""), "station": q.get("stationId", ""), "name": q.get("stationName", ""), "level": q.get("level"),
                "aimedArr": c.get("aimedArr"), "aimedDep": c.get("aimedDep"), "arr": c.get("arr"), "dep": c.get("dep")}
    legs = []
    for l in j["legs"]:
        if l["type"] == "walk":
            legs.append({"t": "walk", "kind": l["kind"], "dep": l["dep"], "arr": l["arr"], "s": l["durationS"], "m": l["distanceM"],
                         "approx": l.get("approximate", False), "parts": walk_parts(l), "to": (l["to"].get("quay") or {}).get("id")})
        else:
            legs.append({"t": "ride", "line": l["line"].get("name", ""), "cat": l["line"].get("category", ""), "mode": l["line"].get("mode", ""),
                         "trip": l["tripId"], "date": l["serviceDate"], "from": call_of(l["from"]), "to": call_of(l["to"]),
                         "seated": l.get("stayOnBoard", False), "headway": l.get("headwayS")})
    return {"dep": j["dep"], "arr": j["arr"], "transfers": j["transfers"], "walkS": j["walkS"], "legs": legs, "alerts": [a["kind"] for a in j.get("alerts", [])]}


def plan_trip(engine, trip):
    from kante_client import KanteError
    found, order, errors = {}, [], []
    base = {"from": {"pos": {"lat": trip["from"][0], "lon": trip["from"][1]}}, "to": {"pos": {"lat": trip["to"][0], "lon": trip["to"][1]}}, "time": trip["time"]}
    for name, opts in VARIANTS.items():
        req = dict(base, options=opts) if opts else dict(base)
        pages, res = [req, None] if name == "default" else [req], None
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
                sig = tuple((l["trip"], l["from"]["quay"], l["to"]["quay"]) if l["t"] == "ride" else (l["kind"], l["m"]) for l in jj["legs"]) + (jj["dep"],)
                if sig not in found:
                    found[sig] = dict(jj, found=[])
                    order.append(sig)
                found[sig]["found"].append(name if i == 0 else f"{name}+later")
    return dict(trip, journeys=[found[s] for s in order], errors=errors)


def cmd_sample(a):
    from kante_client import Engine
    cache = Path(a.out).with_suffix(".addresses.json.gz")
    if cache.exists():
        addr = json.load(gzip.open(cache, "rt"))
    else:
        addr = load_addresses(a.data)
        json.dump(addr, gzip.open(cache, "wt"))
    print({c: {k: len(v) for k, v in d.items()} for c, d in addr.items()}, file=sys.stderr)
    trips = sample_trips(addr, a.trips, a.days.split(","), random.Random(a.seed))
    engine, done = Engine(a.engine), 0
    with gzip.open(a.out, "wt") as out, cf.ThreadPoolExecutor(a.workers) as ex:
        for rec in ex.map(lambda t: plan_trip(engine, t), trips):
            out.write(json.dumps(rec, separators=(",", ":")) + "\n")
            done += 1
            if done % 200 == 0:
                print(f"{done}/{len(trips)}", file=sys.stderr, flush=True)


# ---------------------------------------------------------------- analyse

def load_shelter(path):
    by, refuge = collections.defaultdict(collections.Counter), {}
    for r in csv.DictReader(open(path, encoding="utf-8")):
        by[r["sloid"]][r["class"]] += 1
        if r["refuge_s"]:
            refuge[r["sloid"]] = min(float(r["refuge_s"]), refuge.get(r["sloid"], 1e9))
    order = ["open", "roof", "underground", "indoor"]
    return {s: max(c.items(), key=lambda kv: (kv[1], -order.index(kv[0])))[0] for s, c in by.items()}, refuge


def walk_exposure(leg, w):
    parts = leg["parts"]
    m = sum(parts.values())
    if m <= 0:
        return 0.0, {"open": 0.0, "roof": 0.0, "under": 0.0, "indoor": 0.0}
    secs = {k: leg["s"] * v / m for k, v in parts.items()}
    return sum(w[k] * v for k, v in secs.items()), secs


def wait_exposure(quay, wait_s, in_vehicle_s, shelter, w, refuge_ok):
    cls, refuge = shelter
    out_s = max(0.0, wait_s - in_vehicle_s)
    part = CLASS_PART[cls.get(quay, "open")]
    e = out_s * w[part]
    if refuge_ok and quay in refuge and out_s >= 2 * refuge[quay] + REFUGE_MARGIN_S:
        e = min(e, 2 * refuge[quay] * w["open"] + REFUGE_MARGIN_S * w[part])
    return e, out_s, part


def scheduled(j, shelter, w):
    walk_e = wait_e = walk_open = 0.0
    t = j["dep"]
    for l in j["legs"]:
        if l["t"] == "walk":
            e, secs = walk_exposure(l, w)
            walk_e += e
            walk_open += secs["open"]
            t = l["arr"]
        else:
            if not l["seated"]:
                dep, varr = l["from"]["aimedDep"] or l["from"]["dep"], l["from"]["aimedArr"]
                wait = max(0, dep - t)
                inveh = max(0, dep - max(t, varr)) if varr and varr < dep else 0
                wait_e += wait_exposure(l["from"]["quay"], wait, inveh, shelter, w, False)[0]
            t = l["to"]["aimedArr"] or l["to"]["arr"]
    return {"exp": walk_e + wait_e, "walk": walk_e, "wait": wait_e, "walk_open_s": walk_open}


class Day:
    def __init__(self, path):
        self.calls = collections.defaultdict(dict)
        self.deps = collections.defaultdict(list)
        self.by_minute = collections.defaultdict(list)
        with gzip.open(path, "rt", newline="") as f:
            r = csv.reader(f)
            next(r)
            for fahrt, st, line, _prod, sa, a, _ar, sd, d, _dr, canc, _extra in r:
                num = lambda x: int(x) if x else None
                rec = (num(sa), num(a) or num(sa), num(sd), num(d) or num(sd), canc == "1")
                self.calls[fahrt][st] = rec
                if rec[2] is not None:
                    self.deps[(st, line)].append((rec[2], fahrt))
                    self.by_minute[(st, rec[2])].append((line, fahrt))
        for v in self.deps.values():
            v.sort()

    def find(self, st, line, sched_dep, to_st, sched_arr):
        cands = self.by_minute.get((st, sched_dep), [])
        def reaching(fs):
            fs = [f for f in fs if to_st in self.calls[f] and (self.calls[f][to_st][0] or 0) >= sched_dep]
            return [f for f in fs if self.calls[f][to_st][0] == sched_arr] or fs
        same = reaching([f for ln, f in cands if ln == line])
        if same:
            return same[0]
        loose = reaching([f for ln, f in cands if ln.endswith(line) or line.endswith(ln)])
        if len(loose) == 1:
            return loose[0]
        anyl = reaching([f for _, f in cands])
        return anyl[0] if len(anyl) == 1 else None

    def headway(self, st, line, to_st, sched_dep):
        v = self.deps.get((st, line), [])
        i = bisect.bisect_right(v, (sched_dep, "\uffff"))
        for sd, f in v[i:i + 40]:
            if sd > sched_dep and to_st in self.calls[f] and (self.calls[f][to_st][0] or 0) > sd:
                return sd - sched_dep
        return None

    def next_reaching(self, st, line, to_st, t, after_sched):
        best = None
        for sd, f in self.deps.get((st, line), []):
            if sd < after_sched - 1800:
                continue
            a, b = self.calls[f].get(st), self.calls[f].get(to_st)
            if not a or not b or a[4] or b[4] or a[3] is None or b[1] is None:
                continue
            if a[3] >= t and b[1] > a[3] and (best is None or a[3] < best[0]):
                best = (a[3], b[1], f)
            if sd > t + MISSED_WAIT_MAX_S:
                break
        return best


class Replanner:
    def __init__(self, engine):
        self.engine, self.cache, self.asked = engine, {}, 0

    def __call__(self, station, to, t):
        if self.engine is None or not station:
            return None
        key = (station, tuple(to), t // 60)
        if key not in self.cache:
            self.asked += 1
            try:
                res = self.engine.ask("Plan", {"from": {"id": station}, "to": {"pos": {"lat": to[0], "lon": to[1]}}, "time": t}, timeout=60)
                js = [journey_of(j) for j in res.get("journeys", [])]
            except Exception:  # noqa: BLE001
                js = []
            self.cache[key] = min(js, key=lambda j: (j["arr"], j["transfers"])) if js else None
        return self.cache[key]


def replay(j, day, shelter, w, live, to=None, replan=None, t_start=None, depth=0):
    legs = j["legs"]
    rides = [l for l in legs if l["t"] == "ride"]
    plan = []
    for l in rides:
        a, b, sd = station_uic(l["from"]["quay"]), station_uic(l["to"]["quay"]), l["from"]["aimedDep"]
        if not a or not b or sd is None:
            return None
        f = day.find(a, norm_line(l["line"]), sd, b, l["to"]["aimedArr"])
        if f is None:
            return None
        plan.append((a, b, f))
    t = j["dep"] if t_start is None else t_start
    if live and t_start is None and rides and legs[0]["t"] == "walk":
        first = day.calls[plan[0][2]][plan[0][0]]
        if not first[4] and first[3] is not None:
            t = max(j["dep"], first[3] - legs[0]["s"] - LIVE_BUFFER_S)
    wait_e = walk_e = out_wait = 0.0
    missed, held, here, ri = 0, [], None, 0
    for l in legs:
        if l["t"] == "walk":
            walk_e += walk_exposure(l, w)[0]
            t += l["s"]
            here = l["arr"]
            continue
        a, b, f = plan[ri]
        ri += 1
        ca, cb = day.calls[f][a], day.calls[f][b]
        if l["seated"] and not ca[4]:
            t = max(t, cb[1] or t)
            continue
        dep = ca[3]
        gone = ca[4] or dep is None or dep < t - CATCH_S or cb[4] or cb[1] is None
        if ri > 1 and here is not None:
            held.append((l["from"]["aimedDep"] - here, gone, l["mode"]))
        if gone:
            missed += 1
            again = replan(l["from"]["station"], to, t) if replan and to and depth < 3 else None
            if again is not None:
                rest = replay(again, day, shelter, w, live, to, replan, t_start=max(t, again["dep"]), depth=depth + 1)
                if rest is not None:
                    if rest.get("stranded"):
                        return rest
                    return {"stranded": False, "arr": rest["arr"], "exp": walk_e + wait_e + rest["exp"], "walk": walk_e + rest["walk"],
                            "wait": wait_e + rest["wait"], "missed": missed + rest["missed"], "out_wait_s": out_wait + rest["out_wait_s"],
                            "replanned": 1 + rest.get("replanned", 0), "held": held}
            nxt = day.next_reaching(a, norm_line(l["line"]), b, t, l["from"]["aimedDep"])
            if nxt is None:
                return {"stranded": True}
            dep, arr, varr = nxt[0], nxt[1], None
        else:
            arr, varr = cb[1], (ca[1] if ca[0] is not None else None)
        wait = max(0, dep - t)
        inveh = max(0, dep - max(t, varr)) if varr and varr < dep else 0
        e, o, _ = wait_exposure(l["from"]["quay"], wait, inveh, shelter, w, live)
        wait_e += e
        out_wait += o
        t, here = arr, l["to"]["aimedArr"]
    return {"stranded": False, "arr": t, "exp": walk_e + wait_e, "walk": walk_e, "wait": wait_e,
            "missed": missed, "out_wait_s": out_wait, "replanned": 0, "held": held}


def bucket(slack):
    return max(i for i, b in enumerate(SLACK_BUCKETS) if slack >= b) if slack >= 0 else 0


def risk(j, shelter, w, pmiss, day=None):
    cls, rt, re_, here, first = shelter[0], 0.0, 0.0, None, True
    for l in j["legs"]:
        if l["t"] == "walk":
            here = l["arr"]
            continue
        if not first and not l["seated"] and here is not None:
            p = pmiss[bucket(l["from"]["aimedDep"] - here)]
            h = l.get("headway")
            if h is None and day is not None:
                h = day.headway(station_uic(l["from"]["quay"]), norm_line(l["line"]), station_uic(l["to"]["quay"]), l["from"]["aimedDep"])
            h = min(h or 900, 1800)
            rt += p * h
            re_ += p * h * w[CLASS_PART[cls.get(l["from"]["quay"], "open")]]
        first, here = False, l["to"]["aimedArr"]
    return rt, re_


def pick_policy(trip, base, sched, wt, cap, extra=None):
    best, best_c = None, None
    for j in trip["journeys"]:
        if j["arr"] > base["arr"] + cap:
            continue
        rt, re_ = extra(j) if extra else (0.0, 0.0)
        c = j["arr"] + rt + wt * (sched[id(j)]["exp"] + re_) + max(0, base["dep"] - j["dep"])
        if best_c is None or c < best_c - 1e-6:
            best, best_c = j, c
    return best


def summary(rows, f):
    xs = sorted(x for r in rows if (x := f(r)) is not None)
    q = lambda p: xs[min(len(xs) - 1, int(p * (len(xs) - 1) + 0.5))] if xs else float("nan")
    return {"n": len(xs), "mean": round(statistics.fmean(xs), 2) if xs else None, "p50": round(q(0.5), 2), "p90": round(q(0.9), 2)}


def cmd_analyse(a):
    engine = None
    if a.engine:
        from kante_client import Engine
        engine = Engine(a.engine)
    replan, w, shelter = Replanner(engine), WEIGHTS[a.weights], load_shelter(a.shelter)
    trips = [t for l in gzip.open(a.candidates, "rt") if (t := json.loads(l))["journeys"]]
    os.makedirs(a.out, exist_ok=True)
    print(f"{len(trips)} trips with journeys", file=sys.stderr)

    settings = [(wt, cap) for wt in (1, 2, 4) for cap in (300, 600, 900)]
    per_trip = []
    for t in trips:
        js = [j for j in t["journeys"] if "default" in j["found"]]
        if not js:
            continue
        base = min(js, key=lambda j: (j["arr"], j["transfers"], -j["dep"]))
        sched = {id(j): scheduled(j, shelter, w) for j in t["journeys"]}
        picks = {s: pick_policy(t, base, sched, *s) for s in settings}
        floor = min(sched[id(j)]["exp"] for j in t["journeys"] if j["arr"] <= base["arr"] + 900)
        per_trip.append({"id": t["id"], "kind": t["kind"], "city": t["city"], "day": t["day"], "km": t["km"],
                         "base": base, "sched": sched, "trip": t, "b": sched[id(base)], "picks": picks, "floor": floor})

    report = {
        "weights": a.weights, "trips": len(per_trip), "by_kind": collections.Counter(r["kind"] for r in per_trip),
        "fastest": {
            "outside_min": summary(per_trip, lambda r: r["b"]["exp"] / 60),
            "walk_min": summary(per_trip, lambda r: r["b"]["walk"] / 60),
            "wait_min": summary(per_trip, lambda r: r["b"]["wait"] / 60),
            "duration_min": summary(per_trip, lambda r: (r["base"]["arr"] - r["base"]["dep"]) / 60),
            "share_wait": round(sum(r["b"]["wait"] for r in per_trip) / max(1, sum(r["b"]["exp"] for r in per_trip)), 3),
        },
        "floor_within_15": summary(per_trip, lambda r: (r["b"]["exp"] - r["floor"]) / 60),
    }
    report["timetable"] = []
    for wt, cap in settings:
        changed = [r for r in per_trip if r["picks"][(wt, cap)] is not r["base"]]
        saved = lambda r, s=(wt, cap): (r["b"]["exp"] - r["sched"][id(r["picks"][s])]["exp"]) / 60
        later = lambda r, s=(wt, cap): (r["picks"][s]["arr"] - r["base"]["arr"]) / 60
        report["timetable"].append({
            "w": wt, "cap_min": cap // 60, "changed": round(len(changed) / len(per_trip), 3),
            "saved_all": summary(per_trip, saved), "later_all": summary(per_trip, later),
            "saved_changed": summary(changed, saved), "later_changed": summary(changed, later),
            "saved_ge2": round(sum(1 for r in per_trip if saved(r) >= 2) / len(per_trip), 3),
            "saved_ge5": round(sum(1 for r in per_trip if saved(r) >= 5) / len(per_trip), 3),
            "rel_saved": round(sum(saved(r) for r in per_trip) * 60 / max(1, sum(r["b"]["exp"] for r in per_trip)), 3),
            "by_kind": {k: {"changed": round(sum(1 for r in changed if r["kind"] == k) / max(1, sum(1 for r in per_trip if r["kind"] == k)), 3),
                            "saved": summary([r for r in per_trip if r["kind"] == k], saved),
                            "later": summary([r for r in per_trip if r["kind"] == k], later)} for k in ("urban", "agglo", "intercity")},
        })

    MAIN = (2, 600)
    all_days = sorted({r["day"] for r in per_trip})
    paths = {d: Path(a.istdaten) / f"{d}.csv.gz" for d in all_days}
    for d in all_days:
        if not paths[d].exists():
            print(f"no measured times for {d}", file=sys.stderr)
    days = [d for d in all_days if paths[d].exists()]

    tally = collections.defaultdict(lambda: [0, 0])
    for d in days:
        day = Day(paths[d])
        for r in [r for r in per_trip if r["day"] == d]:
            x = replay(r["base"], day, shelter, w, False, r["trip"]["to"], replan)
            for slack, gone, _ in (x or {}).get("held", []):
                tally[bucket(slack)][0] += 1
                tally[bucket(slack)][1] += int(gone)
        print(f"{d}: fitted ({replan.asked} replans asked)", file=sys.stderr)
        del day
    pmiss = [tally[i][1] / tally[i][0] if tally[i][0] else 0.0 for i in range(len(SLACK_BUCKETS))]
    report["missed_by_slack"] = [{"from_s": b, "changes": tally[i][0], "missed": round(pmiss[i], 3)} for i, b in enumerate(SLACK_BUCKETS)]

    POLICIES = ("fastest", "less", "robust")
    KEYS = [p + l for p in POLICIES for l in ("", "+live")]
    replays = []
    for d in days:
        day = Day(paths[d])
        for r in [r for r in per_trip if r["day"] == d]:
            r["robust"] = pick_policy(r["trip"], r["base"], r["sched"], *MAIN, extra=lambda j: risk(j, shelter, w, pmiss, day))
            out = {"id": r["id"], "kind": r["kind"], "base_sched": r["b"]["exp"], "base_arr": r["base"]["arr"]}
            for pol, j in (("fastest", r["base"]), ("less", r["picks"][MAIN]), ("robust", r["robust"])):
                for live in (False, True):
                    out[f"{pol}{'+live' if live else ''}"] = replay(j, day, shelter, w, live, r["trip"]["to"], replan)
            replays.append(out)
        print(f"{d}: {len(replays)} trips replayed ({replan.asked} replans asked)", file=sys.stderr)
        del day

    rob = [r for r in per_trip if "robust" in r]
    report["timetable_robust"] = {
        "changed": round(sum(1 for r in rob if r["robust"] is not r["base"]) / len(rob), 3),
        "saved": summary(rob, lambda r: (r["b"]["exp"] - r["sched"][id(r["robust"])]["exp"]) / 60),
        "later": summary(rob, lambda r: (r["robust"]["arr"] - r["base"]["arr"]) / 60),
        "transfers": summary(rob, lambda r: r["robust"]["transfers"] - r["base"]["transfers"]),
    }
    ok = [r for r in replays if all(r[k] and not r[k]["stranded"] for k in KEYS)]
    rep = {"trips": len(replays), "matched": len(ok),
           "stranded": {k: sum(1 for r in replays if r[k] and r[k]["stranded"]) for k in POLICIES}}
    for k in KEYS:
        rep[k] = {
            "outside_min": summary(ok, lambda r, k=k: r[k]["exp"] / 60),
            "walk_min": summary(ok, lambda r, k=k: r[k]["walk"] / 60),
            "wait_min": summary(ok, lambda r, k=k: r[k]["wait"] / 60),
            "late_vs_fastest_plan_min": summary(ok, lambda r, k=k: (r[k]["arr"] - r["base_arr"]) / 60),
            "missed_share": round(sum(1 for r in ok if r[k]["missed"]) / max(1, len(ok)), 3),
            "replanned_share": round(sum(1 for r in ok if r[k].get("replanned")) / max(1, len(ok)), 3),
        }
    rep["planned_vs_real_fastest_outside_min"] = summary(ok, lambda r: (r["fastest"]["exp"] - r["base_sched"]) / 60)
    for k in KEYS[1:]:
        rep[f"saved_{k}"] = summary(ok, lambda r, k=k: (r["fastest"]["exp"] - r[k]["exp"]) / 60)
        rep[f"saved_{k}_ge5"] = round(sum(1 for r in ok if r["fastest"]["exp"] - r[k]["exp"] >= 300) / max(1, len(ok)), 3)
        rep[f"worse_{k}_ge2"] = round(sum(1 for r in ok if r[k]["exp"] - r["fastest"]["exp"] >= 120) / max(1, len(ok)), 3)
        rep[f"later_{k}"] = summary(ok, lambda r, k=k: (r[k]["arr"] - r["fastest"]["arr"]) / 60)
    rep["by_kind"] = {kind: {k: {"outside": summary([r for r in ok if r["kind"] == kind], lambda r, k=k: r[k]["exp"] / 60)["mean"],
                                 "later": summary([r for r in ok if r["kind"] == kind], lambda r, k=k: (r[k]["arr"] - r["fastest"]["arr"]) / 60)["mean"]}
                             for k in KEYS} for kind in ("urban", "agglo", "intercity")}
    report["replay"] = rep
    json.dump(report, open(Path(a.out) / f"report-{a.weights}.json", "w"), indent=1, default=str)
    with open(Path(a.out) / f"trips-{a.weights}.csv", "w", newline="") as f:
        wr, rp = csv.writer(f), {r["id"]: r for r in ok}
        wr.writerow(["id", "kind", "city", "km", "base_min", "base_outside", "base_walk", "base_wait", "less_outside", "less_later", "floor15",
                     "real_fastest", "real_fastest_live", "real_less", "real_less_live", "real_less_live_later", "real_robust_live", "real_robust_live_later"])
        for r in per_trip:
            p, x = r["picks"][MAIN], rp.get(r["id"])
            g = lambda k: round(x[k]["exp"] / 60, 2) if x else ""
            wr.writerow([r["id"], r["kind"], r["city"], r["km"], round((r["base"]["arr"] - r["base"]["dep"]) / 60, 1), round(r["b"]["exp"] / 60, 2),
                         round(r["b"]["walk"] / 60, 2), round(r["b"]["wait"] / 60, 2), round(r["sched"][id(p)]["exp"] / 60, 2),
                         round((p["arr"] - r["base"]["arr"]) / 60, 1), round(r["floor"] / 60, 2),
                         g("fastest"), g("fastest+live"), g("less"), g("less+live"),
                         round((x["less+live"]["arr"] - x["fastest"]["arr"]) / 60, 1) if x else "", g("robust+live"),
                         round((x["robust+live"]["arr"] - x["fastest"]["arr"]) / 60, 1) if x else ""])
    print(json.dumps(report, indent=1, default=str))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("istdaten")
    p.add_argument("cache")
    p.add_argument("days", nargs="+")
    p = sub.add_parser("sample")
    p.add_argument("--engine", default="http://127.0.0.1:18093")
    p.add_argument("--data", required=True)
    p.add_argument("--trips", type=int, default=3000)
    p.add_argument("--days", required=True)
    p.add_argument("--seed", type=int, default=1)
    p.add_argument("--workers", type=int, default=8)
    p.add_argument("--out", required=True)
    p = sub.add_parser("analyse")
    p.add_argument("--candidates", required=True)
    p.add_argument("--shelter", required=True)
    p.add_argument("--istdaten", required=True)
    p.add_argument("--out", required=True)
    p.add_argument("--weights", default="cold", choices=list(WEIGHTS))
    p.add_argument("--engine")
    a = ap.parse_args()
    {"istdaten": cmd_istdaten, "sample": cmd_sample, "analyse": cmd_analyse}[a.cmd](a)


if __name__ == "__main__":
    main()
