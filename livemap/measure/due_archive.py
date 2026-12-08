"""Archive what the engine's Due says, as it says it, for later comparison with what was measured (due_compare.py and
archive/docs/ar-recognition-plan.md, step 2). Runs next to the engine on the server (deploy/units/kante-due-archive.service).

Every POLL_S seconds, for the stations inside the city boxes below (the first STATIONS of each, in a fixed order),
asks Due for the next 30 minutes and appends one JSON line per station to DIR/due-YYYY-MM-DD.jsonl.gz, each poll's lines
written at once as one whole gzip member (so a stop mid-poll loses that poll, never the file):
{"t": engine time, "recv": wall clock, "station": "<id>", "uic": 85xxxxx, "due": [...]}, each entry cut to what the
comparison needs, under the names and words of the engine's JSON API's day (as
kante_client.word() says them), so older files read the same. Only runs with live data are kept unless --all is given. Files older than KEEP_DAYS are deleted.

    python3 -I due_archive.py DIR [--engine http://127.0.0.1:8080] [--poll 60] [--stations 12] [--keep 28] [--all] [--once]
"""
import argparse, datetime as dt, gzip, json, os, signal, sys, time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "kante" / "tools"))
from kante_client import Engine, coord, pb, word  # noqa: E402

CITIES = {  # w,s,e,n (as archive/livemap/measure/identify_sim.py): bus and tram stops of the city centres
    "Bern": (7.425, 46.940, 7.455, 46.955), "Zürich": (8.525, 47.365, 8.555, 47.385), "Basel": (7.575, 47.545, 7.605, 47.565),
    "Genève": (6.130, 46.195, 6.160, 46.215), "Lausanne": (6.620, 46.510, 6.650, 46.525), "Luzern": (8.295, 47.040, 8.320, 47.055),
}
# the fields kept: (as the archive names them, the Due field)
KEEP = (("tripId", "trip_id"), ("serviceDate", "service_date"), ("seq", "seq"), ("headsign", "headsign"), ("quayId", "quay_id"),
        ("aimedArr", "aimed_arr"), ("aimedDep", "aimed_dep"), ("arr", "arr"), ("dep", "dep"), ("forecastArr", "forecast_arr"),
        ("forecastDep", "forecast_dep"), ("profiled", "profiled"), ("delayS", "delay_s"), ("cancelled", "cancelled"),
        ("extra", "extra"))
LIVE = (pb.LIVE_STATE_OBSERVED, pb.LIVE_STATE_PREDICTED)


def stations_in(kante, box, t=None):
    """UIC numbers of the stations with boarding points in a box: Due around a 3 x 3 grid of points, each
    boarding point's SLOID ("ch:1:sloid:7000:1:2") naming its station."""
    w, s, e, n = box
    found = set()
    for i in range(3):
        for j in range(3):
            lat, lon = s + (n - s) * (i + 0.5) / 3, w + (e - w) * (j + 0.5) / 3
            req = pb.DueRequest(near=coord(round(lat, 5), round(lon, 5)), radius=400, before=0, after=3600, limit=200)
            if t:
                req.t = t
            for d in kante.due(req).due:
                p = d.quay_id.split("sloid:")
                if len(p) == 2 and p[1].split(":")[0].isdigit():
                    found.add(8500000 + int(p[1].split(":")[0]))
    return sorted(found)


def present(m, f):
    """Whether a message has a field: an optional one when set, any other always."""
    try:
        return m.HasField(f)
    except ValueError:  # (a field without presence)
        return True


def cut(d):
    out = {k: getattr(d, f) for k, f in KEEP if present(d, f)}
    out["state"] = word(pb.DueState, d.state) or None
    out = {k: v for k, v in out.items() if v is not None and v != ""}
    out["line"] = d.line.name or None
    out["mode"] = word(pb.Mode, d.line.mode) or None
    li = d.live_info
    out["live"] = word(pb.LiveState, li.state) or None
    if li.HasField("observed_seq"):
        out["observedSeq"], out["observedKind"] = li.observed_seq, word(pb.ObservedKind, li.observed_kind) or None
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("dir")
    ap.add_argument("--engine", default="http://127.0.0.1:8080")
    ap.add_argument("--poll", type=int, default=60)
    ap.add_argument("--stations", type=int, default=12, help="stations per city")
    ap.add_argument("--keep", type=int, default=28, help="days of files kept")
    ap.add_argument("--all", action="store_true", help="keep timetable-only runs too")
    ap.add_argument("--once", action="store_true", help="one poll, then stop (a check)")
    a = ap.parse_args()
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))  # systemctl stop: unwind and exit cleanly, not mid-write
    os.makedirs(a.dir, exist_ok=True)
    kante = Engine(a.engine, timeout=60)
    stations = []
    for box in CITIES.values():
        stations += [str(u) for u in stations_in(kante, box)[: a.stations]]
    print(f"due_archive: {len(stations)} stations every {a.poll} s -> {a.dir}", flush=True)
    while True:
        start = time.time()
        day = dt.date.today().isoformat()
        n = kept = 0
        lines = []
        for sid in stations:
            try:
                d = kante.due(station=sid, before=0, after=1800, limit=200)
            except Exception as e:  # a gap is itself a finding: written down
                lines.append(json.dumps({"recv": time.time(), "station": sid, "error": str(e)}) + "\n")
                continue
            due = [cut(x) for x in d.due if a.all or x.live_info.state in LIVE]
            lines.append(json.dumps({"t": d.t, "recv": time.time(), "station": sid, "uic": int(sid),
                                     "complete": d.complete, "due": due}, ensure_ascii=False) + "\n")
            n += 1
            kept += len(due)
        blob = gzip.compress("".join(lines).encode("utf-8"))
        with open(os.path.join(a.dir, f"due-{day}.jsonl.gz"), "ab") as f:
            f.write(blob)
        cutoff = (dt.date.today() - dt.timedelta(days=a.keep)).isoformat()
        for name in os.listdir(a.dir):
            if name.startswith("due-") and name[4:14] < cutoff:
                os.remove(os.path.join(a.dir, name))
        if a.once:
            print(f"due_archive: {n} stations, {kept} runs kept", flush=True)
            return
        time.sleep(max(1, a.poll - (time.time() - start)))


if __name__ == "__main__":
    main()
