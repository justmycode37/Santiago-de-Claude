#!/usr/bin/env python3
"""wikidata-pictures.py without the network: python3 -I kante/scripts/test_wikidata_pictures.py"""
import datetime
import importlib.util
import pathlib
import tempfile

spec = importlib.util.spec_from_file_location("wikidata_pictures", pathlib.Path(__file__).with_name("wikidata-pictures.py"))
wp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(wp)


def claim(v, rank="normal"):
    return {"rank": rank, "mainsnak": {"datavalue": {"value": v}}}


ENTITIES = {
    "Q1": {"id": "Q1", "claims": {"P18": [claim("Old.jpg", "deprecated"), claim("Zytglogge Bern.jpg"), claim("Best.jpg", "preferred")]}},
    "Q2": {"id": "Q2", "claims": {"P154": [claim("Migros\tlogo.svg")]}},
    "Q3": {"id": "Q3", "missing": ""},
    # Q4 is a redirect to Q40 now
    "Q40": {"id": "Q40", "redirects": {"from": "Q4", "to": "Q40"}, "claims": {"P18": [claim("Moved.jpg")]}},
}
asked = []


def fetch(ids):
    asked.append(list(ids))
    return {"entities": {("Q40" if q == "Q4" else q): ENTITIES.get("Q40" if q == "Q4" else q, {"id": q, "missing": ""}) for q in ids}}


day = datetime.date(2026, 12, 9)
with tempfile.TemporaryDirectory() as d:
    cache = str(pathlib.Path(d, "wikidata", "pictures.tsv"))
    quiet = lambda *a: None
    assert wp.run(["Q1", "Q2", "Q3", "Q4", "Q1", "not-an-item"], cache, fetch=fetch, today=day, pause=0, log=quiet) == 0
    got = wp.read_cache(cache)
    assert got["Q1"] == ("Best.jpg", "", "2026-12-09"), got["Q1"]
    assert got["Q2"] == ("", "Migros logo.svg", "2026-12-09"), got["Q2"]
    assert got["Q3"] == ("", "", "2026-12-09")
    assert got["Q4"] == ("Moved.jpg", "", "2026-12-09")
    assert asked == [["Q1", "Q2", "Q3", "Q4"]], asked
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
    # nothing wanted (the list failed): the cache is left alone
    before = open(cache, encoding="utf-8").read()
    assert wp.run([], cache, fetch=fetch, today=day + datetime.timedelta(days=400), log=quiet) == 1
    assert open(cache, encoding="utf-8").read() == before
print("ok")
