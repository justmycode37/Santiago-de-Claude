#!/usr/bin/env python3
"""Fetch a state's INSPIRE AD 4.0 addresses from an unpaged WFS (Lower Saxony) into a zip for kante_link::register.

    python3 -I scripts/fetch/inspire_ad_wfs.py ni OUT.zip [--user-agent UA] [--max-seconds 10800]

Splits addresses into square tiles (skipping empty, quartering > --split-above), street names by localId digit
prefix (using a NOT-digit filter only when digit counts fall short of the parent count), and admin units at once.
Gzipped parts are kept in OUT.zip.parts/ (expiring after 7 days) so interrupted runs resume; OUT.zip is replaced only
when inline + xlink:href record counts match WFS numberMatched for all three feature types.
"""
import argparse, collections, gzip, os, re, shutil, sys, time, urllib.parse, urllib.request, zipfile

SOURCES = {"ni": {"url": "https://www.inspire.niedersachsen.de/doorman/noauth/alkis-dls-ad", "crs": "urn:ogc:def:crs:EPSG::25832", "area": (330000, 5680000, 690000, 5990000)}}
TYPES = ("ad:AdminUnitName", "ad:ThoroughfareName", "ad:Address")
PIECES = {"admin": "ad:AdminUnitName", "streets": "ad:ThoroughfareName", "addresses": "ad:Address"}
FILTER = '<fes:Filter xmlns:fes="http://www.opengis.net/fes/2.0" xmlns:ad="http://inspire.ec.europa.eu/schemas/ad/4.0" xmlns:base="http://inspire.ec.europa.eu/schemas/base/3.3">{}</fes:Filter>'
DIGITS, WEEK = "0123456789", 7 * 86400


def like(prefix):
    return ('<fes:PropertyIsLike wildCard="*" singleChar="." escapeChar="!"><fes:ValueReference>ad:inspireId/'
            f'base:Identifier/base:localId</fes:ValueReference><fes:Literal>{prefix}*</fes:Literal></fes:PropertyIsLike>')


def id_filter(base, p, rest=False):
    terms = [like(base + p)] if p else []
    if rest:
        terms.append("<fes:Not><fes:Or>" + "".join(like(base + p + d) for d in DIGITS) + "</fes:Or></fes:Not>")
    return {} if not terms else {"FILTER": FILTER.format(terms[0] if len(terms) == 1 else "<fes:And>" + "".join(terms) + "</fes:And>")}


class Service:
    def __init__(self, url, ua, pause, retry_pause, tries=4):
        self.url, self.ua, self.pause, self.retry_pause, self.tries, self.last = url, ua, pause, retry_pause, tries, 0.0

    def get(self, **params):
        q = urllib.parse.urlencode({"SERVICE": "WFS", "VERSION": "2.0.0", "REQUEST": "GetFeature", **params})
        for i in range(self.tries):
            time.sleep(max(0.0, self.last + self.pause - time.time()))
            try:
                req = urllib.request.Request(self.url + "?" + q, headers={"User-Agent": self.ua})
                with urllib.request.urlopen(req, timeout=900) as r:
                    body = r.read()
                self.last = time.time()
                if b"ExceptionReport" in body[:2000]:
                    raise RuntimeError(body[:300].decode("utf-8", "replace"))
                return body
            except Exception as e:  # noqa: BLE001 (retry, then stop and resume next run)
                self.last = time.time()
                if i + 1 == self.tries:
                    raise
                print(f"  retry after {e}", file=sys.stderr)
                time.sleep(self.retry_pause * (i + 1))
        raise RuntimeError("no tries")

    def hits(self, typename, **params):
        body = self.get(TYPENAMES=typename, RESULTTYPE="hits", **params)
        m = re.search(rb'numberMatched="(\d+)"', body)
        if not m:
            raise RuntimeError(f"{typename}: no count in {body[:200]!r}")
        return int(m.group(1))


def ids(body, kind):
    return re.findall(rb"<(?:[\w.-]+:)?" + kind.encode() + rb'\s[^>]*?gml:id="([^"]+)"', body)


def refs(body):
    return [re.split(rb"[/#]", h)[-1] for h in re.findall(rb'<(?:[\w.-]+:)?member\s+xlink:href="([^"]+)"\s*/>', body)]


class Parts:
    def __init__(self, out):
        self.dir = out + ".parts"
        stamp = os.path.join(self.dir, "started")
        if os.path.exists(stamp) and time.time() - os.path.getmtime(stamp) > WEEK:
            print(f"  {self.dir}: older than a week, fetched again", file=sys.stderr)
            shutil.rmtree(self.dir)
        os.makedirs(self.dir, exist_ok=True)
        if not os.path.exists(stamp):
            open(stamp, "w").close()

    path = lambda self, name: os.path.join(self.dir, name + ".gml.gz")
    have = lambda self, name: os.path.exists(self.path(name))
    names = lambda self: sorted(n[:-7] for n in os.listdir(self.dir) if n.endswith(".gml.gz"))

    def put(self, name, body):
        tmp = self.path(name) + ".tmp"
        with gzip.open(tmp, "wb", compresslevel=6) as f:
            f.write(body)
        os.replace(tmp, self.path(name))

    def read(self, name):
        with gzip.open(self.path(name), "rb") as f:
            return f.read()


def fetch(args, src, area, svc, parts):
    start = time.time()

    def in_time():
        if time.time() - start > args.max_seconds:
            print(f"error: {args.state}: not done within {args.max_seconds:.0f} s; the pieces are kept for the next run", file=sys.stderr)
            return False
        return True

    if not parts.have("admin"):
        parts.put("admin", svc.get(TYPENAMES="ad:AdminUnitName"))
    street, base, todo = "ad:ThoroughfareName", "ThoroughfareName_", [("", None)]
    while todo:
        p, n = todo.pop(0)
        name = f"streets-{p or 'all'}"
        if parts.have(name) or parts.have(f"empty-{name}"):
            continue
        if not in_time():
            return 1
        n = svc.hits(street, **id_filter(base, p)) if n is None else n
        if n == 0:
            parts.put(f"empty-{name}", b"")
        elif n > args.split_above and len(p) < 30:
            digits = [(p + d, svc.hits(street, **id_filter(base, p + d))) for d in DIGITS]
            todo[:0] = digits
            rest = n - sum(c for _, c in digits)
            if rest and not parts.have(f"{name}-rest"):
                print(f"  {args.state}: {rest} street names go on with no digit after {base}{p}", file=sys.stderr, flush=True)
                parts.put(f"{name}-rest", svc.get(TYPENAMES=street, **id_filter(base, p, True)))
        else:
            parts.put(name, svc.get(TYPENAMES=street, **id_filter(base, p)))
    x0, y0, x1, y1 = area
    todo, fetched = [(x, y, args.tile_m) for x in range(x0, x1, args.tile_m) for y in range(y0, y1, args.tile_m)], 0
    while todo:
        x, y, s = todo.pop(0)
        name = f"addresses-{x}-{y}-{s}"
        if parts.have(name) or parts.have(f"empty-{x}-{y}-{s}"):
            continue
        if not in_time():
            return 1
        bbox = f"{x},{y},{x + s},{y + s},{src['crs']}"
        n = svc.hits("ad:Address", BBOX=bbox)
        if n == 0:
            parts.put(f"empty-{x}-{y}-{s}", b"")
        elif n > args.split_above and s > 500:
            h = s // 2
            todo[:0] = [(x, y, h), (x + h, y, h), (x, y + h, h), (x + h, y + h, h)]
        else:
            parts.put(name, svc.get(TYPENAMES="ad:Address", BBOX=bbox))
            fetched += n
            print(f"  {args.state}: tile {x},{y} ({s} m): {n} addresses ({fetched} this run, {time.time() - start:.0f} s)", file=sys.stderr, flush=True)
    # Verify distinct inline + xlink:href records match WFS numberMatched per type
    counted, records = {t: svc.hits(t) for t in TYPES}, {t: {} for t in TYPES}
    for p in parts.names():
        if p.startswith("empty-"):
            continue
        t = PIECES[p.split("-")[0]]
        body = parts.read(p)
        here = collections.Counter(ids(body, t.split(":")[1]))
        here.update(refs(body))
        for i, k in here.items():
            records[t][i] = max(records[t].get(i, 0), k)
    seen = {t: sum(r.values()) for t, r in records.items()}
    short = [f"{t} {seen[t]} of {counted[t]}" for t in TYPES if seen[t] != counted[t]]
    if short:
        print(f"error: {args.state}: the pieces hold {', '.join(short)}; kept for the next run", file=sys.stderr)
        return 1
    part = args.out + ".part"
    with zipfile.ZipFile(part, "w", zipfile.ZIP_DEFLATED) as z:
        for p in parts.names():
            if not p.startswith("empty-"):
                z.writestr(p + ".gml", parts.read(p))
    os.replace(part, args.out)
    shutil.rmtree(parts.dir)
    print(f"  {args.state}: " + ", ".join(f"{len(records[t])} {t} ({seen[t]} records)" for t in TYPES) + f" in {time.time() - start:.0f} s")
    return 0


def main():
    a = argparse.ArgumentParser()
    a.add_argument("state", choices=sorted(SOURCES))
    a.add_argument("out")
    a.add_argument("--user-agent", default="kante-prototype/0.1")
    a.add_argument("--max-seconds", type=float, default=10800)
    a.add_argument("--pause", type=float, default=0.5)
    a.add_argument("--retry-pause", type=float, default=10)
    a.add_argument("--tile-m", type=int, default=10000)
    a.add_argument("--split-above", type=int, default=30000)
    a.add_argument("--url")
    a.add_argument("--area")
    args = a.parse_args()
    src = SOURCES[args.state]
    area = tuple(int(v) for v in args.area.split(",")) if args.area else src["area"]
    try:
        return fetch(args, src, area, Service(args.url or src["url"], args.user_agent, args.pause, args.retry_pause), Parts(args.out))
    except Exception as e:  # noqa: BLE001
        print(f"error: {args.state}: {e}; the pieces are kept for the next run", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
