"""Swiss public transport data for Cassie's answers: stations, connections and departures.

Everything Cassie says about a time, a platform, a line or a number of changes comes from here, never from the
language model: the model only reads the question (reader.py), code looks the answer up and the sentences are built
from what it found (answers.py).

The source is the open transport API of opendata.ch (https://transport.opendata.ch, the Swiss timetable with live
delays, free, no key). Its coordinates are swapped: `x` is the latitude and `y` the longitude.
"""
from __future__ import annotations

import re
from dataclasses import dataclass, field
from datetime import datetime
from typing import Any, Protocol
from zoneinfo import ZoneInfo

import httpx

ZURICH = ZoneInfo("Europe/Zurich")
DEFAULT_BASE = "https://transport.opendata.ch/v1"


@dataclass
class Place:
    """A station or stop."""
    id: str
    name: str
    lat: float | None = None
    lon: float | None = None
    #: metres from where it was looked up from (a search around a position), else None
    distance: float | None = None


@dataclass
class Leg:
    """One ride of a connection (walks are left out)."""
    line: str  # "IC 8", "T 9", "B 12"
    category: str  # "IC", "S", "T", "B", ...
    direction: str
    dep_name: str
    dep_time: datetime
    dep_platform: str
    arr_name: str
    arr_time: datetime
    arr_platform: str


@dataclass
class Connection:
    origin: Place
    destination: Place
    dep_time: datetime
    arr_time: datetime
    #: minutes late at the start, as now forecast (0: on time or not known)
    delay_min: int
    platform: str
    transfers: int
    legs: list[Leg] = field(default_factory=list)

    @property
    def minutes(self) -> int:
        return max(0, round((self.arr_time - self.dep_time).total_seconds() / 60))

    @property
    def lines(self) -> list[str]:
        return [leg.line for leg in self.legs]


@dataclass
class Departure:
    line: str
    category: str
    direction: str
    time: datetime
    platform: str
    delay_min: int


class TransitError(RuntimeError):
    """The timetable could not be asked (network, the service, an answer it did not understand)."""


class Transit(Protocol):
    """What the brain needs of a timetable: tests pass a stand-in."""

    async def find(self, query: str) -> Place | None: ...

    async def nearest(self, lat: float, lon: float) -> Place | None: ...

    async def nearby(self, lat: float, lon: float, limit: int = 4) -> list[Place]: ...

    async def connections(self, origin: str, destination: str, when: datetime | None, arrive_by: bool,
                          limit: int = 3) -> list[Connection]: ...

    async def departures(self, station: str, when: datetime | None, limit: int = 6) -> tuple[Place | None, list[Departure]]: ...


# ------------------------------------------------------------------ reading the API's answers

def parse_time(value: str | None) -> datetime | None:
    """'2026-12-10T11:02:00+0100' -> an aware datetime in Swiss time; None for nothing or garbage."""
    if not value:
        return None
    try:
        return datetime.strptime(value, "%Y-%m-%dT%H:%M:%S%z").astimezone(ZURICH)
    except ValueError:
        return None


def _place(raw: dict[str, Any] | None) -> Place | None:
    if not raw or not raw.get("name"):
        return None
    coord = raw.get("coordinate") or {}
    lat, lon = coord.get("x"), coord.get("y")
    dist = raw.get("distance")
    return Place(id=str(raw.get("id") or ""), name=str(raw["name"]),
                 lat=float(lat) if isinstance(lat, (int, float)) else None,
                 lon=float(lon) if isinstance(lon, (int, float)) else None,
                 distance=float(dist) if isinstance(dist, (int, float)) else None)


def _delay(stop: dict[str, Any]) -> int:
    """Minutes late, from the forecast where there is one, else the API's own `delay`."""
    planned = parse_time(stop.get("departure") or stop.get("arrival"))
    prog = stop.get("prognosis") or {}
    forecast = parse_time(prog.get("departure") or prog.get("arrival"))
    if planned and forecast:
        return max(0, round((forecast - planned).total_seconds() / 60))
    d = stop.get("delay")
    return int(d) if isinstance(d, (int, float)) and d > 0 else 0


def _platform(stop: dict[str, Any]) -> str:
    """The platform now forecast (a change of platform) else the planned one. '' for none (most buses)."""
    prog = (stop.get("prognosis") or {}).get("platform")
    plat = prog or stop.get("platform") or ""
    return re.sub(r"!$", "", str(plat)).strip()  # the API marks a changed platform with a trailing "!"


def line_label(category: str | None, number: str | None, name: str | None = None) -> str:
    """'IC' + '8' -> 'IC 8'; a tram's number alone gets its category ('T 9'); a train number (5 digits) is left out."""
    cat = (category or "").strip()
    num = (number or "").strip()
    if num and (len(num) >= 4 and num.isdigit()):
        num = ""  # the train's own number (e.g. 1081), not the line
    if cat and num:
        return f"{cat} {num}"
    return cat or num or (name or "").strip()


def read_connection(raw: dict[str, Any]) -> Connection | None:
    frm, to = raw.get("from") or {}, raw.get("to") or {}
    origin, destination = _place(frm.get("station")), _place(to.get("station"))
    dep, arr = parse_time(frm.get("departure")), parse_time(to.get("arrival"))
    if not (origin and destination and dep and arr):
        return None
    legs: list[Leg] = []
    for sec in raw.get("sections") or []:
        j = sec.get("journey")
        d, a = sec.get("departure") or {}, sec.get("arrival") or {}
        if not j:
            continue  # a walk
        dt, at = parse_time(d.get("departure")), parse_time(a.get("arrival"))
        ds, as_ = _place(d.get("station")), _place(a.get("station"))
        if not (dt and at and ds and as_):
            continue
        legs.append(Leg(line=line_label(j.get("category"), j.get("number"), j.get("name")),
                        category=str(j.get("category") or ""), direction=str(j.get("to") or ""),
                        dep_name=ds.name, dep_time=dt, dep_platform=_platform(d),
                        arr_name=as_.name, arr_time=at, arr_platform=_platform(a)))
    transfers = raw.get("transfers")
    # (from a position, or with a walk first, the delay and the platform are those of the first ride, not of "from")
    first = next((sec.get("departure") or {} for sec in raw.get("sections") or [] if sec.get("journey")), frm)
    return Connection(origin=origin, destination=destination, dep_time=dep, arr_time=arr,
                      delay_min=_delay(frm) or _delay(first), platform=_platform(frm) or _platform(first),
                      transfers=int(transfers) if isinstance(transfers, int) else max(0, len(legs) - 1), legs=legs)


def read_departure(raw: dict[str, Any]) -> Departure | None:
    stop = raw.get("stop") or {}
    t = parse_time(stop.get("departure"))
    if not t:
        return None
    return Departure(line=line_label(raw.get("category"), raw.get("number"), raw.get("name")),
                     category=str(raw.get("category") or ""), direction=str(raw.get("to") or ""), time=t,
                     platform=_platform(stop), delay_min=_delay(stop))


# ------------------------------------------------------------------ the client

class OpenTransport:
    """transport.opendata.ch. One shared HTTP client; every call has a short timeout so a turn never hangs."""

    def __init__(self, base: str = DEFAULT_BASE, client: httpx.AsyncClient | None = None, timeout: float = 6.0):
        self.base = base.rstrip("/")
        self.client = client or httpx.AsyncClient(timeout=timeout, headers={"User-Agent": "santiago-cassie/0.1"})

    async def _get(self, path: str, params: dict[str, Any]) -> dict[str, Any]:
        try:
            r = await self.client.get(f"{self.base}/{path}", params=params)
            r.raise_for_status()
            data = r.json()
        except (httpx.HTTPError, ValueError) as e:
            raise TransitError(f"{path}: {e.__class__.__name__}") from e
        if not isinstance(data, dict):
            raise TransitError(f"{path}: unexpected answer")
        return data

    async def find(self, query: str) -> Place | None:
        data = await self._get("locations", {"query": query, "type": "station"})
        for raw in data.get("stations") or []:
            p = _place(raw)
            if p and p.id:
                return p
        return None

    async def nearest(self, lat: float, lon: float) -> Place | None:
        found = await self.nearby(lat, lon, 1)
        return found[0] if found else None

    async def nearby(self, lat: float, lon: float, limit: int = 4) -> list[Place]:
        """The stops nearest to a position, the nearest first."""
        data = await self._get("locations", {"x": f"{lat:.6f}", "y": f"{lon:.6f}", "type": "station"})
        found = [p for p in (_place(raw) for raw in data.get("stations") or []) if p and p.id]
        return sorted(found, key=lambda p: p.distance if p.distance is not None else 1e9)[:limit]

    async def connections(self, origin: str, destination: str, when: datetime | None, arrive_by: bool,
                          limit: int = 3) -> list[Connection]:
        params: dict[str, Any] = {"from": origin, "to": destination, "limit": limit}
        if when:
            local = when.astimezone(ZURICH)
            params |= {"date": local.strftime("%Y-%m-%d"), "time": local.strftime("%H:%M"),
                       "isArrivalTime": 1 if arrive_by else 0}
        data = await self._get("connections", params)
        return [c for c in (read_connection(raw) for raw in data.get("connections") or []) if c]

    async def departures(self, station: str, when: datetime | None, limit: int = 6) -> tuple[Place | None, list[Departure]]:
        params: dict[str, Any] = {"limit": limit}
        params["id" if station.isdigit() else "station"] = station
        if when:
            params["datetime"] = when.astimezone(ZURICH).strftime("%Y-%m-%d %H:%M")
        data = await self._get("stationboard", params)
        place = _place(data.get("station"))
        return place, [d for d in (read_departure(raw) for raw in data.get("stationboard") or []) if d]

    async def aclose(self) -> None:
        await self.client.aclose()
