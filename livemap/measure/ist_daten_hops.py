#!/usr/bin/env python3
"""Train and evaluate learned hop/dwell travel-time profiles from Swiss Ist-Daten.
Usage: python3 -I ist_daten_hops.py --days 15 --cache DIR [--out DIR] [--write-profile] [--keep-raw]
"""
import argparse, csv, datetime as dt, gzip, json, os, re, sys, time, urllib.request
from array import array
from collections import Counter, defaultdict
from multiprocessing import Pool

DATASET_PAGES = [
    "https://data.opentransportdata.swiss/en/dataset/ist-daten-v2",
    "https://data.opentransportdata.swiss/de/dataset/ist-daten-v2",
]
UA = "Mozilla/5.0 (research script; ist_daten_hops.py)"
FORMAT, MIN_N, MAX_DUR, SHORT = "v3", 5, 7200, 120
CSV_COLS = ["BETRIEBSTAG", "FAHRT_BEZEICHNER", "BETREIBER_ABK", "PRODUKT_ID", "BPUIC",
            "ANKUNFTSZEIT", "AN_PROGNOSE", "AN_PROGNOSE_STATUS", "ABFAHRTSZEIT", "AB_PROGNOSE",
            "AB_PROGNOSE_STATUS", "DURCHFAHRT_TF", "FAELLT_AUS_TF", "ZUSATZFAHRT_TF", "SLOID"]
MODES = ["train", "tram", "bus", "other"]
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
        links = {m.group(1): m.group(0) for m in re.finditer(
            r'https://data\.opentransportdata\.swiss/dataset/[^"\s]*?/download/(\d{4}-\d{2}-\d{2})_istdaten\.csv', html)}
        if links:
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
    b = _base.get(s[:10])
    if b is None:
        b = _base[s[:10]] = dt.date(int(s[6:10]), int(s[3:5]), int(s[:2])).toordinal() * 86400
    return b + int(s[11:13]) * 3600 + int(s[14:16]) * 60 + (int(s[17:19]) if len(s) > 16 else 0)


def station_uic(sloid, bpuic):
    if sloid.startswith("ch:1:sloid:"):
        num = sloid.split(":")[3]
        if num.isdigit() and int(num) < 100000:
            return str(8500000 + int(num))
    return bpuic[:7] if len(bpuic) == 9 else bpuic


def reduce_day(args):
    day, url, cache, keep_raw = args
    comp = os.path.join(cache, f"{day}.{FORMAT}.tsv.gz")
    statf = os.path.join(cache, f"{day}.{FORMAT}.stats.json")
    if os.path.exists(comp) and os.path.exists(statf):
        return day, "cached"
    rawdir = os.path.join(cache, "raw")
    os.makedirs(rawdir, exist_ok=True)
    raw = os.path.join(rawdir, f"{day}_istdaten.csv")
    t0 = time.time()
    if not os.path.exists(raw):
        download(url, raw)
    t1 = time.time()

    ev = defaultdict(lambda: [0, 0, 0, 0])
    hopst = defaultdict(lambda: [0, 0, 0, 0, 0])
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
                sdur = sa - prev[6]
                hs = hopst[mode]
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
                cur_rows = []
                reappear += jid in seen_ids
                seen_ids.add(jid)
                cur_id = jid
            bp = station_uic(row[iSL] if len(row) > iSL else "", row[iBP])
            if not bp.startswith("85"):
                skip["non_swiss_stop"] += 1
                continue
            if row[iPT] == "true":
                skip["pass_through"] += 1
                continue
            if row[iXT] == "true":
                skip["extra_journey_row"] += 1
                continue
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
        "hours": {str(k): v for k, v in hours_ev.items()},
        "download_s": round(t1 - t0, 1), "reduce_s": round(time.time() - t1, 1),
    }
    with open(statf, "w", encoding="utf-8") as f:
        json.dump(stats, f)
    if not keep_raw:
        os.remove(raw)
    return day, f"ok {nrows} rows, dl {t1 - t0:.0f}s, reduce {time.time() - t1:.0f}s"


def day_type(day):
    wd = dt.date.fromisoformat(day).weekday()
    return 0 if wd < 5 else (1 if wd == 5 else 2)


def coarse(h):
    return 0 if h < 6 else 1 if h < 9 else 2 if h < 16 else 3 if h < 19 else 4


def read_lines(cache, day, kind):
    with gzip.open(os.path.join(cache, f"{day}.{FORMAT}.tsv.gz"), "rt", encoding="utf-8") as f:
        for line in f:
            if line[0] == kind:
                yield line.rstrip("\n").split("\t")[1:]


def keys(a, b, h, d):
    k2 = int(a) * 100000000 + int(b)
    return k2 * 72 + d * 24 + h, k2 * 15 + d * 5 + coarse(h), k2


class Profile:
    def __init__(self):
        self.raw = [defaultdict(lambda: array("h")) for _ in range(3)]
        self.med = self.n = None

    def add(self, ks, dur):
        for r, k in zip(self.raw, ks):
            r[k].append(dur)

    def freeze(self):
        self.med, self.n = [{}, {}, {}], [{}, {}, {}]
        for i, r in enumerate(self.raw):
            for k in list(r):
                a = r.pop(k)
                n = len(a)
                if n < MIN_N:
                    continue
                s = sorted(a)
                self.med[i][k] = round(s[n // 2] if n % 2 else (s[n // 2 - 1] + s[n // 2]) / 2)
                self.n[i][k] = n
        self.raw = None

    def predict(self, ks, fallback, scheme):
        if scheme != "pair":
            i = 0 if scheme == "hourly" else 1
            if (v := self.med[i].get(ks[i])) is not None:
                return v, 0
        if (v := self.med[2].get(ks[2])) is not None:
            return v, 1
        return fallback, 2


class Acc:
    def __init__(self):
        self.abs = defaultdict(lambda: array("i"))
        self.sgn, self.cnt = defaultdict(float), Counter()

    def add(self, groups, e):
        ae = abs(e)
        for g in groups:
            self.abs[g].append(ae)
            self.sgn[g] += e
            self.cnt[g] += 1

    def summary(self, g):
        a = sorted(self.abs[g])
        n = len(a)
        if not n:
            return None
        pct = lambda p: a[min(n - 1, int(p * (n - 1) + 0.5))]
        return {"n": n, "mae": sum(a) / n, "median": pct(0.5), "p90": pct(0.9),
                "within30": sum(1 for x in a if x <= 30) / n, "bias": self.sgn[g] / n}


def evaluate(kind, train_days, test_days, cache):
    prof, t0, ntrain = Profile(), time.time(), 0
    for day in train_days:
        d = day_type(day)
        for _m, a, b, h, sdur, adur in read_lines(cache, day, kind):
            prof.add(keys(a, b, int(h), d), int(adur))
            ntrain += 1
    prof.freeze()
    print(f"[{kind}] trained on {ntrain} samples, keys hourly={len(prof.med[0])} "
          f"coarse={len(prof.med[1])} pair={len(prof.med[2])} ({time.time() - t0:.0f}s)", flush=True)

    acc = {s: Acc() for s in ("sched", "hourly", "coarse", "pair")}
    levels, ntest = {s: Counter() for s in ("hourly", "coarse", "pair")}, 0
    for day in test_days:
        d = day_type(day)
        for mode, a, b, h, sdur, adur in read_lines(cache, day, kind):
            h, sdur, adur = int(h), int(sdur), int(adur)
            ks = keys(a, b, h, d)
            sz = ("short" if sdur <= SHORT else "long") if kind == "H" else ("zero" if sdur == 0 else "pos")
            groups = ["all", "mode:" + mode, sz, f"mode:{mode}|{sz}"]
            if sdur == 0:
                groups += ["sched=0s", f"mode:{mode}|sched=0s"]
            acc["sched"].add(groups, sdur - adur)
            for s in ("hourly", "coarse", "pair"):
                p, lv = prof.predict(ks, sdur, s)
                levels[s][lv] += 1
                acc[s].add(groups, p - adur)
            ntest += 1
    print(f"[{kind}] evaluated {ntest} test samples", flush=True)
    return prof, acc, levels, ntrain, ntest


def fmt_table(acc, kind):
    groups = ["all"] + [f"mode:{m}" for m in MODES] + (["short", "long", "sched=0s"] if kind == "H" else ["zero", "pos"])
    for m in MODES:
        groups += [f"mode:{m}|{k}" for k in (("short", "long", "sched=0s") if kind == "H" else ("zero", "pos"))]
    rows = [
        "| group | n | scheduled MAE / med / p90 | learned (hourly) MAE / med / p90 "
        "| learned (coarse) MAE / med / p90 | learned (pair only) MAE / med / p90 | within 30 s sched → hourly → pair |",
        "|---|---:|---|---|---|---|---|",
    ]
    fmt = lambda x: f"{x['mae']:.1f} / {x['median']:.0f} / {x['p90']:.0f}"
    for g in groups:
        s = {k: acc[k].summary(g) for k in acc}
        if s["sched"]:
            rows.append(f"| {g} | {s['sched']['n']} | {fmt(s['sched'])} | {fmt(s['hourly'])} | {fmt(s['coarse'])} "
                        f"| {fmt(s['pair'])} | {100 * s['sched']['within30']:.0f}% → {100 * s['hourly']['within30']:.0f}% → {100 * s['pair']['within30']:.0f}% |")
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
    row4 = lambda name, v: f"| {name} | {v[0] + v[2]:,} | {100 * (v[1] + v[3]) / max(1, v[0] + v[2]):.1f}% | {100 * v[1] / max(1, v[0]):.1f}% | {100 * v[3] / max(1, v[2]):.1f}% |"
    all4 = [sum(x[i] for x in bymode.values()) for i in range(4)]
    modes_tbl = "\n".join(["| mode | stop events | measured | arrivals measured | departures measured |", "|---|---:|---:|---:|---:|"]
                          + [row4(m, bymode[m]) for m in MODES if bymode[m][0] + bymode[m][2]] + [row4("**all**", all4)])
    ops_tbl = "\n".join(["| operator | stop events | measured | arrivals | departures |", "|---|---:|---:|---:|---:|"]
                        + [row4(o, v) for o, v in sorted(byop.items(), key=lambda kv: -(kv[1][0] + kv[1][2]))[:10]])
    tt = [sum(hopst[m][i] for m in MODES) for i in range(5)]
    hrow = lambda name, v: f"| {name} | {v[0]:,} | {v[1]:,} ({100 * v[1] / max(1, v[0]):.1f}%) | {v[2]:,} | {v[3]:,} ({100 * v[3] / max(1, v[2]):.1f}%) |"
    hops_tbl = "\n".join(["| mode | consecutive scheduled stop pairs | scheduled duration 0 s | pairs with both ends measured | …of those scheduled 0 s |",
                          "|---|---:|---:|---:|---:|"] + [hrow(m, hopst[m]) for m in MODES if hopst[m][0]] + [hrow("**all**", tt)])
    day_tbl = "| day | | stop events | measured |\n|---|---|---:|---:|\n" + "\n".join(
        f"| {d} | {dt.date.fromisoformat(d).strftime('%a')} | {v[0]:,} | {100 * v[1] / max(1, v[0]):.1f}% |" for d, v in perday.items())
    st = "| field / status | count (non-cancelled & cancelled, non-extra, Swiss stops) |\n|---|---:|\n" + "\n".join(
        f"| {k.replace('|', ' ')} | {v:,} |" for k, v in sorted(status.items()))
    return {"modes": modes_tbl, "ops": ops_tbl, "hops": hops_tbl, "perday": day_tbl, "status": st, "skip": dict(skip), "reappear": reappear}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--days", type=int, default=15)
    ap.add_argument("--cache", required=True)
    ap.add_argument("--out", default=None)
    ap.add_argument("--end", default=None)
    ap.add_argument("--workers", type=int, default=4)
    ap.add_argument("--test-days", type=int, default=2)
    ap.add_argument("--cached-only", action="store_true")
    ap.add_argument("--calendar-holdout", action="store_true")
    ap.add_argument("--keep-raw", action="store_true")
    ap.add_argument("--write-profile", action="store_true")
    args = ap.parse_args()
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    cache = os.path.abspath(args.cache)
    out = os.path.abspath(args.out or os.path.join(cache, "out"))
    os.makedirs(cache, exist_ok=True)
    os.makedirs(out, exist_ok=True)

    if args.cached_only:
        suffix = f".{FORMAT}.tsv.gz"
        links = {f[:-len(suffix)]: None for f in os.listdir(cache)
                 if f.endswith(suffix) and os.path.isfile(os.path.join(cache, f[:-len(suffix)] + f".{FORMAT}.stats.json"))}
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
    res = ["# computed results", f"days: {days[0]} … {days[-1]} ({len(days)}); test: {test_days}; train: {len(train_days)} days", "",
           "## Measured share of stop events (all days)", rep["modes"], "", rep["ops"], "", rep["perday"], "",
           "## Hops with 0 s scheduled duration", rep["hops"], "", "## Status values", rep["status"], "",
           f"skipped rows: {rep['skip']}; journeys appearing in >1 block: {rep['reappear']}", ""]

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
    with open(os.path.join(out, "results.md"), "w", encoding="utf-8") as f:
        f.write(text)
    print(text)
    if not helped:
        print("(profile not written: learned profile did not improve MAE by >20%)")


if __name__ == "__main__":
    main()
