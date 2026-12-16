#!/usr/bin/env python3
"""Fetch state address registers from unpaged INSPIRE AD 4.0 WFS (ni) or OGC API Features (bb, sl) into a zip for kante_link::register.

    python3 -I scripts/fetch/inspire_ad_wfs.py ni|bb|sl OUT.zip [--user-agent UA] [--max-seconds 10800]

ni: splits addresses into square tiles (skipping empty, quartering > --split-above), street names by localId digit
prefix (using a NOT-digit filter only when digit counts fall short of the parent count), and admin units at once.
Gzipped parts live in OUT.zip.parts/ (expiring after 7 days) so interrupted runs resume; OUT.zip is replaced only
when inline + xlink:href record counts match WFS numberMatched for all three feature types.
bb/sl: pages OGC API Features into HK-DE semicolon-separated text; replaces OUT.zip when >= 99% of numberMatched (>= 50,000) arrive.
"""
import argparse, collections, gzip, json, os, re, shutil, sys, time, urllib.parse, urllib.request, zipfile

WFS = {"ni": {"url": "https://www.inspire.niedersachsen.de/doorman/noauth/alkis-dls-ad", "crs": "urn:ogc:def:crs:EPSG::25832", "area": (330000, 5680000, 690000, 5990000)}}
OGC = {
    "bb": {"url": "https://ogc-api.geobasis-bb.de/datasets/gaz/collections/Hauskoordinaten/items",
           "params": {"f": "json", "landschluessel": "12", "crs": "http://www.opengis.net/def/crs/EPSG/0/25833"}, "limit": 10000, "code": "12", "name": "Brandenburg"},
    "sl": {"url": "https://geoportal.saarland.de/spatial-objects/416/collections/GDI_ALKIS_Gebaeude:Hauskoordinaten/items",
           "params": {"f": "json"}, "limit": 2500, "code": "10", "name": "Saarland"},
}
PIECES = {"admin": "ad:AdminUnitName", "streets": "ad:ThoroughfareName", "addresses": "ad:Address"}
TYPES, DIGITS, WEEK = tuple(PIECES.values()), "0123456789", 7 * 86400
FILTER = '<fes:Filter xmlns:fes="http://www.opengis.net/fes/2.0" xmlns:ad="http://inspire.ec.europa.eu/schemas/ad/4.0" xmlns:base="http://inspire.ec.europa.eu/schemas/base/3.3">{}</fes:Filter>'
COLUMNS = "nba;oid;qua;landschl;land;regbezschl;regbez;kreisschl;kreis;gmdschl;gmd;ottschl;ott;strschl;str;hnr;adz;zone;ostwert;nordwert;postplz;postonm"
text = lambda v: "" if v is None else str(v).replace(";", ",").replace("\r", " ").replace("\n", " ").strip()
like = lambda p: f'<fes:PropertyIsLike wildCard="*" singleChar="." escapeChar="!"><fes:ValueReference>ad:inspireId/base:Identifier/base:localId</fes:ValueReference><fes:Literal>{p}*</fes:Literal></fes:PropertyIsLike>'


def http_retry(url, headers, timeout=180, tries=4, retry_pause=10, pause=0.0, state=None, check=None):
    for i in range(tries):
        if state is not None: time.sleep(max(0.0, state[0] + pause - time.time()))
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=timeout) as r: body = r.read()
            if state is not None: state[0] = time.time()
            if check: check(body)
            return body
        except Exception as e:  # noqa: BLE001 (retry, then fail so callers keep existing output / resume next run)
            if state is not None: state[0] = time.time()
            if i + 1 == tries: raise
            print(f"  retry after {e}", file=sys.stderr); time.sleep(retry_pause * (i + 1))
    raise RuntimeError("no tries")


def atomic_zip(out, items):
    part = out + ".part"
    with zipfile.ZipFile(part, "w", zipfile.ZIP_DEFLATED) as z:
        for name, data in items: z.writestr(name, data)
    os.replace(part, out)


def id_filter(base, p, rest=False):
    terms = ([like(base + p)] if p else []) + (["<fes:Not><fes:Or>" + "".join(like(base + p + d) for d in DIGITS) + "</fes:Or></fes:Not>"] if rest else [])
    return {} if not terms else {"FILTER": FILTER.format(terms[0] if len(terms) == 1 else "<fes:And>" + "".join(terms) + "</fes:And>")}


def fetch_wfs(args, src):
    area = tuple(int(v) for v in args.area.split(",")) if args.area else src["area"]
    url, last, start, pdir = args.url or src["url"], [0.0], time.time(), args.out + ".parts"
    stamp = os.path.join(pdir, "started")
    if os.path.exists(stamp) and time.time() - os.path.getmtime(stamp) > WEEK:
        print(f"  {pdir}: older than a week, fetched again", file=sys.stderr); shutil.rmtree(pdir)
    os.makedirs(pdir, exist_ok=True)
    if not os.path.exists(stamp): open(stamp, "w").close()
    ppath, have = (lambda n: os.path.join(pdir, n + ".gml.gz")), (lambda n: os.path.exists(os.path.join(pdir, n + ".gml.gz")))
    def put(n, b):
        tmp = ppath(n) + ".tmp"
        with gzip.open(tmp, "wb", compresslevel=6) as f: f.write(b)
        os.replace(tmp, ppath(n))
    def get(**params):
        q = urllib.parse.urlencode({"SERVICE": "WFS", "VERSION": "2.0.0", "REQUEST": "GetFeature", **params})
        def chk(b):
            if b"ExceptionReport" in b[:2000]: raise RuntimeError(b[:300].decode("utf-8", "replace"))
        return http_retry(f"{url}?{q}", {"User-Agent": args.user_agent}, 900, 4, args.retry_pause, args.pause, last, chk)
    def hits(typename, **params):
        body = get(TYPENAMES=typename, RESULTTYPE="hits", **params)
        if not (m := re.search(rb'numberMatched="(\d+)"', body)): raise RuntimeError(f"{typename}: no count in {body[:200]!r}")
        return int(m.group(1))
    def in_time():
        if time.time() - start <= args.max_seconds: return True
        print(f"error: {args.state}: not done within {args.max_seconds:.0f} s; the pieces are kept for the next run", file=sys.stderr); return False

    if not have("admin"): put("admin", get(TYPENAMES="ad:AdminUnitName"))
    street, base, todo = "ad:ThoroughfareName", "ThoroughfareName_", [("", None)]
    while todo:
        p, n = todo.pop(0); name = f"streets-{p or 'all'}"
        if have(name) or have(f"empty-{name}"): continue
        if not in_time(): return 1
        n = hits(street, **id_filter(base, p)) if n is None else n
        if n == 0: put(f"empty-{name}", b"")
        elif n > args.split_above and len(p) < 30:
            digits = [(p + d, hits(street, **id_filter(base, p + d))) for d in DIGITS]; todo[:0] = digits
            if (rest := n - sum(c for _, c in digits)) and not have(f"{name}-rest"):
                print(f"  {args.state}: {rest} street names go on with no digit after {base}{p}", file=sys.stderr, flush=True)
                put(f"{name}-rest", get(TYPENAMES=street, **id_filter(base, p, True)))
        else: put(name, get(TYPENAMES=street, **id_filter(base, p)))
    x0, y0, x1, y1 = area
    todo, fetched = [(x, y, args.tile_m) for x in range(x0, x1, args.tile_m) for y in range(y0, y1, args.tile_m)], 0
    while todo:
        x, y, s = todo.pop(0); name = f"addresses-{x}-{y}-{s}"
        if have(name) or have(f"empty-{x}-{y}-{s}"): continue
        if not in_time(): return 1
        bbox = f"{x},{y},{x + s},{y + s},{src['crs']}"
        n = hits("ad:Address", BBOX=bbox)
        if n == 0: put(f"empty-{x}-{y}-{s}", b"")
        elif n > args.split_above and s > 500: h = s // 2; todo[:0] = [(x, y, h), (x + h, y, h), (x, y + h, h), (x + h, y + h, h)]
        else:
            put(name, get(TYPENAMES="ad:Address", BBOX=bbox)); fetched += n
            print(f"  {args.state}: tile {x},{y} ({s} m): {n} addresses ({fetched} this run, {time.time() - start:.0f} s)", file=sys.stderr, flush=True)
    # Verify distinct inline + xlink:href records match WFS numberMatched per type
    counted, records = {t: hits(t) for t in TYPES}, {t: {} for t in TYPES}
    parts = sorted(n[:-7] for n in os.listdir(pdir) if n.endswith(".gml.gz") and not n.startswith("empty-"))
    def read(n):
        with gzip.open(ppath(n), "rb") as f: return f.read()
    for p in parts:
        t, body = PIECES[p.split("-")[0]], read(p)
        here = collections.Counter(re.findall(rb"<(?:[\w.-]+:)?" + t.split(":")[1].encode() + rb'\s[^>]*?gml:id="([^"]+)"', body))
        here.update(re.split(rb"[/#]", h)[-1] for h in re.findall(rb'<(?:[\w.-]+:)?member\s+xlink:href="([^"]+)"\s*/>', body))
        for i, k in here.items(): records[t][i] = max(records[t].get(i, 0), k)
    seen = {t: sum(r.values()) for t, r in records.items()}
    if short := [f"{t} {seen[t]} of {counted[t]}" for t in TYPES if seen[t] != counted[t]]:
        print(f"error: {args.state}: the pieces hold {', '.join(short)}; kept for the next run", file=sys.stderr); return 1
    atomic_zip(args.out, ((p + ".gml", read(p)) for p in parts)); shutil.rmtree(pdir)
    print(f"  {args.state}: " + ", ".join(f"{len(records[t])} {t} ({seen[t]} records)" for t in TYPES) + f" in {time.time() - start:.0f} s")
    return 0


def ogc_row(state, f, src):
    p = f.get("properties") or {}
    if state == "bb":
        c = (f.get("geometry") or {}).get("coordinates") or []
        if len(c) < 2 or str(p.get("landschluessel", "")) != src["code"]: return None
        return ["", text(p.get("id")), "", src["code"], src["name"], "", "", "", "", "", text(p.get("gemeindename")), "",
                text(p.get("ortsteilname")), "", text(p.get("strassenname")), text(p.get("hnr_adz") or p.get("hnr")), "", "33",
                f"{float(c[0]):.3f}", f"{float(c[1]):.3f}", text(p.get("post_plz")), ""]
    if str(p.get("LAN", "")).zfill(2) != src["code"] or p.get("XCOORD") is None or p.get("YCOORD") is None: return None
    plz = text(p.get("PLZ"))
    return ["", text(p.get("OI")), text(p.get("QUA")), src["code"], src["name"], "", "", text(p.get("KRS")), "", text(p.get("GMD")),
            text(p.get("ONM")), text(p.get("OTT")), "", text(p.get("SSS")), text(p.get("STN")), text(p.get("HNR")), text(p.get("ADZ")),
            "32", f"{float(p['XCOORD']):.3f}", f"{float(p['YCOORD']):.3f}", plz.zfill(5) if plz.isdigit() else plz, text(p.get("ONM"))]


def fetch_ogc(args, src):
    start, rows, offset, matched = time.time(), [], 0, None
    hdrs = {"User-Agent": args.user_agent, "Accept": "application/geo+json, application/json"}
    while True:
        page = json.loads(http_retry(src["url"] + "?" + urllib.parse.urlencode(dict(src["params"], limit=src["limit"], offset=offset)), hdrs))
        matched, feats = (page.get("numberMatched") if matched is None else matched), (page.get("features") or [])
        rows.extend(";".join(r) for f in feats if (r := ogc_row(args.state, f, src))); offset += len(feats)
        if offset // src["limit"] % 10 == 0: print(f"  {args.state}: {offset} of {matched}", file=sys.stderr)
        if len(feats) < src["limit"]: break
        if time.time() - start > args.max_seconds:
            print(f"error: {args.state}: not done within {args.max_seconds:.0f} s ({offset} of {matched})", file=sys.stderr); return 1
        time.sleep(args.pause)
    if not matched or len(rows) < 0.99 * matched or len(rows) < 50000:
        print(f"error: {args.state}: {len(rows)} addresses of {matched} the service counts", file=sys.stderr); return 1
    atomic_zip(args.out, [(f"adressen-{args.state}.txt", (COLUMNS + "\n" + "\n".join(rows) + "\n").encode("utf-8"))])
    print(f"  {args.state}: {len(rows)} addresses ({matched} counted) in {time.time() - start:.0f} s")
    return 0


def main(default_max=10800):
    a = argparse.ArgumentParser()
    a.add_argument("state", choices=sorted({*WFS, *OGC})); a.add_argument("out")
    a.add_argument("--user-agent", default="kante-prototype/0.1"); a.add_argument("--max-seconds", type=float, default=default_max)
    a.add_argument("--pause", type=float, default=0.5); a.add_argument("--retry-pause", type=float, default=10)
    a.add_argument("--tile-m", type=int, default=10000); a.add_argument("--split-above", type=int, default=30000)
    a.add_argument("--url"); a.add_argument("--area")
    args = a.parse_args()
    try: return fetch_wfs(args, WFS[args.state]) if args.state in WFS else fetch_ogc(args, OGC[args.state])
    except Exception as e:  # noqa: BLE001
        print(f"error: {args.state}: {e}{'; the pieces are kept for the next run' if args.state in WFS else ''}", file=sys.stderr); return 1


if __name__ == "__main__": sys.exit(main())
