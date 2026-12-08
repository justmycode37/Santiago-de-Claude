"""How much time outside would a "less time outside" mode save, and what would it cost? Reads the journeys of
plan_sample.py, the boarding points' shelter (the `shelter` binary of kante-link) and the measured times of the same
days (istdaten.py), and compares, per trip:

  - fastest: the journey of the engine's default answer that arrives first (fewer changes, then leaving later, on a
    tie): what a traveller takes today;
  - less-outside: of every journey found, the one with the least  arrival + w × minutes outside  (leaving before the
    fastest one does counts as time too), arriving at most `cap` after the fastest;

first by the timetable, then replayed against what the vehicles really did on that day ("plan and go": leave when
the plan says, wait at the stop for the vehicle as it really came, miss a connection when it left before you got
there and take the line's next one), and with live departure times ("live": leave home once the first vehicle's real
departure is known, and wait out a change at the nearest indoor space when there is time to walk there and back).

    python3 -I analyse.py --candidates C.jsonl.gz --shelter shelter.csv --istdaten DIR --out DIR [--weights cold]

Minutes outside are weighted by what is over you: open 1, roof 0.5 (shelters, covered platforms, arcades),
underground 0.25 (underpasses, platforms below the street), indoors and in a vehicle 0. A wait is spent at the
boarding point (its `class`), or in the vehicle once it stands at the platform; a walk splits by its own parts.
"""
import argparse, bisect, collections, csv, gzip, json, math, os, statistics, sys, unicodedata
from pathlib import Path

WEIGHTS = {
    "cold": {"open": 1.0, "roof": 0.5, "under": 0.25, "indoor": 0.0},
    "rain": {"open": 1.0, "roof": 0.1, "under": 0.0, "indoor": 0.0},
    "open-only": {"open": 1.0, "roof": 1.0, "under": 1.0, "indoor": 0.0},
}
CLASS_PART = {"open": "open", "roof": "roof", "underground": "under", "indoor": "indoor"}
REFUGE_MARGIN_S = 60
LIVE_BUFFER_S = 90
MISSED_WAIT_MAX_S = 3600
# a vehicle logged as leaving this many seconds before you get there is still caught
CATCH_S = 10
SLACK_BUCKETS = (0, 30, 60, 120, 240, 480)


def norm_line(s):
    s = unicodedata.normalize("NFKD", s or "").encode("ascii", "ignore").decode().lower()
    return "".join(c for c in s if c.isalnum())


def station_uic(quay_or_station):
    p = (quay_or_station or "").split("sloid:")
    if len(p) == 2 and p[1].split(":")[0].isdigit():
        return str(8500000 + int(p[1].split(":")[0]))
    return None


# ---------------------------------------------------------------- shelter

def load_shelter(path):
    by = collections.defaultdict(collections.Counter)
    refuge = {}
    for r in csv.DictReader(open(path, encoding="utf-8")):
        by[r["sloid"]][r["class"]] += 1
        if r["refuge_s"]:
            t = float(r["refuge_s"])
            refuge[r["sloid"]] = min(t, refuge.get(r["sloid"], 1e9))
    order = ["open", "roof", "underground", "indoor"]
    cls = {s: max(c.items(), key=lambda kv: (kv[1], -order.index(kv[0])))[0] for s, c in by.items()}
    return cls, refuge


# ---------------------------------------------------------------- exposure

def walk_exposure(leg, w):
    parts = leg["parts"]
    m = sum(parts.values())
    if m <= 0:
        return 0.0, {"open": 0.0, "roof": 0.0, "under": 0.0, "indoor": 0.0}
    secs = {k: leg["s"] * v / m for k, v in parts.items()}
    return sum(w[k] * v for k, v in secs.items()), secs


def wait_exposure(quay, wait_s, in_vehicle_s, shelter, w, refuge_ok):
    """Weighted seconds of a wait of wait_s at a boarding point, in_vehicle_s of it in the vehicle standing there;
    with refuge_ok, the rest is waited at the nearest indoor space when there is time to walk there and back."""
    cls, refuge = shelter
    out_s = max(0.0, wait_s - in_vehicle_s)
    part = CLASS_PART[cls.get(quay, "open")]
    e = out_s * w[part]
    if refuge_ok and quay in refuge:
        r = refuge[quay]
        if out_s >= 2 * r + REFUGE_MARGIN_S:
            e = min(e, 2 * r * w["open"] + REFUGE_MARGIN_S * w[part])
    return e, out_s, part


def scheduled(j, shelter, w):
    """A journey by the timetable: weighted seconds outside, and where they are."""
    total, walk_e, wait_e = 0.0, 0.0, 0.0
    t = j["dep"]
    walk_open = 0.0
    for i, l in enumerate(j["legs"]):
        if l["t"] == "walk":
            e, secs = walk_exposure(l, w)
            walk_e += e
            walk_open += secs["open"]
            t = l["arr"]
        else:
            if not l["seated"]:
                dep = l["from"]["aimedDep"] or l["from"]["dep"]
                varr = l["from"]["aimedArr"]
                wait = max(0, dep - t)
                inveh = max(0, dep - max(t, varr)) if varr and varr < dep else 0
                e, _, _ = wait_exposure(l["from"]["quay"], wait, inveh, shelter, w, refuge_ok=False)
                wait_e += e
            t = l["to"]["aimedArr"] or l["to"]["arr"]
    return {"exp": walk_e + wait_e, "walk": walk_e, "wait": wait_e, "walk_open_s": walk_open}


# ---------------------------------------------------------------- measured times

class Day:
    """The measured calls of one day that the journeys need: by (station, line), each vehicle's (fahrt) calls."""

    def __init__(self, path, wanted=None):
        self.calls = collections.defaultdict(dict)        # fahrt -> station -> (sched_arr, arr, sched_dep, dep, cancelled)
        self.deps = collections.defaultdict(list)          # (station, line) -> [(sched_dep, fahrt)]
        self.by_minute = collections.defaultdict(list)     # (station, sched_dep) -> [(line, fahrt)]
        with gzip.open(path, "rt", newline="") as f:
            r = csv.reader(f)
            next(r)
            for fahrt, st, line, prod, sa, a, ar, sd, d, dr, canc, extra in r:
                if wanted is not None and (st, line) not in wanted and st not in wanted:
                    continue
                num = lambda x: int(x) if x else None
                rec = (num(sa), num(a) or num(sa), num(sd), num(d) or num(sd), canc == "1")
                self.calls[fahrt][st] = rec
                if rec[2] is not None:
                    self.deps[(st, line)].append((rec[2], fahrt))
                    self.by_minute[(st, rec[2])].append((line, fahrt))
        for v in self.deps.values():
            v.sort()

    def find(self, st, line, sched_dep, to_st, sched_arr):
        """The fahrt that leaves st at sched_dep on that line and then calls at to_st (at sched_arr, where more than
        one would do); failing the line, the only one leaving then that gets there."""
        cands = self.by_minute.get((st, sched_dep), [])
        def reaching(fs):
            fs = [f for f in fs if to_st in self.calls[f] and (self.calls[f][to_st][0] or 0) >= sched_dep]
            exact = [f for f in fs if self.calls[f][to_st][0] == sched_arr]
            return exact or fs
        same = reaching([f for ln, f in cands if ln == line])
        if same:
            return same[0]
        loose = reaching([f for ln, f in cands if ln.endswith(line) or line.endswith(ln)])
        if len(loose) == 1:
            return loose[0]
        anyl = reaching([f for _, f in cands])
        return anyl[0] if len(anyl) == 1 else None

    def headway(self, st, line, to_st, sched_dep):
        """Timetabled seconds from sched_dep to the line's next vehicle from st that also gets to to_st."""
        v = self.deps.get((st, line), [])
        i = bisect.bisect_right(v, (sched_dep, "\uffff"))
        for sd, f in v[i:i + 40]:
            if sd > sched_dep and to_st in self.calls[f] and (self.calls[f][to_st][0] or 0) > sd:
                return sd - sched_dep
        return None

    def next_reaching(self, st, line, to_st, t, after_sched):
        """The first vehicle of the line leaving st at or after t (measured), that then calls at to_st."""
        best = None
        for sd, f in self.deps.get((st, line), []):
            if sd < after_sched - 1800:
                continue
            c = self.calls[f]
            a = c.get(st)
            b = c.get(to_st)
            if not a or not b or a[4] or b[4] or a[3] is None or b[1] is None:
                continue
            if a[3] >= t and b[1] > a[3] and (best is None or a[3] < best[0]):
                best = (a[3], b[1], f)
            if sd > t + MISSED_WAIT_MAX_S:
                break
        return best


def wanted_keys(journeys):
    keys = set()
    for j in journeys:
        for l in j["legs"]:
            if l["t"] != "ride":
                continue
            line = norm_line(l["line"])
            a, b = station_uic(l["from"]["quay"]), station_uic(l["to"]["quay"])
            if a and b:
                keys.add((a, line))
                keys.add((b, line))
                keys.add(a)
                keys.add(b)
    return keys


class Replanner:
    """Plans again from a station at the time a connection was missed (the engine, by the timetable), as the app
    would; the fastest journey of the answer."""

    def __init__(self, engine):
        self.engine, self.cache, self.asked = engine, {}, 0

    def __call__(self, station, to, t):
        if self.engine is None or not station:
            return None
        key = (station, tuple(to), t // 60)
        if key not in self.cache:
            from plan_sample import journey_of
            self.asked += 1
            try:
                res = self.engine.ask("Plan", {"from": {"id": station}, "to": {"pos": {"lat": to[0], "lon": to[1]}}, "time": t}, timeout=60)
                js = [journey_of(j) for j in res.get("journeys", [])]
            except Exception:  # noqa: BLE001
                js = []
            self.cache[key] = min(js, key=lambda j: (j["arr"], j["transfers"])) if js else None
        return self.cache[key]


def replay(j, day, shelter, w, live, to=None, replan=None, t_start=None, depth=0):
    """The journey as it would have gone on the day: None when a ride of it cannot be found in the measured data.
    A connection missed (the vehicle gone, or cancelled) is planned again from that station at that time and the new
    journey followed, up to three times; without an answer, the line's next vehicle that gets there."""
    legs = j["legs"]
    rides = [l for l in legs if l["t"] == "ride"]
    plan = []
    for l in rides:
        a, b = station_uic(l["from"]["quay"]), station_uic(l["to"]["quay"])
        sd = l["from"]["aimedDep"]
        if not a or not b or sd is None:
            return None
        f = day.find(a, norm_line(l["line"]), sd, b, l["to"]["aimedArr"])
        if f is None:
            return None
        plan.append((a, b, f))
    t = j["dep"] if t_start is None else t_start
    if live and t_start is None and rides and legs[0]["t"] == "walk":
        a, b, f = plan[0]
        first = day.calls[f][a]
        if not first[4] and first[3] is not None:
            t = max(j["dep"], first[3] - legs[0]["s"] - LIVE_BUFFER_S)
    wait_e, walk_e, missed, out_wait = 0.0, 0.0, 0, 0.0
    held = []          # (planned seconds to spare, missed) of each change of the plan
    here = None        # when the plan gets you to the next boarding point
    ri = 0
    for li, l in enumerate(legs):
        if l["t"] == "walk":
            e, _ = walk_exposure(l, w)
            walk_e += e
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
            dep, arr = nxt[0], nxt[1]
            varr = None
        else:
            arr = cb[1]
            varr = ca[1] if ca[0] is not None else None
        wait = max(0, dep - t)
        inveh = max(0, dep - max(t, varr)) if varr and varr < dep else 0
        e, o, _ = wait_exposure(l["from"]["quay"], wait, inveh, shelter, w, refuge_ok=live)
        wait_e += e
        out_wait += o
        t = arr
        here = l["to"]["aimedArr"]
    return {"stranded": False, "arr": t, "exp": walk_e + wait_e, "walk": walk_e, "wait": wait_e, "missed": missed, "out_wait_s": out_wait,
            "replanned": 0, "held": held}


# ---------------------------------------------------------------- policies

def fastest(trip):
    js = [j for j in trip["journeys"] if "default" in j["found"]]
    if not js:
        return None
    return min(js, key=lambda j: (j["arr"], j["transfers"], -j["dep"]))


def less_outside(trip, base, sched, wt, cap):
    best, best_c = None, None
    for j in trip["journeys"]:
        if j["arr"] > base["arr"] + cap:
            continue
        c = j["arr"] + wt * sched[id(j)]["exp"] + max(0, base["dep"] - j["dep"])
        if best_c is None or c < best_c - 1e-6:
            best, best_c = j, c
    return best


def bucket(slack):
    return max(i for i, b in enumerate(SLACK_BUCKETS) if slack >= b) if slack >= 0 else 0


def risk(j, shelter, w, pmiss, day=None):
    """Expected seconds lost, and expected weighted seconds outside, to connections that do not hold: each change's
    chance of being missed (pmiss, by its planned time to spare) times a wait of its next ride's headway (at most
    30 min; 15 min where the headway is not known) at its boarding point."""
    cls = shelter[0]
    rt = re = 0.0
    here, first = None, True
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
            re += p * h * w[CLASS_PART[cls.get(l["from"]["quay"], "open")]]
        first = False
        here = l["to"]["aimedArr"]
    return rt, re


def robust(trip, base, sched, wt, cap, shelter, w, pmiss, day=None):
    """less_outside, counting what missed connections are expected to cost in time and outside."""
    best, best_c = None, None
    for j in trip["journeys"]:
        if j["arr"] > base["arr"] + cap:
            continue
        rt, re = risk(j, shelter, w, pmiss, day)
        c = j["arr"] + rt + wt * (sched[id(j)]["exp"] + re) + max(0, base["dep"] - j["dep"])
        if best_c is None or c < best_c - 1e-6:
            best, best_c = j, c
    return best


def q(xs, p):
    xs = sorted(xs)
    if not xs:
        return float("nan")
    return xs[min(len(xs) - 1, int(p * (len(xs) - 1) + 0.5))]


def summary(rows, f):
    xs = [f(r) for r in rows]
    xs = [x for x in xs if x is not None]
    return {"n": len(xs), "mean": round(statistics.fmean(xs), 2) if xs else None, "p50": round(q(xs, 0.5), 2), "p90": round(q(xs, 0.9), 2)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--candidates", required=True)
    ap.add_argument("--shelter", required=True)
    ap.add_argument("--istdaten", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--weights", default="cold", choices=list(WEIGHTS))
    ap.add_argument("--engine", help="replan missed connections with this engine (else: the line's next vehicle)")
    a = ap.parse_args()
    engine = None
    if a.engine:
        sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
        from kante_client import Engine
        engine = Engine(a.engine)
    replan = Replanner(engine)
    w = WEIGHTS[a.weights]
    shelter = load_shelter(a.shelter)
    trips = [json.loads(l) for l in gzip.open(a.candidates, "rt")]
    trips = [t for t in trips if t["journeys"]]
    os.makedirs(a.out, exist_ok=True)
    print(f"{len(trips)} trips with journeys", file=sys.stderr)

    # ---- by the timetable
    settings = [(wt, cap) for wt in (1, 2, 4) for cap in (300, 600, 900)]
    per_trip = []
    for t in trips:
        base = fastest(t)
        if base is None:
            continue
        sched = {id(j): scheduled(j, shelter, w) for j in t["journeys"]}
        row = {"id": t["id"], "kind": t["kind"], "city": t["city"], "day": t["day"], "km": t["km"], "base": base, "sched": sched, "trip": t,
               "b": sched[id(base)], "picks": {}}
        for wt, cap in settings:
            j = less_outside(t, base, sched, wt, cap)
            row["picks"][(wt, cap)] = j
        # the least outside reachable within 15 min whatever it costs
        within = [j for j in t["journeys"] if j["arr"] <= base["arr"] + 900]
        row["floor"] = min(sched[id(j)]["exp"] for j in within)
        per_trip.append(row)

    report = {"weights": a.weights, "trips": len(per_trip), "by_kind": collections.Counter(r["kind"] for r in per_trip)}
    report["fastest"] = {
        "outside_min": summary(per_trip, lambda r: r["b"]["exp"] / 60),
        "walk_min": summary(per_trip, lambda r: r["b"]["walk"] / 60),
        "wait_min": summary(per_trip, lambda r: r["b"]["wait"] / 60),
        "duration_min": summary(per_trip, lambda r: (r["base"]["arr"] - r["base"]["dep"]) / 60),
        "share_wait": round(sum(r["b"]["wait"] for r in per_trip) / max(1, sum(r["b"]["exp"] for r in per_trip)), 3),
    }
    report["floor_within_15"] = summary(per_trip, lambda r: (r["b"]["exp"] - r["floor"]) / 60)
    sched_rows = []
    for (wt, cap) in settings:
        changed = [r for r in per_trip if r["picks"][(wt, cap)] is not r["base"]]
        saved = lambda r: (r["b"]["exp"] - r["sched"][id(r["picks"][(wt, cap)])]["exp"]) / 60
        later = lambda r: (r["picks"][(wt, cap)]["arr"] - r["base"]["arr"]) / 60
        sched_rows.append({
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
    report["timetable"] = sched_rows

    # ---- replay on the measured times
    MAIN = (2, 600)
    days = sorted({r["day"] for r in per_trip})
    paths = {d: Path(a.istdaten) / f"{d}.csv.gz" for d in days}
    for d in [d for d in days if not paths[d].exists()]:
        print(f"no measured times for {d}", file=sys.stderr)
    days = [d for d in days if paths[d].exists()]
    # how often a change holds, by its planned time to spare: from the fastest journeys as they went
    tally = collections.defaultdict(lambda: [0, 0])
    first_pass = {}
    for d in days:
        day = Day(paths[d])
        for r in [r for r in per_trip if r["day"] == d]:
            x = replay(r["base"], day, shelter, w, False, r["trip"]["to"], replan)
            first_pass[r["id"]] = x
            for slack, gone, mode in (x or {}).get("held", []):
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
            r["robust"] = robust(r["trip"], r["base"], r["sched"], MAIN[0], MAIN[1], shelter, w, pmiss, day)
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
            "outside_min": summary(ok, lambda r: r[k]["exp"] / 60),
            "walk_min": summary(ok, lambda r: r[k]["walk"] / 60),
            "wait_min": summary(ok, lambda r: r[k]["wait"] / 60),
            "late_vs_fastest_plan_min": summary(ok, lambda r: (r[k]["arr"] - r["base_arr"]) / 60),
            "missed_share": round(sum(1 for r in ok if r[k]["missed"]) / max(1, len(ok)), 3),
            "replanned_share": round(sum(1 for r in ok if r[k].get("replanned")) / max(1, len(ok)), 3),
        }
    rep["planned_vs_real_fastest_outside_min"] = summary(ok, lambda r: (r["fastest"]["exp"] - r["base_sched"]) / 60)
    for k in KEYS[1:]:
        rep[f"saved_{k}"] = summary(ok, lambda r: (r["fastest"]["exp"] - r[k]["exp"]) / 60)
        rep[f"saved_{k}_ge5"] = round(sum(1 for r in ok if r["fastest"]["exp"] - r[k]["exp"] >= 300) / max(1, len(ok)), 3)
        rep[f"worse_{k}_ge2"] = round(sum(1 for r in ok if r[k]["exp"] - r["fastest"]["exp"] >= 120) / max(1, len(ok)), 3)
        rep[f"later_{k}"] = summary(ok, lambda r: (r[k]["arr"] - r["fastest"]["arr"]) / 60)
    rep["by_kind"] = {kind: {k: {"outside": summary([r for r in ok if r["kind"] == kind], lambda r: r[k]["exp"] / 60)["mean"],
                                 "later": summary([r for r in ok if r["kind"] == kind], lambda r: (r[k]["arr"] - r["fastest"]["arr"]) / 60)["mean"]}
                             for k in KEYS} for kind in ("urban", "agglo", "intercity")}
    report["replay"] = rep
    json.dump(report, open(Path(a.out) / f"report-{a.weights}.json", "w"), indent=1, default=str)
    with open(Path(a.out) / f"trips-{a.weights}.csv", "w", newline="") as f:
        wr = csv.writer(f)
        wr.writerow(["id", "kind", "city", "km", "base_min", "base_outside", "base_walk", "base_wait", "less_outside", "less_later", "floor15",
                     "real_fastest", "real_fastest_live", "real_less", "real_less_live", "real_less_live_later", "real_robust_live",
                     "real_robust_live_later"])
        rp = {r["id"]: r for r in ok}
        for r in per_trip:
            p = r["picks"][MAIN]
            x = rp.get(r["id"])
            g = lambda k: round(x[k]["exp"] / 60, 2) if x else ""
            wr.writerow([r["id"], r["kind"], r["city"], r["km"], round((r["base"]["arr"] - r["base"]["dep"]) / 60, 1), round(r["b"]["exp"] / 60, 2),
                         round(r["b"]["walk"] / 60, 2), round(r["b"]["wait"] / 60, 2), round(r["sched"][id(p)]["exp"] / 60, 2),
                         round((p["arr"] - r["base"]["arr"]) / 60, 1), round(r["floor"] / 60, 2),
                         g("fastest"), g("fastest+live"), g("less"), g("less+live"),
                         round((x["less+live"]["arr"] - x["fastest"]["arr"]) / 60, 1) if x else "", g("robust+live"),
                         round((x["robust+live"]["arr"] - x["fastest"]["arr"]) / 60, 1) if x else ""])
    print(json.dumps(report, indent=1, default=str))


if __name__ == "__main__":
    main()
