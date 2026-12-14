#!/usr/bin/env python3
"""Full 3-country DACH scale-gate evaluation and correctness audit.

Measures a live DACH engine (and optional Swiss reference) on:
  1. Memory stages (RssAnon / RssFile) at start, after Swiss requests, after DE/AT, after 5-city map, idle.
  2. Plan latency by distance class (city <15 km, regional 20-50 km, intercity 100-300 km,
     long >500 km, cross_border) against Swiss requests of the same distance class.
  3. Named DACH corridor & village matrix (Stream A's 7 journeys + Berlin, Munich, Hamburg,
     Cologne, Frankfurt, Stuttgart, Vienna, Graz, Innsbruck, Salzburg, villages, cross-border).
  4. Correctness audits on live DACH answers:
       - Zero-second / zero-meter inter-ride transfers (e.g. Hannover, Erfurt, Magdeburg).
       - Through-trains across feed cuts (one continuous ride / in-seat continuation).
       - Duplicate border bus departures (same line within <=60 s at Swiss border stations).
"""

import argparse
import copy
import datetime
import json
import math
import os
import sys
import time
from collections import Counter, defaultdict

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "compare")))
import same  # noqa: E402


def haversine_km(lat1, lon1, lat2, lon2):
    r = 6371.0088
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp = p2 - p1
    dl = math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(min(1.0, math.sqrt(a)))


def pct(vals, q):
    if not vals:
        return None
    s = sorted(vals)
    idx = min(len(s) - 1, max(0, int(round(q * (len(s) - 1)))))
    return round(s[idx], 2)


def read_rss_mb(pid):
    if not pid:
        return {}
    out = {}
    try:
        with open(f"/proc/{pid}/status", "r", encoding="utf-8") as f:
            for line in f:
                for k in ("VmRSS", "VmHWM", "RssAnon", "RssFile", "RssShmem"):
                    if line.startswith(k + ":"):
                        out[k] = round(int(line.split()[1]) / 1024.0, 2)
    except OSError:
        pass
    return out


def shift_req_body(body, shift_s):
    if not shift_s:
        return body
    b = copy.deepcopy(body)
    for k in ("time", "at", "from", "date"):
        if k in b and isinstance(b[k], int) and b[k] > 1_000_000_000:
            b[k] += shift_s
    return b


def dist_class(km):
    if km is None:
        return "unknown"
    if km < 15.0:
        return "city (<15km)"
    if km < 50.0:
        return "regional (15-50km)"
    if km < 100.0:
        return "medium (50-100km)"
    if km < 300.0:
        return "intercity (100-300km)"
    if km < 500.0:
        return "long-mid (300-500km)"
    return "long (>500km)"


def req_km(req):
    if "km" in req and isinstance(req["km"], (int, float)):
        return float(req["km"])
    b = req.get("body", {})
    p1 = (b.get("from") or {}).get("pos")
    p2 = (b.get("to") or {}).get("pos")
    if p1 and p2 and "lat" in p1 and "lat" in p2:
        return haversine_km(p1["lat"], p1["lon"], p2["lat"], p2["lon"])
    return None


def _call_station(call):
    if not isinstance(call, dict):
        return "?"
    q = call.get("quay") or {}
    return q.get("stationName") or q.get("name") or call.get("name") or "?"


def _call_time(call, key):
    if not isinstance(call, dict):
        return 0
    return int(call.get(key) or call.get("aimed" + key.capitalize()) or 0)


def inspect_plan_correctness(req_id, resp):
    """Inspect a PlanResponse dict (engine.proto JSON) for 0s/0m transfers and duplicate border buses."""
    zero_transfers = []
    dup_buses = []
    journeys = resp.get("journeys") or []

    # Check 0s/0m inter-ride transfers
    for ji, j in enumerate(journeys):
        legs = j.get("legs") or []
        for li in range(len(legs) - 1):
            a = legs[li]
            b = legs[li + 1]
            # Pattern 1: ride -> walk -> ride where walk has 0s or 0m
            if "ride" in a and "walk" in b and li + 2 < len(legs) and "ride" in legs[li + 2]:
                w = b["walk"]
                r1 = a["ride"]
                r2 = legs[li + 2]["ride"]
                dur = int(w.get("durationS", 0) or 0)
                dist = int(w.get("distanceM", 0) or 0)
                arr1 = _call_time(r1.get("to"), "arr")
                dep2 = _call_time(r2.get("from"), "dep")
                gap = dep2 - arr1 if (arr1 and dep2) else dur
                if dur == 0 or dist == 0 or gap <= 0:
                    st = _call_station(r1.get("to"))
                    if st == "?":
                        st = _call_station(r2.get("from"))
                    zero_transfers.append({
                        "req": req_id,
                        "journey": ji,
                        "station": st,
                        "walk_dur_s": dur,
                        "walk_m": dist,
                        "gap_s": gap,
                        "official_min_s": w.get("officialMinS"),
                        "line1": (r1.get("line") or {}).get("name", ""),
                        "line2": (r2.get("line") or {}).get("name", ""),
                    })
            # Pattern 2: ride -> ride directly (no walk leg) without stayOnBoard
            elif "ride" in a and "ride" in b:
                r1, r2 = a["ride"], b["ride"]
                stay = bool(r2.get("stayOnBoard"))
                arr1 = _call_time(r1.get("to"), "arr")
                dep2 = _call_time(r2.get("from"), "dep")
                gap = dep2 - arr1 if (arr1 and dep2) else 0
                if not stay:
                    st = _call_station(r1.get("to"))
                    zero_transfers.append({
                        "req": req_id,
                        "journey": ji,
                        "station": st,
                        "walk_dur_s": 0,
                        "walk_m": 0,
                        "gap_s": gap,
                        "line1": (r1.get("line") or {}).get("name", ""),
                        "line2": (r2.get("line") or {}).get("name", ""),
                        "direct_ride_to_ride": True,
                    })

    # Check duplicate bus journeys (same first bus line departing <= 60 s apart with same arrival)
    bus_sigs = []
    for ji, j in enumerate(journeys):
        rides = [l["ride"] for l in (j.get("legs") or []) if "ride" in l]
        if not rides:
            continue
        r0 = rides[0]
        mode = str((r0.get("line") or {}).get("mode", "")).lower()
        if "bus" in mode:
            lname = (r0.get("line") or {}).get("name", "")
            dep = _call_time(r0.get("from"), "dep")
            arr = _call_time(rides[-1].get("to"), "arr")
            frm = _call_station(r0.get("from"))
            to = _call_station(rides[-1].get("to"))
            bus_sigs.append((ji, lname, dep, arr, frm, to, r0.get("tripId", "")))
    for i in range(len(bus_sigs)):
        for k in range(i + 1, len(bus_sigs)):
            j1, l1, d1, a1, f1, t1, tid1 = bus_sigs[i]
            j2, l2, d2, a2, f2, t2, tid2 = bus_sigs[k]
            if l1 and l1 == l2 and tid1 != tid2 and abs(d1 - d2) <= 60 and abs(a1 - a2) <= 120:
                dup_buses.append({
                    "req": req_id,
                    "line": l1,
                    "from": f1,
                    "to": t1,
                    "dep_diff_s": abs(d1 - d2),
                    "arr_diff_s": abs(a1 - a2),
                })

    return zero_transfers, dup_buses


# Named DACH corridors & villages (Stream A's 7 + extended distance classes)
NAMED_JOURNEYS = [
    # Stream A's 7 hand-checked journeys
    ("A1_ZH_MUC", "cross_border", (47.3779, 8.5402), (48.1402, 11.5583), "Zürich HB -> München Hbf", True),
    ("A2_BS_FR", "cross_border", (47.5474, 7.5896), (47.9977, 7.8414), "Basel SBB -> Freiburg Hbf", True),
    ("A3_ZH_VIE", "cross_border", (47.3779, 8.5402), (48.1851, 16.3765), "Zürich HB -> Wien Hbf", False),
    ("A4_BER_MUC", "long (>500km)", (52.5251, 13.3694), (48.1402, 11.5583), "Berlin Hbf -> München Hbf", False),
    ("A5_HAM_CGN", "long-mid (300-500km)", (53.5530, 10.0067), (50.9432, 6.9587), "Hamburg Hbf -> Köln Hbf", False),
    ("A6_VIE_SZG", "intercity (100-300km)", (48.1851, 16.3765), (47.8130, 13.0459), "Wien Hbf -> Salzburg Hbf", False),
    ("A7_KRU_BAY", "regional (15-50km)", (47.5037, 11.2792), (47.6730, 12.0156), "Krün -> Bayrischzell (Upper Bavaria villages)", False),
    # Extended DACH cities, villages, cross-border & transfer hubs
    ("X1_ZH_HAM", "cross_border", (47.3779, 8.5402), (53.5530, 10.0067), "Zürich HB -> Hamburg Hbf", True),
    ("X2_ZH_STR", "cross_border", (47.3779, 8.5402), (48.7840, 9.1816), "Zürich HB -> Stuttgart Hbf", True),
    ("X3_FRA_BER", "long-mid (300-500km)", (50.1071, 8.6638), (52.5251, 13.3694), "Frankfurt Hbf -> Berlin Hbf", False),
    ("X4_CGN_MUC", "long-mid (300-500km)", (50.9432, 6.9587), (48.1402, 11.5583), "Köln Hbf -> München Hbf", False),
    ("X5_HAM_MUC", "long (>500km)", (53.5530, 10.0067), (48.1402, 11.5583), "Hamburg Hbf -> München Hbf", False),
    ("X6_STR_FRA", "intercity (100-300km)", (48.7840, 9.1816), (50.1071, 8.6638), "Stuttgart Hbf -> Frankfurt Hbf", False),
    ("X7_MUC_INN", "cross_border", (48.1402, 11.5583), (47.2633, 11.4010), "München Hbf -> Innsbruck Hbf", False),
    ("X8_VIE_GRZ", "intercity (100-300km)", (48.1851, 16.3765), (47.0722, 15.4167), "Wien Hbf -> Graz Hbf", False),
    ("X9_HAN_ERF", "intercity (100-300km)", (52.3767, 9.7410), (50.9726, 11.0384), "Hannover Hbf -> Erfurt Hbf (hub transfer check)", False),
    ("X10_HAM_ERF", "long-mid (300-500km)", (53.5530, 10.0067), (50.9726, 11.0384), "Hamburg Hbf -> Erfurt Hbf (Hannover transfer)", False),
    ("X11_BER_MAG", "intercity (100-300km)", (52.5251, 13.3694), (52.1304, 11.6272), "Berlin Hbf -> Magdeburg Hbf", False),
    ("X12_BER_CITY", "city (<15km)", (52.5219, 13.4132), (52.5070, 13.3324), "Berlin Alexanderplatz -> Zoologischer Garten", False),
    ("X13_MUC_CITY", "city (<15km)", (48.1372, 11.5755), (48.1740, 11.5520), "München Marienplatz -> Olympiapark", False),
    ("X14_VIE_CITY", "city (<15km)", (48.2082, 16.3738), (48.1849, 16.3122), "Wien Stephansplatz -> Schönbrunn", False),
    ("X15_HAM_CITY", "city (<15km)", (53.5413, 9.9841), (53.5608, 9.9896), "Hamburg Elbphilharmonie -> Dammtor", False),
    ("X16_KN_SH", "cross_border", (47.6596, 9.1778), (47.6979, 8.6327), "Konstanz -> Schaffhausen (border bus/rail)", False),
    ("X17_BS_LOR", "cross_border", (47.5673, 7.6068), (47.6155, 7.6652), "Basel Bad Bf -> Lörrach (border)", False),
    ("X18_ITZ_IMM", "long (>500km)", (53.9209, 9.5150), (47.9396, 8.7327), "Itzehoe -> Immendingen (Stream A check)", False),
]

BORDER_STATIONS = [
    ("Basel Bad Bf", 47.5673, 7.6068),
    ("Schaffhausen", 47.6979, 8.6327),
    ("Konstanz", 47.6596, 9.1778),
    ("Kreuzlingen", 47.6458, 9.1731),
    ("St. Margrethen", 47.4533, 9.6383),
    ("Bregenz", 47.5031, 9.7406),
    ("Lindau-Reutin", 47.5540, 9.7010),
    ("Waldshut", 47.6213, 8.2121),
    ("Singen", 47.7590, 8.8404),
]


def run_req_set(url, path, shift_s=0, limit_per_method=None, methods=None):
    reqs = []
    with open(path, "r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            r = json.loads(line)
            if methods and r["method"] not in methods:
                continue
            reqs.append(r)

    if limit_per_method:
        counts = Counter()
        filtered = []
        for r in reqs:
            m = r["method"]
            if counts[m] < limit_per_method:
                filtered.append(r)
                counts[m] += 1
        reqs = filtered

    by_method = defaultdict(list)
    by_class = defaultdict(list)
    errors = Counter()
    empty_plans = 0
    total_plans = 0
    zero_transfers = []
    dup_buses = []

    t_start = time.perf_counter()
    for r in reqs:
        m = r["method"]
        body = shift_req_body(r["body"], shift_s)
        t0 = time.perf_counter()
        resp, _ = same.call(url, m, body)
        ms = (time.perf_counter() - t0) * 1000.0
        if "error" in resp:
            errors[m] += 1
            continue
        by_method[m].append(ms)
        if m == "Plan":
            total_plans += 1
            if not resp.get("journeys"):
                empty_plans += 1
            cls = r.get("class")
            if cls == "cross-border":
                cls = "cross_border"
            if not cls or cls not in ("city", "regional", "intercity", "long", "cross_border"):
                km = req_km(r)
                cls = dist_class(km)
            else:
                cls = {
                    "city": "city (<15km)",
                    "regional": "regional (15-50km)",
                    "intercity": "intercity (100-300km)",
                    "long": "long (>500km)",
                    "cross_border": "cross_border",
                }[cls]
            by_class[cls].append(ms)
            zt, db = inspect_plan_correctness(r["id"], resp)
            zero_transfers.extend(zt)
            dup_buses.extend(db)

    wall = time.perf_counter() - t_start
    return {
        "count": len(reqs),
        "wall_s": round(wall, 2),
        "errors": dict(errors),
        "total_plans": total_plans,
        "empty_plans": empty_plans,
        "by_method": {
            m: {"n": len(v), "p50": pct(v, 0.50), "p95": pct(v, 0.95), "p99": pct(v, 0.99), "max": round(max(v), 2)}
            for m, v in sorted(by_method.items())
        },
        "plan_by_class": {
            c: {"n": len(v), "p50": pct(v, 0.50), "p95": pct(v, 0.95), "max": round(max(v), 2)}
            for c, v in sorted(by_class.items())
        },
        "zero_transfers_count": len(zero_transfers),
        "zero_transfers_samples": zero_transfers[:25],
        "dup_buses_count": len(dup_buses),
        "dup_buses_samples": dup_buses[:25],
    }


def run_named_journeys(url, plan_ts, repeats=3):
    results = []
    zero_transfers = []
    dup_buses = []
    for jid, cls, (lat1, lon1), (lat2, lon2), label, check_through in NAMED_JOURNEYS:
        km = round(haversine_km(lat1, lon1, lat2, lon2), 1)
        body = {
            "from": {"pos": {"lat": lat1, "lon": lon1}},
            "to": {"pos": {"lat": lat2, "lon": lon2}},
            "time": plan_ts,
            "options": {},
        }
        times = []
        last_resp = None
        for _ in range(repeats):
            t0 = time.perf_counter()
            resp, _ = same.call(url, "Plan", body)
            times.append((time.perf_counter() - t0) * 1000.0)
            last_resp = resp
        err = last_resp.get("error") if isinstance(last_resp, dict) else "unknown"
        journeys = (last_resp or {}).get("journeys") or []
        zt, db = inspect_plan_correctness(jid, last_resp or {})
        zero_transfers.extend(zt)
        dup_buses.extend(db)
        first_summary = None
        through_ok = None
        if journeys:
            j0 = journeys[0]
            rides = [l["ride"] for l in (j0.get("legs") or []) if "ride" in l]
            lines = [(r.get("line") or {}).get("name", "?") for r in rides]
            stay_flags = [bool(r.get("stayOnBoard")) for r in rides]
            feeds = [r.get("feed") or "ch" for r in rides]
            dur_min = round((j0.get("arr", 0) - j0.get("dep", 0)) / 60.0, 1) if j0.get("arr") and j0.get("dep") else None
            first_summary = {
                "journeys": len(journeys),
                "rides": len(rides),
                "lines": lines,
                "stay_on_board": stay_flags,
                "feeds": feeds,
                "dur_min": dur_min,
            }
            if check_through:
                # Direct 1-ride OR multi-piece stayOnBoard continuation in any of the top 5 journeys
                through_ok = False
                for jj in journeys[:5]:
                    rr = [l["ride"] for l in (jj.get("legs") or []) if "ride" in l]
                    if len(rr) == 1:
                        through_ok = True
                        break
                    if rr and all(bool(r.get("stayOnBoard")) for r in rr[1:]):
                        through_ok = True
                        break
        results.append({
            "id": jid,
            "label": label,
            "class": cls,
            "km": km,
            "times_ms": [round(t, 1) for t in times],
            "median_ms": pct(times, 0.50),
            "error": err,
            "first": first_summary,
            "through_one_ride_ok": through_ok,
        })
    return results, zero_transfers, dup_buses


def audit_border_departures(url, dep_ts):
    findings = []
    for name, lat, lon in BORDER_STATIONS:
        sr, _ = same.call(url, "Search", {"q": name, "near": {"lat": lat, "lon": lon}, "limit": 3})
        st_id = None
        for r in sr.get("results") or []:
            if r.get("id") and r.get("kind") in (None, "", "station", "STATION", 0):
                st_id = r["id"]
                break
        if not st_id and sr.get("results"):
            st_id = sr["results"][0].get("id")
        if not st_id:
            findings.append({"station": name, "error": "not found in Search"})
            continue
        dr, _ = same.call(url, "Departures", {"station": st_id, "time": dep_ts, "limit": 80})
        deps = dr.get("departures") or []
        dups = []
        bus_deps = []
        for d in deps:
            line = d.get("line") or {}
            mode = str(line.get("mode", "")).lower()
            if "bus" in mode:
                bus_deps.append((line.get("name", ""), int(d.get("dep") or d.get("aimedDep") or 0), d.get("headsign", ""), d.get("tripId", ""), d.get("feed") or "ch"))
        for i in range(len(bus_deps)):
            for k in range(i + 1, len(bus_deps)):
                l1, t1, h1, id1, f1 = bus_deps[i]
                l2, t2, h2, id2, f2 = bus_deps[k]
                if l1 and l1 == l2 and abs(t1 - t2) <= 60 and id1 != id2:
                    dups.append({"line": l1, "diff_s": abs(t1 - t2), "h1": h1, "h2": h2, "f1": f1, "f2": f2, "t1": t1, "t2": t2})
        findings.append({
            "station": name,
            "station_id": st_id,
            "total_deps": len(deps),
            "bus_deps": len(bus_deps),
            "dup_bus_pairs": len(dups),
            "samples": dups[:5],
        })
    return findings


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", required=True)
    ap.add_argument("--pid", type=int, default=0)
    ap.add_argument("--ref-url", default="")
    ap.add_argument("--shift-days", type=int, default=41)
    ap.add_argument("--plan-date", default="2027-01-20T08:00:00+01:00")
    ap.add_argument("--ch-requests", required=True)
    ap.add_argument("--de-requests", required=True)
    ap.add_argument("--at-requests", required=True)
    ap.add_argument("--city-requests", required=True)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()

    shift_s = args.shift_days * 86400
    plan_ts = int(datetime.datetime.fromisoformat(args.plan_date).timestamp())
    report = {
        "url": args.url,
        "shift_days": args.shift_days,
        "plan_date": args.plan_date,
        "load_start": open("/proc/loadavg").read().strip(),
        "rss_stages": {},
    }

    report["rss_stages"]["before"] = read_rss_mb(args.pid)
    meta, _ = same.call(args.url, "GetMeta", {})
    report["meta"] = {
        "counts": meta.get("counts"),
        "regions": [{"id": r.get("id"), "features": r.get("features")} for r in (meta.get("regions") or [])],
        "validFrom": meta.get("validFrom"),
        "validTo": meta.get("validTo"),
        "features": meta.get("features"),
    }

    print(f"[1/5] Running Swiss request set on DACH (shift={args.shift_days}d) ...", flush=True)
    report["ch_on_dach"] = run_req_set(args.url, args.ch_requests, shift_s=shift_s)
    report["rss_stages"]["after_ch"] = read_rss_mb(args.pid)
    print("  CH on DACH Plan:", report["ch_on_dach"]["by_method"].get("Plan"), "RSS:", report["rss_stages"]["after_ch"], flush=True)

    if args.ref_url:
        print("[1b/5] Running Swiss Plan distance classes on reference ...", flush=True)
        report["ch_ref_plans"] = run_req_set(args.ref_url, args.ch_requests, shift_s=0, methods={"Plan"})

    print(f"[2/5] Running German request set (shift={args.shift_days}d) ...", flush=True)
    report["de"] = run_req_set(args.url, args.de_requests, shift_s=shift_s)
    report["rss_stages"]["after_de"] = read_rss_mb(args.pid)
    print("  DE Plan:", report["de"]["by_method"].get("Plan"), "RSS:", report["rss_stages"]["after_de"], flush=True)

    print(f"[3/5] Running Austrian request set (shift={args.shift_days}d) ...", flush=True)
    report["at"] = run_req_set(args.url, args.at_requests, shift_s=shift_s)
    report["rss_stages"]["after_at"] = read_rss_mb(args.pid)
    print("  AT Plan:", report["at"]["by_method"].get("Plan"), "RSS:", report["rss_stages"]["after_at"], flush=True)

    print("[4/5] Running 5-city DACH map request set (Berlin, Munich, Hamburg, Vienna, Innsbruck) ...", flush=True)
    report["cities_map"] = run_req_set(args.url, args.city_requests, shift_s=0)
    report["rss_stages"]["after_cities_map"] = read_rss_mb(args.pid)
    print("  5-city map:", report["cities_map"]["by_method"], flush=True)

    print("[5/5] Running 25 named DACH journeys + correctness audits (0s transfers, through-trains, border buses) ...", flush=True)
    named, zt, db = run_named_journeys(args.url, plan_ts, repeats=3)
    report["named_journeys"] = named
    report["named_zero_transfers"] = zt
    report["named_dup_buses"] = db
    report["border_departures_audit"] = audit_border_departures(args.url, plan_ts)
    report["rss_stages"]["after_named"] = read_rss_mb(args.pid)
    report["load_end"] = open("/proc/loadavg").read().strip()

    with open(args.out, "w", encoding="utf-8") as f:
        json.dump(report, f, indent=2)
    print(f"Wrote {args.out}", flush=True)


if __name__ == "__main__":
    main()
