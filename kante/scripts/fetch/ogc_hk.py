#!/usr/bin/env python3
"""Page through a state's OGC API Features house-coordinate service (Brandenburg, Saarland) and write a zip of HK-DE
semicolon-separated text for kante_link::register. Replaces OUT.zip only when >= 99% of numberMatched (>= 50,000) arrive.

    python3 -I scripts/fetch/ogc_hk.py bb OUT.zip [--user-agent UA] [--max-seconds 3600]
"""
import argparse, io, json, os, sys, time, urllib.parse, urllib.request, zipfile

SOURCES = {
    "bb": {"url": "https://ogc-api.geobasis-bb.de/datasets/gaz/collections/Hauskoordinaten/items",
           "params": {"f": "json", "landschluessel": "12", "crs": "http://www.opengis.net/def/crs/EPSG/0/25833"}, "limit": 10000, "code": "12", "name": "Brandenburg"},
    "sl": {"url": "https://geoportal.saarland.de/spatial-objects/416/collections/GDI_ALKIS_Gebaeude:Hauskoordinaten/items",
           "params": {"f": "json"}, "limit": 2500, "code": "10", "name": "Saarland"},
}
COLUMNS = "nba;oid;qua;landschl;land;regbezschl;regbez;kreisschl;kreis;gmdschl;gmd;ottschl;ott;strschl;str;hnr;adz;zone;ostwert;nordwert;postplz;postonm"
text = lambda v: "" if v is None else str(v).replace(";", ",").replace("\r", " ").replace("\n", " ").strip()


def row_bb(f, src):
    p, c = f.get("properties") or {}, (f.get("geometry") or {}).get("coordinates") or []
    if len(c) < 2 or str(p.get("landschluessel", "")) != src["code"]:
        return None
    return ["", text(p.get("id")), "", src["code"], src["name"], "", "", "", "", "", text(p.get("gemeindename")), "",
            text(p.get("ortsteilname")), "", text(p.get("strassenname")), text(p.get("hnr_adz") or p.get("hnr")), "", "33",
            "%.3f" % float(c[0]), "%.3f" % float(c[1]), text(p.get("post_plz")), ""]


def row_sl(f, src):
    p = f.get("properties") or {}
    if str(p.get("LAN", "")).zfill(2) != src["code"] or p.get("XCOORD") is None or p.get("YCOORD") is None:
        return None
    plz = text(p.get("PLZ"))
    return ["", text(p.get("OI")), text(p.get("QUA")), src["code"], src["name"], "", "", text(p.get("KRS")), "", text(p.get("GMD")),
            text(p.get("ONM")), text(p.get("OTT")), "", text(p.get("SSS")), text(p.get("STN")), text(p.get("HNR")), text(p.get("ADZ")),
            "32", "%.3f" % float(p["XCOORD"]), "%.3f" % float(p["YCOORD"]), plz.zfill(5) if plz.isdigit() else plz, text(p.get("ONM"))]


def get(url, ua, tries=4):
    for i in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": ua, "Accept": "application/geo+json, application/json"})
            with urllib.request.urlopen(req, timeout=180) as r:
                return json.load(r)
        except Exception as e:  # noqa: BLE001
            if i + 1 == tries:
                raise
            print(f"  retry after {e}", file=sys.stderr)
            time.sleep(10 * (i + 1))
    raise RuntimeError("no tries")


def main():
    a = argparse.ArgumentParser()
    a.add_argument("state", choices=sorted(SOURCES)); a.add_argument("out")
    a.add_argument("--user-agent", default="kante-prototype/0.1"); a.add_argument("--max-seconds", type=float, default=3600); a.add_argument("--pause", type=float, default=0.5)
    args = a.parse_args()
    src, to_row, start, rows, offset, matched = SOURCES[args.state], {"bb": row_bb, "sl": row_sl}[args.state], time.time(), [], 0, None
    while True:
        page = get(src["url"] + "?" + urllib.parse.urlencode(dict(src["params"], limit=src["limit"], offset=offset)), args.user_agent)
        matched = page.get("numberMatched") if matched is None else matched
        feats = page.get("features") or []
        for f in feats:
            if r := to_row(f, src):
                rows.append(";".join(r))
        offset += len(feats)
        if offset // src["limit"] % 10 == 0:
            print(f"  {args.state}: {offset} of {matched}", file=sys.stderr)
        if len(feats) < src["limit"]:
            break
        if time.time() - start > args.max_seconds:
            print(f"error: {args.state}: not done within {args.max_seconds:.0f} s ({offset} of {matched})", file=sys.stderr)
            return 1
        time.sleep(args.pause)
    if not matched or len(rows) < 0.99 * matched or len(rows) < 50000:
        print(f"error: {args.state}: {len(rows)} addresses of {matched} the service counts", file=sys.stderr)
        return 1
    part = args.out + ".part"
    with zipfile.ZipFile(part, "w", zipfile.ZIP_DEFLATED) as z, z.open(f"adressen-{args.state}.txt", "w") as f:
        w = io.TextIOWrapper(f, encoding="utf-8", newline="\n")
        w.write(COLUMNS + "\n")
        for r in rows:
            w.write(r + "\n")
        w.flush(); w.detach()
    os.replace(part, args.out)
    print(f"  {args.state}: {len(rows)} addresses ({matched} counted) in {time.time() - start:.0f} s")
    return 0


if __name__ == "__main__":
    sys.exit(main())
