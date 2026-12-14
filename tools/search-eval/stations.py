"""Make a frozen station spelling suite from station-eval sample and the DELFI registry."""
import argparse
import csv
import io
import re
import zipfile
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("sample", type=Path)
parser.add_argument("zhv", type=Path)
args = parser.parse_args()
stations = [line.split("\t") for line in args.sample.read_text(encoding="utf8").splitlines()]
keys = {s[2] for s in stations}
towns = {}
with zipfile.ZipFile(args.zhv) as z:
    filename, = [n for n in z.namelist() if n.endswith(".csv")]
    with z.open(filename) as raw:
        for row in csv.DictReader(io.TextIOWrapper(raw, encoding="utf-8-sig"), delimiter=";"):
            if row["DHID"] in keys and row["Municipality"] not in ("-", ""):
                towns[row["DHID"]] = row["Municipality"].split(",")[0].strip()

swap = {"Hbf": "Hauptbahnhof", "Bf": "Bahnhof", "ZOB": "Busbahnhof",
        "Pbf": "Personenbahnhof", "Flughafen": "Airport"}
swap.update({v: k for k, v in swap.items()})
swap["Bhf"] = "Bf"
words = re.compile(r"\b(" + "|".join(swap) + r")\b")
translations = {"Köln": "Cologne", "München": "Munich", "Wien": "Vienna"}
for cc, _, key, station, lat, lon, name, *extra in stations:
    # IFOPT area 49 in these feeds is Wiener Linien. All other towns come from zHV.
    town = "Wien" if key.startswith("at:49:") else towns.get(key, "")
    if not town and extra:
        town = extra[0]
    plain = re.sub(r"^(?:S\+U |[SU] |D-)", "", name)
    if town:
        pattern = re.escape(town).replace(r"\ ", r"\s*")
        plain = re.sub(r"(?<!\w)" + pattern + r"(?!\w)", "", plain, flags=re.I)
    plain = re.sub(r"[(),]", " ", plain)
    plain = " ".join(plain.split()) or name
    queries = {name: "shown"}
    if len(extra) >= 2:
        queries.setdefault(extra[1], "display")
        for alias in extra[2:]:
            queries.setdefault(alias, "other-feed")
    if town:
        for q in (f"{town} {plain}", f"{plain} {town}"):
            queries.setdefault(q, "town")
    for q in list(queries):
        queries.setdefault(words.sub(lambda m: swap[m[0]], q), "abbr")
    for q in list(queries):
        queries.setdefault(q.lower().replace("ä", "ae").replace("ö", "oe").replace("ü", "ue").replace("ß", "ss")
                           if re.search("[äöüÄÖÜß]", q) else q, "fold")
        for local, english in translations.items():
            queries.setdefault(q.replace(local, english), "english")
    if re.search(r"\b(Hauptbahnhof|Hbf)\b", name):
        queries.setdefault("Hauptbahnhof", "near")
    for q, group in queries.items():
        # Bare Hbf has no unique answer without a map position.
        if q.casefold() in ("hauptbahnhof", "hbf"):
            print(cc, "near", station, float(lat) + .001, float(lon) + .001, q, sep="\t")
        else:
            print(cc, group, station, "", "", q, sep="\t")
