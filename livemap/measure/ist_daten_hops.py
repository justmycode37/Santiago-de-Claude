#!/usr/bin/env python3
"""Train/evaluate Ist-Daten hop & dwell profiles, or compare/archive Kante Due answers.
Usage:
  python3 -I ist_daten_hops.py --days 15 --cache DIR [--out DIR] [--write-profile] [--keep-raw]
  python3 -I ist_daten_hops.py compare ARCHIVE_DIR ISTDATEN_DIR [--days YYYY-MM-DD,...]
  python3 -I ist_daten_hops.py archive DIR [--engine URL] [--poll 60] [--stations 12] [--keep 28] [--all] [--once]
"""
import argparse, collections, csv, datetime as dt, gzip, json, os, re, signal, sys, time, unicodedata, urllib.request, zlib
from array import array
from collections import Counter, defaultdict
from multiprocessing import Pool
from pathlib import Path

DATASET_PAGES = [
    "https://data.opentransportdata.swiss/en/dataset/ist-daten-v2",
    "https://data.opentransportdata.swiss/de/dataset/ist-daten-v2",
]
UA = "Mozilla/5.0 (research script; ist_daten_hops.py)"
FORMAT, MIN_N, MAX_DUR, SHORT = "v3", 5, 7200, 120
CSV_COLS = [
    "BETRIEBSTAG", "FAHRT_BEZEICHNER", "BETREIBER_ABK", "PRODUKT_ID", "BPUIC", "ANKUNFTSZEIT", "AN_PROGNOSE",
    "AN_PROGNOSE_STATUS", "ABFAHRTSZEIT", "AB_PROGNOSE", "AB_PROGNOSE_STATUS", "DURCHFAHRT_TF", "FAELLT_AUS_TF", "ZUSATZFAHRT_TF", "SLOID",
]
MODES = ["train", "tram", "bus", "other"]
BUCKETS = [(0, 120), (120, 300), (300, 600), (600, 1200), (1200, 1800)]
GZIP_MAGIC, CHUNK = bytes((0x1F, 0x8B, 0x08)), 1 << 16
CITIES = {
    "Bern": (7.425, 46.940, 7.455, 46.955), "Zürich": (8.525, 47.365, 8.555, 47.385), "Basel": (7.575, 47.545, 7.605, 47.565),
    "Genève": (6.130, 46.195, 6.160, 46.215), "Lausanne": (6.620, 46.510, 6.650, 46.525), "Luzern": (8.295, 47.040, 8.320, 47.055),
}
KEEP = (
    ("tripId", "trip_id"), ("serviceDate", "service_date"), ("seq", "seq"), ("headsign", "headsign"), ("quayId", "quay_id"),
    ("aimedArr", "aimed_arr"), ("aimedDep", "aimed_dep"), ("arr", "arr"), ("dep", "dep"), ("forecastArr", "forecast_arr"),
    ("forecastDep", "forecast_dep"), ("profiled", "profiled"), ("delayS", "delay_s"), ("cancelled", "cancelled"), ("extra", "extra"),
)
_base = {}

def mode_of(prod):
    return {"zug": "train", "tram": "tram", "bus": "bus"}.get(prod.strip().lower(), "other")

def http_get(url, timeout=60):
    return urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": UA}), timeout=timeout)

def discover_links():
    last = None
    for page in DATASET_PAGES:
        try:
            html = http_get(page).read().decode("utf-8", "replace")
        except Exception as e:
            last = e
            continue
        pat = r'https://data\.opentransportdata\.swiss/dataset/[^"\s]*?/download/(\d{4}-\d{2}-\d{2})_istdaten\.csv'
        if links := {m.group(1): m.group(0) for m in re.finditer(pat, html)}:
            return links
    raise SystemExit(f"could not find Ist-Daten download links ({last})")

def pick_days(links, n, end=None):
    days = [d for d in sorted(links) if not end or d <= end][-n:]
    for a, b in zip(days, days[1:]):
        if (dt.date.fromisoformat(b) - dt.date.fromisoformat(a)).days != 1:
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
    if (b := _base.get(s[:10])) is None:
        b = _base[s[:10]] = dt.date(int(s[6:10]), int(s[3:5]), int(s[:2])).toordinal() * 86400
    return b + int(s[11:13]) * 3600 + int(s[14:16]) * 60 + (int(s[17:19]) if len(s) > 16 else 0)

def station_uic(sloid, bpuic):
    if sloid.startswith("ch:1:sloid:"):
        num = sloid.split(":")[3]
        if num.isdigit() and int(num) < 100000:
            return str(8500000 + int(num))
    return bpuic[:7] if len(bpuic) == 9 else bpuic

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
    rawdir = os.path.join(cache, "raw")
    os.makedirs(rawdir, exist_ok=True)
    raw, t0 = os.path.join(rawdir, f"{day}_istdaten.csv"), time.time()
    if not os.path.exists(raw):
        download(url, raw)
    t1 = time.time()
    ev, hopst = defaultdict(lambda: [0, 0, 0, 0]), defaultdict(lambda: [0, 0, 0, 0, 0])
    status, prods, skip, seen_ids, reappear = Counter(), Counter(), Counter(), set(), 0
    hours_ev = defaultdict(lambda: [0, 0])
    out = gzip.open(comp + ".tmp", "wt", encoding="utf-8", compresslevel=6)

    def flush(rows):
        mode = rows[0][0]
        rows.sort(key=lambda r: (r[6] if r[6] is not None else r[4] if r[4] is not None else 0))
        prev = None
        for r in rows:
            _, _, bp, cancelled, sa, aa, sd, ad = r
            if prev is not None and not prev[3] and not cancelled and prev[6] is not None and sa is not None:
                sdur, hs = sa - prev[6], hopst[mode]
                hs[0] += 1
                hs[1] += sdur == 0
                hs[4] += sdur < 0
                if prev[7] is not None and aa is not None:
                    adur = aa - prev[7]
                    hs[2] += 1
                    hs[3] += sdur == 0
                    if 0 <= sdur <= MAX_DUR and 0 <= adur <= MAX_DUR:
                        out.write(f"H\t{mode}\t{prev[2]}\t{bp}\t{(prev[6] % 86400) // 3600}\t{sdur}\t{adur}\n")
                    else:
                        skip["hop_out_of_range"] += 1
            prev = r
        for r, n in zip(rows, rows[1:]):
            if r[3] or n[3] or None in r[4:8]:
                continue
            sdw, adw = r[6] - r[4], r[7] - r[5]
            if 0 <= sdw <= MAX_DUR and 0 <= adw <= MAX_DUR:
                out.write(f"D\t{mode}\t{r[2]}\t{n[2]}\t{(r[4] % 86400) // 3600}\t{sdw}\t{adw}\n")
            else:
                skip["dwell_out_of_range"] += 1

    nrows, cur_id, cur_rows = 0, None, []
    with open(raw, encoding="utf-8", newline="") as f:
        rd = csv.reader(f, delimiter=";")
        header = next(rd)
        iBT, iFB, iOP, iPR, iBP, iSA, iAA, iAS, iSD, iAD, iDS, iPT, iCX, iXT, iSL = (header.index(c) for c in CSV_COLS)
        for row in rd:
            nrows += 1
            if len(row) <= iXT:
                skip["short_row"] += 1
                continue
            jid = row[iBT] + "|" + row[iFB]
            if jid != cur_id:
                if cur_rows:
                    flush(cur_rows)
                cur_rows, reappear, cur_id = [], reappear + (jid in seen_ids), jid
                seen_ids.add(jid)
            bp = station_uic(row[iSL] if len(row) > iSL else "", row[iBP])
            for cond, reason in ((not bp.startswith("85"), "non_swiss_stop"), (row[iPT] == "true", "pass_through"), (row[iXT] == "true", "extra_journey_row")):
                if cond:
                    skip[reason] += 1
                    break
            else:
                cancelled = row[iCX] == "true"
                if cancelled:
                    skip["cancelled_row"] += 1
                mode, op = mode_of(row[iPR]), row[iOP]
                prods[row[iPR]] += 1
                sa, sd = tsec(row[iSA]), tsec(row[iSD])
                aa = tsec(row[iAA]) if row[iAS] == "REAL" else None
                ad = tsec(row[iAD]) if row[iDS] == "REAL" else None
                if sa is not None:
                    status[("arr", row[iAS])] += 1
                if sd is not None:
                    status[("dep", row[iDS])] += 1
                if not cancelled:
                    e = ev[(mode, op)]
                    for idx, sched, act in ((0, sa, aa), (2, sd, ad)):
                        if sched is not None:
                            e[idx] += 1
                            e[idx + 1] += act is not None
                            h = hours_ev[(sched % 86400) // 3600]
                            h[0] += 1
                            h[1] += act is not None
                cur_rows.append((mode, op, bp, cancelled, sa, aa, sd, ad))
        if cur_rows:
            flush(cur_rows)
    out.close()
    os.replace(comp + ".tmp", comp)
    stats = {
        "day": day, "rows": nrows, "journey_chunks_reappearing": reappear,
        "events": {f"{m}|{o}": v for (m, o), v in ev.items()}, "hops": dict(hopst), "skip": dict(skip),
        "status": {f"{k[0]}|{k[1]}": v for k, v in status.items()}, "products": dict(prods),
        "hours": {str(k): v for k, v in hours_ev.items()}, "download_s": round(t1 - t0, 1), "reduce_s": round(time.time() - t1, 1),
    }
    with open(statf, "w", encoding="utf-8") as f:
        json.dump(stats, f)
    if not keep_raw:
        os.remove(raw)
    return day, f"ok {nrows} rows, dl {t1 - t0:.0f}s, reduce {time.time() - t1:.0f}s"

def day_type(day):
    wd = dt.date.fromisoformat(day).weekday()
    return 0 if wd < 5 else (1 if wd == 5 else 2)

def read_lines(cache, day, kind):
    with gzip.open(os.path.join(cache, f"{day}.{FORMAT}.tsv.gz"), "rt", encoding="utf-8") as f:
        for line in f:
            if line[0] == kind:
                yield line.rstrip("\n").split("\t")[1:]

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
        self.med, self.n = [{}, {}, {}], [{}, {}, {}]
        for i, r in enumerate(self.raw):
            for k in list(r):
                a = r.pop(k)
                if (n := len(a)) < MIN_N:
                    continue
                s = sorted(a)
                self.med[i][k] = round(s[n // 2] if n % 2 else (s[n // 2 - 1] + s[n // 2]) / 2)
                self.n[i][k] = n
        self.raw = None

    def predict(self, ks, fallback, scheme):
        if scheme != "pair" and (v := self.med[0 if scheme == "hourly" else 1].get(ks[0 if scheme == "hourly" else 1])) is not None:
            return v, 0
        return (v, 1) if (v := self.med[2].get(ks[2])) is not None else (fallback, 2)

class Acc:
    def __init__(self):
        self.abs, self.sgn, self.cnt = defaultdict(lambda: array("i")), defaultdict(float), Counter()

    def add(self, groups, e):
        ae = abs(e)
        for g in groups:
            self.abs[g].append(ae)
            self.sgn[g] += e
            self.cnt[g] += 1

    def summary(self, g):
        if not (a := self.abs[g]):
            return None
        n = len(a)
        return {"n": n, "mae": sum(a) / n, "median": q(a, 0.5), "p90": q(a, 0.9),
                "within30": sum(1 for x in a if x <= 30) / n, "bias": self.sgn[g] / n}

def evaluate(kind, train_days, test_days, cache):
    prof, t0, ntrain = Profile(), time.time(), 0
    for day in train_days:
        d = day_type(day)
        for _m, a, b, h, sdur, adur in read_lines(cache, day, kind):
            prof.add(keys(a, b, int(h), d), int(adur))
            ntrain += 1
    prof.freeze()
    print(f"[{kind}] trained on {ntrain} samples, keys hourly={len(prof.med[0])} coarse={len(prof.med[1])} "
          f"pair={len(prof.med[2])} ({time.time() - t0:.0f}s)", flush=True)
    acc = {s: Acc() for s in ("sched", "hourly", "coarse", "pair")}
    levels, ntest = {s: Counter() for s in ("hourly", "coarse", "pair")}, 0
    for day in test_days:
        d = day_type(day)
        for mode, a, b, h, sdur, adur in read_lines(cache, day, kind):
            h, sdur, adur = int(h), int(sdur), int(adur)
            ks = keys(a, b, h, d)
            sz = ("short" if sdur <= SHORT else "long") if kind == "H" else ("zero" if sdur == 0 else "pos")
            groups = ["all", "mode:" + mode, sz, f"mode:{mode}|{sz}"] + (["sched=0s", f"mode:{mode}|sched=0s"] if sdur == 0 else [])
            acc["sched"].add(groups, sdur - adur)
            for s in ("hourly", "coarse", "pair"):
                p, lv = prof.predict(ks, sdur, s)
                levels[s][lv] += 1
                acc[s].add(groups, p - adur)
            ntest += 1
    print(f"[{kind}] evaluated {ntest} test samples", flush=True)
    return prof, acc, levels, ntrain, ntest

def fmt_table(acc, kind):
    subs = ("short", "long", "sched=0s") if kind == "H" else ("zero", "pos")
    groups = ["all", *(f"mode:{m}" for m in MODES), *subs, *(f"mode:{m}|{k}" for m in MODES for k in subs)]
    rows = [
        "| group | n | scheduled MAE / med / p90 | learned (hourly) MAE / med / p90 "
        "| learned (coarse) MAE / med / p90 | learned (pair only) MAE / med / p90 | within 30 s sched → hourly → pair |",
        "|---|---:|---|---|---|---|---|",
    ]
    fmt = lambda x: f"{x['mae']:.1f} / {x['median']:.0f} / {x['p90']:.0f}"
    for g in groups:
        s = {k: acc[k].summary(g) for k in acc}
        if s["sched"]:
            w30 = " → ".join(f"{100 * s[k]['within30']:.0f}%" for k in ("sched", "hourly", "pair"))
            rows.append(f"| {g} | {s['sched']['n']} | {fmt(s['sched'])} | {fmt(s['hourly'])} | {fmt(s['coarse'])} | {fmt(s['pair'])} | {w30} |")
    return "\n".join(rows)

def write_profile(prof, path_prefix, kind, pair_only=False):
    path = f"{path_prefix}_{'hop' if kind == 'H' else 'dwell'}{'_paironly' if pair_only else ''}.csv.gz"
    with gzip.open(path, "wt", encoding="utf-8", compresslevel=9) as f:
        f.write("a,b,daytype,hour,n,median_s\n")
        for k, m in sorted(prof.med[2].items()):
            f.write(f"{k // 100000000},{k % 100000000},*,*,{prof.n[2][k]},{m}\n")
        for k, m in ([] if pair_only else sorted(prof.med[0].items())):
            k2, r = divmod(k, 72)
            f.write(f"{k2 // 100000000},{k2 % 100000000},{r // 24},{r % 24},{prof.n[0][k]},{m}\n")
    return path, os.path.getsize(path)

def share_report(days, cache):
    tot, hopst = defaultdict(lambda: [0, 0, 0, 0]), defaultdict(lambda: [0, 0, 0, 0, 0])
    skip, status, perday, reappear = Counter(), Counter(), {}, 0
    for d in days:
        with open(os.path.join(cache, f"{d}.{FORMAT}.stats.json"), encoding="utf-8") as f:
            s = json.load(f)
        reappear += s["journey_chunks_reappearing"]
        t = [0, 0]
        for k, v in s["events"].items():
            mo = tuple(k.split("|", 1))
            for i in range(4):
                tot[mo][i] += v[i]
            t[0] += v[0] + v[2]
            t[1] += v[1] + v[3]
        perday[d] = t
        for m, v in s["hops"].items():
            for i in range(5):
                hopst[m][i] += v[i]
        skip.update(s["skip"])
        status.update(s["status"])
    bymode, byop = defaultdict(lambda: [0, 0, 0, 0]), defaultdict(lambda: [0, 0, 0, 0])
    for (m, o), v in tot.items():
        for i in range(4):
            bymode[m][i] += v[i]
            byop[o][i] += v[i]
    pct_ = lambda a, b: f"{100 * a / max(1, b):.1f}%"
    row4 = lambda name, v: f"| {name} | {v[0] + v[2]:,} | {pct_(v[1] + v[3], v[0] + v[2])} | {pct_(v[1], v[0])} | {pct_(v[3], v[2])} |"
    all4 = [sum(x[i] for x in bymode.values()) for i in range(4)]
    modes_tbl = "\n".join(["| mode | stop events | measured | arrivals measured | departures measured |", "|---|---:|---:|---:|---:|",
                           *(row4(m, bymode[m]) for m in MODES if bymode[m][0] + bymode[m][2]), row4("**all**", all4)])
    ops_tbl = "\n".join(["| operator | stop events | measured | arrivals | departures |", "|---|---:|---:|---:|---:|",
                         *(row4(o, v) for o, v in sorted(byop.items(), key=lambda kv: -(kv[1][0] + kv[1][2]))[:10])])
    tt = [sum(hopst[m][i] for m in MODES) for i in range(5)]
    hrow = lambda name, v: f"| {name} | {v[0]:,} | {v[1]:,} ({pct_(v[1], v[0])}) | {v[2]:,} | {v[3]:,} ({pct_(v[3], v[2])}) |"
    hops_tbl = "\n".join(["| mode | consecutive scheduled stop pairs | scheduled duration 0 s | pairs with both ends measured | …of those scheduled 0 s |",
                          "|---|---:|---:|---:|---:|", *(hrow(m, hopst[m]) for m in MODES if hopst[m][0]), hrow("**all**", tt)])
    day_tbl = "\n".join(["| day | | stop events | measured |", "|---|---|---:|---:|",
                         *(f"| {d} | {dt.date.fromisoformat(d).strftime('%a')} | {v[0]:,} | {pct_(v[1], v[0])} |" for d, v in perday.items())])
    st = "\n".join(["| field / status | count (non-cancelled & cancelled, non-extra, Swiss stops) |", "|---|---:|",
                    *(f"| {k.replace('|', ' ')} | {v:,} |" for k, v in sorted(status.items()))])
    return {"modes": modes_tbl, "ops": ops_tbl, "hops": hops_tbl, "perday": day_tbl, "status": st, "skip": dict(skip), "reappear": reappear}

# ---- Due archive & Ist-Daten comparison ----

def norm_line(s):
    s = unicodedata.normalize("NFKD", s or "").encode("ascii", "ignore").decode().lower()
    return "".join(c for c in s if c.isalnum())

def swiss_offset(utc):
    last_sun = lambda m: (d := dt.datetime(utc.year, m + 1, 1, tzinfo=dt.timezone.utc) - dt.timedelta(days=1)) - dt.timedelta(days=(d.weekday() + 1) % 7)
    return 2 if last_sun(3).replace(hour=1) <= utc < last_sun(10).replace(hour=1) else 1

def local_minute(unix):
    u = dt.datetime.fromtimestamp(unix, dt.timezone.utc)
    return (u + dt.timedelta(hours=swiss_offset(u))).strftime("%d.%m.%Y %H:%M")

def unix_of(local):
    naive = dt.datetime.strptime(local, "%d.%m.%Y %H:%M:%S" if len(local) > 16 else "%d.%m.%Y %H:%M")
    for off in (1, 2):
        u = naive.replace(tzinfo=dt.timezone(dt.timedelta(hours=off)))
        if swiss_offset(u.astimezone(dt.timezone.utc)) == off:
            return int(u.timestamp())
    return int(naive.replace(tzinfo=dt.timezone(dt.timedelta(hours=1))).timestamp())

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
            nxt = len(raw) if nxt < 0 else nxt
            end = nxt
            while end - 1 > pos and raw[end - 1] == 0x1F or end - 2 > pos and raw[end - 2:end] == GZIP_MAGIC[:2]:
                end -= 1 if raw[end - 1] == 0x1F else 2
            text = (inflate(data, pos, end)[0] or b"")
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
                preds[key].append({"t": rec["t"], "arr": d["arr"], "raw": d.get("forecastArr") or d["arr"],
                                   "profiled": bool(d.get("profiled")), "live": d["live"], "mode": d.get("mode") or "other"})
    return preds

def measured(cache, day, keys_):
    want = {k for k in keys_ if k[0] == day}
    if not want:
        return {}
    p = os.path.join(cache, f"{day}_istdaten.csv")
    if not os.path.exists(p):
        links = discover_links()
        if day not in links:
            raise SystemExit(f"Ist-Daten for {day} is not published (yet)")
        download(links[day], p)
    out = {}
    with open(p, encoding="utf-8", newline="") as f:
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

def run_archive(argv):
    sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "kante" / "tools"))
    from kante_client import Engine, coord, pb, word

    ap = argparse.ArgumentParser()
    ap.add_argument("dir")
    for flag, kw in (("--engine", {"default": "http://127.0.0.1:8080"}), ("--poll", {"type": int, "default": 60}),
                     ("--stations", {"type": int, "default": 12}), ("--keep", {"type": int, "default": 28}),
                     ("--all", {"action": "store_true"}), ("--once", {"action": "store_true"})):
        ap.add_argument(flag, **kw)
    a = ap.parse_args(argv)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    os.makedirs(a.dir, exist_ok=True)
    kante, live_states = Engine(a.engine, timeout=60), (pb.LIVE_STATE_OBSERVED, pb.LIVE_STATE_PREDICTED)

    def stations_in(box):
        w, s, e, n = box
        found = set()
        for i in range(3):
            for j in range(3):
                req = pb.DueRequest(near=coord(round(s + (n - s) * (i + 0.5) / 3, 5), round(w + (e - w) * (j + 0.5) / 3, 5)),
                                    radius=400, before=0, after=3600, limit=200)
                found.update(u for d in kante.due(req).due if (u := station_of_quay(d.quay_id, None)))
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
        out.update(line=d.line.name or None, mode=word(pb.Mode, d.line.mode) or None, live=word(pb.LiveState, d.live_info.state) or None)
        if d.live_info.HasField("observed_seq"):
            out["observedSeq"], out["observedKind"] = d.live_info.observed_seq, word(pb.ObservedKind, d.live_info.observed_kind) or None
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

def run_compare(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("archive")
    ap.add_argument("istdaten")
    ap.add_argument("--days", default="")
    a = ap.parse_args(argv)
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
    prof, allerr, esterr = defaultdict(lambda: ([], [])), defaultdict(list), defaultdict(list)
    for k, ps in preds.items():
        for p in ps:
            for src, is_est in ((real, False), (est, True)):
                if k not in src:
                    continue
                actual = src[k][1]
                if not (b := next((f"{lo // 60}–{hi // 60} min" for lo, hi in BUCKETS if lo <= actual - p["t"] < hi), None)):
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
        if xs := esterr.get(b):
            print(f"- {b}: n {len(xs):,}, p50 {q(xs, .5):.0f} s, p90 {q(xs, .9):.0f} s")

def main():
    if len(sys.argv) > 1 and sys.argv[1] in ("archive", "compare"):
        return (run_archive if sys.argv[1] == "archive" else run_compare)(sys.argv[2:])
    ap = argparse.ArgumentParser()
    for flag, kw in (("--days", {"type": int, "default": 15}), ("--cache", {"required": True}), ("--out", {}), ("--end", {}),
                     ("--workers", {"type": int, "default": 4}), ("--test-days", {"type": int, "default": 2}),
                     ("--cached-only", {"action": "store_true"}), ("--calendar-holdout", {"action": "store_true"}),
                     ("--keep-raw", {"action": "store_true"}), ("--write-profile", {"action": "store_true"})):
        ap.add_argument(flag, **kw)
    args = ap.parse_args()
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    cache, out = os.path.abspath(args.cache), os.path.abspath(args.out or os.path.join(args.cache, "out"))
    os.makedirs(cache, exist_ok=True)
    os.makedirs(out, exist_ok=True)
    if args.cached_only:
        suf = f".{FORMAT}.tsv.gz"
        links = {f[:-len(suf)]: None for f in os.listdir(cache)
                 if f.endswith(suf) and os.path.isfile(os.path.join(cache, f[:-len(suf)] + f".{FORMAT}.stats.json"))}
    else:
        links = discover_links()
    days = pick_days(links, args.days, args.end)
    if not days:
        ap.error("no complete days in the selected window")
    print("days:", days[0], "…", days[-1], f"({len(days)})", flush=True)
    if not args.cached_only:
        with Pool(args.workers) as pool:
            for d, msg in pool.imap_unordered(reduce_day, [(d, links[d], cache, args.keep_raw) for d in days]):
                print(d, msg, flush=True)
    weekdays = [d for d in days if dt.date.fromisoformat(d).weekday() < 5]
    test_days = (days if args.calendar_holdout else weekdays)[-args.test_days:]
    train_days = [d for d in days if d not in test_days]
    if args.test_days < 1 or len(test_days) != args.test_days or not train_days:
        ap.error("the selected window must contain training days and the requested test days")
    print("train:", train_days, "\ntest:", test_days, flush=True)
    rep = share_report(days, cache)
    res = [
        "# computed results", f"days: {days[0]} … {days[-1]} ({len(days)}); test: {test_days}; train: {len(train_days)} days", "",
        "## Measured share of stop events (all days)", rep["modes"], "", rep["ops"], "", rep["perday"], "",
        "## Hops with 0 s scheduled duration", rep["hops"], "", "## Status values", rep["status"], "",
        f"skipped rows: {rep['skip']}; journeys appearing in >1 block: {rep['reappear']}", "",
    ]
    helped = False
    for kind, title in (("H", "Hop travel time (departure A → arrival B)"), ("D", "Dwell time (arrival → departure at a stop)")):
        prof, acc, levels, ntrain, ntest = evaluate(kind, train_days, test_days, cache)
        lv_str = lambda k: {lv: f"{100 * v / max(1, ntest):.1f}%" for lv, v in sorted(levels[k].items())}
        res += [f"## {title}", f"train samples {ntrain:,}; test samples {ntest:,}; abs error of predicted minus actual, seconds", "",
                fmt_table(acc, kind), "",
                f"prediction level used (hourly): {lv_str('hourly')} (0=bucket, 1=pair, 2=schedule fallback); "
                f"coarse: {lv_str('coarse')}; pair only: {lv_str('pair')}", ""]
        if acc["hourly"].summary("all")["mae"] < 0.8 * acc["sched"].summary("all")["mae"] or args.write_profile:
            helped = True
            p, size = write_profile(prof, os.path.join(out, "profile"), kind)
            p2, size2 = write_profile(prof, os.path.join(out, "profile"), kind, pair_only=True)
            res += [f"profile written: {p} ({size:,} bytes); pair-only: {p2} ({size2:,} bytes)", ""]
        del prof
    text = "\n".join(res)
    Path(os.path.join(out, "results.md")).write_text(text, encoding="utf-8")
    print(text)
    if not helped:
        print("(profile not written: learned profile did not improve MAE by >20%)")

if __name__ == "__main__":
    main()
