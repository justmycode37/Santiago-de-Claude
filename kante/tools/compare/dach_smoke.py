#!/usr/bin/env python3
"""Smoke and sanity check (72 requests) for a live 3-country Kante engine."""
import argparse, datetime, gzip, json, math, sys, time, urllib.request
import same

JOURNEYS = [
    ("Berlin Hbf -> München Hbf", 52.5251, 13.3694, 48.1402, 11.5583), ("Hamburg Hbf -> Köln Hbf", 53.5530, 10.0067, 50.9432, 6.9587),
    ("Hamburg Hbf -> Erfurt Hbf (Hannover hub)", 53.5530, 10.0067, 50.9726, 11.0384), ("Frankfurt Hbf -> Stuttgart Hbf", 50.1071, 8.6638, 48.7840, 9.1816),
    ("Wien Hbf -> Salzburg Hbf", 48.1851, 16.3765, 47.8130, 13.0459), ("Innsbruck Hbf -> Graz Hbf", 47.2633, 11.4010, 47.0722, 15.4167),
    ("Zürich HB -> Wien Hbf", 47.3779, 8.5402, 48.1851, 16.3765), ("Zürich HB -> München Hbf", 47.3779, 8.5402, 48.1402, 11.5583),
    ("Basel SBB -> Freiburg Hbf", 47.5474, 7.5896, 47.9977, 7.8414), ("Konstanz -> Zürich HB", 47.6596, 9.1778, 47.3779, 8.5402),
    ("Bavaria villages: Krün -> Bayrischzell", 47.5037, 11.2792, 47.6730, 12.0156), ("Tyrol villages: Seefeld -> Mayrhofen", 47.3292, 11.1874, 47.1695, 11.8639),
    ("Vienna tram: Schottentor -> Praterstern", 48.2143, 16.3618, 48.2186, 16.3922), ("Berlin tram: Alexanderplatz -> Nordbahnhof", 52.5219, 13.4132, 52.5318, 13.3883),
]
STATION_QUERIES = [
    ("Berlin Hbf", "Berlin"), ("München Hbf", "München"), ("Hamburg Hbf", "Hamburg"), ("Köln Hbf", "Köln"),
    ("Frankfurt (Main) Hbf", "Frankfurt"), ("Wien Hbf", "Wien"), ("Salzburg Hbf", "Salzburg"),
    ("Innsbruck Hbf", "Innsbruck"), ("Graz Hbf", "Graz"), ("Zürich HB", "Zürich"),
]
ADDRESS_QUERIES = [
    ("Unter den Linden 1, Berlin", "Berlin"), ("Marienplatz 1, München", "München"), ("Jungfernstieg 1, Hamburg", "Hamburg"),
    ("Zeil 106, Frankfurt", "Frankfurt"), ("Königstraße 1, Stuttgart", "Stuttgart"), ("Stephansplatz 1, Wien", "Wien"),
    ("Maria-Theresien-Straße 18, Innsbruck", "Innsbruck"), ("Getreidegasse 9, Salzburg", "Salzburg"),
    ("Herrengasse 16, Graz", "Graz"), ("Bahnhofstrasse 1, Zürich", "Zürich"),
]
CITIES_REV = [
    ("Berlin Brandenburger Tor", 52.5163, 13.3777), ("München Marienplatz", 48.1372, 11.5755),
    ("Hamburg Rathaus", 53.5504, 9.9924), ("Wien Stephansplatz", 48.2082, 16.3738), ("Innsbruck Goldenes Dachl", 47.2686, 11.3933),
]
CITY_WALKS = [
    ("Berlin Hbf -> Reichstag", 52.5251, 13.3694, 52.5186, 13.3762), ("München Hbf -> Marienplatz", 48.1402, 11.5583, 48.1372, 11.5755),
    ("Hamburg Hbf -> Rathaus", 53.5530, 10.0067, 53.5504, 9.9924), ("Wien Stephansplatz -> Karlsplatz", 48.2082, 16.3738, 48.1984, 16.3702),
    ("Innsbruck Hbf -> Goldenes Dachl", 47.2633, 11.4010, 47.2686, 11.3933),
]
VEH_BOXES = [
    ("Berlin centre", {"southWest": {"lat": 52.50, "lon": 13.34}, "northEast": {"lat": 52.54, "lon": 13.43}}),
    ("Wien centre", {"southWest": {"lat": 48.18, "lon": 16.34}, "northEast": {"lat": 48.23, "lon": 16.40}}),
]
TILE_STATIONS = [("Berlin Hbf", 52.5251, 13.3694, "Berlin"), ("München Hbf", 48.1402, 11.5583, "München"), ("Wien Hbf", 48.1851, 16.3765, "Wien")]

def haversine_km(lat1, lon1, lat2, lon2):
    p1, p2 = math.radians(lat1), math.radians(lat2)
    return 12742.0176 * math.asin(min(1.0, math.sqrt(math.sin((p2 - p1) / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(math.radians(lon2 - lon1) / 2) ** 2)))

def latlon_to_tile(lat, lon, z=12):
    n = 1 << z
    return int((lon + 180.0) / 360.0 * n), int((1.0 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2.0 * n)

def _call_time(c, key): return int(c.get(key) or c.get("aimed" + key.capitalize()) or 0) if isinstance(c, dict) else 0
def _call_pos(c): p = ((c or {}).get("quay") or {}).get("pos") or {}; return (p["lat"], p["lon"]) if "lat" in p and "lon" in p else None

def check_plan_sanity(resp):
    issues, journeys = [], resp.get("journeys") or []
    if not journeys: return ["no journeys returned"]
    for ji, j in enumerate(journeys[:5]):
        j_dep, j_arr = int(j.get("dep") or 0), int(j.get("arr") or 0)
        if j_dep <= 0 or j_arr < j_dep: issues.append(f"j{ji}: bad journey bounds dep={j_dep} arr={j_arr}")
        legs, prev_arr = j.get("legs") or [], 0
        for li, leg in enumerate(legs):
            if leg.get("type") == "ride":
                fc, tc = leg.get("from") or {}, leg.get("to") or {}
                dep, arr = _call_time(fc, "dep"), _call_time(tc, "arr")
                if dep <= 0 or arr < dep: issues.append(f"j{ji}.l{li}: ride dep={dep} > arr={arr}")
                if prev_arr and dep < prev_arr: issues.append(f"j{ji}.l{li}: ride starts before previous leg ended ({dep} < {prev_arr})")
                calls = [fc] + (leg.get("intermediate") or []) + [tc]
                for ci, (c1, c2) in enumerate(zip(calls, calls[1:])):
                    t1, t2 = _call_time(c1, "dep") or _call_time(c1, "arr"), _call_time(c2, "arr") or _call_time(c2, "dep")
                    if t1 and t2 and t2 < t1: issues.append(f"j{ji}.l{li}.c{ci}: call time reversed {t1} > {t2}")
                    p1, p2 = _call_pos(c1), _call_pos(c2)
                    if p1 and p2:
                        km, dt_s = haversine_km(*p1, *p2), max(1, t2 - t1) if (t1 and t2) else 60
                        if km > 20.0 and km / (dt_s / 3600.0) > 400.0: issues.append(f"j{ji}.l{li}.c{ci}: impossible hop {km:.1f}km in {dt_s}s ({km / (dt_s / 3600.0):.0f}km/h)")
                        if km > 400.0: issues.append(f"j{ji}.l{li}.c{ci}: >400km single hop ({km:.1f}km)")
                if li > 0 and legs[li - 1].get("type") == "ride" and not leg.get("stayOnBoard"):
                    issues.append(f"j{ji}.l{li}: ride-to-ride with no walk leg and stayOnBoard=false at {((legs[li - 1].get('to') or {}).get('quay') or {}).get('stationName') or '?'}")
                prev_arr = arr
            elif leg.get("type") == "walk":
                is_xfer = str(leg.get("kind") or "") in ("transfer", "WALK_KIND_TRANSFER") or (0 < li < len(legs) - 1 and legs[li - 1].get("type") == "ride" and legs[li + 1].get("type") == "ride")
                if is_xfer:
                    q1, q2 = (legs[li - 1].get("to") or {}).get("quay") or {}, (legs[li + 1].get("from") or {}).get("quay") or {}
                    gap, st = _call_time(legs[li + 1].get("from"), "dep") - _call_time(legs[li - 1].get("to"), "arr"), q1.get("stationName") or "?"
                    if int(leg.get("durationS") or 0) == 0 and int(leg.get("officialMinS") or 0) == 0 and not (q1.get("id") and q1.get("id") == q2.get("id") and q1.get("label")):
                        issues.append(f"j{ji}.l{li}: 0s transfer at station-level/diff-quay without officialMinS at {st} ({q1.get('id')} -> {q2.get('id')})")
                    if gap <= 0: issues.append(f"j{ji}.l{li}: transfer gap={gap}s <= 0 at {st}")
                if int(leg.get("arr") or 0): prev_arr = int(leg["arr"])
    return issues

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", default="http://127.0.0.1:8201"); ap.add_argument("--plan-date", default="2027-01-20T08:00:00+01:00"); ap.add_argument("--out", required=True)
    args = ap.parse_args()
    url, plan_ts, checks = args.url.rstrip("/"), int(datetime.datetime.fromisoformat(args.plan_date).timestamp()), []

    def record(cat, name, ok, ms, detail, issues=None):
        ok_all = bool(ok and not issues)
        checks.append({"category": cat, "name": name, "ok": ok_all, "ms": round(ms, 1), "detail": detail, "issues": issues or []})
        print(f"  [{'PASS' if ok_all else 'FAIL'}] {cat:11s} {name:43s} {ms:7.1f}ms  {detail}" + (f"  ISSUES={issues}" if issues else ""), flush=True)

    def ask_check(cat, name, method, body, inspect_fn):
        t0 = time.perf_counter(); resp, _ = same.call(url, method, body); ms = (time.perf_counter() - t0) * 1000
        if "error" in resp: record(cat, name, False, ms, f"error={resp['error']}", [str(resp["error"])])
        else: record(cat, name, True, ms, *inspect_fn(resp))
        return resp

    def inspect_meta(m):
        regs = {r.get("id"): set(r.get("features") or []) for r in (m.get("regions") or [])}
        issues = [f"missing region {r}" for r in ("ch", "de", "at") if r not in regs] + [
            f"region {r} missing feature '{f}' (has {sorted(regs[r])})" for r in ("ch", "de", "at") if r in regs
            for f in ("walk", "platforms", "addresses", "search") if f not in regs[r]]
        c = m.get("counts") or {}
        return f"regions={list(regs)} stations={c.get('stations')} trips={c.get('trips')} doors={c.get('doors')} tiles={len(m.get('tiles') or [])}", issues

    def inspect_plan(resp):
        js, summary = resp.get("journeys") or [], "0 journeys"
        if js:
            j0 = js[0]; rides = [l for l in (j0.get("legs") or []) if l.get("type") == "ride"]
            lines = [((r.get("line") or {}).get("name", "?") + ("*" if r.get("stayOnBoard") else "")) for r in rides]
            summary = f"{len(js)}j, j0={round((int(j0.get('arr', 0)) - int(j0.get('dep', 0))) / 60.0)}m rides={lines} feeds={[r.get('feed') or 'ch' for r in rides]} plats={[((r.get('from') or {}).get('quay') or {}).get('label', '') for r in rides]}"
        return summary, check_plan_sanity(resp)

    meta = ask_check("GetMeta", "regions & counts", "GetMeta", {}, inspect_meta)
    for name, la1, lo1, la2, lo2 in JOURNEYS:
        ask_check("Plan", name, "Plan", {"from": {"pos": {"lat": la1, "lon": lo1}}, "to": {"pos": {"lat": la2, "lon": lo2}}, "time": plan_ts, "options": {}}, inspect_plan)

    resolved, sample_trips = [], {}
    for cat, queries, collect in (("SearchStn", STATION_QUERIES, True), ("SearchAddr", ADDRESS_QUERIES, False)):
        for q, expect in queries:
            def _s(resp, q=q, expect=expect, collect=collect):
                res = resp.get("results") or []
                if not res: return "n=0 top=none", ["no results"]
                top = res[0]
                issues = [] if expect.lower() in f"{top.get('name', '')} {top.get('detail', '')}".lower() else [f"top result '{top.get('name')}' [{top.get('detail', '')}] missing '{expect}'"]
                if collect:
                    st = next((r for r in res if r.get("kind") == "station"), top)
                    resolved.append((q, st.get("id"), st.get("name")))
                return f"n={len(res)} top={top.get('name')} [{top.get('detail', '')}]" + (f" ({top.get('id')})" if collect else ""), issues
            ask_check(cat, q, "Search", {"q": q, "limit": 5}, _s)

    for q, st_id, _ in resolved:
        def _deps(resp, q=q):
            deps = resp.get("departures") or []
            if not deps: return "n=0", ["0 departures"]
            times = [int(d.get("dep") or 0) for d in deps]
            qmap = {qq.get("id"): qq.get("label", "") for qq in (resp.get("quays") or [])}
            for city, key in (("Berlin Hbf", "de"), ("Wien Hbf", "at")):
                if q == city and key not in sample_trips: sample_trips[key] = (deps[0].get("tripId"), deps[0].get("serviceDate"))
            return f"n={len(deps)} plats={sum(1 for d in deps if qmap.get(d.get('quayId')))}/{len(deps)}", (["departures not sorted by time"] if any(a > b for a, b in zip(times, times[1:])) else [])
        ask_check("Departures", f"{q} ({st_id})", "Departures", {"station": st_id, "time": plan_ts, "limit": 20}, _deps)
        ask_check("Due", f"{q} ({st_id})", "Due", {"station": st_id, "t": plan_ts},
                  lambda r: (f"n={len(d)}", [] if d else ["0 due items"]) if (d := r.get("departures") or r.get("due") or r.get("items") or []) is not None else ("", []))

    for name, lat, lon in CITIES_REV:
        ask_check("Reverse", name, "Reverse", {"pos": {"lat": lat, "lon": lon}}, lambda r: (
            f"{(lbl := r.get('name') or (r.get('place') or {}).get('name') or r.get('label') or '')} [{r.get('detail') or (r.get('place') or {}).get('detail') or ''}]",
            [] if lbl else [f"empty reverse label: {list(r)}"]))
    for name, la1, lo1, la2, lo2 in CITY_WALKS:
        ask_check("PlanWalk", name, "PlanWalk", {"from": {"pos": {"lat": la1, "lon": lo1}}, "to": {"pos": {"lat": la2, "lon": lo2}}, "time": plan_ts, "options": {}}, lambda r: (
            f"{(w := r.get('walk') or r).get('distanceM')}m / {w.get('durationS')}s approx={w.get('approximate', False)}",
            ([f"bad walk dist={int(w.get('distanceM') or 0)}m dur={int(w.get('durationS') or 0)}s"] if int(w.get("distanceM") or 0) <= 0 or int(w.get("durationS") or 0) <= 0 else [])
            + (["approximate straight-line walk"] if w.get("approximate") else [])))
    for tag, (tid, sdate) in sample_trips.items():
        ask_check("GetTrip", f"{tag}: {tid}", "GetTrip", {"id": tid, "date": sdate, "t": plan_ts}, lambda r: (
            f"calls={len(c := r.get('calls') or [])} path_pts={len(r.get('path') or [])}",
            [f"fewer than 2 calls ({len(c)})"] if len(c) < 2 else ([] if r.get("path") else ["empty shape path"])))
    for name, bbox in VEH_BOXES:
        ask_check("Vehicles", name, "Vehicles", {"bbox": bbox, "t": plan_ts}, lambda r: (f"n={len(v := r.get('vehicles') or [])}", [] if v else ["0 vehicles"]))

    ptile = next((t for t in (meta.get("tiles") or []) if t.get("kind") == "platforms" or "platforms" in str(t.get("path") or t.get("url") or "")), None)
    tile_base, tile_zoom, tile_fmt = ((ptile.get("path") or ptile.get("url")).rstrip("/"), int(ptile.get("zoom") or 12), str(ptile.get("format") or "pf1")) if ptile else (None, 12, "pf1")
    for name, lat, lon, expect in TILE_STATIONS:
        t0, issues, detail = time.perf_counter(), [], ""
        if not tile_base: issues, ms = ["GetMeta.tiles has no platforms path"], 0.0
        else:
            x, y = latlon_to_tile(lat, lon, tile_zoom)
            path = tile_base.replace("{z}", str(tile_zoom)).replace("{x}", str(x)).replace("{y}", str(y)) if "{x}" in tile_base else f"{tile_base}/{tile_zoom}/{x}/{y}.{tile_fmt}"
            try:
                with urllib.request.urlopen(urllib.request.Request(path if path.startswith("http") else url + path, headers={"Accept-Encoding": "gzip"}), timeout=10) as r:
                    raw = gzip.decompress(r.read()) if r.headers.get("Content-Encoding") == "gzip" else r.read()
                ms, detail = (time.perf_counter() - t0) * 1000, f"{tile_zoom}/{x}/{y}.{tile_fmt} bytes={len(raw)}"
                if len(raw) < 16: issues.append(f"tile {tile_zoom}/{x}/{y}.{tile_fmt} too small ({len(raw)}B)")
                if expect.lower() not in raw.decode("utf-8", errors="ignore").lower(): issues.append(f"tile {tile_zoom}/{x}/{y}.{tile_fmt} missing '{expect}'")
            except Exception as e: ms, issues = (time.perf_counter() - t0) * 1000, [f"HTTP error: {e}"]
        record("Tiles", name, not issues, ms, detail, issues)

    passed = sum(1 for c in checks if c["ok"])
    failed = len(checks) - passed
    with open(args.out, "w", encoding="utf-8") as f: json.dump({"url": url, "plan_date": args.plan_date, "total": len(checks), "passed": passed, "failed": failed, "checks": checks}, f, indent=2, ensure_ascii=False)
    print(f"\nSUMMARY: {passed}/{len(checks)} passed, {failed} failed -> {args.out}", flush=True)
    sys.exit(0 if failed == 0 else 1)

if __name__ == "__main__":
    main()
