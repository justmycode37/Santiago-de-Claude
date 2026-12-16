#!/usr/bin/env python3
"""Smoke and sanity check (72 requests) for a live 3-country Kante engine."""
import argparse, datetime, gzip, json, math, sys, time, urllib.request
import same

P = {
    "BER": (52.5251, 13.3694), "MUC": (48.1402, 11.5583), "HAM": (53.5530, 10.0067), "CGN": (50.9432, 6.9587),
    "ERF": (50.9726, 11.0384), "FRA": (50.1071, 8.6638), "STR": (48.7840, 9.1816), "VIE": (48.1851, 16.3765),
    "SZG": (47.8130, 13.0459), "INN": (47.2633, 11.4010), "GRZ": (47.0722, 15.4167), "ZRH": (47.3779, 8.5402),
    "BSL": (47.5474, 7.5896), "FRB": (47.9977, 7.8414), "KNZ": (47.6596, 9.1778), "KRN": (47.5037, 11.2792),
    "BYZ": (47.6730, 12.0156), "SFD": (47.3292, 11.1874), "MRH": (47.1695, 11.8639), "SCH": (48.2143, 16.3618),
    "PRT": (48.2186, 16.3922), "ALX": (52.5219, 13.4132), "NBF": (52.5318, 13.3883), "BBT": (52.5163, 13.3777),
    "MRM": (48.1372, 11.5755), "HMR": (53.5504, 9.9924), "STP": (48.2082, 16.3738), "GDL": (47.2686, 11.3933),
    "RTG": (52.5186, 13.3762), "KPL": (48.1984, 16.3702),
}
JOURNEYS = [(n, *P[a], *P[b]) for n, a, b in (
    ("Berlin Hbf -> München Hbf", "BER", "MUC"), ("Hamburg Hbf -> Köln Hbf", "HAM", "CGN"), ("Hamburg Hbf -> Erfurt Hbf (Hannover hub)", "HAM", "ERF"),
    ("Frankfurt Hbf -> Stuttgart Hbf", "FRA", "STR"), ("Wien Hbf -> Salzburg Hbf", "VIE", "SZG"), ("Innsbruck Hbf -> Graz Hbf", "INN", "GRZ"),
    ("Zürich HB -> Wien Hbf", "ZRH", "VIE"), ("Zürich HB -> München Hbf", "ZRH", "MUC"), ("Basel SBB -> Freiburg Hbf", "BSL", "FRB"),
    ("Konstanz -> Zürich HB", "KNZ", "ZRH"), ("Bavaria villages: Krün -> Bayrischzell", "KRN", "BYZ"), ("Tyrol villages: Seefeld -> Mayrhofen", "SFD", "MRH"),
    ("Vienna tram: Schottentor -> Praterstern", "SCH", "PRT"), ("Berlin tram: Alexanderplatz -> Nordbahnhof", "ALX", "NBF"))]
STATION_QUERIES = [(q, q.split()[0]) for q in ("Berlin Hbf", "München Hbf", "Hamburg Hbf", "Köln Hbf", "Frankfurt (Main) Hbf", "Wien Hbf", "Salzburg Hbf", "Innsbruck Hbf", "Graz Hbf", "Zürich HB")]
ADDRESS_QUERIES = [(q, q.rsplit(", ", 1)[1]) for q in ("Unter den Linden 1, Berlin", "Marienplatz 1, München", "Jungfernstieg 1, Hamburg", "Zeil 106, Frankfurt", "Königstraße 1, Stuttgart", "Stephansplatz 1, Wien", "Maria-Theresien-Straße 18, Innsbruck", "Getreidegasse 9, Salzburg", "Herrengasse 16, Graz", "Bahnhofstrasse 1, Zürich")]
CITIES_REV = [(n, *P[k]) for n, k in (("Berlin Brandenburger Tor", "BBT"), ("München Marienplatz", "MRM"), ("Hamburg Rathaus", "HMR"), ("Wien Stephansplatz", "STP"), ("Innsbruck Goldenes Dachl", "GDL"))]
CITY_WALKS = [(n, *P[a], *P[b]) for n, a, b in (("Berlin Hbf -> Reichstag", "BER", "RTG"), ("München Hbf -> Marienplatz", "MUC", "MRM"), ("Hamburg Hbf -> Rathaus", "HAM", "HMR"), ("Wien Stephansplatz -> Karlsplatz", "STP", "KPL"), ("Innsbruck Hbf -> Goldenes Dachl", "INN", "GDL"))]
VEH_BOXES = [("Berlin centre", {"southWest": {"lat": 52.50, "lon": 13.34}, "northEast": {"lat": 52.54, "lon": 13.43}}), ("Wien centre", {"southWest": {"lat": 48.18, "lon": 16.34}, "northEast": {"lat": 48.23, "lon": 16.40}})]
TILE_STATIONS = [(n, *P[k], n.split()[0]) for n, k in (("Berlin Hbf", "BER"), ("München Hbf", "MUC"), ("Wien Hbf", "VIE"))]

def haversine_km(la1, lo1, la2, lo2):
    p1, p2 = math.radians(la1), math.radians(la2)
    return 12742.0176 * math.asin(min(1.0, math.sqrt(math.sin((p2 - p1) / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(math.radians(lo2 - lo1) / 2) ** 2)))
def latlon_to_tile(lat, lon, z=12): n = 1 << z; return int((lon + 180.0) / 360.0 * n), int((1.0 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2.0 * n)
def _ct(c, k): return int(c.get(k) or c.get("aimed" + k.capitalize()) or 0) if isinstance(c, dict) else 0
def _cp(c): p = ((c or {}).get("quay") or {}).get("pos") or {}; return (p["lat"], p["lon"]) if "lat" in p and "lon" in p else None

def check_plan_sanity(resp):
    issues, js = [], resp.get("journeys") or []
    if not js: return ["no journeys returned"]
    for ji, j in enumerate(js[:5]):
        jd, ja, legs, prev = int(j.get("dep") or 0), int(j.get("arr") or 0), j.get("legs") or [], 0
        if jd <= 0 or ja < jd: issues.append(f"j{ji}: bad bounds dep={jd} arr={ja}")
        for li, leg in enumerate(legs):
            if leg.get("type") == "ride":
                fc, tc = leg.get("from") or {}, leg.get("to") or {}; dep, arr = _ct(fc, "dep"), _ct(tc, "arr")
                if dep <= 0 or arr < dep: issues.append(f"j{ji}.l{li}: ride dep={dep} > arr={arr}")
                if prev and dep < prev: issues.append(f"j{ji}.l{li}: starts before prev ({dep} < {prev})")
                calls = [fc] + (leg.get("intermediate") or []) + [tc]
                for ci, (c1, c2) in enumerate(zip(calls, calls[1:])):
                    t1, t2, p1, p2 = _ct(c1, "dep") or _ct(c1, "arr"), _ct(c2, "arr") or _ct(c2, "dep"), _cp(c1), _cp(c2)
                    if t1 and t2 and t2 < t1: issues.append(f"j{ji}.l{li}.c{ci}: reversed {t1} > {t2}")
                    if p1 and p2:
                        km, dt = haversine_km(*p1, *p2), max(1, t2 - t1) if (t1 and t2) else 60
                        if km > 20.0 and km / (dt / 3600.0) > 400.0: issues.append(f"j{ji}.l{li}.c{ci}: impossible hop {km:.1f}km in {dt}s")
                        if km > 400.0: issues.append(f"j{ji}.l{li}.c{ci}: >400km hop ({km:.1f}km)")
                if li > 0 and legs[li - 1].get("type") == "ride" and not leg.get("stayOnBoard"):
                    issues.append(f"j{ji}.l{li}: ride-to-ride without walk/stayOnBoard at {((legs[li - 1].get('to') or {}).get('quay') or {}).get('stationName') or '?'}")
                prev = arr
            elif leg.get("type") == "walk":
                if str(leg.get("kind") or "") in ("transfer", "WALK_KIND_TRANSFER") or (0 < li < len(legs) - 1 and legs[li - 1].get("type") == "ride" and legs[li + 1].get("type") == "ride"):
                    q1, q2 = (legs[li - 1].get("to") or {}).get("quay") or {}, (legs[li + 1].get("from") or {}).get("quay") or {}
                    gap, st = _ct(legs[li + 1].get("from"), "dep") - _ct(legs[li - 1].get("to"), "arr"), q1.get("stationName") or "?"
                    if int(leg.get("durationS") or 0) == 0 and int(leg.get("officialMinS") or 0) == 0 and not (q1.get("id") and q1.get("id") == q2.get("id") and q1.get("label")):
                        issues.append(f"j{ji}.l{li}: 0s transfer without officialMinS at {st}")
                    if gap <= 0: issues.append(f"j{ji}.l{li}: transfer gap={gap}s <= 0 at {st}")
                if int(leg.get("arr") or 0): prev = int(leg["arr"])
    return issues

def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--url", default="http://127.0.0.1:8201"); ap.add_argument("--plan-date", default="2027-01-20T08:00:00+01:00"); ap.add_argument("--out", required=True)
    args = ap.parse_args(); url, ts, checks, resolved, trips = args.url.rstrip("/"), int(datetime.datetime.fromisoformat(args.plan_date).timestamp()), [], [], {}
    def rec(cat, name, ok, ms, detail, issues=None):
        ok_all = bool(ok and not issues); checks.append({"category": cat, "name": name, "ok": ok_all, "ms": round(ms, 1), "detail": detail, "issues": issues or []})
        print(f"  [{'PASS' if ok_all else 'FAIL'}] {cat:11s} {name:43s} {ms:7.1f}ms  {detail}" + (f"  ISSUES={issues}" if issues else ""), flush=True)
    def ask(cat, name, method, body, fn):
        t0 = time.perf_counter(); r, _ = same.call(url, method, body); ms = (time.perf_counter() - t0) * 1000
        rec(cat, name, False, ms, f"error={r['error']}", [str(r["error"])]) if "error" in r else rec(cat, name, True, ms, *fn(r)); return r
    def _meta(m):
        regs, c = {r.get("id"): set(r.get("features") or []) for r in (m.get("regions") or [])}, m.get("counts") or {}
        return f"regions={list(regs)} stations={c.get('stations')} trips={c.get('trips')} doors={c.get('doors')} tiles={len(m.get('tiles') or [])}", [f"missing region {r}" for r in ("ch", "de", "at") if r not in regs] + [f"region {r} missing '{f}'" for r in ("ch", "de", "at") if r in regs for f in ("walk", "platforms", "addresses", "search") if f not in regs[r]]
    def _plan(r):
        js = r.get("journeys") or []
        if not js: return "0 journeys", check_plan_sanity(r)
        j0 = js[0]; rides = [l for l in (j0.get("legs") or []) if l.get("type") == "ride"]
        return f"{len(js)}j, j0={round((int(j0.get('arr', 0)) - int(j0.get('dep', 0))) / 60.0)}m rides={[((x.get('line') or {}).get('name', '?') + ('*' if x.get('stayOnBoard') else '')) for x in rides]} feeds={[x.get('feed') or 'ch' for x in rides]} plats={[((x.get('from') or {}).get('quay') or {}).get('label', '') for x in rides]}", check_plan_sanity(r)

    meta = ask("GetMeta", "regions & counts", "GetMeta", {}, _meta)
    for n, a1, o1, a2, o2 in JOURNEYS: ask("Plan", n, "Plan", {"from": {"pos": {"lat": a1, "lon": o1}}, "to": {"pos": {"lat": a2, "lon": o2}}, "time": ts, "options": {}}, _plan)
    for cat, qs, collect in (("SearchStn", STATION_QUERIES, True), ("SearchAddr", ADDRESS_QUERIES, False)):
        for q, exp in qs:
            def _s(r, q=q, exp=exp, collect=collect):
                res = r.get("results") or []
                if not res: return "n=0", ["no results"]
                top = res[0]
                if collect: st = next((x for x in res if x.get("kind") == "station"), top); resolved.append((q, st.get("id"), st.get("name")))
                return f"n={len(res)} top={top.get('name')} [{top.get('detail', '')}]", ([] if exp.lower() in f"{top.get('name', '')} {top.get('detail', '')}".lower() else [f"top '{top.get('name')}' missing '{exp}'"])
            ask(cat, q, "Search", {"q": q, "limit": 5}, _s)
    for q, sid, _ in resolved:
        def _d(r, q=q):
            ds = r.get("departures") or []
            if not ds: return "n=0", ["0 departures"]
            ts_, qm = [int(d.get("dep") or 0) for d in ds], {qq.get("id"): qq.get("label", "") for qq in (r.get("quays") or [])}
            for city, k in (("Berlin Hbf", "de"), ("Wien Hbf", "at")):
                if q == city and k not in trips: trips[k] = (ds[0].get("tripId"), ds[0].get("serviceDate"))
            return f"n={len(ds)} plats={sum(1 for d in ds if qm.get(d.get('quayId')))}/{len(ds)}", (["departures unsorted"] if any(a > b for a, b in zip(ts_, ts_[1:])) else [])
        ask("Departures", f"{q} ({sid})", "Departures", {"station": sid, "time": ts, "limit": 20}, _d)
        ask("Due", f"{q} ({sid})", "Due", {"station": sid, "t": ts}, lambda r: (f"n={len(d)}", [] if d else ["0 due"]) if (d := r.get("departures") or r.get("due") or r.get("items") or []) is not None else ("", []))
    for n, la, lo in CITIES_REV: ask("Reverse", n, "Reverse", {"pos": {"lat": la, "lon": lo}}, lambda r: (f"{(lbl := r.get('name') or (r.get('place') or {}).get('name') or r.get('label') or '')} [{r.get('detail') or (r.get('place') or {}).get('detail') or ''}]", [] if lbl else ["empty reverse label"]))
    for n, a1, o1, a2, o2 in CITY_WALKS: ask("PlanWalk", n, "PlanWalk", {"from": {"pos": {"lat": a1, "lon": o1}}, "to": {"pos": {"lat": a2, "lon": o2}}, "time": ts, "options": {}}, lambda r: (f"{(w := r.get('walk') or r).get('distanceM')}m/{w.get('durationS')}s", (["bad walk"] if int(w.get("distanceM") or 0) <= 0 or int(w.get("durationS") or 0) <= 0 else []) + (["approximate walk"] if w.get("approximate") else [])))
    for tag, (tid, sdate) in trips.items(): ask("GetTrip", f"{tag}: {tid}", "GetTrip", {"id": tid, "date": sdate, "t": ts}, lambda r: (f"calls={len(c := r.get('calls') or [])} path={len(r.get('path') or [])}", [f"<2 calls ({len(c)})"] if len(c) < 2 else ([] if r.get("path") else ["empty path"])))
    for n, bb in VEH_BOXES: ask("Vehicles", n, "Vehicles", {"bbox": bb, "t": ts}, lambda r: (f"n={len(v := r.get('vehicles') or [])}", [] if v else ["0 vehicles"]))
    pt = next((t for t in (meta.get("tiles") or []) if t.get("kind") == "platforms" or "platforms" in str(t.get("path") or t.get("url") or "")), None)
    tb, tz, tf = ((pt.get("path") or pt.get("url")).rstrip("/"), int(pt.get("zoom") or 12), str(pt.get("format") or "pf1")) if pt else (None, 12, "pf1")
    for n, la, lo, exp in TILE_STATIONS:
        t0, iss, det = time.perf_counter(), [], ""
        if not tb: iss, ms = ["no platforms tile path"], 0.0
        else:
            x, y = latlon_to_tile(la, lo, tz); p = tb.replace("{z}", str(tz)).replace("{x}", str(x)).replace("{y}", str(y)) if "{x}" in tb else f"{tb}/{tz}/{x}/{y}.{tf}"
            try:
                with urllib.request.urlopen(urllib.request.Request(p if p.startswith("http") else url + p, headers={"Accept-Encoding": "gzip"}), timeout=10) as r:
                    raw = gzip.decompress(r.read()) if r.headers.get("Content-Encoding") == "gzip" else r.read()
                ms, det = (time.perf_counter() - t0) * 1000, f"{tz}/{x}/{y}.{tf} {len(raw)}B"
                if len(raw) < 16: iss.append(f"tile too small ({len(raw)}B)")
                if exp.lower() not in raw.decode("utf-8", errors="ignore").lower(): iss.append(f"tile missing '{exp}'")
            except Exception as e: ms, iss = (time.perf_counter() - t0) * 1000, [f"HTTP error: {e}"]
        rec("Tiles", n, not iss, ms, det, iss)
    passed = sum(1 for c in checks if c["ok"]); failed = len(checks) - passed
    with open(args.out, "w", encoding="utf-8") as f: json.dump({"url": url, "plan_date": args.plan_date, "total": len(checks), "passed": passed, "failed": failed, "checks": checks}, f, indent=2, ensure_ascii=False)
    print(f"\nSUMMARY: {passed}/{len(checks)} passed, {failed} failed -> {args.out}", flush=True); sys.exit(0 if failed == 0 else 1)

if __name__ == "__main__": main()
