#!/usr/bin/env python3
"""Fetch Wikidata photos (P18) and brand logos (P154) into raw/wikidata/pictures.tsv.
Usage: kante wikidata-wanted --data DIR | python3 -I scripts/wikidata-pictures.py --cache DIR/raw/wikidata/pictures.tsv
"""
import argparse, datetime, gzip, json, os, sys, time, urllib.error, urllib.parse, urllib.request

API = "https://www.wikidata.org/w/api.php"
BATCH = 50
UA = os.environ.get("KANTE_WIKIDATA_UA") or "kante-prototype/0.1 (journey planner engine; search index pictures, fetched at build time)"
PAUSE = 1.0 if os.environ.get("KANTE_WIKIDATA_UA") else 6.5
HEADER = "qid\tp18\tp154\tfetched"


def is_qid(v):
    return 2 <= len(v) <= 12 and v[0] == "Q" and v[1] != "0" and v[1:].isascii() and v[1:].isdigit()


def clean(v):
    if not isinstance(v, str):
        return ""
    v = " ".join(v.split())
    return v if 0 < len(v) <= 240 else ""


def read_cache(path):
    cache = {}
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                p = line.rstrip("\n").split("\t")
                if len(p) >= 4 and is_qid(p[0]):
                    cache[p[0]] = (p[1], p[2], p[3])
    except FileNotFoundError:
        pass
    return cache


def write_cache(path, cache):
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    tmp = path + ".part"
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        f.write(HEADER + "\n")
        for q in sorted(cache, key=lambda q: int(q[1:])):
            f.write("%s\t%s\t%s\t%s\n" % (q, *cache[q]))
    os.replace(tmp, path)


def first_value(claims, prop):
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
    def __init__(self, qid, info):
        super().__init__(info)
        self.qid = qid


def pictures_of(answer, asked):
    out = {q: ("", "") for q in asked}
    for key, e in (answer.get("entities") or {}).items():
        q = ((e.get("redirects") or {}).get("from")) or e.get("id") or key
        if q not in out or "missing" in e:
            continue
        claims = e.get("claims") or {}
        out[q] = (clean(first_value(claims, "P18")), clean(first_value(claims, "P154")))
    return out


def ask(ids, tries=5):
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
        time.sleep(min(wait + 1 if wait else 5 * 2 ** attempt, 300))
    raise RuntimeError("Wikidata did not answer")


def fetch_batch(fetch, ids, log=print, pause=PAUSE, sleep=time.sleep):
    out, ids, first = {}, list(ids), True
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
        log("wikidata: no items wanted; the cache is left as it is")
        return 1
    todo = [q for q in wanted if q not in cache]
    if not new_only:
        todo += sorted((q for q in wanted if q in cache and cache[q][2] < old), key=lambda q: cache[q][2])
    wanted_set = set(wanted)
    for q in [q for q in cache if q not in wanted_set and cache[q][2] < old]:
        del cache[q]
    log("wikidata: %d items wanted, %d cached, %d to fetch" % (len(wanted), sum(1 for q in wanted if q in cache), len(todo)))
    start, done, status = time.monotonic(), 0, 0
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
    except Exception as e:
        log("wikidata: %s" % e)
        status = 1
    write_cache(path, cache)
    have = [cache[q] for q in wanted if q in cache]
    log("wikidata: fetched %d; %d items cached, %d with a photo, %d with a logo; %d of the %d wanted not cached%s" % (
        done, len(have), sum(1 for c in have if c[0]), sum(1 for c in have if c[1]), len(wanted) - len(have), len(wanted),
        "" if len(have) == len(wanted) else " (the engine lists \"search-pictures\" once none is missing)"))
    return status


def main():
    ap = argparse.ArgumentParser(description="Fetch Wikidata photos and logos for the search index")
    ap.add_argument("--cache", required=True)
    ap.add_argument("--qids", help="wanted QIDs, one per line (default: stdin)")
    ap.add_argument("--max-age-days", type=int, default=30)
    ap.add_argument("--pause", type=float, default=PAUSE)
    ap.add_argument("--max-seconds", type=float)
    ap.add_argument("--new-only", action="store_true")
    a = ap.parse_args()
    with (open(a.qids, encoding="utf-8") if a.qids else sys.stdin) as src:
        wanted = [line.strip() for line in src if line.strip()]
    sys.exit(run(wanted, a.cache, max_age_days=a.max_age_days, pause=a.pause,
                 max_seconds=a.max_seconds, new_only=a.new_only, log=lambda m: print(m, flush=True)))


if __name__ == "__main__":
    main()
