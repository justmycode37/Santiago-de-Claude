#!/usr/bin/env python3
"""Compare archived Kante Due answers with measured Ist-Daten, or archive live Due answers.
  python3 -I due_compare.py ARCHIVE_DIR ISTDATEN_DIR [--days YYYY-MM-DD,...]
  python3 -I due_compare.py archive DIR [--engine URL] [--poll 60] [--stations 12] [--keep 28] [--all] [--once]
"""
import argparse, collections, csv, datetime as dt, gzip, importlib.util
import json, os, signal, sys, time, unicodedata, zlib
from pathlib import Path

HERE = os.path.dirname(os.path.abspath(__file__))
BUCKETS = [(0, 120), (120, 300), (300, 600), (600, 1200), (1200, 1800)]
GZIP_MAGIC = bytes((0x1F, 0x8B, 0x08))
CHUNK = 1 << 16

CITIES = {
    "Bern": (7.425, 46.940, 7.455, 46.955), "Zürich": (8.525, 47.365, 8.555, 47.385),
    "Basel": (7.575, 47.545, 7.605, 47.565), "Genève": (6.130, 46.195, 6.160, 46.215),
    "Lausanne": (6.620, 46.510, 6.650, 46.525), "Luzern": (8.295, 47.040, 8.320, 47.055),
}
KEEP = (("tripId", "trip_id"), ("serviceDate", "service_date"), ("seq", "seq"), ("headsign", "headsign"), ("quayId", "quay_id"),
        ("aimedArr", "aimed_arr"), ("aimedDep", "aimed_dep"), ("arr", "arr"), ("dep", "dep"), ("forecastArr", "forecast_arr"),
        ("forecastDep", "forecast_dep"), ("profiled", "profiled"), ("delayS", "delay_s"), ("cancelled", "cancelled"), ("extra", "extra"))


def norm_line(s):
    s = unicodedata.normalize("NFKD", s or "").encode("ascii", "ignore").decode().lower()
    return "".join(c for c in s if c.isalnum())


def swiss_offset(utc):
    def last_sunday(y, m):
        d = dt.datetime(y, m + 1, 1, tzinfo=dt.timezone.utc) - dt.timedelta(days=1)
        return d - dt.timedelta(days=(d.weekday() + 1) % 7)
    y = utc.year
    return 2 if last_sunday(y, 3).replace(hour=1) <= utc < last_sunday(y, 10).replace(hour=1) else 1


def local_minute(unix):
    u = dt.datetime.fromtimestamp(unix, dt.timezone.utc)
    return (u + dt.timedelta(hours=swiss_offset(u))).strftime("%d.%m.%Y %H:%M")


def unix_of(local):
    fmt = "%d.%m.%Y %H:%M:%S" if len(local) > 16 else "%d.%m.%Y %H:%M"
    naive = dt.datetime.strptime(local, fmt)
    for off in (1, 2):
        u = naive.replace(tzinfo=dt.timezone(dt.timedelta(hours=off)))
        if swiss_offset(u.astimezone(dt.timezone.utc)) == off:
            return int(u.timestamp())
    return int(naive.replace(tzinfo=dt.timezone(dt.timedelta(hours=1))).timestamp())


def station_of_quay(quay, fallback):
    p = (quay or "").split("sloid:")
    if len(p) == 2 and p[1].split(":")[0].isdigit():
        return 8500000 + int(p[1].split(":")[0])
    return fallback


def inflate(data, pos, end):
    d, out = zlib.decompressobj(31), []
    try:
        while pos < end and not d.eof:
            nxt = min(pos + CHUNK, end)
            out.append(d.decompress(data[pos:nxt]))
            pos = nxt
    except zlib.error:
        return None, False, pos
    return b"".join(out), d.eof, pos - len(d.unused_data)


def member_starts(raw, pos):
    return len(raw) < pos + 10 or 0x1F in raw[pos + 3:pos + 10] or (raw[pos + 3] in (0, 8) and raw[pos + 8] in (0, 2, 4))


def gzip_lines(path):
    with open(path, "rb") as f:
        raw = f.read()
    data, pos = memoryview(raw), 0
    while pos < len(raw):
        text, whole, nxt = inflate(data, pos, len(raw))
        if not whole:
            nxt = raw.find(GZIP_MAGIC, pos + 1)
            while nxt >= 0 and not (member_starts(raw, nxt) and (nxt >= pos + 10 or inflate(data, nxt, len(raw))[1])):
                nxt = raw.find(GZIP_MAGIC, nxt + 1)
            nxt = len(raw) if nxt < 0 else nxt
            end = nxt
            while end - 1 > pos and raw[end - 1] == 0x1F or end - 2 > pos and raw[end - 2:end] == GZIP_MAGIC[:2]:
                end -= 1 if raw[end - 1] == 0x1F else 2
            text = inflate(data, pos, end)[0] or b""
            text = text[: text.rfind(b"\n") + 1]
            print(f"due_compare: {path}: a damaged gzip member at byte {pos}, read up to byte {nxt}", file=sys.stderr)
        yield from text.splitlines()
        pos = nxt


def load_archive(path, days):
    preds = collections.defaultdict(list)
    for name in sorted(os.listdir(path)):
        if not name.startswith("due-") or (days and name[4:14] not in days):
            continue
        for line in gzip_lines(os.path.join(path, name)):
            try:
                rec = json.loads(line)
            except ValueError:
                continue
            if not isinstance(rec, dict) or "due" not in rec:
                continue
            for d in rec["due"]:
                if not d.get("aimedArr") or not d.get("arr") or d.get("cancelled") or d.get("live") not in ("observed", "predicted") or d.get("seq") == 0:
                    continue
                key = (d["serviceDate"], station_of_quay(d.get("quayId"), rec.get("uic")), norm_line(d.get("line")), local_minute(d["aimedArr"]))
                preds[key].append({"t": rec["t"], "arr": d["arr"], "raw": d.get("forecastArr") or d["arr"], "profiled": bool(d.get("profiled")),
                                   "live": d["live"], "mode": d.get("mode") or "other"})
    return preds


def istdaten_file(cache, day):
    p = os.path.join(cache, f"{day}_istdaten.csv")
    if not os.path.exists(p):
        spec = importlib.util.spec_from_file_location("ist_daten_hops", os.path.join(HERE, "ist_daten_hops.py"))
        assert spec and spec.loader
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        links = mod.discover_links()
        if day not in links:
            raise SystemExit(f"Ist-Daten for {day} is not published (yet)")
        mod.download(links[day], p)
    return p


def measured(cache, day, keys):
    want = {k for k in keys if k[0] == day}
    if not want:
        return {}
    out = {}
    with open(istdaten_file(cache, day), encoding="utf-8", newline="") as f:
        rd = csv.reader(f, delimiter=";")
        ix = {c: i for i, c in enumerate(next(rd))}
        for r in rd:
            if r[ix["FAELLT_AUS_TF"]].lower() == "true" or not r[ix["ANKUNFTSZEIT"]]:
                continue
            bpuic = r[ix["BPUIC"]]
            st = station_of_quay(r[ix["SLOID"]], int(bpuic[:7]) if bpuic[:7].isdigit() else None)
            k = (day, st, norm_line(r[ix["LINIEN_TEXT"]]), r[ix["ANKUNFTSZEIT"]][:16])
            if k in want and r[ix["AN_PROGNOSE"]]:
                out[k] = (r[ix["AN_PROGNOSE_STATUS"]] or "UNBEKANNT", unix_of(r[ix["AN_PROGNOSE"]]))
    return out


def q(xs, p):
    s = sorted(xs)
    return s[min(len(s) - 1, int(p * (len(s) - 1) + 0.5))] if s else float("nan")


def run_archive(argv):
    sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "kante" / "tools"))
    from kante_client import Engine, coord, pb, word

    ap = argparse.ArgumentParser()
    ap.add_argument("dir")
    ap.add_argument("--engine", default="http://127.0.0.1:8080")
    ap.add_argument("--poll", type=int, default=60)
    ap.add_argument("--stations", type=int, default=12)
    ap.add_argument("--keep", type=int, default=28)
    ap.add_argument("--all", action="store_true")
    ap.add_argument("--once", action="store_true")
    a = ap.parse_args(argv)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    os.makedirs(a.dir, exist_ok=True)
    kante = Engine(a.engine, timeout=60)
    live_states = (pb.LIVE_STATE_OBSERVED, pb.LIVE_STATE_PREDICTED)

    def stations_in(box):
        w, s, e, n = box
        found = set()
        for i in range(3):
            for j in range(3):
                req = pb.DueRequest(near=coord(round(s + (n - s) * (i + 0.5) / 3, 5), round(w + (e - w) * (j + 0.5) / 3, 5)),
                                    radius=400, before=0, after=3600, limit=200)
                for d in kante.due(req).due:
                    u = station_of_quay(d.quay_id, None)
                    if u:
                        found.add(u)
        return sorted(found)

    def present(m, f):
        try:
            return m.HasField(f)
        except ValueError:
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

    stations = [str(u) for box in CITIES.values() for u in stations_in(box)[: a.stations]]
    print(f"due_archive: {len(stations)} stations every {a.poll} s -> {a.dir}", flush=True)
    while True:
        start, day, n, kept, lines = time.time(), dt.date.today().isoformat(), 0, 0, []
        for sid in stations:
            try:
                d = kante.due(station=sid, before=0, after=1800, limit=200)
            except Exception as e:
                lines.append(json.dumps({"recv": time.time(), "station": sid, "error": str(e)}) + "\n")
                continue
            due = [cut(x) for x in d.due if a.all or x.live_info.state in live_states]
            lines.append(json.dumps({"t": d.t, "recv": time.time(), "station": sid, "uic": int(sid),
                                     "complete": d.complete, "due": due}, ensure_ascii=False) + "\n")
            n += 1
            kept += len(due)
        with open(os.path.join(a.dir, f"due-{day}.jsonl.gz"), "ab") as f:
            f.write(gzip.compress("".join(lines).encode("utf-8")))
        cutoff = (dt.date.today() - dt.timedelta(days=a.keep)).isoformat()
        for name in os.listdir(a.dir):
            if name.startswith("due-") and name[4:14] < cutoff:
                os.remove(os.path.join(a.dir, name))
        if a.once:
            print(f"due_archive: {n} stations, {kept} runs kept", flush=True)
            return
        time.sleep(max(1, a.poll - (time.time() - start)))


def main():
    if len(sys.argv) > 1 and sys.argv[1] == "archive":
        return run_archive(sys.argv[2:])
    ap = argparse.ArgumentParser()
    ap.add_argument("archive")
    ap.add_argument("istdaten")
    ap.add_argument("--days", default="")
    a = ap.parse_args()
    days = [d for d in a.days.split(",") if d]
    preds = load_archive(a.archive, days)
    days = days or sorted({k[0] for k in preds})
    truth = {}
    for d in days:
        truth.update(measured(a.istdaten, d, preds.keys()))
    n_pred = sum(len(v) for v in preds.values())
    real = {k: v for k, v in truth.items() if v[0] == "REAL"}
    est = {k: v for k, v in truth.items() if v[0] == "GESCHAETZT"}
    print(f"# Due arrivals against Ist-Daten, {days[0]} … {days[-1]}\n")
    print(f"archived predictions of live runs: {n_pred:,} ({len(preds):,} runs at a station); runs found in Ist-Daten: "
          f"{len(truth):,} ({100 * len(truth) / max(1, len(preds)):.1f}%), of which measured (REAL) {len(real):,}, estimated {len(est):,}\n")

    prof, allerr, esterr = collections.defaultdict(lambda: ([], [])), collections.defaultdict(list), collections.defaultdict(list)
    for k, ps in preds.items():
        for p in ps:
            for src, is_est in ((real, False), (est, True)):
                if k not in src:
                    continue
                actual = src[k][1]
                b = next((f"{lo // 60}–{hi // 60} min" for lo, hi in BUCKETS if lo <= actual - p["t"] < hi), None)
                if not b:
                    continue
                if is_est:
                    esterr[b].append(abs(p["arr"] - actual))
                    continue
                allerr[(b, p["live"])].append(abs(p["arr"] - actual))
                allerr[(b, "mode:" + p["mode"])].append(abs(p["arr"] - actual))
                if p["profiled"]:
                    prof[b][0].append(abs(p["arr"] - actual))
                    prof[b][1].append(abs(p["raw"] - actual))
    print("## Profiled vs the forecast's own time, said at the same instant (|error| s, against REAL)\n")
    print("| horizon | n | profiled MAE / p50 / p90 | forecast MAE / p50 / p90 | profiled closer |\n|---|---:|---|---|---:|")
    for lo, hi in BUCKETS:
        b = f"{lo // 60}–{hi // 60} min"
        pe, re_ = prof[b]
        if pe:
            closer = sum(x < y for x, y in zip(pe, re_)) / len(pe)
            print(f"| {b} | {len(pe):,} | {sum(pe) / len(pe):.0f} / {q(pe, .5):.0f} / {q(pe, .9):.0f} | "
                  f"{sum(re_) / len(re_):.0f} / {q(re_, .5):.0f} / {q(re_, .9):.0f} | {100 * closer:.0f}% |")
    groups = sorted({g for _, g in allerr})
    print("\n## Arrival error of every live run, as an interval (|error| s: p50 / p80 / p90, against REAL)\n")
    print("| horizon | " + " | ".join(groups) + " |\n|---|" + "---|" * len(groups))
    for lo, hi in BUCKETS:
        b = f"{lo // 60}–{hi // 60} min"
        cells = [f"{q(xs, .5):.0f} / {q(xs, .8):.0f} / {q(xs, .9):.0f} (n {len(xs):,})" if (xs := allerr.get((b, g))) else "-" for g in groups]
        print(f"| {b} | " + " | ".join(cells) + " |")
    print("\n## Against rows Ist-Daten marks estimated (GESCHAETZT): not measurements, shown apart\n")
    for lo, hi in BUCKETS:
        b = f"{lo // 60}–{hi // 60} min"
        if (xs := esterr.get(b)):
            print(f"- {b}: n {len(xs):,}, p50 {q(xs, .5):.0f} s, p90 {q(xs, .9):.0f} s")


if __name__ == "__main__":
    main()
