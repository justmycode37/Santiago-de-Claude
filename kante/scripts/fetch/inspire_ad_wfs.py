#!/usr/bin/env python3
"""A state's INSPIRE addresses (AD 4.0) from its WFS, kept as the GML the service gives, in a zip that
kante_link::register_de reads like a state's published INSPIRE file: for the states that offer them only as a
service (Lower Saxony).

    python3 -I scripts/fetch/inspire_ad_wfs.py ni OUT.zip [--user-agent UA] [--max-seconds 10800]

The service pages nothing, so the addresses are read in square tiles of the state's area (asked first how many a tile
has: an empty one is skipped, a full one cut in four), the street names by the beginning of their ids (asked first how
many: a beginning with too many split a digit further; the ids that go on with no digit, as many as the beginning has
more than its ten digits together, fetched beside, by a filter long enough that Lower Saxony's gateway refuses it, so
only where there are any; ids follow no pattern to rely on), the administrative units at once. Each piece is kept as it comes, gzipped, in OUT.zip.parts/, so
that a run stopped (by --max-seconds, a failure) goes on where it stopped; pieces older than a week are not used.
OUT.zip is written only when every feature type has as many records as the service counts (an id once, or as often as
the service gives it by reference beside), then the
pieces are removed; anything else leaves OUT.zip as it was and exits 1. Politely: one request at a time, a pause
between two, a few tries each. Downloads are untrusted data: only ids and counts are read here, as text.
"""

import argparse
import collections
import gzip
import os
import re
import shutil
import sys
import time
import urllib.parse
import urllib.request
import zipfile

SOURCES = {
    # LGLN's ALKIS addresses: the state's area in EPSG:25832 with a margin (Borkum to the Elbe east of Lüchow,
    # Göttingen's south to Cuxhaven)
    "ni": {
        "url": "https://www.inspire.niedersachsen.de/doorman/noauth/alkis-dls-ad",
        "crs": "urn:ogc:def:crs:EPSG::25832",
        "area": (330000, 5680000, 690000, 5990000),
    },
}
TYPES = ("ad:AdminUnitName", "ad:ThoroughfareName", "ad:Address")
PIECES = {"admin": "ad:AdminUnitName", "streets": "ad:ThoroughfareName", "addresses": "ad:Address"}
FILTER = ('<fes:Filter xmlns:fes="http://www.opengis.net/fes/2.0" xmlns:ad="http://inspire.ec.europa.eu/schemas/ad/4.0" '
          'xmlns:base="http://inspire.ec.europa.eu/schemas/base/3.3">{}</fes:Filter>')
DIGITS = "0123456789"
WEEK = 7 * 86400


def like(prefix):
    """The features whose id (inspireId's localId) begins with prefix."""
    return ('<fes:PropertyIsLike wildCard="*" singleChar="." escapeChar="!"><fes:ValueReference>ad:inspireId/'
            f"base:Identifier/base:localId</fes:ValueReference><fes:Literal>{prefix}*</fes:Literal></fes:PropertyIsLike>")


def id_filter(base, p, rest=False):
    """The request's filter for the features whose id begins with base + p (p "": all); with rest, of those only the ones
    that go on with no digit (p "": whose id does not begin with base and a digit)."""
    terms = [like(base + p)] if p else []
    if rest:
        terms.append("<fes:Not><fes:Or>" + "".join(like(base + p + d) for d in DIGITS) + "</fes:Or></fes:Not>")
    if not terms:
        return {}
    return {"FILTER": FILTER.format(terms[0] if len(terms) == 1 else "<fes:And>" + "".join(terms) + "</fes:And>")}


class Service:
    def __init__(self, url, ua, pause, retry_pause, tries=4):
        self.url, self.ua, self.pause, self.retry_pause, self.tries = url, ua, pause, retry_pause, tries
        self.last = 0.0

    def get(self, **params):
        q = urllib.parse.urlencode(dict({"SERVICE": "WFS", "VERSION": "2.0.0", "REQUEST": "GetFeature"}, **params))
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
            except Exception as e:  # noqa: BLE001 (tried again, then the run stops and is resumed next time)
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
    """The gml:ids of the features of a kind ("Address") in a piece."""
    return re.findall(rb"<(?:[\w.-]+:)?" + kind.encode() + rb'\s[^>]*?gml:id="([^"]+)"', body)


def refs(body):
    """The ids of the members a reply gives by reference (<wfs:member xlink:href="…/Kind_id"/>): a second record under
    an id the reply has inline, which the service counts too."""
    return [re.split(rb"[/#]", h)[-1] for h in re.findall(rb'<(?:[\w.-]+:)?member\s+xlink:href="([^"]+)"\s*/>', body)]


class Parts:
    """The pieces fetched so far, a gzipped GML a piece, in <out>.parts/."""

    def __init__(self, out):
        self.dir = out + ".parts"
        stamp = os.path.join(self.dir, "started")
        if os.path.exists(stamp) and time.time() - os.path.getmtime(stamp) > WEEK:
            print(f"  {self.dir}: older than a week, fetched again", file=sys.stderr)
            shutil.rmtree(self.dir)
        os.makedirs(self.dir, exist_ok=True)
        if not os.path.exists(stamp):
            open(stamp, "w").close()

    def path(self, name):
        return os.path.join(self.dir, name + ".gml.gz")

    def have(self, name):
        return os.path.exists(self.path(name))

    def put(self, name, body):
        tmp = self.path(name) + ".tmp"
        with gzip.open(tmp, "wb", compresslevel=6) as f:
            f.write(body)
        os.replace(tmp, self.path(name))

    def names(self):
        return sorted(n[: -len(".gml.gz")] for n in os.listdir(self.dir) if n.endswith(".gml.gz"))

    def read(self, name):
        with gzip.open(self.path(name), "rb") as f:
            return f.read()


def tiles(area, size):
    x0, y0, x1, y1 = area
    for x in range(x0, x1, size):
        for y in range(y0, y1, size):
            yield x, y, size


def main():
    a = argparse.ArgumentParser()
    a.add_argument("state", choices=sorted(SOURCES))
    a.add_argument("out")
    a.add_argument("--user-agent", default="kante-prototype/0.1")
    a.add_argument("--max-seconds", type=float, default=10800)
    a.add_argument("--pause", type=float, default=0.5)
    a.add_argument("--retry-pause", type=float, default=10, help="seconds before the first retry, more before each next")
    a.add_argument("--tile-m", type=int, default=10000)
    a.add_argument("--split-above", type=int, default=30000)
    a.add_argument("--url", help="another address of the service (a stand-in, for tests)")
    a.add_argument("--area", help="x0,y0,x1,y1 in the service's CRS instead of the state's (for tests)")
    args = a.parse_args()
    src = SOURCES[args.state]
    area = tuple(int(v) for v in args.area.split(",")) if args.area else src["area"]
    svc = Service(args.url or src["url"], args.user_agent, args.pause, args.retry_pause)
    parts = Parts(args.out)
    try:
        return fetch(args, src, area, svc, parts)
    except Exception as e:  # noqa: BLE001 (a request that failed every try: the pieces stay for the next run)
        print(f"error: {args.state}: {e}; the pieces are kept for the next run", file=sys.stderr)
        return 1


def fetch(args, src, area, svc, parts):
    start = time.time()

    def in_time():
        if time.time() - start > args.max_seconds:
            print(f"error: {args.state}: not done within {args.max_seconds:.0f} s; the pieces are kept for the next run", file=sys.stderr)
            return False
        return True

    # the administrative units, at once
    if not parts.have("admin"):
        parts.put("admin", svc.get(TYPENAMES="ad:AdminUnitName"))
    # the street names by the beginning of their ids ("ThoroughfareName_" and digits): one with too many split a digit
    # further (its ten counted at once), and the ids that go on with none fetched beside where the counts leave any
    street, base = "ad:ThoroughfareName", "ThoroughfareName_"
    todo = [("", None)]
    while todo:
        p, n = todo.pop(0)
        name = f"streets-{p or 'all'}"
        if parts.have(name) or parts.have(f"empty-{name}"):
            continue
        if not in_time():
            return 1
        if n is None:
            n = svc.hits(street, **id_filter(base, p))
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
    # the addresses, tile by tile: a tile with none skipped, one with too many cut in four
    todo = list(tiles(area, args.tile_m))
    fetched = 0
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
            continue
        if n > args.split_above and s > 500:
            h = s // 2
            todo[:0] = [(x, y, h), (x + h, y, h), (x, y + h, h), (x + h, y + h, h)]
            continue
        parts.put(name, svc.get(TYPENAMES="ad:Address", BBOX=bbox))
        fetched += n
        print(f"  {args.state}: tile {x},{y} ({s} m): {n} addresses ({fetched} this run, {time.time() - start:.0f} s)", file=sys.stderr, flush=True)

    # whole: as many records of each type as the service counts. A piece is of one type; a record is a feature inline
    # or a member by reference (a second record under an id the reply has, as nine of Lower Saxony's street names
    # are); an id in two pieces (a tile's edge) has as many records as the piece giving it the most
    counted = {t: svc.hits(t) for t in TYPES}
    records = {t: {} for t in TYPES}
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


if __name__ == "__main__":
    sys.exit(main())
