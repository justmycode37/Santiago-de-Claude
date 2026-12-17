#!/usr/bin/env python3
"""Train/evaluate Ist-Daten hop & dwell profiles, or compare/archive Kante Due answers.
Usage: ist_daten_hops.py --days 15 --cache DIR [--out DIR] [--write-profile] [--keep-raw]
       ist_daten_hops.py compare ARCHIVE_DIR ISTDATEN_DIR [--days YYYY-MM-DD,...]
       ist_daten_hops.py archive DIR [--engine URL] [--poll 60] [--stations 12] [--keep 28] [--all] [--once]"""
import argparse, csv, datetime as dt, gzip, json, os, re, signal, sys, time, unicodedata, urllib.request, zlib
from array import array
from collections import Counter, defaultdict
from multiprocessing import Pool
from pathlib import Path

DATASET_PAGES = [f"https://data.opentransportdata.swiss/{lg}/dataset/ist-daten-v2" for lg in ("en", "de")]
UA, FORMAT, MIN_N, MAX_DUR, SHORT = "Mozilla/5.0 (research script; ist_daten_hops.py)", "v3", 5, 7200, 120
CSV_COLS = ("BETRIEBSTAG FAHRT_BEZEICHNER BETREIBER_ABK PRODUKT_ID BPUIC ANKUNFTSZEIT AN_PROGNOSE AN_PROGNOSE_STATUS "
            "ABFAHRTSZEIT AB_PROGNOSE AB_PROGNOSE_STATUS DURCHFAHRT_TF FAELLT_AUS_TF ZUSATZFAHRT_TF SLOID").split()
MODES, BUCKETS = ["train", "tram", "bus", "other"], [(0, 120), (120, 300), (300, 600), (600, 1200), (1200, 1800)]
GZIP_MAGIC, CHUNK, _base = bytes((0x1F, 0x8B, 0x08)), 1 << 16, {}
CITIES = {"Bern": (7.425, 46.940, 7.455, 46.955), "Zürich": (8.525, 47.365, 8.555, 47.385), "Basel": (7.575, 47.545, 7.605, 47.565),
          "Genève": (6.130, 46.195, 6.160, 46.215), "Lausanne": (6.620, 46.510, 6.650, 46.525), "Luzern": (8.295, 47.040, 8.320, 47.055)}
KEEP = (("tripId", "trip_id"), ("serviceDate", "service_date"), ("seq", "seq"), ("headsign", "headsign"), ("quayId", "quay_id"),
        ("aimedArr", "aimed_arr"), ("aimedDep", "aimed_dep"), ("arr", "arr"), ("dep", "dep"), ("forecastArr", "forecast_arr"),
        ("forecastDep", "forecast_dep"), ("profiled", "profiled"), ("delayS", "delay_s"), ("cancelled", "cancelled"), ("extra", "extra"))

def pct(a, b, d=1):
    return f"{100 * a / max(1, b):.{d}f}%"
def md_table(headers, align, rows):
    sep = "|" + "|".join("---:" if c == "r" else "---" for c in align) + "|"
    return "\n".join(["| " + " | ".join(headers) + " |", sep, *("| " + " | ".join(map(str, r)) + " |" for r in rows)])
def parse_args(argv, pos, flags):
    ap = argparse.ArgumentParser()
    for p in pos:
        ap.add_argument(p)
    for f, v in flags:
        ap.add_argument(f, **(v if isinstance(v, dict) else {"action": "store_true"} if isinstance(v, bool)
                              else {"type": int, "default": v} if isinstance(v, int) else ({"default": v} if v is not None else {})))
    return ap, ap.parse_args(argv)
def mode_of(prod):
    return {"zug": "train", "tram": "tram", "bus": "bus"}.get(prod.strip().lower(), "other")
def http_get(url, timeout=60):
    return urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": UA}), timeout=timeout)
def discover_links():
    last, pat = None, r'https://data\.opentransportdata\.swiss/dataset/[^"\s]*?/download/(\d{4}-\d{2}-\d{2})_istdaten\.csv'
    for page in DATASET_PAGES:
        try:
            if links := {m.group(1): m.group(0) for m in re.finditer(pat, http_get(page).read().decode("utf-8", "replace"))}:
                return links
        except Exception as e:
            last = e
    raise SystemExit(f"could not find Ist-Daten download links ({last})")
def pick_days(links, n, end=None):
    days = [d for d in sorted(links) if not end or d <= end][-n:]
    for a, b in (p for p in zip(days, days[1:]) if (dt.date.fromisoformat(p[1]) - dt.date.fromisoformat(p[0])).days != 1):
        print(f"warning: gap between {a} and {b} in the available days", file=sys.stderr)
    return days
def download(url, dest):
    tmp = dest + ".part"
    with http_get(url, timeout=120) as r, open(tmp, "wb") as f:
        while chunk := r.read(1 << 20):
            f.write(chunk)
    os.replace(tmp, dest)
def tsec(s):
    if not s:
        return None
    b = _base.get(s[:10]) or _base.setdefault(s[:10], dt.date(int(s[6:10]), int(s[3:5]), int(s[:2])).toordinal() * 86400)
    return b + int(s[11:13]) * 3600 + int(s[14:16]) * 60 + (int(s[17:19]) if len(s) > 16 else 0)
def station_uic(sloid, bpuic):
    p = sloid.split(":") if sloid.startswith("ch:1:sloid:") else ()
    return str(8500000 + int(p[3])) if len(p) > 3 and p[3].isdigit() and int(p[3]) < 100000 else (bpuic[:7] if len(bpuic) == 9 else bpuic)
def station_of_quay(quay, fallback):
    p = (quay or "").split("sloid:")
    return 8500000 + int(p[1].split(":")[0]) if len(p) == 2 and p[1].split(":")[0].isdigit() else fallback
def q(xs, p):
    s = sorted(xs)
    return s[min(len(s) - 1, int(p * (len(s) - 1) + 0.5))] if s else float("nan")
def reduce_day(args):
    day, url, cache, keep_raw = args
    comp, statf = os.path.join(cache, f"{day}.{FORMAT}.tsv.gz"), os.path.join(cache, f"{day}.{FORMAT}.stats.json")
    if os.path.exists(comp) and os.path.exists(statf):
        return day, "cached"
    raw, t0 = Path(cache, "raw", f"{day}_istdaten.csv"), time.time()
    raw.parent.mkdir(parents=True, exist_ok=True)
    if not raw.exists():
        download(url, str(raw))
    t1 = time.time()
    ev, hopst, hours_ev = defaultdict(lambda: [0, 0, 0, 0]), defaultdict(lambda: [0, 0, 0, 0, 0]), defaultdict(lambda: [0, 0])
    status, prods, skip, seen_ids, reappear, nrows, cur_id, cur_rows = Counter(), Counter(), Counter(), set(), 0, 0, None, []
    with open(raw, encoding="utf-8", newline="") as f, gzip.open(comp + ".tmp", "wt", encoding="utf-8", compresslevel=6) as out:
        def emit(kind, mode, a, b, t, s, ac, err):
            if 0 <= s <= MAX_DUR and 0 <= ac <= MAX_DUR:
                out.write(f"{kind}\t{mode}\t{a}\t{b}\t{(t % 86400) // 3600}\t{s}\t{ac}\n")
            else:
                skip[err] += 1
        def flush(rows):
            mode = rows[0][0] if rows else ""
            rows.sort(key=lambda r: r[6] if r[6] is not None else (r[4] or 0))
            for p, r in ((p, r) for p, r in zip(rows, rows[1:]) if not p[3] and not r[3]):
                if p[6] is not None and r[4] is not None:
                    sdur, hs = r[4] - p[6], hopst[mode]
                    hs[0], hs[1], hs[4] = hs[0] + 1, hs[1] + (sdur == 0), hs[4] + (sdur < 0)
                    if p[7] is not None and r[5] is not None:
                        hs[2], hs[3] = hs[2] + 1, hs[3] + (sdur == 0)
                        emit("H", mode, p[2], r[2], p[6], sdur, r[5] - p[7], "hop_out_of_range")
                if None not in p[4:8]:
                    emit("D", mode, p[2], r[2], p[4], p[6] - p[4], p[7] - p[5], "dwell_out_of_range")
        rd = csv.reader(f, delimiter=";")
        header = next(rd)
        iBT, iFB, iOP, iPR, iBP, iSA, iAA, iAS, iSD, iAD, iDS, iPT, iCX, iXT, iSL = (header.index(c) for c in CSV_COLS)
        for nrows, row in enumerate(rd, 1):
            if len(row) <= iXT:
                skip["short_row"] += 1
                continue
            if (jid := row[iBT] + "|" + row[iFB]) != cur_id:
                flush(cur_rows)
                cur_rows, reappear, cur_id = [], reappear + (jid in seen_ids), jid
                seen_ids.add(jid)
            bp = station_uic(row[iSL] if len(row) > iSL else "", row[iBP])
            if reason := ("non_swiss_stop" if not bp.startswith("85") else "pass_through" if row[iPT] == "true"
                          else "extra_journey_row" if row[iXT] == "true" else None):
                skip[reason] += 1
                continue
            cancelled, mode, op = row[iCX] == "true", mode_of(row[iPR]), row[iOP]
            skip["cancelled_row"] += cancelled
            prods[row[iPR]] += 1
            sa, sd = tsec(row[iSA]), tsec(row[iSD])
            aa, ad = (tsec(row[iAA]) if row[iAS] == "REAL" else None), (tsec(row[iAD]) if row[iDS] == "REAL" else None)
            for tag, idx, sched, act, st in (("arr", 0, sa, aa, row[iAS]), ("dep", 2, sd, ad, row[iDS])):
                if sched is not None:
                    status[(tag, st)] += 1
                    if not cancelled:
                        e, h = ev[(mode, op)], hours_ev[(sched % 86400) // 3600]
                        e[idx], e[idx + 1], h[0], h[1] = e[idx] + 1, e[idx + 1] + (act is not None), h[0] + 1, h[1] + (act is not None)
            cur_rows.append((mode, op, bp, cancelled, sa, aa, sd, ad))
        flush(cur_rows)
    os.replace(comp + ".tmp", comp)
    Path(statf).write_text(json.dumps({
        "day": day, "rows": nrows, "journey_chunks_reappearing": reappear, "events": {f"{m}|{o}": v for (m, o), v in ev.items()},
        "hops": dict(hopst), "skip": {k: v for k, v in skip.items() if v}, "status": {f"{k[0]}|{k[1]}": v for k, v in status.items()},
        "products": dict(prods), "hours": {str(k): v for k, v in hours_ev.items()}, "download_s": round(t1 - t0, 1), "reduce_s": round(time.time() - t1, 1),
    }), encoding="utf-8")
    if not keep_raw:
        raw.unlink()
    return day, f"ok {nrows} rows, dl {t1 - t0:.0f}s, reduce {time.time() - t1:.0f}s"
def day_type(day):
    return min(2, max(0, dt.date.fromisoformat(day).weekday() - 4))
def read_lines(cache, day, kind):
    with gzip.open(os.path.join(cache, f"{day}.{FORMAT}.tsv.gz"), "rt", encoding="utf-8") as f:
        yield from (line.rstrip("\n").split("\t")[1:] for line in f if line[0] == kind)
def keys(a, b, h, d):
    k2 = int(a) * 100000000 + int(b)
    coarse = 0 if h < 6 else 1 if h < 9 else 2 if h < 16 else 3 if h < 19 else 4
    return k2 * 72 + d * 24 + h, k2 * 15 + d * 5 + coarse, k2
class Profile:
    def __init__(self):
        self.raw, self.med, self.n = [defaultdict(lambda: array("h")) for _ in range(3)], None, None
    def add(self, ks, dur):
        for r, k in zip(self.raw, ks):
            r[k].append(dur)
    def freeze(self):
        meds = [{k: (round(s[n // 2] if n % 2 else (s[n // 2 - 1] + s[n // 2]) / 2), n)
                 for k in list(r) if (n := len(a := r.pop(k))) >= MIN_N and (s := sorted(a))} for r in self.raw]
        self.med, self.n, self.raw = [{k: v[0] for k, v in m.items()} for m in meds], [{k: v[1] for k, v in m.items()} for m in meds], None
    def predict(self, ks, fallback, scheme):
        i = 0 if scheme == "hourly" else 1
        if scheme != "pair" and (v := self.med[i].get(ks[i])) is not None:
            return v, 0
        return (v, 1) if (v := self.med[2].get(ks[2])) is not None else (fallback, 2)
class Acc:
    def __init__(self):
        self.abs, self.sgn = defaultdict(lambda: array("i")), defaultdict(float)
    def add(self, groups, e):
        for g in groups:
            self.abs[g].append(abs(e))
            self.sgn[g] += e
    def summary(self, g):
        if not (a := self.abs[g]):
            return None
        n = len(a)
        return {"n": n, "mae": sum(a) / n, "median": q(a, 0.5), "p90": q(a, 0.9), "within30": sum(x <= 30 for x in a) / n, "bias": self.sgn[g] / n}
def evaluate(kind, train_days, test_days, cache):
    prof, t0, ntrain, schemes = Profile(), time.time(), 0, ("hourly", "coarse", "pair")
    for ntrain, (d, (_, a, b, h, _, adur)) in enumerate(((day_type(day), r) for day in train_days for r in read_lines(cache, day, kind)), 1):
        prof.add(keys(a, b, int(h), d), int(adur))
    prof.freeze()
    print(f"[{kind}] trained on {ntrain} samples, keys hourly={len(prof.med[0])} coarse={len(prof.med[1])} "
          f"pair={len(prof.med[2])} ({time.time() - t0:.0f}s)", flush=True)
    acc, levels, ntest = {s: Acc() for s in ("sched", *schemes)}, {s: Counter() for s in schemes}, 0
    for ntest, (d, (mode, a, b, h, sdur, adur)) in enumerate(((day_type(day), r) for day in test_days for r in read_lines(cache, day, kind)), 1):
        h, sdur, adur = int(h), int(sdur), int(adur)
        ks, sz = keys(a, b, h, d), (("short" if sdur <= SHORT else "long") if kind == "H" else ("zero" if sdur == 0 else "pos"))
        groups = ["all", f"mode:{mode}", sz, f"mode:{mode}|{sz}"] + (["sched=0s", f"mode:{mode}|sched=0s"] if sdur == 0 else [])
        acc["sched"].add(groups, sdur - adur)
        for s in schemes:
            p, lv = prof.predict(ks, sdur, s)
            levels[s][lv] += 1
            acc[s].add(groups, p - adur)
    print(f"[{kind}] evaluated {ntest} test samples", flush=True)
    return prof, acc, levels, ntrain, ntest
def fmt_table(acc, kind):
    subs = ("short", "long", "sched=0s") if kind == "H" else ("zero", "pos")
    groups = ["all", *(f"mode:{m}" for m in MODES), *subs, *(f"mode:{m}|{k}" for m in MODES for k in subs)]
    fmt = lambda x: f"{x['mae']:.1f} / {x['median']:.0f} / {x['p90']:.0f}"
    hdr = ["group", "n", "scheduled MAE / med / p90", "learned (hourly) MAE / med / p90",
           "learned (coarse) MAE / med / p90", "learned (pair only) MAE / med / p90", "within 30 s sched → hourly → pair"]
    rows = [[g, s["sched"]["n"], *(fmt(s[k]) for k in ("sched", "hourly", "coarse", "pair")),
             " → ".join(f"{100 * s[k]['within30']:.0f}%" for k in ("sched", "hourly", "pair"))]
            for g in groups if (s := {k: acc[k].summary(g) for k in acc})["sched"]]
    return md_table(hdr, "lrlllll", rows)
def write_profile(prof, path_prefix, kind, pair_only=False):
    path = f"{path_prefix}_{'hop' if kind == 'H' else 'dwell'}{'_paironly' if pair_only else ''}.csv.gz"
    with gzip.open(path, "wt", encoding="utf-8", compresslevel=9) as f:
        f.write("a,b,daytype,hour,n,median_s\n")
        f.writelines(f"{k // 100000000},{k % 100000000},*,*,{prof.n[2][k]},{m}\n" for k, m in sorted(prof.med[2].items()))
        if not pair_only:
            f.writelines(f"{k // 72 // 100000000},{k // 72 % 100000000},{k % 72 // 24},{k % 24},{prof.n[0][k]},{m}\n"
                         for k, m in sorted(prof.med[0].items()))
    return path, os.path.getsize(path)
def share_report(days, cache):
    bymode, byop, hopst = defaultdict(lambda: [0, 0, 0, 0]), defaultdict(lambda: [0, 0, 0, 0]), defaultdict(lambda: [0, 0, 0, 0, 0])
    skip, status, perday, reappear, vadd = Counter(), Counter(), {}, 0, lambda a, b: [x + y for x, y in zip(a, b)]
    for d in days:
        s = json.loads(Path(cache, f"{d}.{FORMAT}.stats.json").read_text(encoding="utf-8"))
        reappear += s["journey_chunks_reappearing"]
        perday[d] = [sum(v[0] + v[2] for v in s["events"].values()), sum(v[1] + v[3] for v in s["events"].values())]
        for k, v in s["events"].items():
            m, o = k.split("|", 1)
            bymode[m], byop[o] = vadd(bymode[m], v), vadd(byop[o], v)
        for m, v in s["hops"].items():
            hopst[m] = vadd(hopst[m], v)
        skip.update(s["skip"])
        status.update(s["status"])
    row4 = lambda name, v: [name, f"{v[0] + v[2]:,}", pct(v[1] + v[3], v[0] + v[2]), pct(v[1], v[0]), pct(v[3], v[2])]
    hrow = lambda name, v: [name, f"{v[0]:,}", f"{v[1]:,} ({pct(v[1], v[0])})", f"{v[2]:,}", f"{v[3]:,} ({pct(v[3], v[2])})"]
    all4, tt = [sum(x[i] for x in bymode.values()) for i in range(4)], [sum(hopst[m][i] for m in MODES) for i in range(5)]
    return {
        "modes": md_table(["mode", "stop events", "measured", "arrivals measured", "departures measured"], "lrrrr",
                          [*(row4(m, bymode[m]) for m in MODES if bymode[m][0] + bymode[m][2]), row4("**all**", all4)]),
        "ops": md_table(["operator", "stop events", "measured", "arrivals", "departures"], "lrrrr",
                        [row4(o, v) for o, v in sorted(byop.items(), key=lambda kv: -(kv[1][0] + kv[1][2]))[:10]]),
        "hops": md_table(["mode", "consecutive scheduled stop pairs", "scheduled duration 0 s", "pairs with both ends measured", "…of those scheduled 0 s"],
                         "lrrrr", [*(hrow(m, hopst[m]) for m in MODES if hopst[m][0]), hrow("**all**", tt)]),
        "perday": md_table(["day", "", "stop events", "measured"], "llrr",
                           [[d, dt.date.fromisoformat(d).strftime("%a"), f"{v[0]:,}", pct(v[1], v[0])] for d, v in perday.items()]),
        "status": md_table(["field / status", "count (non-cancelled & cancelled, non-extra, Swiss stops)"], "lr",
                           [[k.replace("|", " "), f"{v:,}"] for k, v in sorted(status.items())]),
        "skip": dict(skip), "reappear": reappear,
    }

# ---- Due archive & Ist-Daten comparison ----
def norm_line(s):
    return "".join(c for c in unicodedata.normalize("NFKD", s or "").encode("ascii", "ignore").decode().lower() if c.isalnum())
def swiss_offset(utc):
    last_sun = lambda m: (d := dt.datetime(utc.year, m + 1, 1, tzinfo=dt.timezone.utc) - dt.timedelta(days=1)) - dt.timedelta(days=(d.weekday() + 1) % 7)
    return 2 if last_sun(3).replace(hour=1) <= utc < last_sun(10).replace(hour=1) else 1
def local_minute(unix):
    u = dt.datetime.fromtimestamp(unix, dt.timezone.utc)
    return (u + dt.timedelta(hours=swiss_offset(u))).strftime("%d.%m.%Y %H:%M")
def unix_of(local):
    naive = dt.datetime.strptime(local, "%d.%m.%Y %H:%M:%S" if len(local) > 16 else "%d.%m.%Y %H:%M")
    cands = [naive.replace(tzinfo=dt.timezone(dt.timedelta(hours=h))) for h in (1, 2)]
    return int(next((u for h, u in zip((1, 2), cands) if swiss_offset(u.astimezone(dt.timezone.utc)) == h), cands[0]).timestamp())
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
    raw = Path(path).read_bytes()
    data, pos = memoryview(raw), 0
    while pos < len(raw):
        text, whole, nxt = inflate(data, pos, len(raw))
        if not whole:
            nxt = raw.find(GZIP_MAGIC, pos + 1)
            while nxt >= 0 and not (member_starts(raw, nxt) and (nxt >= pos + 10 or inflate(data, nxt, len(raw))[1])):
                nxt = raw.find(GZIP_MAGIC, nxt + 1)
            nxt = end = len(raw) if nxt < 0 else nxt
            while end - 1 > pos and raw[end - 1] == 0x1F or end - 2 > pos and raw[end - 2:end] == GZIP_MAGIC[:2]:
                end -= 1 if raw[end - 1] == 0x1F else 2
            text = (t := inflate(data, pos, end)[0] or b"")[: t.rfind(b"\n") + 1]
            print(f"due_compare: {path}: a damaged gzip member at byte {pos}, read up to byte {nxt}", file=sys.stderr)
        yield from text.splitlines()
        pos = nxt
def load_archive(path, days):
    preds = defaultdict(list)
    for name in (n for n in sorted(os.listdir(path)) if n.startswith("due-") and (not days or n[4:14] in days)):
        for line in gzip_lines(os.path.join(path, name)):
            try:
                rec = json.loads(line)
            except ValueError:
                continue
            for d in (rec.get("due", ()) if isinstance(rec, dict) else ()):
                if d.get("aimedArr") and d.get("arr") and not d.get("cancelled") and d.get("live") in ("observed", "predicted") and d.get("seq") != 0:
                    key = (d["serviceDate"], station_of_quay(d.get("quayId"), rec.get("uic")), norm_line(d.get("line")), local_minute(d["aimedArr"]))
                    preds[key].append({"t": rec["t"], "arr": d["arr"], "raw": d.get("forecastArr") or d["arr"],
                                       "profiled": bool(d.get("profiled")), "live": d["live"], "mode": d.get("mode") or "other"})
    return preds
def measured(cache, day, keys_):
    if not (want := {k for k in keys_ if k[0] == day}):
        return {}
    p = os.path.join(cache, f"{day}_istdaten.csv")
    if not os.path.exists(p):
        if day not in (links := discover_links()):
            raise SystemExit(f"Ist-Daten for {day} is not published (yet)")
        download(links[day], p)
    with open(p, encoding="utf-8", newline="") as f:
        rd = csv.reader(f, delimiter=";")
        ix = {c: i for i, c in enumerate(next(rd))}
        return {
            k: (r[ix["AN_PROGNOSE_STATUS"]] or "UNBEKANNT", unix_of(r[ix["AN_PROGNOSE"]]))
            for r in rd if r[ix["FAELLT_AUS_TF"]].lower() != "true" and r[ix["ANKUNFTSZEIT"]] and r[ix["AN_PROGNOSE"]]
            and (k := (day, station_of_quay(r[ix["SLOID"]], int(r[ix["BPUIC"]][:7]) if r[ix["BPUIC"]][:7].isdigit() else None),
                       norm_line(r[ix["LINIEN_TEXT"]]), r[ix["ANKUNFTSZEIT"]][:16])) in want
        }
def run_archive(argv):
    sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "kante" / "tools"))
    from kante_client import Engine, coord, pb, word
    _, a = parse_args(argv, ("dir",), (("--engine", "http://127.0.0.1:8080"), ("--poll", 60), ("--stations", 12), ("--keep", 28),
                                       ("--all", False), ("--once", False)))
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    os.makedirs(a.dir, exist_ok=True)
    kante, live_states = Engine(a.engine, timeout=60), (pb.LIVE_STATE_OBSERVED, pb.LIVE_STATE_PREDICTED)
    def cut(d):
        out = {k: v for k, f in KEEP if (not d.DESCRIPTOR.fields_by_name[f].has_presence or d.HasField(f)) and (v := getattr(d, f)) not in (None, "")}
        out.update(line=d.line.name or None, mode=word(pb.Mode, d.line.mode) or None, live=word(pb.LiveState, d.live_info.state) or None,
                   **({"state": st} if (st := word(pb.DueState, d.state)) else {}),
                   **({"observedSeq": d.live_info.observed_seq, "observedKind": word(pb.ObservedKind, d.live_info.observed_kind) or None}
                      if d.live_info.HasField("observed_seq") else {}))
        return out
    stations = [str(u) for w, s, e, n in CITIES.values() for u in sorted(set(filter(None, (
        station_of_quay(d.quay_id, None) for i in range(3) for j in range(3)
        for d in kante.due(pb.DueRequest(near=coord(round(s + (n - s) * (i + 0.5) / 3, 5), round(w + (e - w) * (j + 0.5) / 3, 5)),
                                         radius=400, before=0, after=3600, limit=200)).due
    ))))[: a.stations]]
    print(f"due_archive: {len(stations)} stations every {a.poll} s -> {a.dir}", flush=True)
    while True:
        start, day, n, kept, lines = time.time(), dt.date.today().isoformat(), 0, 0, []
        for sid in stations:
            try:
                d = kante.due(station=sid, before=0, after=1800, limit=200)
                due = [cut(x) for x in d.due if a.all or x.live_info.state in live_states]
                rec, n, kept = {"t": d.t, "recv": time.time(), "station": sid, "uic": int(sid), "complete": d.complete, "due": due}, n + 1, kept + len(due)
            except Exception as e:
                rec = {"recv": time.time(), "station": sid, "error": str(e)}
            lines.append(json.dumps(rec, ensure_ascii=False) + "\n")
        with open(os.path.join(a.dir, f"due-{day}.jsonl.gz"), "ab") as f:
            f.write(gzip.compress("".join(lines).encode("utf-8")))
        cutoff = (dt.date.today() - dt.timedelta(days=a.keep)).isoformat()
        for name in (fn for fn in os.listdir(a.dir) if fn.startswith("due-") and fn[4:14] < cutoff):
            os.remove(os.path.join(a.dir, name))
        if a.once:
            return print(f"due_archive: {n} stations, {kept} runs kept", flush=True)
        time.sleep(max(1, a.poll - (time.time() - start)))
def run_compare(argv):
    _, a = parse_args(argv, ("archive", "istdaten"), (("--days", ""),))
    days = [d for d in a.days.split(",") if d]
    preds = load_archive(a.archive, days)
    days = days or sorted({k[0] for k in preds})
    truth = {k: v for d in days for k, v in measured(a.istdaten, d, preds.keys()).items()}
    n_pred, (n_real, n_est) = sum(len(v) for v in preds.values()), (sum(v[0] == s for v in truth.values()) for s in ("REAL", "GESCHAETZT"))
    print(f"# Due arrivals against Ist-Daten, {days[0]} … {days[-1]}\n\n"
          f"archived predictions of live runs: {n_pred:,} ({len(preds):,} runs at a station); runs found in Ist-Daten: "
          f"{len(truth):,} ({pct(len(truth), len(preds))}), of which measured (REAL) {n_real:,}, estimated {n_est:,}\n")
    buckets = [(lo, hi, f"{lo // 60}–{hi // 60} min") for lo, hi in BUCKETS]
    prof, allerr, esterr = defaultdict(lambda: ([], [])), defaultdict(list), defaultdict(list)
    for k, ps in ((k, ps) for k, ps in preds.items() if k in truth and truth[k][0] in ("REAL", "GESCHAETZT")):
        st, actual = truth[k]
        for p, b in ((p, b) for p in ps if (b := next((lbl for lo, hi, lbl in buckets if lo <= actual - p["t"] < hi), None))):
            err = abs(p["arr"] - actual)
            if st == "GESCHAETZT":
                esterr[b].append(err)
            else:
                allerr[(b, p["live"])].append(err)
                allerr[(b, "mode:" + p["mode"])].append(err)
                if p["profiled"]:
                    prof[b][0].append(err)
                    prof[b][1].append(abs(p["raw"] - actual))
    mstat = lambda xs: f"{sum(xs) / len(xs):.0f} / {q(xs, .5):.0f} / {q(xs, .9):.0f}"
    groups = sorted({g for _, g in allerr})
    print("\n\n".join([
        "## Profiled vs the forecast's own time, said at the same instant (|error| s, against REAL)",
        md_table(["horizon", "n", "profiled MAE / p50 / p90", "forecast MAE / p50 / p90", "profiled closer"], "lrllr",
                 [[b, f"{len(pe):,}", mstat(pe), mstat(re_), pct(sum(x < y for x, y in zip(pe, re_)), len(pe), 0)]
                  for _, _, b in buckets if (pe := prof[b][0]) and (re_ := prof[b][1])]),
        "## Arrival error of every live run, as an interval (|error| s: p50 / p80 / p90, against REAL)",
        md_table(["horizon", *groups], "l" * (1 + len(groups)),
                 [[b, *(f"{q(xs, .5):.0f} / {q(xs, .8):.0f} / {q(xs, .9):.0f} (n {len(xs):,})" if (xs := allerr.get((b, g))) else "-" for g in groups)]
                  for _, _, b in buckets]),
        "## Against rows Ist-Daten marks estimated (GESCHAETZT): not measurements, shown apart",
        "\n".join(f"- {b}: n {len(xs):,}, p50 {q(xs, .5):.0f} s, p90 {q(xs, .9):.0f} s" for _, _, b in buckets if (xs := esterr.get(b))),
    ]))
def main():
    if len(sys.argv) > 1 and sys.argv[1] in ("archive", "compare"):
        return (run_archive if sys.argv[1] == "archive" else run_compare)(sys.argv[2:])
    ap, args = parse_args(None, (), (
        ("--days", 15), ("--cache", {"required": True}), ("--out", None), ("--end", None), ("--workers", 4), ("--test-days", 2),
        ("--cached-only", False), ("--calendar-holdout", False), ("--keep-raw", False), ("--write-profile", False),
    ))
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    cache, out = os.path.abspath(args.cache), os.path.abspath(args.out or os.path.join(args.cache, "out"))
    for d in (cache, out):
        os.makedirs(d, exist_ok=True)
    suf = f".{FORMAT}.tsv.gz"
    links = ({f[:-len(suf)]: None for f in os.listdir(cache)
              if f.endswith(suf) and os.path.isfile(os.path.join(cache, f[:-len(suf)] + f".{FORMAT}.stats.json"))}
             if args.cached_only else discover_links())
    if not (days := pick_days(links, args.days, args.end)):
        ap.error("no complete days in the selected window")
    print("days:", days[0], "…", days[-1], f"({len(days)})", flush=True)
    if not args.cached_only:
        with Pool(args.workers) as pool:
            for d, msg in pool.imap_unordered(reduce_day, [(d, links[d], cache, args.keep_raw) for d in days]):
                print(d, msg, flush=True)
    test_days = (days if args.calendar_holdout else [d for d in days if dt.date.fromisoformat(d).weekday() < 5])[-args.test_days:]
    train_days = [d for d in days if d not in test_days]
    if args.test_days < 1 or len(test_days) != args.test_days or not train_days:
        ap.error("the selected window must contain training days and the requested test days")
    print("train:", train_days, "\ntest:", test_days, flush=True)
    rep, helped = share_report(days, cache), False
    res = [
        "# computed results", f"days: {days[0]} … {days[-1]} ({len(days)}); test: {test_days}; train: {len(train_days)} days", "",
        "## Measured share of stop events (all days)", rep["modes"], "", rep["ops"], "", rep["perday"], "",
        "## Hops with 0 s scheduled duration", rep["hops"], "", "## Status values", rep["status"], "",
        f"skipped rows: {rep['skip']}; journeys appearing in >1 block: {rep['reappear']}", "",
    ]
    for kind, title in (("H", "Hop travel time (departure A → arrival B)"), ("D", "Dwell time (arrival → departure at a stop)")):
        prof, acc, levels, ntrain, ntest = evaluate(kind, train_days, test_days, cache)
        lv_str = lambda k: {lv: pct(v, ntest) for lv, v in sorted(levels[k].items())}
        res += [f"## {title}", f"train samples {ntrain:,}; test samples {ntest:,}; abs error of predicted minus actual, seconds", "", fmt_table(acc, kind),
                "", f"prediction level used (hourly): {lv_str('hourly')} (0=bucket, 1=pair, 2=schedule fallback); "
                f"coarse: {lv_str('coarse')}; pair only: {lv_str('pair')}", ""]
        if acc["hourly"].summary("all")["mae"] < 0.8 * acc["sched"].summary("all")["mae"] or args.write_profile:
            helped = True
            (p, size), (p2, size2) = (write_profile(prof, os.path.join(out, "profile"), kind, po) for po in (False, True))
            res += [f"profile written: {p} ({size:,} bytes); pair-only: {p2} ({size2:,} bytes)", ""]
        del prof
    Path(out, "results.md").write_text(text := "\n".join(res), encoding="utf-8")
    print(text + ("" if helped else "\n(profile not written: learned profile did not improve MAE by >20%)"))

if __name__ == "__main__":
    main()
