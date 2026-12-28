#!/usr/bin/env python3
"""Fetch Wikidata photos (P18) and brand logos (P154) into raw/wikidata/pictures.tsv.
Usage: kante wikidata-wanted --data DIR | python3 -I scripts/wikidata-pictures.py --cache DIR/raw/wikidata/pictures.tsv"""

import argparse, datetime, gzip, json, os, sys, time, urllib.error, urllib.parse, urllib.request

API, BATCH, HEADER = "https://www.wikidata.org/w/api.php", 50, "qid\tp18\tp154\tfetched"
UA = (
    os.environ.get("KANTE_WIKIDATA_UA")
    or "kante-prototype/0.1 (journey planner engine; search index pictures, fetched at build time)"
)
PAUSE = 1.0 if os.environ.get("KANTE_WIKIDATA_UA") else 6.5
is_qid = lambda v: 2 <= len(v) <= 12 and v[0] == "Q" and v[1] != "0" and v[1:].isascii() and v[1:].isdigit()
clean = lambda v: v2 if isinstance(v, str) and 0 < len(v2 := " ".join(v.split())) <= 240 else ""


def read_cache(path):
    try:
        with open(path, encoding="utf-8") as f:
            return {
                p[0]: (p[1], p[2], p[3]) for line in f if len(p := line.rstrip("\n").split("\t")) >= 4 and is_qid(p[0])
            }
    except FileNotFoundError:
        return {}


def write_cache(path, cache):
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    with open(tmp := path + ".part", "w", encoding="utf-8", newline="\n") as f:
        f.writelines(
            [HEADER + "\n", *("%s\t%s\t%s\t%s\n" % (q, *cache[q]) for q in sorted(cache, key=lambda q: int(q[1:])))]
        )
    os.replace(tmp, path)


def first_value(claims, prop):
    vals = [
        (c.get("rank", "normal"), v)
        for c in claims.get(prop) or []
        if c.get("rank", "normal") != "deprecated"
        and isinstance(v := ((c.get("mainsnak") or {}).get("datavalue") or {}).get("value"), str)
    ]
    return next((v for r, v in vals if r == "preferred"), vals[0][1] if vals else "")


class NoSuchEntity(RuntimeError):
    def __init__(self, qid, info):
        super().__init__(info)
        self.qid = qid


def pictures_of(answer, asked):
    out = {q: ("", "") for q in asked}
    out.update(
        {
            q: (clean(first_value(cl, "P18")), clean(first_value(cl, "P154")))
            for key, e in (answer.get("entities") or {}).items()
            if "missing" not in e and (q := ((e.get("redirects") or {}).get("from")) or e.get("id") or key) in out
            for cl in (e.get("claims") or {},)
        }
    )
    return out


def ask(ids, tries=5):
    q = urllib.parse.urlencode(
        {"action": "wbgetentities", "ids": "|".join(ids), "props": "claims", "format": "json", "maxlag": "5"}
    )
    req = urllib.request.Request(f"{API}?{q}", headers={"User-Agent": UA, "Accept-Encoding": "gzip"})
    for attempt in range(tries):
        wait = None
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                body = r.read()
                data = json.loads(gzip.decompress(body) if r.headers.get("Content-Encoding") == "gzip" else body)
            if not (err := data.get("error")):
                return data
            if err.get("code") == "no-such-entity":
                raise NoSuchEntity(err.get("id") or "", err.get("info") or "no such entity")
            if err.get("code") != "maxlag":
                raise RuntimeError("Wikidata: %s" % (err.get("info") or err.get("code")))
            wait = 5
        except urllib.error.HTTPError as e:
            if e.code not in (429, 500, 502, 503, 504):
                raise
            wait = int(ra) if (ra := e.headers.get("Retry-After") or "").isdigit() and int(ra) > 0 else None
        except (urllib.error.URLError, TimeoutError, ConnectionError):
            if attempt + 1 == tries:
                raise
        time.sleep(min(wait + 1 if wait else 5 * 2**attempt, 300))
    raise RuntimeError("Wikidata did not answer")


def fetch_batch(fetch, ids, log=print, pause=PAUSE, sleep=time.sleep):
    out, ids, first = {}, list(ids), True
    while ids:
        if not first:
            sleep(pause)
        first = False
        try:
            return {**out, **pictures_of(fetch(ids), ids)}
        except NoSuchEntity as e:
            if (bad := e.qid if e.qid in ids else (ids[0] if len(ids) == 1 else None)) is not None:
                log("wikidata: %s is no item; cached without a picture" % bad)
                ids.remove(bad)
                out[bad] = ("", "")
            else:
                for q in ids:
                    sleep(pause)
                    out.update(fetch_batch(fetch, [q], log, pause, sleep))
                return out
    return out


def run(wanted, path, fetch=ask, today=None, max_age_days=30, pause=PAUSE, max_seconds=None, new_only=False, log=print):
    today, cache = today or datetime.date.today(), read_cache(path)
    old = (today - datetime.timedelta(days=max_age_days)).isoformat()
    if not (wanted := sorted({q for q in wanted if is_qid(q)}, key=lambda q: int(q[1:]))):
        log("wikidata: no items wanted; the cache is left as it is")
        return 1
    todo = [q for q in wanted if q not in cache] + (
        [] if new_only else sorted((q for q in wanted if q in cache and cache[q][2] < old), key=lambda q: cache[q][2])
    )
    wanted_set = set(wanted)
    for q in [q for q in cache if q not in wanted_set and cache[q][2] < old]:
        del cache[q]
    log("wikidata: %d items wanted, %d cached, %d to fetch" % (len(wanted), sum(q in cache for q in wanted), len(todo)))
    start, done, status = time.monotonic(), 0, 0
    try:
        for i in range(0, len(todo), BATCH):
            if max_seconds is not None and time.monotonic() - start > max_seconds:
                log("wikidata: stopping after %d s; the rest next time" % max_seconds)
                break
            ids = todo[i : i + BATCH]
            cache.update(
                {q: (p18, p154, today.isoformat()) for q, (p18, p154) in fetch_batch(fetch, ids, log, pause).items()}
            )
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
    note = "" if len(have) == len(wanted) else ' (the engine lists "search-pictures" once none is missing)'
    log(
        "wikidata: fetched %d; %d items cached, %d with a photo, %d with a logo; %d of the %d wanted not cached%s"
        % (
            done,
            len(have),
            sum(bool(c[0]) for c in have),
            sum(bool(c[1]) for c in have),
            len(wanted) - len(have),
            len(wanted),
            note,
        )
    )
    return status


def main():
    ap = argparse.ArgumentParser(description="Fetch Wikidata photos and logos for the search index")
    for f, kw in (
        ("--cache", {"required": True}),
        ("--qids", {"help": "wanted QIDs, one per line (default: stdin)"}),
        ("--max-age-days", {"type": int, "default": 30}),
        ("--pause", {"type": float, "default": PAUSE}),
        ("--max-seconds", {"type": float}),
        ("--new-only", {"action": "store_true"}),
    ):
        ap.add_argument(f, **kw)
    a = ap.parse_args()
    with open(a.qids, encoding="utf-8") if a.qids else sys.stdin as src:
        wanted = [line.strip() for line in src if line.strip()]
    sys.exit(
        run(
            wanted,
            a.cache,
            max_age_days=a.max_age_days,
            pause=a.pause,
            max_seconds=a.max_seconds,
            new_only=a.new_only,
            log=lambda m: print(m, flush=True),
        )
    )


if __name__ == "__main__":
    main()
