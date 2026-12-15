#!/usr/bin/env python3
"""wikidata.py without the network: python3 -I kante/scripts/test_wikidata.py"""
import datetime
import importlib.util
import pathlib
import tempfile

spec = importlib.util.spec_from_file_location("wikidata", pathlib.Path(__file__).with_name("wikidata.py"))
wp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(wp)


def claim(v, rank="normal"):
    return {"rank": rank, "mainsnak": {"datavalue": {"value": v}}}


ENTITIES = {
    "Q1": {"id": "Q1", "claims": {"P18": [claim("Old.jpg", "deprecated"), claim("Zytglogge Bern.jpg"), claim("Best.jpg", "preferred")]}},
    "Q2": {"id": "Q2", "claims": {"P154": [claim("Migros\tlogo.svg")]}},
    "Q3": {"id": "Q3", "missing": ""},
    # Q4 is a redirect to Q40 now: Wikidata answers with Q40, under the id asked for (as it does, 2026-12-09)
    "Q4": {"id": "Q40", "redirects": {"from": "Q4", "to": "Q40"}, "claims": {"P18": [claim("Moved.jpg")]}},
    # an item with neither a photo nor a logo
    "Q5": {"id": "Q5", "claims": {"P31": [claim("Q5")]}},
}
asked = []


def fetch(ids):
    asked.append(list(ids))
    return {"entities": {q: ENTITIES.get(q, {"id": q, "missing": ""}) for q in ids}}


day = datetime.date(2026, 12, 9)
with tempfile.TemporaryDirectory() as d:
    cache = str(pathlib.Path(d, "wikidata", "pictures.tsv"))
    quiet = lambda *a: None
    assert wp.run(["Q1", "Q2", "Q3", "Q4", "Q5", "Q1", "not-an-item", "Q0", "Q042"], cache, fetch=fetch, today=day, pause=0, log=quiet) == 0
    got = wp.read_cache(cache)
    assert got["Q1"] == ("Best.jpg", "", "2026-12-09"), got["Q1"]
    assert got["Q2"] == ("", "Migros logo.svg", "2026-12-09"), got["Q2"]
    # deleted, and without a picture: cached all the same (the engine's cache is complete with them)
    assert got["Q3"] == ("", "", "2026-12-09")
    assert got["Q5"] == ("", "", "2026-12-09")
    # redirected: the target's photo
    assert got["Q4"] == ("Moved.jpg", "", "2026-12-09")
    # ids that are none are not asked for ("Q0", a leading zero: Wikidata refuses the whole request)
    assert asked == [["Q1", "Q2", "Q3", "Q4", "Q5"]], asked
    assert not wp.is_qid("Q0") and not wp.is_qid("Q042") and not wp.is_qid("Q١") and wp.is_qid("Q10")
    assert open(cache, encoding="utf-8").readline().startswith("qid\tp18\tp154\tfetched")

    # a day later: nothing to fetch; 40 days later: all of it again, the unwanted Q3 dropped
    asked.clear()
    wp.run(["Q1", "Q2", "Q3", "Q4"], cache, fetch=fetch, today=day + datetime.timedelta(days=1), pause=0, log=quiet)
    assert asked == []
    wp.run(["Q1", "Q2", "Q4"], cache, fetch=fetch, today=day + datetime.timedelta(days=40), pause=0, log=quiet)
    assert asked == [["Q1", "Q2", "Q4"]] and "Q3" not in wp.read_cache(cache)

    # more than a batch: 50 at a time; a failure keeps what was fetched before it
    many = ["Q%d" % i for i in range(100, 220)]
    calls = []

    def flaky(ids):
        calls.append(len(ids))
        if len(calls) == 3:
            raise RuntimeError("down")
        return fetch(ids)
    assert wp.run(many, cache, fetch=flaky, today=day, pause=0, log=quiet) == 1
    assert calls == [50, 50, 20]
    assert sum(1 for q in many if q in wp.read_cache(cache)) == 100
    # an id Wikidata refuses as no entity at all ("no-such-entity", the whole request refused): cached without a
    # picture, and the rest of its batch asked again without it; the batches after it fetched as well
    refused = {"Q301", "Q350"}
    calls.clear()

    def strict(ids):
        calls.append(list(ids))
        bad = [q for q in ids if q in refused]
        if bad:
            raise wp.NoSuchEntity(bad[0], 'Could not find an entity with the ID "%s".' % bad[0])
        return fetch(ids)
    more = ["Q%d" % i for i in range(300, 400)]
    assert wp.run(more, cache, fetch=strict, today=day, pause=0, log=quiet) == 0
    got = wp.read_cache(cache)
    assert all(q in got for q in more) and got["Q301"] == ("", "", "2026-12-09") and got["Q350"] == ("", "", "2026-12-09")
    assert [len(c) for c in calls] == [50, 49, 50, 49], [len(c) for c in calls]
    # one refused without saying which: each asked alone
    calls.clear()
    slept = []
    assert wp.fetch_batch(lambda ids: strict(ids) if len(ids) == 1 else (_ for _ in ()).throw(wp.NoSuchEntity("", "?")),
                          ["Q350", "Q351"], log=quiet, pause=6.5, sleep=slept.append) == {"Q350": ("", ""), "Q351": ("", "")}
    # each of those requests after the first waits the pause, as the batches do (10 a minute without a contact)
    assert [len(c) for c in calls] == [1, 1] and slept == [6.5, 6.5], (calls, slept)
    # and so does the request asked again without a refused id
    calls.clear()
    slept.clear()
    assert len(wp.fetch_batch(strict, ["Q301", "Q302", "Q303"], log=quiet, pause=6.5, sleep=slept.append)) == 3
    assert [len(c) for c in calls] == [3, 2] and slept == [6.5], (calls, slept)
    # a failure of the network is no answer: those items stay uncached, to be asked again
    calls.clear()

    def offline(ids):
        raise OSError("network unreachable")
    assert wp.run(["Q500", "Q501"], cache, fetch=offline, today=day, pause=0, log=quiet) == 1
    assert "Q500" not in wp.read_cache(cache)

    # --new-only: the items not cached yet, not those a month old
    asked.clear()
    wp.run(["Q1", "Q2", "Q600"], cache, fetch=fetch, today=day + datetime.timedelta(days=100), pause=0, new_only=True, log=quiet)
    assert asked == [["Q600"]], asked

    # nothing wanted (the list failed): the cache is left alone
    before = open(cache, encoding="utf-8").read()
    assert wp.run([], cache, fetch=fetch, today=day + datetime.timedelta(days=400), log=quiet) == 1
    assert open(cache, encoding="utf-8").read() == before

# ---- ibnr: a country's station numbers, as the query service answers (2026-12-15)
def row(q, n, coord, name=None):
    b = {"item": {"type": "uri", "value": "http://www.wikidata.org/entity/" + q}, "ibnr": {"type": "literal", "value": n},
         "coord": {"type": "literal", "value": coord}}
    if name is not None:
        b["name"] = {"xml:lang": "de", "type": "literal", "value": name}
    return b


ANSWER = {"results": {"bindings": [
    row("Q165368", "8103000", "Point(16.3764 48.1852)", "Wien Hauptbahnhof"),
    # two places: the first; two names: the first
    row("Q699", "8100002", "Point(13.0459 47.8130)", "Salzburg Hauptbahnhof"),
    row("Q699", "8100002", "Point(13.05 47.81)", "Salzburg Hbf"),
    # two numbers, none preferred: left out
    row("Q700", "8100013", "Point(14.29 48.29)", "Linz Hauptbahnhof"),
    row("Q700", "8100014", "Point(14.29 48.29)", "Linz Hauptbahnhof"),
    # not seven digits, no name, not a point, not an item
    row("Q701", "810001", "Point(14 47)", "Kurz"),
    row("Q702", "8100020", "Point(14 47)"),
    row("Q703", "8100021", "Punkt", "Nirgends"),
    {"item": {"value": "http://www.wikidata.org/entity/L5"}, "ibnr": {"value": "8100022"}, "coord": {"value": "Point(1 1)"}},
]}}
asked_q = []


def sparql(q):
    asked_q.append(q)
    return ANSWER


assert wp.ibnr_rows(ANSWER) == [("Q699", "8100002", 47.813, 13.0459, "Salzburg Hauptbahnhof"), ("Q165368", "8103000", 48.1852, 16.3764, "Wien Hauptbahnhof")]
assert "wdt:P954" in wp.ibnr_query("Q40", "de") and "wd:Q55678" in wp.ibnr_query("Q40", "de") and "wd:Q40" in wp.ibnr_query("Q40", "de") and "P722" not in wp.ibnr_query("Q40", "de")
with tempfile.TemporaryDirectory() as d:
    out = pathlib.Path(d) / "at" / "registry" / "ibnr.tsv"
    assert wp.run_ibnr("Q40", "de", str(out), fetch=sparql, min_rows=1, log=quiet) == 0 and len(asked_q) == 1
    lines = out.read_text(encoding="utf-8").splitlines()
    assert lines == ["qid\tibnr\tlat\tlon\tname", "Q699\t8100002\t47.8130000\t13.0459000\tSalzburg Hauptbahnhof",
                     "Q165368\t8103000\t48.1852000\t16.3764000\tWien Hauptbahnhof"], lines
    # too few rows, or no answer: the file there stays
    assert wp.run_ibnr("Q40", "de", str(out), fetch=sparql, min_rows=100, log=quiet) == 1
    assert wp.run_ibnr("Q40", "de", str(out), fetch=lambda q: (_ for _ in ()).throw(OSError("offline")), log=quiet) == 1
    assert out.read_text(encoding="utf-8").splitlines() == lines
print("ok")
