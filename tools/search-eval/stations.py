"""Make a frozen station spelling suite from station-eval sample and the DELFI registry."""
import argparse, csv, io, re, zipfile
from pathlib import Path

ap = argparse.ArgumentParser(description=__doc__)
ap.add_argument("sample", type=Path)
ap.add_argument("zhv", type=Path)
args = ap.parse_args()
stations = [line.split("\t") for line in args.sample.read_text(encoding="utf8").splitlines()]
keys, towns = {s[2] for s in stations}, {}
with zipfile.ZipFile(args.zhv) as z:
    fn, = [n for n in z.namelist() if n.endswith(".csv")]
    with z.open(fn) as raw:
        for row in csv.DictReader(io.TextIOWrapper(raw, encoding="utf-8-sig"), delimiter=";"):
            if row["DHID"] in keys and row["Municipality"] not in ("-", ""):
                towns[row["DHID"]] = row["Municipality"].split(",")[0].strip()

swap = {"Hbf": "Hauptbahnhof", "Bf": "Bahnhof", "ZOB": "Busbahnhof", "Pbf": "Personenbahnhof", "Flughafen": "Airport"}
swap.update({v: k for k, v in swap.items()})
swap["Bhf"] = "Bf"
words = re.compile(r"\b(" + "|".join(swap) + r")\b")
translations = {"Köln": "Cologne", "München": "Munich", "Wien": "Vienna"}
FOLD = str.maketrans({"ä": "ae", "ö": "oe", "ü": "ue", "ß": "ss"})

for cc, _, key, station, lat, lon, name, *extra in stations:
    town = "Wien" if key.startswith("at:49:") else towns.get(key, "")
    if not town and extra:
        town = extra[0]
    plain = re.sub(r"^(?:S\+U |[SU] |D-)", "", name)
    if town:
        plain = re.sub(r"(?<!\w)" + re.escape(town).replace(r"\ ", r"\s*") + r"(?!\w)", "", plain, flags=re.I)
    plain = " ".join(re.sub(r"[(),]", " ", plain).split()) or name
    queries = {name: "shown"}
    if len(extra) >= 2:
        queries.setdefault(extra[1], "display")
        for alias in extra[2:]: queries.setdefault(alias, "other-feed")
    if town:
        for q in (f"{town} {plain}", f"{plain} {town}"): queries.setdefault(q, "town")
    for q in list(queries): queries.setdefault(words.sub(lambda m: swap[m[0]], q), "abbr")
    for q in list(queries):
        queries.setdefault(q.lower().translate(FOLD) if re.search("[äöüÄÖÜß]", q) else q, "fold")
        for local, eng in translations.items(): queries.setdefault(q.replace(local, eng), "english")
    if re.search(r"\b(Hauptbahnhof|Hbf)\b", name): queries.setdefault("Hauptbahnhof", "near")
    for q, group in queries.items():
        if q.casefold() in ("hauptbahnhof", "hbf"):
            print(cc, "near", station, float(lat) + .001, float(lon) + .001, q, sep="\t")
        else:
            print(cc, group, station, "", "", q, sep="\t")
