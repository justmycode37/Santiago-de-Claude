#!/usr/bin/env python3
"""wikidata-pictures.py without the network: python3 -I kante/scripts/test_wikidata_pictures.py"""
import datetime, importlib.util, pathlib, tempfile

spec = importlib.util.spec_from_file_location("wikidata_pictures", pathlib.Path(__file__).with_name("wikidata-pictures.py"))
wp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(wp)

claim = lambda v, rank="normal": {"rank": rank, "mainsnak": {"datavalue": {"value": v}}}
ENTITIES = {
    "Q1": {"id": "Q1", "claims": {"P18": [claim("Old.jpg", "deprecated"), claim("Zytglogge Bern.jpg"), claim("Best.jpg", "preferred")]}},
    "Q2": {"id": "Q2", "claims": {"P154": [claim("Migros\tlogo.svg")]}},
    "Q3": {"id": "Q3", "missing": ""},
    "Q4": {"id": "Q40", "redirects": {"from": "Q4", "to": "Q40"}, "claims": {"P18": [claim("Moved.jpg")]}},
    "Q5": {"id": "Q5", "claims": {"P31": [claim("Q5")]}},
}
asked = []

def fetch(ids):
    asked.append(list(ids))
    return {"entities": {q: ENTITIES.get(q, {"id": q, "missing": ""}) for q in ids}}

day = datetime.date(2026, 12, 9)
with tempfile.TemporaryDirectory() as d:
    cache, quiet = str(pathlib.Path(d, "wikidata", "pictures.tsv")), lambda *a: None
    assert wp.run(["Q1", "Q2", "Q3", "Q4", "Q5", "Q1", "not-an-item", "Q0", "Q042"], cache, fetch=fetch, today=day, pause=0, log=quiet) == 0
    got = wp.read_cache(cache)
    for k, want in (("Q1", ("Best.jpg", "", "2026-12-09")), ("Q2", ("", "Migros logo.svg", "2026-12-09")),
                    ("Q3", ("", "", "2026-12-09")), ("Q4", ("Moved.jpg", "", "2026-12-09")), ("Q5", ("", "", "2026-12-09"))):
        assert got[k] == want, (k, got[k])
    assert asked == [["Q1", "Q2", "Q3", "Q4", "Q5"]], asked
    assert not wp.is_qid("Q0") and not wp.is_qid("Q042") and not wp.is_qid("Q١") and wp.is_qid("Q10")
    assert open(cache, encoding="utf-8").readline().startswith("qid\tp18\tp154\tfetched")

    asked.clear()
    wp.run(["Q1", "Q2", "Q3", "Q4"], cache, fetch=fetch, today=day + datetime.timedelta(days=1), pause=0, log=quiet)
    assert asked == []
    wp.run(["Q1", "Q2", "Q4"], cache, fetch=fetch, today=day + datetime.timedelta(days=40), pause=0, log=quiet)
    assert asked == [["Q1", "Q2", "Q4"]] and "Q3" not in wp.read_cache(cache)

    many, calls = [f"Q{i}" for i in range(100, 220)], []
    def flaky(ids):
        calls.append(len(ids))
        if len(calls) == 3:
            raise RuntimeError("down")
        return fetch(ids)
    assert wp.run(many, cache, fetch=flaky, today=day, pause=0, log=quiet) == 1
    assert calls == [50, 50, 20] and sum(1 for q in many if q in wp.read_cache(cache)) == 100

    refused, calls = {"Q301", "Q350"}, []
    def strict(ids):
        calls.append(list(ids))
        if bad := [q for q in ids if q in refused]:
            raise wp.NoSuchEntity(bad[0], f'Could not find an entity with the ID "{bad[0]}".')
        return fetch(ids)
    more = [f"Q{i}" for i in range(300, 400)]
    assert wp.run(more, cache, fetch=strict, today=day, pause=0, log=quiet) == 0
    got = wp.read_cache(cache)
    assert all(q in got for q in more) and got["Q301"] == ("", "", "2026-12-09") and got["Q350"] == ("", "", "2026-12-09")
    assert [len(c) for c in calls] == [50, 49, 50, 49], [len(c) for c in calls]

    calls, slept = [], []
    assert wp.fetch_batch(lambda ids: strict(ids) if len(ids) == 1 else (_ for _ in ()).throw(wp.NoSuchEntity("", "?")),
                          ["Q350", "Q351"], log=quiet, pause=6.5, sleep=slept.append) == {"Q350": ("", ""), "Q351": ("", "")}
    assert [len(c) for c in calls] == [1, 1] and slept == [6.5, 6.5], (calls, slept)
    calls, slept = [], []
    assert len(wp.fetch_batch(strict, ["Q301", "Q302", "Q303"], log=quiet, pause=6.5, sleep=slept.append)) == 3
    assert [len(c) for c in calls] == [3, 2] and slept == [6.5], (calls, slept)

    assert wp.run(["Q500", "Q501"], cache, fetch=lambda ids: (_ for _ in ()).throw(OSError("network unreachable")), today=day, pause=0, log=quiet) == 1
    assert "Q500" not in wp.read_cache(cache)

    asked.clear()
    wp.run(["Q1", "Q2", "Q600"], cache, fetch=fetch, today=day + datetime.timedelta(days=100), pause=0, new_only=True, log=quiet)
    assert asked == [["Q600"]], asked

    before = pathlib.Path(cache).read_text(encoding="utf-8")
    assert wp.run([], cache, fetch=fetch, today=day + datetime.timedelta(days=400), log=quiet) == 1
    assert pathlib.Path(cache).read_text(encoding="utf-8") == before
print("ok")
