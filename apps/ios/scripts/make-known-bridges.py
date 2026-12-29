#!/usr/bin/env python3
"""Makes `bridges-known.json`: what Wikipedia's tables on Swiss bridges and Wikidata (CC0) say about how each is built, for `bridge_build.py`. One line for each bridge: its name, the page that says so, place (longitude, latitude),
then what is given of: structure, whether that stands over the deck, whether it has a roof, metres of length, width, longest span, number of openings, metres of height, of its beams' or truss's depth, of its arch's rise; of a
few the width of every opening, one after the other from the western end (`spans`).
Only figures are taken, no text. A page without a place, or that says nothing of how the bridge is built, is left out.

Usage: python apps/ios/scripts/make-known-bridges.py [--cache folder]        (asks slowly, for Wikipedia refuses quick ones: some 3 minutes)
"""

import argparse, collections, json, pathlib, re, time, urllib.error, urllib.parse, urllib.request

OUT = pathlib.Path(__file__).with_name("bridges-known.json")
AGENT = {"User-Agent": "MapClient/1.0"}
BRIDGES = "?b wdt:P17 wd:Q39; wdt:P31/wdt:P279* wd:Q12280"
PAGES = f"SELECT ?b ?a ?w WHERE {{ {BRIDGES}. ?a schema:about ?b; schema:isPartOf ?w. VALUES ?w {{<https://de.wikipedia.org/> <https://fr.wikipedia.org/>}} }}"
FACTS = f"SELECT ?b ?name ?place ?length ?height ?width ?spans WHERE {{ {BRIDGES}; wdt:P625 ?place. OPTIONAL{{?b rdfs:label ?name. FILTER(LANG(?name)='de')}} OPTIONAL{{?b wdt:P2043 ?length}} OPTIONAL{{?b wdt:P2048 ?height}} OPTIONAL{{?b wdt:P2049 ?width}} OPTIONAL{{?b wdt:P1314 ?spans}} }}"
FIELDS = ("structure", "above", "roofed", "length", "width", "span", "openings", "height", "depth", "rise")
# What the same pages say in their text only, and their tables not at all or otherwise (read on 26 December 2026).
SAID = {
    "Holzbrücke Bad Säckingen": {"openings": 7},
    "Wiesener Viadukt": {"span": 55.0},
    "Soliser Viadukt": {"span": 42.0},
    "Sitterviadukt (Südostbahn)": {"openings": 12},
    "Aarebrücke Felsenau–Koblenz": {"openings": 2, "above": True},
    "Jonction-Viadukt": {"openings": 3},
    "Pont sur le Rhône (Evouettes)": {"openings": 9},
    "Hochrheinbrücke": {"openings": 3},
    "Rheinbrücke Koblenz–Waldshut": {"openings": 3},
    "Rheinbrücke Zurzach–Rheinheim": {"openings": 3},
    "Rheinbrücke Kaiserstuhl–Hohentengen": {"openings": 2},
    "Viaduc de Grandfey": {"openings": 7},
    "Gmündertobelbrücke": {"span": 79.0, "openings": 7},
    "Halenbrücke": {"openings": 5},
    "Hundwilertobelbrücke (1925)": {"openings": 10},
    "Rheinbrücke Eglisau": {"openings": 3},
    "Rheinbrücke Rüdlingen": {"openings": 4},
    "Kanderviadukt": {"span": 25.0, "openings": 11},
    "Viadukt Combe Maran": {"span": 16.0, "openings": 12},
    "Chauderon-Brücke": {"span": 28.75, "openings": 6},
    "Eisenbahnbrücke Hemishofen": {"openings": 4},
    "Rheinfelder Brücke": {"openings": 3},
    "Reussbrücke Rottenschwil–Unterlunkhofen": {"openings": 2},
    "Passerella della Torretta": {"openings": 4},
    "Weiermattbrücke": {"openings": 8},
}
ROWS = [
    (
        "Biaschina-Viadukt, on the valley's side",
        "https://de.wikipedia.org/wiki/Biaschina-Viadukt",
        [8.85816, 46.4201],
        [62, 140, 160, 140, 85, 58],
    ),
    (
        "Biaschina-Viadukt, on the mountain's side",
        "https://de.wikipedia.org/wiki/Biaschina-Viadukt",
        [8.85799, 46.42007],
        [62, 140, 160, 140, 78],
    ),
    ("Dreirosenbrücke", "https://de.wikipedia.org/wiki/Dreirosenbrücke", [7.584722, 47.570833], [84, 105, 77]),
    ("Fridolinsbrücke", "https://de.wikipedia.org/wiki/Fridolinsbrücke", [7.949167, 47.546111], [53, 85, 106]),
]
WORDS = {
    "ein": 1,
    "eine": 1,
    "zwei": 2,
    "drei": 3,
    "vier": 4,
    "fünf": 5,
    "sechs": 6,
    "sieben": 7,
    "acht": 8,
    "neun": 9,
    "zehn": 10,
    "elf": 11,
    "zwölf": 12,
}


def sparql(q):
    with urllib.request.urlopen(
        urllib.request.Request(
            "https://query.wikidata.org/sparql?format=json&query=" + urllib.parse.quote(q), headers=AGENT
        ),
        timeout=100,
    ) as r:
        return json.load(r)["results"]["bindings"]


def pages():
    """[(host, title, wikidata's number, text, places)]"""
    by, out = collections.defaultdict(dict), []
    for x in sparql(PAGES):
        by[x["w"]["value"][8:-1]][urllib.parse.unquote(x["a"]["value"].split("/wiki/")[1]).replace("_", " ")] = x["b"][
            "value"
        ].split("/")[-1]
    for host, titles in by.items():
        names = sorted(titles)
        for i in range(0, len(names), 50):
            ask = urllib.parse.urlencode(
                dict(
                    action="query",
                    prop="revisions|coordinates",
                    rvprop="content",
                    rvslots="main",
                    titles="|".join(names[i : i + 50]),
                    colimit="500",
                    format="json",
                    formatversion="2",
                )
            ).encode()
            for _ in range(8):
                try:
                    with urllib.request.urlopen(
                        urllib.request.Request(f"https://{host}/w/api.php", data=ask, headers=AGENT), timeout=60
                    ) as r:
                        got = json.load(r)
                    break
                except urllib.error.HTTPError as e:
                    time.sleep(min(90, int(e.headers.get("Retry-After") or 20)) + 3)
            else:
                raise SystemExit(f"{host} does not answer")
            out += [
                (
                    host,
                    q["title"],
                    titles.get(q["title"]),
                    q["revisions"][0]["slots"]["main"]["content"],
                    [(c["lon"], c["lat"]) for c in q.get("coordinates", [])],
                )
                for q in got["query"]["pages"]
                if "revisions" in q
            ]
            time.sleep(6)
    return out


def table(text, name):
    """The fields of a page's table of this name."""
    m = re.search(r"\{\{\s*" + name, text)
    if not m:
        return {}
    deep, out, key = 0, {}, None
    for q in re.finditer(r"\{\{|\}\}", text[m.start() :]):
        deep += 1 if q.group() == "{{" else -1
        if not deep:
            break
    for line in text[m.start() : m.start() + q.end()].split("\n"):
        f = re.match(r"\s*\|\s*([\wÄÖÜäöüéèà' -]+?)\s*=(.*)$", line)
        if f:
            key = f.group(1)
            out[key] = f.group(2).strip()
        elif key:
            out[key] += " " + line.strip()
    return {k: plain(v) for k, v in out.items() if v}


def plain(v):
    v = re.sub(r"<ref[^>]*/>|<ref.*?</ref>|<!--.*?-->", "", v)
    v = re.sub(r"\{\{(?:unité|nombre|Unité)\|([^|}]*)\|?([^|}]*).*?\}\}", r"\1 \2", v)
    v = re.sub(r"\[\[(?:[^\]|]*\|)?([^\]]*)\]\]", r"\1", v)
    return re.sub(
        r"\s+", " ", re.sub(r"<[^>]*>", " ", v.replace("&nbsp;", " ").replace("\u00a0", " ").replace("&shy;", ""))
    ).strip(" }")


def metres(v, low, high):
    """The first length in a field, if it is one a bridge can have."""
    for n, unit in re.findall(r"(\d[\d.' ]*(?:,\d+)?|\d+\.\d+)\s*(km\b|m\b|Meter|mètres|metres|$)", v or ""):
        n = n.strip().replace("'", "").replace(" ", "")
        # (a point is one of thousands in German, if three digits follow it)
        n = float(re.sub(r"\.(?=\d{3}\b)", "", n).replace(",", ".")) if n.count(".") < 2 else None
        if n is not None and low <= (n := n * (1000 if unit == "km" else 1)) <= high:
            return round(n, 2)


def number(v):
    v = (v or "").lower()
    if m := re.match(r"(?:ca\. )?(\d{1,2})\b(?!\s*(?:,|m\b|x|×|\+|–))", v):
        return int(m.group(1))
    return next((n for w, n in WORDS.items() if re.match(w + r"\b", v)), None)


def built(v):
    """Structure, whether it stands over the deck, whether there is a roof."""
    v = v.lower()
    kinds = [
        ("cable-stayed", r"schrägseil|hauban|schrägkabel"),
        ("suspension", r"hängebr|hängesteg|seilbrücke|seilsteg|kettenbr|spannband|suspendu|suspension"),
        ("arch", r"bogen|gewölb|\barc\b|\barcs\b|voûte|arche|sichel"),
        ("truss", r"fachwerk|gitter|fischbauch|treillis|linsenträger|howe"),
        (
            "beam",
            r"balken|platten|hohlkasten|kasten|träger|poutre|sprengwerk|rahmen|spannbeton|verbund|precontraint|précontraint|jochbr|dalle|caisson",
        ),
    ]
    found = next((k for k, w in kinds if re.search(w, v)), None)
    above = (
        bool(re.search(r"stabbogen|langer|unten ?liegend|abgehängt|bow-?string|tablier inférieur|trogbr", v))
        or found in ("truss",)
        and "oben" not in v
        and bool(re.search(r"halbparabel|parabelträger|durchfahrt", v))
    )
    return found, above, bool(re.search(r"gedeckt|überdach|ziegel|couvert|dach", v))


def main(cache):
    kept = cache and pathlib.Path(cache) / "known-pages.json"
    if kept and kept.exists():
        got = json.loads(kept.read_text())
    else:
        got = [pages(), sparql(FACTS)]
        if kept:
            kept.write_text(json.dumps(got, ensure_ascii=False))
    text, facts = got
    rows = {}
    for host, title, item, page, at in text:
        if not at:
            continue
        link = f"https://{host}/wiki/" + title.replace(" ", "_")
        if host.startswith("de"):
            t = table(page, "Infobox Br")
            structure, above, roofed = built(t.get("KONSTRUKTION", "") + " " + title)
            row = [
                structure,
                above,
                roofed or "GEDECKTE" in page[:400].upper(),
                metres(t.get("LÄNGE"), 4, 4000),
                metres(t.get("BREITE"), 0.5, 60),
                metres(t.get("SPANNE"), 3, 700),
                number(t.get("ÖFFNUNGEN")),
                metres(t.get("HÖHE"), 1, 260),
                metres(t.get("KONSTRUKTIONSHÖHE"), 0.2, 15),
                metres(t.get("PFEILHÖHE"), 0.5, 100),
            ]
        else:
            t = table(page, "Infobox Pont")
            structure, above, roofed = built(t.get("type", "") + " " + title)
            row = [
                structure,
                above,
                roofed,
                metres(t.get("longueur"), 4, 4000),
                metres(t.get("largeur"), 0.5, 60),
                metres(t.get("portée"), 3, 700),
                None,
                metres(t.get("hauteur"), 1, 260),
                None,
                None,
            ]
        if not t:
            continue
        old = rows.get(item or link)
        # (what the one page leaves open the other one may say)
        if old:
            old[4] = [a if a not in (None, False) else b for a, b in zip(old[4], row)]
        else:
            rows[item or link] = [title, link, round(at[0][0], 6), round(at[0][1], 6), row]
    for x in facts:
        item, v = (
            x["b"]["value"].split("/")[-1],
            lambda k, low, high: (
                round(float(x[k]["value"]), 2) if k in x and low <= float(x[k]["value"]) <= high else None
            ),
        )
        row = [
            None,
            False,
            False,
            v("length", 4, 4000),
            v("width", 0.5, 60),
            None,
            int(n) if (n := v("spans", 1, 80)) else None,
            v("height", 1, 260),
            None,
            None,
        ]
        if item in rows:
            rows[item][4] = [a if a not in (None, False) else b for a, b in zip(rows[item][4], row)]
        elif row[6] or row[3] and row[7]:
            lon, lat = map(float, x["place"]["value"][6:-1].split())
            rows[item] = [
                x.get("name", {}).get("value", item),
                f"https://www.wikidata.org/wiki/{item}",
                round(lon, 6),
                round(lat, 6),
                row,
            ]
    good = sorted((r for r in rows.values() if r[4][0] or r[4][5] or r[4][6]), key=lambda r: (-(r[4][3] or 0), r[0]))
    out = [
        {
            "name": n,
            "source": s,
            "at": [lon, lat],
            **{k: v for k, v in zip(FIELDS, row) if v not in (None, False)},
            **SAID.get(n, {}),
        }
        for n, s, lon, lat, row in good
    ]
    if lacks := set(SAID) - {r["name"] for r in out}:
        raise SystemExit(f"no page for {lacks}")
    out += [{"name": n, "source": s, "at": at, "spans": spans} for n, s, at, spans in ROWS]
    OUT.write_text("[\n" + ",\n".join(json.dumps(r, ensure_ascii=False) for r in out) + "\n]\n")
    print(f"{len(out)} bridges; " + ", ".join(f"{sum(k in r for r in out)} {k}" for k in FIELDS))
    print(collections.Counter(r.get("structure") for r in out).most_common())


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--cache")
    main(p.parse_args().cache)
