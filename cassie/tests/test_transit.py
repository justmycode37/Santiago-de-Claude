import asyncio
import json
from pathlib import Path

import httpx

from cassie.transit import OpenTransport, TransitError, line_label, parse_time

FIX = Path(__file__).parent / "fixtures"


def client(routes: dict[str, str], seen: list | None = None) -> OpenTransport:
    def handle(req: httpx.Request) -> httpx.Response:
        if seen is not None:
            seen.append(req)
        name = req.url.path.rsplit("/", 1)[-1]
        if name == "locations" and "x" in req.url.params:
            name = "nearby"
        if name not in routes:
            return httpx.Response(503)
        return httpx.Response(200, json=json.loads((FIX / routes[name]).read_text()))
    return OpenTransport(client=httpx.AsyncClient(transport=httpx.MockTransport(handle)))


def test_parse_time_is_swiss_and_tolerant():
    t = parse_time("2026-12-14T08:18:00+0100")
    assert (t.hour, t.minute, str(t.tzinfo)) == (8, 18, "Europe/Zurich")
    assert parse_time(None) is None and parse_time("soon") is None


def test_line_label():
    assert line_label("IC", "1") == "IC 1"
    assert line_label("T", "9") == "T 9"
    assert line_label("IR", "2317") == "IR"  # a train's own number is not its line
    assert line_label(None, None, "Bus 12") == "Bus 12"


def test_connections_are_read_with_rides_only():
    seen: list = []
    t = client({"connections": "connections.json"}, seen)
    cons = asyncio.run(t.connections("Bern, Zytglogge", "Zürich HB", parse_time("2026-12-14T08:00:00+0100"), False))
    assert len(cons) == 2
    first = cons[0]
    assert first.dep_time.strftime("%H:%M") == "08:18" and first.arr_time.strftime("%H:%M") == "09:28"
    assert first.minutes == 70 and first.transfers == 0
    assert first.lines == ["IC 1"]  # the walk to the station is not a ride
    assert first.legs[0].dep_name == "Bern" and first.legs[0].dep_platform
    q = seen[0].url.params
    assert q["date"] == "2026-12-14" and q["time"] == "08:00" and q["isArrivalTime"] == "0"


def test_departures_and_nearest():
    t = client({"stationboard": "stationboard.json", "nearby": "nearby.json"})
    place, deps = asyncio.run(t.departures("Bern", None))
    assert place.name == "Bern" and len(deps) >= 4
    assert all(d.line and d.time for d in deps)
    near = asyncio.run(t.nearest(46.948, 7.4474))
    assert near.name == "Bern, Zytglogge"


def test_errors_become_transit_errors():
    t = client({})
    try:
        asyncio.run(t.find("Bern"))
    except TransitError:
        pass
    else:
        raise AssertionError("a failing service must raise TransitError")
