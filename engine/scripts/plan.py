#!/usr/bin/env python3
"""Dev helper: ask Plan and print journeys readably.
usage: plan.py FROM TO [YYYY-MM-DDTHH:MM] [key=value ...]   FROM/TO = 'st:…', 'lat,lon', or a search string
options: speed=1.3 stairs=ok|avoid|never wheelchair=1 margin=120 arrive=1 host=http://localhost:8080 steps=1 raw=1 onboard=TRIP@YYYY-MM-DD"""

import datetime, sys, zoneinfo
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from kante_client import Engine, KanteError, coord, pb, to_json, word  # noqa: E402

tz = lambda: zoneinfo.ZoneInfo("Europe/Zurich")
hm = lambda t: datetime.datetime.fromtimestamp(t, tz()).strftime("%H:%M:%S")
opt = lambda m, f: getattr(m, f) if m.HasField(f) else None
args = [a for a in sys.argv[1:] if "=" not in a or a.startswith("st:")]
kv = dict(a.split("=", 1) for a in sys.argv[1:] if "=" in a and not a.startswith("st:"))


def place(kante, s):
    if s.startswith("st:"):
        return pb.PlaceRef(id=s)
    try:
        lat, lon = map(float, s.split(","))
        return pb.PlaceRef(pos=coord(lat, lon))
    except ValueError:
        results = kante.search(q=s).results
        if not results:
            raise KanteError("NOT_FOUND", f"No place found for {s!r}")
        r = results[0]
        return pb.PlaceRef(id=r.id, pos=r.pos, name=r.name)


def plan(kante):
    req = pb.PlanRequest(
        to=place(kante, args[1]),
        options=pb.PlanOptions(
            walk_speed=float(kv.get("speed", 1.3)),
            stairs=pb.Stairs.Value("STAIRS_" + kv.get("stairs", "ok").upper()),
            escalators=kv.get("escalators", "1") == "1",
            wheelchair=kv.get("wheelchair", "0") == "1",
            transfer_margin_s=int(kv.get("margin", 0)),
            max_walk_min=float(kv.get("maxwalk", 20)),
        ),
    )
    if "onboard" in kv:
        req.onboard.trip_id, req.onboard.service_date = kv["onboard"].rsplit("@", 1)
    else:
        getattr(req, "from").CopyFrom(place(kante, args[0]))
    if len(args) > 2:
        req.time = int(datetime.datetime.fromisoformat(args[2]).replace(tzinfo=tz()).timestamp())
    if kv.get("arrive") == "1":
        req.arrive_by = True
    return kante.plan(req)


if len(args) < 2:
    sys.exit(__doc__)
try:
    with Engine(kv.get("host", "http://localhost:8080")) as kante:
        res = plan(kante)
except KanteError as e:
    sys.exit(str(e))
if kv.get("raw") == "1":
    sys.exit(print(to_json(res)))
print(
    f"{getattr(res, 'from').name} -> {res.to.name}   {len(res.journeys)} journeys in {res.took_ms:.1f} ms  realtime={res.realtime}"
)


def show(j):
    print(
        f"\n{hm(j.dep)} -> {hm(j.arr)}  {j.duration_s // 60} min  {j.transfers} changes  walk {j.walk_s // 60} min / {j.walk_m} m"
    )
    for leg in j.legs:
        if leg.WhichOneof("kind") == "walk":
            w = leg.walk
            extra = "".join(
                f" {k}={v}"
                for k, f in (
                    ("stairsUp", "stairs_up"),
                    ("stairsDown", "stairs_down"),
                    ("lifts", "lifts"),
                    ("escalators", "escalators"),
                )
                if (v := getattr(w, f))
            )
            print(
                f"   walk[{word(pb.WalkKind, w.kind)}] {hm(w.dep)}-{hm(w.arr)} {w.duration_s}s {w.distance_m}m{extra} "
                f"slack={opt(w, 'slack_s')} off={opt(w, 'official_min_s')} {'APPROX' if w.approximate else ''} {getattr(w, 'from').name} -> {w.to.name}"
            )
            if kv.get("steps") == "1" and w.steps:
                print("\n".join(f"        - {s.text}  ({s.dist_m} m, {s.dur_s} s)" for s in w.steps))
        else:
            r, f, t = leg.ride, getattr(leg.ride, "from"), leg.ride.to
            q, late = f.quay, f.dep - f.aimed_dep if f.live and f.HasField("aimed_dep") else 0
            print(
                f"   {r.line.category} {r.line.name} -> {r.headsign}  {hm(f.dep)}{'%+d' % late if late else ''} {q.station_name} "
                f"[{word(pb.QuayNoun, q.noun)} {q.label}{q.sectors} L{opt(q, 'level')} {word(pb.QuayPrecision, q.precision)}] "
                f"{q.side.text} towards {opt(r, 'towards')} => {hm(t.arr)} {t.quay.station_name} [{t.quay.label}] "
                f"{len(r.intermediate)} stops {word(pb.LiveState, r.live)}{' STAY' if r.stay_on_board else ''}{' ONBOARD' if r.onboard else ''}"
            )
    for a in j.alerts:
        print(f"   ! {word(pb.AlertSeverity, a.severity)}: {a.text}")


for j in res.journeys:
    show(j)
if res.HasField("walk_only"):
    print("\nWALK ONLY:")
    show(res.walk_only)
