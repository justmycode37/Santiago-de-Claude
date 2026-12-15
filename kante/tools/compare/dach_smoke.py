#!/usr/bin/env python3
"""Smoke and sanity check (72 requests) for a live 3-country Kante engine."""
import argparse, datetime, gzip, json, math, sys, time, urllib.request
import same


def haversine_km(lat1, lon1, lat2, lon2):
    p1, p2 = math.radians(lat1), math.radians(lat2)
    a = math.sin((p2 - p1) / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(math.radians(lon2 - lon1) / 2) ** 2
    return 12742.0176 * math.asin(min(1.0, math.sqrt(a)))


def latlon_to_tile(lat, lon, z=12):
    n = 1 << z
    return int((lon + 180.0) / 360.0 * n), int((1.0 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2.0 * n)


def _pos(c):
    p = ((c or {}).get("quay") or {}).get("pos") or {}
    return (p["lat"], p["lon"]) if "lat" in p and "lon" in p else None


def _tm(c, k):
    return int(c.get(k) or c.get("aimed" + k.capitalize()) or 0) if isinstance(c, dict) else 0


def check_plan_sanity(resp):
    issues, journeys = [], resp.get("journeys") or []
    if not journeys:
        return ["no journeys returned"]
    for ji, j in enumerate(journeys[:5]):
        j_dep, j_arr = int(j.get("dep") or 0), int(j.get("arr") or 0)
        if j_dep <= 0 or j_arr < j_dep:
            issues.append(f"j{ji}: bad journey bounds dep={j_dep} arr={j_arr}")
        legs, prev_arr = j.get("legs") or [], 0
        for li, leg in enumerate(legs):
            if leg.get("type") == "ride":
                fc, tc = leg.get("from") or {}, leg.get("to") or {}
                dep, arr = _tm(fc, "dep"), _tm(tc, "arr")
                if dep <= 0 or arr < dep:
                    issues.append(f"j{ji}.l{li}: ride dep={dep} > arr={arr}")
                if prev_arr and dep < prev_arr:
                    issues.append(f"j{ji}.l{li}: ride starts before previous leg ended ({dep} < {prev_arr})")
                calls = [fc] + (leg.get("intermediate") or []) + [tc]
                for ci in range(len(calls) - 1):
                    c1, c2 = calls[ci], calls[ci + 1]
                    t1, t2 = _tm(c1, "dep") or _tm(c1, "arr"), _tm(c2, "arr") or _tm(c2, "dep")
                    if t1 and t2 and t2 < t1:
                        issues.append(f"j{ji}.l{li}.c{ci}: call time reversed {t1} > {t2}")
                    p1, p2 = _pos(c1), _pos(c2)
                    if p1 and p2:
                        km, dt_s = haversine_km(*p1, *p2), max(1, t2 - t1) if (t1 and t2) else 60
                        kmh = km / (dt_s / 3600.0)
                        if km > 20.0 and kmh > 400.0:
                            issues.append(f"j{ji}.l{li}.c{ci}: impossible hop {km:.1f}km in {dt_s}s ({kmh:.0f}km/h)")
                        if km > 400.0:
                            issues.append(f"j{ji}.l{li}.c{ci}: >400km single hop ({km:.1f}km)")
                if li > 0 and legs[li - 1].get("type") == "ride" and not leg.get("stayOnBoard"):
                    st = ((legs[li - 1].get("to") or {}).get("quay") or {}).get("stationName") or "?"
                    issues.append(f"j{ji}.l{li}: ride-to-ride with no walk leg and stayOnBoard=false at {st}")
                prev_arr = arr
            elif leg.get("type") == "walk":
                dur, kind = int(leg.get("durationS") or 0), str(leg.get("kind") or "")
                is_xfer = kind in ("transfer", "WALK_KIND_TRANSFER") or (0 < li < len(legs) - 1 and legs[li - 1].get("type") == "ride" and legs[li + 1].get("type") == "ride")
                if is_xfer:
                    rp, rn = legs[li - 1], legs[li + 1]
                    q1, q2 = (rp.get("to") or {}).get("quay") or {}, (rn.get("from") or {}).get("quay") or {}
                    gap, off_min, st = _tm(rn.get("from"), "dep") - _tm(rp.get("to"), "arr"), int(leg.get("officialMinS") or 0), q1.get("stationName") or "?"
                    same_plat = bool(q1.get("id") and q1.get("id") == q2.get("id") and q1.get("label"))
                    if dur == 0 and off_min == 0 and not same_plat:
                        issues.append(f"j{ji}.l{li}: 0s transfer at station-level/diff-quay without officialMinS at {st} ({q1.get('id')} -> {q2.get('id')})")
                    if gap <= 0:
                        issues.append(f"j{ji}.l{li}: transfer gap={gap}s <= 0 at {st}")
                if int(leg.get("arr") or 0):
                    prev_arr = int(leg["arr"])
    return issues


JOURNEYS = [
    ("Berlin Hbf -> München Hbf", (52.5251, 13.3694), (48.1402, 11.5583)),
    ("Hamburg Hbf -> Köln Hbf", (53.5530, 10.0067), (50.9432, 6.9587)),
    ("Hamburg Hbf -> Erfurt Hbf (Hannover hub)", (53.5530, 10.0067), (50.9726, 11.0384)),
    ("Frankfurt Hbf -> Stuttgart Hbf", (50.1071, 8.6638), (48.7840, 9.1816)),
    ("Wien Hbf -> Salzburg Hbf", (48.1851, 16.3765), (47.8130, 13.0459)),
    ("Innsbruck Hbf -> Graz Hbf", (47.2633, 11.4010), (47.0722, 15.4167)),
    ("Zürich HB -> Wien Hbf", (47.3779, 8.5402), (48.1851, 16.3765)),
    ("Zürich HB -> München Hbf", (47.3779, 8.5402), (48.1402, 11.5583)),
    ("Basel SBB -> Freiburg Hbf", (47.5474, 7.5896), (47.9977, 7.8414)),
    ("Konstanz -> Zürich HB", (47.6596, 9.1778), (47.3779, 8.5402)),
    ("Bavaria villages: Krün -> Bayrischzell", (47.5037, 11.2792), (47.6730, 12.0156)),
    ("Tyrol villages: Seefeld -> Mayrhofen", (47.3292, 11.1874), (47.1695, 11.8639)),
    ("Vienna tram: Schottentor -> Praterstern", (48.2143, 16.3618), (48.2186, 16.3922)),
    ("Berlin tram: Alexanderplatz -> Nordbahnhof", (52.5219, 13.4132), (52.5318, 13.3883)),
]
STATIONS = ["Berlin Hbf", "München Hbf", "Hamburg Hbf", "Köln Hbf", "Frankfurt (Main) Hbf", "Wien Hbf", "Salzburg Hbf", "Innsbruck Hbf", "Graz Hbf", "Zürich HB"]
ADDRESSES = ["Unter den Linden 1, Berlin", "Marienplatz 1, München", "Jungfernstieg 1, Hamburg", "Zeil 106, Frankfurt", "Königstraße 1, Stuttgart",
             "Stephansplatz 1, Wien", "Maria-Theresien-Straße 18, Innsbruck", "Getreidegasse 9, Salzburg", "Herrengasse 16, Graz", "Bahnhofstrasse 1, Zürich"]
CITIES_REV = [("Berlin Brandenburger Tor", 52.5163, 13.3777), ("München Marienplatz", 48.1372, 11.5755), ("Hamburg Rathaus", 53.5504, 9.9924),
              ("Wien Stephansplatz", 48.2082, 16.3738), ("Innsbruck Goldenes Dachl", 47.2686, 11.3933)]
CITY_WALKS = [("Berlin Hbf -> Reichstag", (52.5251, 13.3694), (52.5186, 13.3762)), ("München Hbf -> Marienplatz", (48.1402, 11.5583), (48.1372, 11.5755)),
              ("Hamburg Hbf -> Rathaus", (53.5530, 10.0067), (53.5504, 9.9924)), ("Wien Stephansplatz -> Karlsplatz", (48.2082, 16.3738), (48.1984, 16.3702)),
              ("Innsbruck Hbf -> Goldenes Dachl", (47.2633, 11.4010), (47.2686, 11.3933))]
VEH_BOXES = [("Berlin centre", {"southWest": {"lat": 52.50, "lon": 13.34}, "northEast": {"lat": 52.54, "lon": 13.43}}),
             ("Wien centre", {"southWest": {"lat": 48.18, "lon": 16.34}, "northEast": {"lat": 48.23, "lon": 16.40}})]
TILE_STATIONS = [("Berlin Hbf", 52.5251, 13.3694, "Berlin"), ("München Hbf", 48.1402, 11.5583, "München"), ("Wien Hbf", 48.1851, 16.3765, "Wien")]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", default="http://127.0.0.1:8201")
    ap.add_argument("--plan-date", default="2027-01-20T08:00:00+01:00")
    ap.add_argument("--out", required=True)
    args = ap.parse_args()
    url, plan_ts, checks = args.url.rstrip("/"), int(datetime.datetime.fromisoformat(args.plan_date).timestamp()), []

    def record(cat, name, ok, ms, detail, issues=None):
        issues = issues or []
        checks.append({"category": cat, "name": name, "ok": bool(ok and not issues), "ms": round(ms, 1), "detail": detail, "issues": issues})
        print(f"  [{'PASS' if (ok and not issues) else 'FAIL'}] {cat:11s} {name:43s} {ms:7.1f}ms  {detail}" + (f"  ISSUES={issues}" if issues else ""), flush=True)

    def ask(cat, name, method, body, check):
        t0 = time.perf_counter()
        resp, _ = same.call(url, method, body)
        ms = (time.perf_counter() - t0) * 1000
        if "error" in resp:
            record(cat, name, False, ms, f"error={resp['error']}", [str(resp["error"])])
            return resp
        detail, issues = check(resp)
        record(cat, name, True, ms, detail, issues)
        return resp

    def chk_meta(m):
        regs, issues = {r.get("id"): r for r in (m.get("regions") or [])}, []
        for r in ("ch", "de", "at"):
            if r not in regs:
                issues.append(f"missing region {r}")
            else:
                feats = set(regs[r].get("features") or [])
                issues += [f"region {r} missing feature '{f}' (has {sorted(feats)})" for f in ("walk", "platforms", "addresses", "search") if f not in feats]
        c = m.get("counts") or {}
        return f"regions={list(regs)} stations={c.get('stations')} trips={c.get('trips')} doors={c.get('doors')} tiles={len(m.get('tiles') or [])}", issues

    meta = ask("GetMeta", "regions & counts", "GetMeta", {}, chk_meta)

    for name, (a1, o1), (a2, o2) in JOURNEYS:
        def chk_plan(r):
            js, s = r.get("journeys") or [], "0 journeys"
            if js:
                j0, rides = js[0], [l for l in (js[0].get("legs") or []) if l.get("type") == "ride"]
                lines = [((x.get("line") or {}).get("name", "?") + ("*" if x.get("stayOnBoard") else "")) for x in rides]
                s = f"{len(js)}j, j0={round((int(j0.get('arr', 0)) - int(j0.get('dep', 0))) / 60.0)}m rides={lines} feeds={[x.get('feed') or 'ch' for x in rides]} plats={[((x.get('from') or {}).get('quay') or {}).get('label', '') for x in rides]}"
            return s, check_plan_sanity(r)
        ask("Plan", name, "Plan", {"from": {"pos": {"lat": a1, "lon": o1}}, "to": {"pos": {"lat": a2, "lon": o2}}, "time": plan_ts, "options": {}}, chk_plan)

    resolved, sample_trips = [], {}
    for q in STATIONS:
        exp = q.split()[0]
        def chk_st(r, q=q, exp=exp):
            res, issues = r.get("results") or [], []
            if not res:
                return "n=0 top=none", ["no results"]
            if exp.lower() not in f"{res[0].get('name', '')} {res[0].get('detail', '')}".lower():
                issues.append(f"top result '{res[0].get('name')}' [{res[0].get('detail', '')}] missing '{exp}'")
            st = next((x for x in res if x.get("kind") == "station"), res[0])
            resolved.append((q, st.get("id"), st.get("name")))
            return f"n={len(res)} top={res[0].get('name')} [{res[0].get('detail', '')}] ({res[0].get('id')})", issues
        ask("SearchStn", q, "Search", {"q": q, "limit": 5}, chk_st)

    for q in ADDRESSES:
        city = q.rsplit(", ", 1)[1]
        def chk_addr(r, city=city):
            res, issues = r.get("results") or [], []
            if not res:
                return "n=0 top=none", ["no results"]
            if city.lower() not in f"{res[0].get('name', '')} {res[0].get('detail', '')}".lower():
                issues.append(f"top-1 missing '{city}': got '{res[0].get('name')}' [{res[0].get('detail', '')}]")
            return f"n={len(res)} top={res[0].get('name')} [{res[0].get('detail', '')}]", issues
        ask("SearchAddr", q, "Search", {"q": q, "limit": 5}, chk_addr)

    for q, st_id, _ in resolved:
        def chk_dep(r, q=q):
            deps, issues = r.get("departures") or [], []
            if not deps:
                return "n=0", ["0 departures"]
            ts = [int(d.get("dep") or 0) for d in deps]
            if any(ts[i] > ts[i + 1] for i in range(len(ts) - 1)):
                issues.append("departures not sorted by time")
            qmap = {qq.get("id"): qq.get("label", "") for qq in (r.get("quays") or [])}
            for city, tag in (("Berlin Hbf", "de"), ("Wien Hbf", "at")):
                if q == city and tag not in sample_trips:
                    sample_trips[tag] = (deps[0].get("tripId"), deps[0].get("serviceDate"))
            return f"n={len(deps)} plats={sum(1 for d in deps if qmap.get(d.get('quayId')))}/{len(deps)}", issues
        ask("Departures", f"{q} ({st_id})", "Departures", {"station": st_id, "time": plan_ts, "limit": 20}, chk_dep)
        ask("Due", f"{q} ({st_id})", "Due", {"station": st_id, "t": plan_ts},
            lambda r: (f"n={len(r.get('departures') or r.get('due') or r.get('items') or [])}", [] if (r.get("departures") or r.get("due") or r.get("items")) else ["0 due items"]))

    for name, lat, lon in CITIES_REV:
        def chk_rev(r):
            lbl = r.get("name") or (r.get("place") or {}).get("name") or r.get("label") or ""
            det = r.get("detail") or (r.get("place") or {}).get("detail") or ""
            return f"{lbl} [{det}]", [] if lbl else [f"empty reverse label: {list(r.keys())}"]
        ask("Reverse", name, "Reverse", {"pos": {"lat": lat, "lon": lon}}, chk_rev)

    for name, (a1, o1), (a2, o2) in CITY_WALKS:
        def chk_walk(r):
            w = r.get("walk") or r
            dm, ds = int(w.get("distanceM") or 0), int(w.get("durationS") or 0)
            issues = ([f"bad walk dist={dm}m dur={ds}s"] if dm <= 0 or ds <= 0 else []) + (["approximate straight-line walk"] if w.get("approximate") else [])
            return f"{w.get('distanceM')}m / {w.get('durationS')}s approx={w.get('approximate', False)}", issues
        ask("PlanWalk", name, "PlanWalk", {"from": {"pos": {"lat": a1, "lon": o1}}, "to": {"pos": {"lat": a2, "lon": o2}}, "time": plan_ts, "options": {}}, chk_walk)

    for tag, (tid, sdate) in sample_trips.items():
        ask("GetTrip", f"{tag}: {tid}", "GetTrip", {"id": tid, "date": sdate, "t": plan_ts},
            lambda r: (f"calls={len(r.get('calls') or [])} path_pts={len(r.get('path') or [])}",
                       [f"fewer than 2 calls ({len(r.get('calls') or [])})"] if len(r.get("calls") or []) < 2 else ([] if r.get("path") else ["empty shape path"])))

    for name, bbox in VEH_BOXES:
        ask("Vehicles", name, "Vehicles", {"bbox": bbox, "t": plan_ts},
            lambda r: (f"n={len(r.get('vehicles') or [])}", [] if r.get("vehicles") else ["0 vehicles"]))

    tile = next((t for t in (meta.get("tiles") or []) if t.get("kind") == "platforms" or "platforms" in str(t.get("path") or t.get("url") or "")), None)
    tile_base = ((tile.get("path") or tile.get("url")).rstrip("/") if tile else None)
    tile_zoom, tile_fmt = (int(tile.get("zoom") or 12), str(tile.get("format") or "pf1")) if tile else (12, "pf1")
    for name, lat, lon, expect in TILE_STATIONS:
        t0, issues, detail = time.perf_counter(), [], ""
        if not tile_base:
            issues.append("GetMeta.tiles has no platforms path")
        else:
            x, y = latlon_to_tile(lat, lon, tile_zoom)
            path = tile_base.replace("{z}", str(tile_zoom)).replace("{x}", str(x)).replace("{y}", str(y)) if "{x}" in tile_base else f"{tile_base}/{tile_zoom}/{x}/{y}.{tile_fmt}"
            try:
                with urllib.request.urlopen(urllib.request.Request(path if path.startswith("http") else url + path, headers={"Accept-Encoding": "gzip"}), timeout=10) as r:
                    raw = gzip.decompress(r.read()) if r.headers.get("Content-Encoding") == "gzip" else r.read()
                detail = f"{tile_zoom}/{x}/{y}.{tile_fmt} bytes={len(raw)}"
                if len(raw) < 16:
                    issues.append(f"tile {tile_zoom}/{x}/{y}.{tile_fmt} too small ({len(raw)}B)")
                if expect.lower() not in raw.decode("utf-8", errors="ignore").lower():
                    issues.append(f"tile {tile_zoom}/{x}/{y}.{tile_fmt} missing '{expect}'")
            except Exception as e:
                issues.append(f"HTTP error: {e}")
        record("Tiles", name, not issues, (time.perf_counter() - t0) * 1000 if tile_base else 0.0, detail, issues)

    passed = sum(c["ok"] for c in checks)
    failed = len(checks) - passed
    with open(args.out, "w", encoding="utf-8") as f:
        json.dump({"url": url, "plan_date": args.plan_date, "total": len(checks), "passed": passed, "failed": failed, "checks": checks}, f, indent=2, ensure_ascii=False)
    print(f"\nSUMMARY: {passed}/{len(checks)} passed, {failed} failed -> {args.out}", flush=True)
    sys.exit(0 if failed == 0 else 1)


if __name__ == "__main__":
    main()
