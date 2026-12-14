#!/usr/bin/env python3
"""DACH ~66-request smoke & sanity suite for a live 3-country Kante engine.

Tests:
  - GetMeta (regions ch, de, at + platform tiles)
  - 13 DACH journeys (Plan): DE intercity, AT intercity, cross-border, Bavaria & Tyrol villages,
    Vienna & Berlin tram/urban rides
  - Search (10 station names + 10 addresses across DE, AT, CH)
  - Departures (10 stations) & Due (10 stations) across DE, AT, CH
  - Reverse (5 cities: Berlin, Munich, Hamburg, Vienna, Innsbruck)
  - PlanWalk (5 cities: Berlin, Munich, Hamburg, Vienna, Innsbruck)
  - GetTrip (German + Austrian trip from live Departures)
  - Vehicles (Berlin + Vienna bounding boxes)
  - Platform tiles (Berlin Hbf, München Hbf, Wien Hbf via GetMeta.tiles URL template)

Checks every answer for sanity: HTTP/gRPC OK, times in order, no 0s transfer, no impossible
>400 km/h long hop, platforms present where expected, station names with towns where expected.
"""

import argparse
import datetime
import gzip
import json
import math
import os
import sys
import time
import urllib.request

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "compare")))
import same  # noqa: E402


def haversine_km(lat1, lon1, lat2, lon2):
    r = 6371.0088
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp = p2 - p1
    dl = math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(min(1.0, math.sqrt(a)))


def latlon_to_tile(lat, lon, z=12):
    n = 1 << z
    x = int((lon + 180.0) / 360.0 * n)
    lat_rad = math.radians(lat)
    y = int((1.0 - math.asinh(math.tan(lat_rad)) / math.pi) / 2.0 * n)
    return x, y


def _call_pos(call):
    q = (call or {}).get("quay") or {}
    p = q.get("pos") or {}
    if "lat" in p and "lon" in p:
        return p["lat"], p["lon"]
    return None


def _call_time(call, key):
    if not isinstance(call, dict):
        return 0
    return int(call.get(key) or call.get("aimed" + key.capitalize()) or 0)


def _is_ride(leg):
    return leg.get("type") == "ride"


def _is_walk(leg):
    return leg.get("type") == "walk"


def check_plan_sanity(resp):
    issues = []
    journeys = resp.get("journeys") or []
    if not journeys:
        return ["no journeys returned"]

    for ji, j in enumerate(journeys[:5]):
        j_dep = int(j.get("dep") or 0)
        j_arr = int(j.get("arr") or 0)
        if j_dep <= 0 or j_arr < j_dep:
            issues.append(f"j{ji}: bad journey bounds dep={j_dep} arr={j_arr}")
        legs = j.get("legs") or []
        prev_arr = 0
        for li, leg in enumerate(legs):
            if _is_ride(leg):
                f_call = leg.get("from") or {}
                t_call = leg.get("to") or {}
                dep = _call_time(f_call, "dep")
                arr = _call_time(t_call, "arr")
                if dep <= 0 or arr < dep:
                    issues.append(f"j{ji}.l{li}: ride dep={dep} > arr={arr}")
                if prev_arr and dep < prev_arr:
                    issues.append(f"j{ji}.l{li}: ride starts before previous leg ended ({dep} < {prev_arr})")
                calls = [f_call] + (leg.get("intermediate") or []) + [t_call]
                for ci in range(len(calls) - 1):
                    c1, c2 = calls[ci], calls[ci + 1]
                    t1 = _call_time(c1, "dep") or _call_time(c1, "arr")
                    t2 = _call_time(c2, "arr") or _call_time(c2, "dep")
                    if t1 and t2 and t2 < t1:
                        issues.append(f"j{ji}.l{li}.c{ci}: call time reversed {t1} > {t2}")
                    p1, p2 = _call_pos(c1), _call_pos(c2)
                    if p1 and p2:
                        km = haversine_km(p1[0], p1[1], p2[0], p2[1])
                        dt_s = max(1, (t2 - t1)) if (t1 and t2) else 60
                        kmh = km / (dt_s / 3600.0)
                        if km > 20.0 and kmh > 400.0:
                            issues.append(f"j{ji}.l{li}.c{ci}: impossible hop {km:.1f}km in {dt_s}s ({kmh:.0f}km/h)")
                        if km > 400.0:
                            issues.append(f"j{ji}.l{li}.c{ci}: >400km single hop ({km:.1f}km)")
                if li > 0 and _is_ride(legs[li - 1]) and not leg.get("stayOnBoard"):
                    st = ((legs[li - 1].get("to") or {}).get("quay") or {}).get("stationName") or "?"
                    issues.append(f"j{ji}.l{li}: ride-to-ride with no walk leg and stayOnBoard=false at {st}")
                prev_arr = arr
            elif _is_walk(leg):
                dur = int(leg.get("durationS") or 0)
                kind = str(leg.get("kind") or "")
                is_transfer = (kind in ("transfer", "WALK_KIND_TRANSFER")) or (
                    li > 0 and li + 1 < len(legs) and _is_ride(legs[li - 1]) and _is_ride(legs[li + 1])
                )
                if is_transfer:
                    r_prev = legs[li - 1]
                    r_next = legs[li + 1]
                    q1 = (r_prev.get("to") or {}).get("quay") or {}
                    q2 = (r_next.get("from") or {}).get("quay") or {}
                    gap = _call_time(r_next.get("from"), "dep") - _call_time(r_prev.get("to"), "arr")
                    off_min = int(leg.get("officialMinS") or 0)
                    st = q1.get("stationName") or "?"
                    same_named_plat = bool(q1.get("id") and q1.get("id") == q2.get("id") and q1.get("label"))
                    if dur == 0 and off_min == 0 and not same_named_plat:
                        issues.append(f"j{ji}.l{li}: 0s transfer at station-level/diff-quay without officialMinS at {st} ({q1.get('id')} -> {q2.get('id')})")
                    if gap <= 0:
                        issues.append(f"j{ji}.l{li}: transfer gap={gap}s <= 0 at {st}")
                w_arr = int(leg.get("arr") or 0)
                if w_arr:
                    prev_arr = w_arr
    return issues


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", default="http://127.0.0.1:8201")
    ap.add_argument("--plan-date", default="2027-01-20T08:00:00+01:00")
    ap.add_argument("--out", required=True)
    args = ap.parse_args()

    url = args.url.rstrip("/")
    plan_ts = int(datetime.datetime.fromisoformat(args.plan_date).timestamp())
    checks = []

    def record(cat, name, ok, ms, detail, issues=None):
        checks.append({
            "category": cat,
            "name": name,
            "ok": bool(ok and not issues),
            "ms": round(ms, 1),
            "detail": detail,
            "issues": issues or [],
        })
        tag = "PASS" if (ok and not issues) else "FAIL"
        print(f"  [{tag}] {cat:11s} {name:43s} {ms:7.1f}ms  {detail}" + (f"  ISSUES={issues}" if issues else ""), flush=True)

    # 1. GetMeta
    t0 = time.perf_counter()
    meta, _ = same.call(url, "GetMeta", {})
    ms = (time.perf_counter() - t0) * 1000
    regs_by_id = {r.get("id"): r for r in (meta.get("regions") or [])}
    reg_ids = list(regs_by_id.keys())
    issues = []
    if "error" in meta:
        issues.append(str(meta["error"]))
    for req_r in ("ch", "de", "at"):
        if req_r not in regs_by_id:
            issues.append(f"missing region {req_r}")
        else:
            feats = set(regs_by_id[req_r].get("features") or [])
            for req_f in ("walk", "platforms", "addresses", "search"):
                if req_f not in feats:
                    issues.append(f"region {req_r} missing feature '{req_f}' (has {sorted(feats)})")
    c = meta.get("counts") or {}
    record("GetMeta", "regions & counts", "error" not in meta, ms,
           f"regions={reg_ids} stations={c.get('stations')} trips={c.get('trips')} doors={c.get('doors')} tiles={len(meta.get('tiles') or [])}",
           issues)

    # 2. Journeys (14 DACH journeys)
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
    for name, (lat1, lon1), (lat2, lon2) in JOURNEYS:
        t0 = time.perf_counter()
        resp, _ = same.call(url, "Plan", {
            "from": {"pos": {"lat": lat1, "lon": lon1}},
            "to": {"pos": {"lat": lat2, "lon": lon2}},
            "time": plan_ts,
            "options": {},
        })
        ms = (time.perf_counter() - t0) * 1000
        if "error" in resp:
            record("Plan", name, False, ms, f"error={resp['error']}", [str(resp["error"])])
            continue
        issues = check_plan_sanity(resp)
        js = resp.get("journeys") or []
        summary = "0 journeys"
        if js:
            j0 = js[0]
            rides = [l for l in (j0.get("legs") or []) if _is_ride(l)]
            lines = [((r.get("line") or {}).get("name", "?") + ("*" if r.get("stayOnBoard") else "")) for r in rides]
            dur_m = round((int(j0.get("arr", 0)) - int(j0.get("dep", 0))) / 60.0)
            plats = [((r.get("from") or {}).get("quay") or {}).get("label", "") for r in rides]
            feeds = [r.get("feed") or "ch" for r in rides]
            summary = f"{len(js)}j, j0={dur_m}m rides={lines} feeds={feeds} plats={plats}"
        record("Plan", name, True, ms, summary, issues)

    # 3. Search: 10 station names
    STATION_QUERIES = [
        ("Berlin Hbf", "Berlin"),
        ("München Hbf", "München"),
        ("Hamburg Hbf", "Hamburg"),
        ("Köln Hbf", "Köln"),
        ("Frankfurt (Main) Hbf", "Frankfurt"),
        ("Wien Hbf", "Wien"),
        ("Salzburg Hbf", "Salzburg"),
        ("Innsbruck Hbf", "Innsbruck"),
        ("Graz Hbf", "Graz"),
        ("Zürich HB", "Zürich"),
    ]
    resolved_stations = []
    for q, expect_sub in STATION_QUERIES:
        t0 = time.perf_counter()
        resp, _ = same.call(url, "Search", {"q": q, "limit": 5})
        ms = (time.perf_counter() - t0) * 1000
        res = resp.get("results") or []
        issues = []
        if "error" in resp:
            issues.append(str(resp["error"]))
        elif not res:
            issues.append("no results")
        else:
            top = res[0]
            nm = top.get("name") or ""
            det = top.get("detail") or ""
            if expect_sub.lower() not in (nm + " " + det).lower():
                issues.append(f"top result '{nm}' [{det}] missing '{expect_sub}'")
            st_res = next((r for r in res if r.get("kind") == "station"), res[0])
            resolved_stations.append((q, st_res.get("id"), st_res.get("name")))
        top_str = f"{res[0].get('name')} [{res[0].get('detail', '')}] ({res[0].get('id')})" if res else "none"
        record("SearchStn", q, "error" not in resp, ms, f"n={len(res)} top={top_str}", issues)

    # 4. Search: 10 addresses across DE, AT, CH
    ADDRESS_QUERIES = [
        ("Unter den Linden 1, Berlin", "Berlin"),
        ("Marienplatz 1, München", "München"),
        ("Jungfernstieg 1, Hamburg", "Hamburg"),
        ("Zeil 106, Frankfurt", "Frankfurt"),
        ("Königstraße 1, Stuttgart", "Stuttgart"),
        ("Stephansplatz 1, Wien", "Wien"),
        ("Maria-Theresien-Straße 18, Innsbruck", "Innsbruck"),
        ("Getreidegasse 9, Salzburg", "Salzburg"),
        ("Herrengasse 16, Graz", "Graz"),
        ("Bahnhofstrasse 1, Zürich", "Zürich"),
    ]
    for q, expect_city in ADDRESS_QUERIES:
        t0 = time.perf_counter()
        resp, _ = same.call(url, "Search", {"q": q, "limit": 5})
        ms = (time.perf_counter() - t0) * 1000
        res = resp.get("results") or []
        issues = []
        if "error" in resp:
            issues.append(str(resp["error"]))
        elif not res:
            issues.append("no results")
        else:
            top = res[0]
            top_txt = f"{top.get('name', '')} {top.get('detail', '')}"
            if expect_city.lower() not in top_txt.lower():
                issues.append(f"top-1 missing '{expect_city}': got '{top.get('name')}' [{top.get('detail', '')}]")
        top_str = f"{res[0].get('name')} [{res[0].get('detail', '')}]" if res else "none"
        record("SearchAddr", q, "error" not in resp, ms, f"n={len(res)} top={top_str}", issues)

    # 5. Departures & Due at the 10 resolved stations
    sample_trips = {}
    for q, st_id, st_name in resolved_stations:
        t0 = time.perf_counter()
        resp, _ = same.call(url, "Departures", {"station": st_id, "time": plan_ts, "limit": 20})
        ms = (time.perf_counter() - t0) * 1000
        deps = resp.get("departures") or []
        issues = []
        if "error" in resp:
            issues.append(str(resp["error"]))
        elif not deps:
            issues.append("0 departures")
        else:
            times = [int(d.get("dep") or 0) for d in deps]
            if any(times[i] > times[i + 1] for i in range(len(times) - 1)):
                issues.append("departures not sorted by time")
            quays_by_id = {qq.get("id"): qq.get("label", "") for qq in (resp.get("quays") or [])}
            with_plat = sum(1 for d in deps if quays_by_id.get(d.get("quayId")))
            if q == "Berlin Hbf" and "de" not in sample_trips:
                sample_trips["de"] = (deps[0].get("tripId"), deps[0].get("serviceDate"))
            if q == "Wien Hbf" and "at" not in sample_trips:
                sample_trips["at"] = (deps[0].get("tripId"), deps[0].get("serviceDate"))
            detail_d = f"n={len(deps)} plats={with_plat}/{len(deps)}"
        if not deps:
            detail_d = "n=0"
        record("Departures", f"{q} ({st_id})", "error" not in resp, ms, detail_d, issues)

        t0 = time.perf_counter()
        resp, _ = same.call(url, "Due", {"station": st_id, "t": plan_ts})
        ms = (time.perf_counter() - t0) * 1000
        dues = resp.get("departures") or resp.get("due") or resp.get("items") or []
        issues = []
        if "error" in resp:
            issues.append(str(resp["error"]))
        elif not dues:
            issues.append("0 due items")
        record("Due", f"{q} ({st_id})", "error" not in resp, ms, f"n={len(dues)}", issues)

    # 6. Reverse (5 cities)
    CITIES_REV = [
        ("Berlin Brandenburger Tor", 52.5163, 13.3777),
        ("München Marienplatz", 48.1372, 11.5755),
        ("Hamburg Rathaus", 53.5504, 9.9924),
        ("Wien Stephansplatz", 48.2082, 16.3738),
        ("Innsbruck Goldenes Dachl", 47.2686, 11.3933),
    ]
    for name, lat, lon in CITIES_REV:
        t0 = time.perf_counter()
        resp, _ = same.call(url, "Reverse", {"pos": {"lat": lat, "lon": lon}})
        ms = (time.perf_counter() - t0) * 1000
        issues = []
        if "error" in resp:
            issues.append(str(resp["error"]))
        else:
            lbl = resp.get("name") or (resp.get("place") or {}).get("name") or resp.get("label") or ""
            det = resp.get("detail") or (resp.get("place") or {}).get("detail") or ""
            if not lbl:
                issues.append(f"empty reverse label: {list(resp.keys())}")
        lbl = resp.get("name") or (resp.get("place") or {}).get("name") or resp.get("label") or ""
        det = resp.get("detail") or (resp.get("place") or {}).get("detail") or ""
        record("Reverse", name, "error" not in resp, ms, f"{lbl} [{det}]", issues)

    # 7. PlanWalk (5 cities)
    CITY_WALKS = [
        ("Berlin Hbf -> Reichstag", (52.5251, 13.3694), (52.5186, 13.3762)),
        ("München Hbf -> Marienplatz", (48.1402, 11.5583), (48.1372, 11.5755)),
        ("Hamburg Hbf -> Rathaus", (53.5530, 10.0067), (53.5504, 9.9924)),
        ("Wien Stephansplatz -> Karlsplatz", (48.2082, 16.3738), (48.1984, 16.3702)),
        ("Innsbruck Hbf -> Goldenes Dachl", (47.2633, 11.4010), (47.2686, 11.3933)),
    ]
    for name, (lat1, lon1), (lat2, lon2) in CITY_WALKS:
        t0 = time.perf_counter()
        resp, _ = same.call(url, "PlanWalk", {
            "from": {"pos": {"lat": lat1, "lon": lon1}},
            "to": {"pos": {"lat": lat2, "lon": lon2}},
            "time": plan_ts,
            "options": {},
        })
        ms = (time.perf_counter() - t0) * 1000
        issues = []
        if "error" in resp:
            issues.append(str(resp["error"]))
        else:
            w = resp.get("walk") or resp
            dm = int(w.get("distanceM") or 0)
            ds = int(w.get("durationS") or 0)
            if dm <= 0 or ds <= 0:
                issues.append(f"bad walk dist={dm}m dur={ds}s")
            if w.get("approximate"):
                issues.append("approximate straight-line walk")
        w = resp.get("walk") or resp
        record("PlanWalk", name, "error" not in resp, ms, f"{w.get('distanceM')}m / {w.get('durationS')}s approx={w.get('approximate', False)}", issues)

    # 8. GetTrip (DE + AT)
    for tag, (tid, sdate) in sample_trips.items():
        t0 = time.perf_counter()
        resp, _ = same.call(url, "GetTrip", {"id": tid, "date": sdate, "t": plan_ts})
        ms = (time.perf_counter() - t0) * 1000
        calls = resp.get("calls") or []
        issues = []
        if "error" in resp:
            issues.append(str(resp["error"]))
        elif len(calls) < 2:
            issues.append(f"fewer than 2 calls ({len(calls)})")
        else:
            if not resp.get("path"):
                issues.append("empty shape path")
        record("GetTrip", f"{tag}: {tid}", "error" not in resp, ms, f"calls={len(calls)} path_pts={len(resp.get('path') or [])}", issues)

    # 9. Vehicles (Berlin + Vienna boxes)
    VEH_BOXES = [
        ("Berlin centre", {"southWest": {"lat": 52.50, "lon": 13.34}, "northEast": {"lat": 52.54, "lon": 13.43}}),
        ("Wien centre", {"southWest": {"lat": 48.18, "lon": 16.34}, "northEast": {"lat": 48.23, "lon": 16.40}}),
    ]
    for name, bbox in VEH_BOXES:
        t0 = time.perf_counter()
        resp, _ = same.call(url, "Vehicles", {"bbox": bbox, "t": plan_ts})
        ms = (time.perf_counter() - t0) * 1000
        vehs = resp.get("vehicles") or []
        issues = []
        if "error" in resp:
            issues.append(str(resp["error"]))
        elif not vehs:
            issues.append("0 vehicles")
        record("Vehicles", name, "error" not in resp, ms, f"n={len(vehs)}", issues)

    # 10. Platform tiles (Berlin Hbf, München Hbf, Wien Hbf)
    tile_base = None
    tile_zoom = 12
    tile_fmt = "pf1"
    for t in (meta.get("tiles") or []):
        if t.get("kind") == "platforms" or "platforms" in str(t.get("path") or t.get("url") or ""):
            tile_base = (t.get("path") or t.get("url")).rstrip("/")
            tile_zoom = int(t.get("zoom") or 12)
            tile_fmt = str(t.get("format") or "pf1")
            break
    TILE_STATIONS = [
        ("Berlin Hbf", 52.5251, 13.3694, "Berlin"),
        ("München Hbf", 48.1402, 11.5583, "München"),
        ("Wien Hbf", 48.1851, 16.3765, "Wien"),
    ]
    for name, lat, lon, expect in TILE_STATIONS:
        t0 = time.perf_counter()
        issues = []
        detail = ""
        if not tile_base:
            issues.append("GetMeta.tiles has no platforms path")
            ms = 0.0
        else:
            x, y = latlon_to_tile(lat, lon, tile_zoom)
            if "{x}" in tile_base:
                path = tile_base.replace("{z}", str(tile_zoom)).replace("{x}", str(x)).replace("{y}", str(y))
            else:
                path = f"{tile_base}/{tile_zoom}/{x}/{y}.{tile_fmt}"
            full_u = path if path.startswith("http") else (url + path)
            try:
                req = urllib.request.Request(full_u, headers={"Accept-Encoding": "gzip"})
                with urllib.request.urlopen(req, timeout=10) as r:
                    raw = r.read()
                    if r.headers.get("Content-Encoding") == "gzip":
                        raw = gzip.decompress(raw)
                ms = (time.perf_counter() - t0) * 1000
                text = raw.decode("utf-8", errors="ignore")
                detail = f"{tile_zoom}/{x}/{y}.{tile_fmt} bytes={len(raw)}"
                if len(raw) < 16:
                    issues.append(f"tile {tile_zoom}/{x}/{y}.{tile_fmt} too small ({len(raw)}B)")
                if expect.lower() not in text.lower():
                    issues.append(f"tile {tile_zoom}/{x}/{y}.{tile_fmt} missing '{expect}'")
            except Exception as e:
                ms = (time.perf_counter() - t0) * 1000
                issues.append(f"HTTP error: {e}")
        record("Tiles", name, not issues, ms, detail, issues)

    passed = sum(1 for c in checks if c["ok"])
    failed = sum(1 for c in checks if not c["ok"])
    out_obj = {
        "url": url,
        "plan_date": args.plan_date,
        "total": len(checks),
        "passed": passed,
        "failed": failed,
        "checks": checks,
    }
    with open(args.out, "w", encoding="utf-8") as f:
        json.dump(out_obj, f, indent=2, ensure_ascii=False)
    print(f"\nSUMMARY: {passed}/{len(checks)} passed, {failed} failed -> {args.out}", flush=True)
    sys.exit(0 if failed == 0 else 1)


if __name__ == "__main__":
    main()
