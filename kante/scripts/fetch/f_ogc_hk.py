#!/usr/bin/env python3
"""A state's house coordinates from its OGC API Features service, written as the HK-DE text kante_link::register_de
reads (a zip with one `;`-separated file): for the states that publish them only as a service (Brandenburg, Saarland).

    python3 -I scripts/fetch/f_ogc_hk.py bb OUT.zip [--user-agent UA] [--max-seconds 3600]

Pages through the collection with `limit`/`offset`, politely (one request at a time, a pause between pages, a few
tries a page), and writes OUT.zip only when the pages hold at least 99 % of the addresses the service counts; anything
else leaves OUT.zip as it was and exits 1. Downloads are untrusted data: only the fields below are read, as text.
"""

import argparse
import io
import json
import os
import sys
import time
import urllib.parse
import urllib.request
import zipfile

# per state: the items URL, page size, the HK-DE fields from a feature, and the state's code
SOURCES = {
    # Brandenburg's gazetteer (with Berlin's addresses, left out by the state key); EPSG:25833 asked for
    "bb": {
        "url": "https://ogc-api.geobasis-bb.de/datasets/gaz/collections/Hauskoordinaten/items",
        "params": {"f": "json", "landschluessel": "12", "crs": "http://www.opengis.net/def/crs/EPSG/0/25833"},
        "limit": 10000,
        "code": "12",
        "name": "Brandenburg",
    },
    # Saarland's ALKIS buildings service: the coordinates are in the properties (UTM 32, the zone before the easting)
    "sl": {
        "url": "https://geoportal.saarland.de/spatial-objects/416/collections/GDI_ALKIS_Gebaeude:Hauskoordinaten/items",
        "params": {"f": "json"},
        "limit": 2500,
        "code": "10",
        "name": "Saarland",
    },
}

COLUMNS = "nba;oid;qua;landschl;land;regbezschl;regbez;kreisschl;kreis;gmdschl;gmd;ottschl;ott;strschl;str;hnr;adz;zone;ostwert;nordwert;postplz;postonm"


def text(v):
    return "" if v is None else str(v).replace(";", ",").replace("\r", " ").replace("\n", " ").strip()


def row_bb(f, src):
    p = f.get("properties") or {}
    c = ((f.get("geometry") or {}).get("coordinates")) or []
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


ROWS = {"bb": row_bb, "sl": row_sl}


def get(url, ua, tries=4):
    for i in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": ua, "Accept": "application/geo+json, application/json"})
            with urllib.request.urlopen(req, timeout=180) as r:
                return json.load(r)
        except Exception as e:  # noqa: BLE001 (a page that fails is tried again, then the whole fetch fails)
            if i + 1 == tries:
                raise
            print(f"  retry after {e}", file=sys.stderr)
            time.sleep(10 * (i + 1))
    raise RuntimeError("no tries")


def main():
    a = argparse.ArgumentParser()
    a.add_argument("state", choices=sorted(SOURCES))
    a.add_argument("out")
    a.add_argument("--user-agent", default="kante-prototype/0.1")
    a.add_argument("--max-seconds", type=float, default=3600)
    a.add_argument("--pause", type=float, default=0.5)
    args = a.parse_args()
    src, to_row = SOURCES[args.state], ROWS[args.state]
    start = time.time()
    rows, offset, matched = [], 0, None
    while True:
        q = dict(src["params"], limit=src["limit"], offset=offset)
        page = get(src["url"] + "?" + urllib.parse.urlencode(q), args.user_agent)
        if matched is None:
            matched = page.get("numberMatched")
        feats = page.get("features") or []
        for f in feats:
            r = to_row(f, src)
            if r:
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
    with zipfile.ZipFile(part, "w", zipfile.ZIP_DEFLATED) as z:
        with z.open(f"adressen-{args.state}.txt", "w") as f:
            w = io.TextIOWrapper(f, encoding="utf-8", newline="\n")
            w.write(COLUMNS + "\n")
            for r in rows:
                w.write(r + "\n")
            w.flush()
            w.detach()
    os.replace(part, args.out)
    print(f"  {args.state}: {len(rows)} addresses ({matched} counted) in {time.time() - start:.0f} s")
    return 0


if __name__ == "__main__":
    sys.exit(main())
