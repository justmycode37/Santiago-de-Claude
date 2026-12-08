"""Download days of the open "Ist-Daten" (every Swiss vehicle's measured arrival and departure at every stop) and keep
the columns the replay needs, one gzip CSV per day: CACHE/YYYY-MM-DD.csv.gz.

    python3 -I istdaten.py CACHE 2026-11-17 2026-11-24 ...

Each raw day (about 0.7 GB) is downloaded, reduced and deleted. Kept, for stops in Switzerland (BPUIC 85…), times as
Unix seconds (an empty field: none):
  fahrt, station (UIC), line (letters and digits, lower case), product, sched_arr, arr, arr_real (1: measured),
  sched_dep, dep, dep_real, cancelled, extra
"""
import csv, datetime as dt, gzip, importlib.util, io, os, sys
from multiprocessing import Pool
from pathlib import Path

HERE = Path(__file__).resolve().parent
HOPS = HERE.parents[2] / "livemap" / "measure" / "ist_daten_hops.py"


def hops():
    spec = importlib.util.spec_from_file_location("ist_daten_hops", HOPS)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


def norm_line(s):
    import unicodedata
    s = unicodedata.normalize("NFKD", s or "").encode("ascii", "ignore").decode().lower()
    return "".join(c for c in s if c.isalnum())


def unix(s):
    """'dd.mm.yyyy HH:MM[:SS]', Swiss local time (winter: UTC+1; summer UTC+2 from the last Sunday of March to the last
    Sunday of October), as Unix seconds."""
    s = s.strip()
    if not s:
        return ""
    fmt = "%d.%m.%Y %H:%M:%S" if s.count(":") == 2 else "%d.%m.%Y %H:%M"
    t = dt.datetime.strptime(s, fmt)
    def last_sunday(y, m):
        d = dt.date(y, m + 1, 1) - dt.timedelta(days=1)
        return d - dt.timedelta(days=(d.weekday() + 1) % 7)
    summer = dt.datetime.combine(last_sunday(t.year, 3), dt.time(2)) <= t < dt.datetime.combine(last_sunday(t.year, 10), dt.time(3))
    return str(int((t - dt.timedelta(hours=2 if summer else 1)).replace(tzinfo=dt.timezone.utc).timestamp()))


def station_uic(sloid, bpuic):
    p = sloid.split("sloid:")
    if len(p) == 2 and p[1].split(":")[0].isdigit():
        return str(8500000 + int(p[1].split(":")[0]))
    return bpuic[:7]


def reduce_day(args):
    cache, day, url = args
    out = Path(cache) / f"{day}.csv.gz"
    if out.exists():
        return day, "cached"
    raw = Path(cache) / f"{day}_istdaten.csv"
    if not raw.exists():
        hops().download(url, str(raw))
    n = 0
    tmp = str(out) + ".part"
    with open(raw, encoding="utf-8-sig", newline="") as f, gzip.open(tmp, "wt", newline="") as g:
        r = csv.reader(f, delimiter=";")
        head = next(r)
        ix = {c: i for i, c in enumerate(head)}
        w = csv.writer(g)
        w.writerow(["fahrt", "station", "line", "product", "sched_arr", "arr", "arr_real", "sched_dep", "dep", "dep_real", "cancelled", "extra"])
        for row in r:
            bp = row[ix["BPUIC"]]
            if not bp.startswith("85") or row[ix["DURCHFAHRT_TF"]] == "true":
                continue
            w.writerow([
                row[ix["FAHRT_BEZEICHNER"]], station_uic(row[ix["SLOID"]], bp), norm_line(row[ix["LINIEN_TEXT"]]), row[ix["PRODUKT_ID"]].strip(),
                unix(row[ix["ANKUNFTSZEIT"]]), unix(row[ix["AN_PROGNOSE"]]), int(row[ix["AN_PROGNOSE_STATUS"]] == "REAL"),
                unix(row[ix["ABFAHRTSZEIT"]]), unix(row[ix["AB_PROGNOSE"]]), int(row[ix["AB_PROGNOSE_STATUS"]] == "REAL"),
                int(row[ix["FAELLT_AUS_TF"]] == "true"), int(row[ix["ZUSATZFAHRT_TF"]] == "true"),
            ])
            n += 1
    os.replace(tmp, out)
    raw.unlink()
    return day, n


def main():
    cache, days = sys.argv[1], sys.argv[2:]
    os.makedirs(cache, exist_ok=True)
    links = hops().discover_links()
    missing = [d for d in days if d not in links]
    if missing:
        raise SystemExit(f"not published: {missing}")
    with Pool(min(len(days), 8)) as p:
        for day, n in p.imap_unordered(reduce_day, [(cache, d, links[d]) for d in days]):
            print(day, n, flush=True)


if __name__ == "__main__":
    main()
