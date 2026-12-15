#!/usr/bin/env python3
"""What the engine takes from Wikidata, fetched when its data is, never while it answers. Two commands:

    kante wikidata-wanted --data DIR | python3 -I scripts/wikidata.py pictures --cache DIR/raw/wikidata/pictures.tsv
    python3 -I scripts/wikidata.py ibnr --country Q183 --out DIR/raw/de/registry/ibnr.tsv

pictures: the photos and logos of the search index's places (below). ibnr: the railway station numbers (IBNR, P954;
not P722, the UIC number, which differs: Frankfurt (Main) Hbf is 8000105, not 8011068) of a country's railway
stations and stops (P17; not its tram and bus stops), with their place (P625) and their name in --lang (de), for the stations the region's other station registries
leave without a number (kante_gtfs's `numbers` matches them by place and name). One query to Wikidata's query
service (query.wikidata.org) a country, a few thousand rows; an item with no number or several (where none is
preferred) is left out. The file is a TSV: `qid`, `ibnr`, `lat`, `lon`, `name`; written whole, and kept as it was
when the answer has fewer than --min-rows (100) rows or none comes. Wikidata's data is CC0.

pictures reads the Wikidata items the index wants (one id a line, on stdin or from --qids FILE: `kante wikidata-wanted` lists
the items of the places without a photo of their own, and of every brand), and asks Wikidata for those the cache does
not have or fetched more than --max-age-days ago (30): 50 at a time (wbgetentities), one request after another with
--pause seconds between, giving way when Wikidata's servers are behind (maxlag) or say to wait (429, 503).

The cache is a small TSV the search build reads (kante/engine/crates/search/src/pictures.rs): `qid`, the item's photo
(P18) and logo (P154) as Wikimedia Commons file names (empty when it has none), and the day it was fetched. It is
written as it goes, so a run that stops (--max-seconds, an error) keeps what it fetched; the next run goes on. An item
no longer wanted is dropped once it is that old. --new-only asks only for the items not cached yet (a deploy: those
of places new in the extract).

Every item Wikidata answers for is cached, with or without a picture, so that the cache can be complete (the engine's
"search-pictures"): one with neither P18 nor P154, one deleted ("missing"), and one Wikidata refuses as no item at all
("no-such-entity": the request is asked again without it) are cached without a picture; a redirected one with its
target's. An item a request that failed (the network, Wikidata down) was for is not cached, and is asked for again
next time.

Wikimedia limits a client whose User-Agent names no contact to 10 requests a minute, and one whose User-Agent has a
contact (a URL or an e-mail address) to 200 (https://www.mediawiki.org/wiki/Wikimedia_APIs/Rate_limits). This script's
own User-Agent names none, so it waits 6.5 s between requests: some 50 minutes for 20 000 items. Set KANTE_WIKIDATA_UA
to a User-Agent with the contact of whoever runs it to wait 1 s instead. The query service (ibnr) is sent the same
User-Agent, one request a country, and asked again only as it says (429 with Retry-After, 5xx).
Exit status: 0, or 1 when Wikidata could not be asked (what was cached before stays).
"""
import argparse
import datetime
import gzip
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://www.wikidata.org/w/api.php"
BATCH = 50  # wbgetentities' most ids a request
UA = os.environ.get("KANTE_WIKIDATA_UA") or "kante-prototype/0.1 (journey planner engine; data fetched at build time)"
# seconds between two requests: under Wikimedia's 10 a minute without a contact in the User-Agent, else well under 200
PAUSE = 1.0 if os.environ.get("KANTE_WIKIDATA_UA") else 6.5
HEADER = "qid\tp18\tp154\tfetched"
SPARQL = "https://query.wikidata.org/sparql"
IBNR_HEADER = "qid\tibnr\tlat\tlon\tname"


def is_qid(v):
    """An item's id, as the engine has it (kante-search's cats.rs): "Q" and a number without leading zeros."""
    return 2 <= len(v) <= 12 and v[0] == "Q" and v[1] != "0" and v[1:].isascii() and v[1:].isdigit()


def clean(v):
    """A Commons file name as the cache keeps it: one line, no tabs; '' when not one."""
    if not isinstance(v, str):
        return ""
    v = " ".join(v.split())
    return v if 0 < len(v) <= 240 else ""


def read_cache(path):
    cache = {}
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                parts = line.rstrip("\n").split("\t")
                if len(parts) >= 4 and is_qid(parts[0]):
                    cache[parts[0]] = (parts[1], parts[2], parts[3])
    except FileNotFoundError:
        pass
    return cache


def write_cache(path, cache):
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    tmp = path + ".part"
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        f.write(HEADER + "\n")
        for q in sorted(cache, key=lambda q: int(q[1:])):
            p18, p154, day = cache[q]
            f.write("%s\t%s\t%s\t%s\n" % (q, p18, p154, day))
    os.replace(tmp, path)


def first_value(claims, prop):
    """The file of a property's best statement: a preferred one, else the first normal one."""
    best = None
    for c in claims.get(prop) or []:
        rank = c.get("rank", "normal")
        if rank == "deprecated":
            continue
        v = ((c.get("mainsnak") or {}).get("datavalue") or {}).get("value")
        if not isinstance(v, str):
            continue
        if rank == "preferred":
            return v
        if best is None:
            best = v
    return best or ""


class NoSuchEntity(RuntimeError):
    """Wikidata refused a request because of one id it names (`qid`) that is no entity at all."""

    def __init__(self, qid, info):
        super().__init__(info)
        self.qid = qid


def pictures_of(answer, asked):
    """{qid: (p18, p154)} for the items asked, from a wbgetentities answer. A missing (deleted) item has none; one
    that is a redirect now has its target's (Wikidata answers with the target, under the id asked for)."""
    out = {q: ("", "") for q in asked}
    for key, e in (answer.get("entities") or {}).items():
        q = ((e.get("redirects") or {}).get("from")) or e.get("id") or key
        if q not in out or "missing" in e:
            continue
        claims = e.get("claims") or {}
        out[q] = (clean(first_value(claims, "P18")), clean(first_value(claims, "P154")))
    return out


def ask(ids, tries=5):
    """One wbgetentities request; waits and asks again when told to."""
    query = urllib.parse.urlencode({"action": "wbgetentities", "ids": "|".join(ids), "props": "claims", "format": "json", "maxlag": "5"})
    req = urllib.request.Request(API + "?" + query, headers={"User-Agent": UA, "Accept-Encoding": "gzip"})
    for attempt in range(tries):
        wait = None
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                body = r.read()
                if r.headers.get("Content-Encoding") == "gzip":
                    body = gzip.decompress(body)
                data = json.loads(body)
            err = data.get("error")
            if not err:
                return data
            if err.get("code") == "no-such-entity":
                raise NoSuchEntity(err.get("id") or "", err.get("info") or "no such entity")
            if err.get("code") != "maxlag":
                raise RuntimeError("Wikidata: %s" % (err.get("info") or err.get("code")))
            wait = 5
        except urllib.error.HTTPError as e:
            if e.code not in (429, 500, 502, 503, 504):
                raise
            try:
                wait = int(e.headers.get("Retry-After") or 0) or None
            except ValueError:
                wait = None
        except (urllib.error.URLError, TimeoutError, ConnectionError):
            if attempt + 1 == tries:
                raise
        # as long as asked (a rate limit's minute), else longer each time
        time.sleep(min(wait + 1 if wait else 5 * 2 ** attempt, 300))
    raise RuntimeError("Wikidata did not answer")


def fetch_batch(fetch, ids, log=print, pause=PAUSE, sleep=time.sleep):
    """{qid: (p18, p154)} for these ids, in one request as a rule. An id Wikidata refuses as no entity at all has no
    pictures, and the request is asked again without it; one it refuses without saying which is found by asking for
    each alone. Every request after the first waits `pause` first, as run()'s batches do (Wikimedia's limit counts
    them all: 10 a minute without a contact). Any other failure is raised (and the ids not cached)."""
    out = {}
    ids = list(ids)
    first = True
    while ids:
        if not first:
            sleep(pause)
        first = False
        try:
            out.update(pictures_of(fetch(ids), ids))
            return out
        except NoSuchEntity as e:
            if e.qid in ids:
                log("wikidata: %s is no item; cached without a picture" % e.qid)
                ids.remove(e.qid)
                out[e.qid] = ("", "")
            elif len(ids) == 1:
                log("wikidata: %s is no item; cached without a picture" % ids[0])
                out[ids[0]] = ("", "")
                return out
            else:
                for q in ids:
                    sleep(pause)
                    out.update(fetch_batch(fetch, [q], log, pause, sleep))
                return out
    return out


def run(wanted, path, fetch=ask, today=None, max_age_days=30, pause=PAUSE, max_seconds=None, new_only=False, log=print):
    today = today or datetime.date.today()
    cache = read_cache(path)
    old = (today - datetime.timedelta(days=max_age_days)).isoformat()
    wanted = sorted({q for q in wanted if is_qid(q)}, key=lambda q: int(q[1:]))
    if not wanted:
        # (`kante wikidata-wanted` failed, most likely): the cache stays as it is
        log("wikidata: no items wanted; the cache is left as it is")
        return 1
    # never fetched first, then the oldest
    todo = [q for q in wanted if q not in cache]
    if not new_only:
        todo += sorted((q for q in wanted if q in cache and cache[q][2] < old), key=lambda q: cache[q][2])
    wanted_set = set(wanted)
    for q in [q for q in cache if q not in wanted_set and cache[q][2] < old]:
        del cache[q]
    log("wikidata: %d items wanted, %d cached, %d to fetch" % (len(wanted), sum(1 for q in wanted if q in cache), len(todo)))
    start = time.monotonic()
    done = 0
    status = 0
    try:
        for i in range(0, len(todo), BATCH):
            if max_seconds is not None and time.monotonic() - start > max_seconds:
                log("wikidata: stopping after %d s; the rest next time" % max_seconds)
                break
            ids = todo[i:i + BATCH]
            for q, (p18, p154) in fetch_batch(fetch, ids, log, pause).items():
                cache[q] = (p18, p154, today.isoformat())
            done += len(ids)
            if (i // BATCH) % 20 == 19:
                write_cache(path, cache)
            if i + BATCH < len(todo):
                time.sleep(pause)
    except Exception as e:  # what was fetched is kept
        log("wikidata: %s" % e)
        status = 1
    write_cache(path, cache)
    have = [cache[q] for q in wanted if q in cache]
    log("wikidata: fetched %d; %d items cached, %d with a photo, %d with a logo; %d of the %d wanted not cached%s" % (
        done, len(have), sum(1 for c in have if c[0]), sum(1 for c in have if c[1]), len(wanted) - len(have), len(wanted),
        "" if len(have) == len(wanted) else " (the engine lists \"search-pictures\" once none is missing)"))
    return status


# ---- ibnr: the railway station numbers of a country's stations

def ibnr_query(country, lang):
    """The query of a country's (`Q183`) railway stations and stops (Q55488, Q55678, and what is one of them) with an
    IBNR and a place, and their names in `lang`. Not the tram and bus stops that have an IBNR too (Wien
    Westbahnhof's tram stop, 8185004, is "Westbahnhof")."""
    return ("SELECT ?item ?ibnr ?coord ?name WHERE { ?item wdt:P954 ?ibnr; wdt:P17 wd:%s; wdt:P625 ?coord. "
            "VALUES ?kind { wd:Q55488 wd:Q55678 } ?item wdt:P31/wdt:P279* ?kind. "
            "OPTIONAL { ?item rdfs:label ?name. FILTER(LANG(?name) = \"%s\") } }" % (country, lang))


def ask_sparql(query, tries=5):
    """One query to the query service, as JSON; waits and asks again when told to (429, 5xx), as ask() does."""
    req = urllib.request.Request(SPARQL + "?" + urllib.parse.urlencode({"query": query}),
                                 headers={"User-Agent": UA, "Accept": "application/sparql-results+json", "Accept-Encoding": "gzip"})
    for attempt in range(tries):
        wait = None
        try:
            with urllib.request.urlopen(req, timeout=120) as r:
                body = r.read()
                if r.headers.get("Content-Encoding") == "gzip":
                    body = gzip.decompress(body)
                return json.loads(body)
        except urllib.error.HTTPError as e:
            if e.code not in (429, 500, 502, 503, 504) or attempt + 1 == tries:
                raise
            try:
                wait = int(e.headers.get("Retry-After") or 0) or None
            except ValueError:
                wait = None
        except (urllib.error.URLError, TimeoutError, ConnectionError):
            if attempt + 1 == tries:
                raise
        time.sleep(min(wait + 1 if wait else 5 * 2 ** attempt, 300))
    raise RuntimeError("Wikidata's query service did not answer")


def point(wkt):
    """(lat, lon) of a WKT point "Point(16.376 48.185)"; None when not one."""
    v = (wkt or "").strip()
    if not (v.startswith("Point(") and v.endswith(")")):
        return None
    try:
        lon, lat = (float(x) for x in v[6:-1].split())
    except ValueError:
        return None
    return (lat, lon) if -90 <= lat <= 90 and -180 <= lon <= 180 else None


def ibnr_rows(answer):
    """[(qid, ibnr, lat, lon, name)] of a query's answer, sorted by item: an item with exactly one number of seven
    digits, its first place and its name (one line, no tabs; the item without a name is left out)."""
    items = {}
    for b in (answer.get("results") or {}).get("bindings") or []:
        q = (b.get("item") or {}).get("value", "").rsplit("/", 1)[-1]
        if not is_qid(q):
            continue
        it = items.setdefault(q, {"numbers": set(), "at": None, "name": ""})
        n = ((b.get("ibnr") or {}).get("value") or "").strip()
        it["numbers"].add(n)
        it["at"] = it["at"] or point((b.get("coord") or {}).get("value"))
        it["name"] = it["name"] or clean((b.get("name") or {}).get("value"))
    rows = []
    for q in sorted(items, key=lambda q: int(q[1:])):
        it = items[q]
        if len(it["numbers"]) != 1 or not it["at"] or not it["name"]:
            continue
        (n,) = it["numbers"]
        if len(n) == 7 and n.isascii() and n.isdigit():
            rows.append((q, n, it["at"][0], it["at"][1], it["name"]))
    return rows


def run_ibnr(country, lang, path, fetch=ask_sparql, min_rows=100, log=print):
    try:
        rows = ibnr_rows(fetch(ibnr_query(country, lang)))
    except Exception as e:  # the file there stays
        log("wikidata: no station numbers for %s: %s; %s is left as it is" % (country, e, path))
        return 1
    if len(rows) < min_rows:
        log("wikidata: only %d station numbers for %s; %s is left as it is" % (len(rows), country, path))
        return 1
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    tmp = path + ".part"
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        f.write(IBNR_HEADER + "\n")
        for r in rows:
            f.write("%s\t%s\t%.7f\t%.7f\t%s\n" % r)
    os.replace(tmp, path)
    log("wikidata: %d station numbers for %s in %s" % (len(rows), country, path))
    return 0


def main():
    ap = argparse.ArgumentParser(description="What the engine takes from Wikidata (see the top of this file)")
    sub = ap.add_subparsers(dest="command", required=True)
    p = sub.add_parser("pictures", help="photos and logos for the search index")
    p.add_argument("--cache", required=True, help="the cache to update (raw/wikidata/pictures.tsv)")
    p.add_argument("--qids", help="the items wanted, one a line (default: stdin)")
    p.add_argument("--max-age-days", type=int, default=30)
    p.add_argument("--pause", type=float, default=PAUSE, help="seconds between two requests (6.5, or 1 with KANTE_WIKIDATA_UA)")
    p.add_argument("--max-seconds", type=float, help="stop after this long (what is fetched is kept)")
    p.add_argument("--new-only", action="store_true", help="only the items not cached yet, not those a month old")
    i = sub.add_parser("ibnr", help="railway station numbers (P954) of a country's stations")
    i.add_argument("--country", required=True, help="the country's item: Q183 Germany, Q40 Austria")
    i.add_argument("--out", required=True, help="the file to write (raw/<region>/registry/ibnr.tsv)")
    i.add_argument("--lang", default="de", help="the language of the names (de)")
    i.add_argument("--min-rows", type=int, default=100)
    a = ap.parse_args()
    log = lambda m: print(m, flush=True)  # (into a deploy's log as it goes)
    if a.command == "ibnr":
        if not is_qid(a.country):
            ap.error("--country: an item id, Q183")
        sys.exit(run_ibnr(a.country, a.lang, a.out, min_rows=a.min_rows, log=log))
    src = open(a.qids, encoding="utf-8") if a.qids else sys.stdin
    with src:
        wanted = [line.strip() for line in src if line.strip()]
    sys.exit(run(wanted, a.cache, max_age_days=a.max_age_days, pause=a.pause, max_seconds=a.max_seconds, new_only=a.new_only, log=log))


if __name__ == "__main__":
    main()
