# Search (`Search`)

The engine's `Search` call (`q`, `near`, `limit`, `tags`, `named`, `within`, `radius_m`) queries `kante-search` for stations and stops, streets and house numbers, postcodes, and places from
OpenStreetMap and official registers. A place can be a town, a restaurant, a shop, a museum, a mountain or something similar.
`near` ranks nearer results first among equal matches; `limit` is 1–30 (default 10; up to 40 with `tags`). `within`
keeps only results inside a box. How matching and ranking work is described at the top of
`engine/crates/search/src/lib.rs`. `Reverse` names what is at a point (below).

## Finding places

- **By name**: "Einstein", "Migros", "Zytglogge". Alternative names, short names and names in other
  languages count too.
- **By kind**: "restaurant", "Apotheke", "Glace", "Baumarkt". Every category also answers to the words people
  type for it in German, French, Italian and English (`cats::keywords`).
- **By what it serves**: "pizza", "sushi", "thai", "kebab", "vegan". These come from the `cuisine` and `diet:*`
  tags, with the common cuisines also in other languages: "italienisch", "japanisch", "pizzeria"
  (`cats::cuisine_keywords`).
- Kind and cuisine words count only when typed (nearly) in full, so "pi" does not list every pizzeria. They
  combine with a town: "pizza zürich", "apotheke thun". English words count as well as the local ones ("library",
  "church", "police station"), and so do the names of a police post ("Polizeiposten", "gendarmerie").
- **A town typed in full** ("Eschen", "Steg") comes before the places whose names only begin with it ("Eschenbach",
  "Steggasse") or only hold it among other words, however near or well known those are. A station or stop of that
  town ("Bern, Bahnhof") still comes before the town, as before. Among the town's stops, its main station (a name
  that after the town only says "Hbf", "Bahnhof", "gare", "stazione", "SBB" …) comes first: "Lörrach" is Lörrach Hbf
  before Lörrach-Stetten, however much nearer the map Stetten is.
- **A country named after a place** ("planken liechtenstein", "steg schweiz", "Vaduz / Liechtenstein") says where:
  the words before it are searched alone and the results in that country come first, those elsewhere after them. The
  words include Germany and Austria ("Deutschland", "Österreich") and Switzerland and Liechtenstein ("schweiz",
  "suisse", "svizzera", "svizra", "switzerland", "liechtenstein", "fürstentum"), the last one also begun ("liechtens").
  A place whose own name holds the word ("Kunstmuseum Liechtenstein", "Hotel Schweizerhof") is still found by it,
  first when its name is typed in full. A map's region or a station's timetable country supplies
  the country. Within the Swiss extract, and for stations across Liechtenstein, search uses the country's
  OpenStreetMap boundary simplified to about 100 m. Punctuation, a slash among it, separates words.
- A business that has a website, opening hours or a photo on OpenStreetMap ranks slightly above a bare name. A
  Wikidata link ranks it higher still. This stands in for ratings, which OpenStreetMap does not have.
- **By OpenStreetMap tag** (`tags`, engines whose `GetMeta.features` list `search-tags`): below.

## Places of a kind (`tags`)

`tags: ["amenity:pharmacy", "shop:chemist"]` lists the places with any of these tags (`key:value`, at most 24),
nearest to `near` first: within `radius_m` of it (default 1500 m, at most 25 km), or inside `within` when it is set.
`limit` is then 1–40. Many kinds are mostly unnamed places (a car park, a cash machine): with `named` (1–40) the
list goes on past the `limit` nearest with places that have a name, until `named` of them are listed, so that the
places with a name are not crowded out by those without (the app asks for 40 and 40). Without it, the `limit`
nearest. `q` is optional; when given, it keeps the places whose names (alternative names, the words
of their kind, an unnamed one's operator) have its words, as the app's filters do ("Gemeinde" among
`office:government`). Each result's `tag` is the tag it was found by, and `dist_m` its distance from `near`.

A place answers to the tag that made it its kind and to its other kinds: a hotel with `amenity=restaurant` also
answers to `amenity:restaurant`, and `cuisine`-like lists ("cafe;bakery") count as each value. The kinds are
OpenStreetMap's `place`, `aeroway`, `tourism`, `amenity`, `leisure`, `shop`, `healthcare`, `historic`, `office`,
`craft`, `man_made`, `natural` and others the index knows (`cats::classify`, `cats::kind_tags`; up to four tags a
place).

Some kinds are often unnamed and still what a traveller looks for. These are found by tag even without a name, and
never by a search for a name (`cats::utility`): `amenity:atm` ("Cash machine"), `amenity:toilets` ("Toilets"; not
those for customers only), `amenity:drinking_water`, `amenity:fountain`, `amenity:parking` (not spaces along a
street), `amenity:charging_station`, `amenity:bicycle_rental` and `amenity:fuel`, unless `access` is `private` or
`no`. An unnamed one is called by its kind, with its operator when mapped ("Cash machine (UBS)"); its `detail` is
its kind and town (with its address when mapped), the town being that of the nearest house. Benches, playgrounds
and post boxes without a name are not in the index.

## Addresses, postcodes and named places

Besides OpenStreetMap, the index reads three optional swisstopo inputs in `data/raw` (`scripts/fetch-data.sh`
fetches them; `engine/crates/search/src/official.rs` reads them). The build works without any of them.

| Input | File | Gives | GetMeta feature |
|---|---|---|---|
| Building address register | `register/adr.csv.zip` | Every Swiss building address: street, number, postcode, locality, municipality, canton | `search-register` |
| Directory of localities and postcodes | `localities/plz.csv.zip` | "3011", "3011 Bern", and villages OpenStreetMap has no place for | `search-names` (with swissNAMES3D) |
| swissNAMES3D | `names/swissnames3d.csv.zip` | Hamlets, quarters, peaks, passes, lakes, valleys, glaciers … | `search-names` |

- **Addresses**: the register's addresses join OpenStreetMap's. An OSM address with the same street and house
  number within 50 m of a register address is its twin and is left out, so a building with several entrances
  mapped counts once. OSM addresses without a twin stay: Liechtenstein's, and the few the register lacks.
- **Municipality and canton**: every address, street and place also answers to its municipality and canton ("Ittigen",
  "BE", "Bern"). These narrow a search but cost a little, so a result in the town of that name ranks first.
- **Postcodes**: one place per postcode and locality, listed as "Postcode" ("3011" → `3011` · Bern). A postcode
  shared by two localities gives two.
- **swissNAMES3D** names rank below OpenStreetMap's places, stops and addresses, so they fill gaps and never push
  those out of the top three. A name OpenStreetMap already has close by is not added again. Its cable car and chair
  lift stations ("Mörlialp (Talstation)") are added as "Cable car station" unless the timetable has a stop within
  150 m.
- **Outbuildings**: the register numbers a house's outbuildings after it ("Erlenring 11.1", a garage of number 11).
  Such an address is named as its house ("Erlenring 11") in results and pin labels.
- **Typed words that find nothing**: when a query finds fewer than three results, words found nowhere and filler
  words ("in", "plz", "gemeinde", "adresse") are left out, then any one other word, then any two. Each of these steps
  ranks below the one before it.

The engine lists `search-tags` and `reverse-poi` only when its index has places by kind and was built with
Liechtenstein's extract too (`raw/osm/liechtenstein-latest.osm.pbf`: Switzerland's has only a strip of it), and
`search-register` and `search-names` in GetMeta's `features` only when it built its index with that
data (`search-names`: swissNAMES3D and the directory of localities and postcodes both), so an app can fall back to
another geocoder until then.

## What a result carries

A `Place` in `SearchResponse.results` (kante/proto/kante/v1/engine.proto), in protobuf's text form:

```text
results {
  id: "poi:3299207088"  kind: PLACE_KIND_POI  name: "Cavallo Star"
  detail: "Restaurant · Bubenbergplatz 8, Bern"
  pos { lat_e7: 469475754 lon_e7: 74382717 }  dist_m: 149   # dist_m: with `near`
  icon: "restaurant"                                    # what to draw (below)
  category: "Restaurant"                                # places: the first part of `detail`
  prominence: 54                                        # places: how well known, 0…100 (below)
  tag: "amenity:restaurant"                             # places: the OpenStreetMap tag of its kind
  info {                                                # places: only what is mapped; absent when nothing is
    cuisine: "Italian, Pizza"
    diet: "Vegan options, Vegetarian options"
    opening_hours: "Mo-Sa 08:30-23:00; Su 10:00-22:00"  # OpenStreetMap's opening_hours, as mapped
    website: "https://www.cavallostar.ch/"
    phone: "+41 31 3117679"
    image: "https://commons.wikimedia.org/wiki/Special:FilePath/….jpg?width=400"
    wikidata: "Q246105"                                 # its photo is property P18 there, when `image` is missing
    brand_wikidata: "Q680727"                           # its brand's logo is property P154 there (Migros, Coop …)
    stars: "4"                                          # hotels
    wheelchair: "yes"                                   # OpenStreetMap's wheelchair: yes, limited or no
    logo: "https://commons.wikimedia.org/wiki/Special:FilePath/….svg?width=400"  # the brand's logo (Wikidata P154)
  }
}
```

`prominence` is ten times the score the app gave a category's places from OpenStreetMap's API and Wikidata (`enrich`
in `src/places.ts`), at most 100: 3 for a Wikidata item, 2 for a photo, 1.5 for a website, 1 for opening hours, 0.4
a hotel star and 0.1 a tag (at most 25), so a tenth of it ranks a list as that score did (`cats::prominence`).

`image` is a Wikimedia Commons file (`image=File:…`, `wikimedia_commons=File:…` or a Commons page URL), scaled to
400 px, or a direct `https` link to a `.jpg`/`.png`/`.webp`. Links to pages that only show a picture (Flickr,
Mapillary, a Commons category) are left out. When OpenStreetMap has no picture, `image` is the photo (P18) of the
place's `wikidata` item, and `logo` the logo (P154) of its `brand_wikidata` item, both from Wikidata as it was when
the index was built (`raw/wikidata/pictures.tsv`, below). The running engine never calls Wikidata. GetMeta lists
`search-pictures` when the file held every item the extract's places name (`kante wikidata-wanted`; items without a
picture are recorded too: one with neither P18 nor P154, one deleted, one Wikidata refuses as no item; a redirected
one with its target's pictures), so that a place without `image` or `logo` has none on Wikidata either: the app then shows
them as they are and does not call Wikidata. On an engine without it (the file is missing some, as after a first
build without `KANTE_WIKIDATA_UA`, or the build log's "… items wanted not in it") the app looks up the `wikidata`
photo, or else the `brand_wikidata` (`brandWikidata` in TypeScript) logo, for what is missing (`fillPhotos` in
`src/app/search-places.ts`, `enrich()` in `src/places.ts` for lists of a kind).

### Icon keys

`station`, `address`, and for places (a postcode is `place`):

| Key | For |
|---|---|
| `restaurant`, `fast_food`, `cafe`, `bar`, `ice_cream`, `bakery` | food and drink |
| `grocery`, `mall`, `shop`, `hairdresser` | shops |
| `pharmacy`, `hospital`, `doctor`, `dentist` | health |
| `hotel`, `hut`, `camping` | places to stay |
| `museum`, `theatre`, `zoo`, `castle`, `sight`, `viewpoint` | culture and sights |
| `worship`, `school`, `library`, `civic`, `police`, `post`, `bank`, `office`, `info` | services |
| `toilets`, `drinking_water` | needs on the way |
| `parking`, `car`, `bike`, `taxi`, `airport` | getting around |
| `sport`, `swim`, `park` | sport and leisure |
| `city`, `village`, `mountain`, `water`, `nature` | towns and landscape |
| `place` | anything else |

New keys may be added; a client should draw an unknown key as `place`.

## Pin labels (`Reverse`)

`Reverse` names what is at a point: a named place within 30 m and no farther than the nearest house (one goes to
it: a shop, a museum, a station's kiosk; not a town, a hill, a road or a power line; only OpenStreetMap's places, so
never a postcode or a swissNAMES3D name, which sit on houses), else the nearest house within
60 m, else the nearest street within 150 m, else the nearest named place, towns and villages preferred. `dist_m` is
how far the answer is from the point, so that the app can say "Near …", and `tag` the kind of a place found. Engines
whose `GetMeta.features` list `reverse-poi` do the first step.

## Rebuilding

The server maps two files in `data/built`. The `search-places` step builds `search-places.bin` from each
selected region's extracts, registers, names and optional pictures. The `search` step builds `search.bin`
from the timetable and that places cache. A timetable change rebuilds only the station file.
`kante build --only search` also refreshes a missing or stale places file. Ship the two files together
with their manifest. The server falls back to station names if the search cache is stale.

Select regions with `--regions ch,de,at`. Switzerland and Liechtenstein share one index. Germany has
one per state when files use Geofabrik names or the corresponding two-letter state codes. Austria has
one national index. Keep each map area once, for example either a state or all its district extracts.
Each index has its own lists for common prefixes. Bounded searches skip indexes whose data lie outside
the requested box. A position without a box still allows a match in another country. The inputs per region are in
[BUILD.md](BUILD.md), "Regions and the raw layout"; Germany and Austria below.

The index also reads Wikidata's photos and logos,
`raw/wikidata/pictures.tsv` (`scripts/fetch-data.sh --wikidata`). `kante wikidata-wanted` lists the Wikidata items
the extract's places name (those without a photo, and every brand: 21 423 for the Swiss extract of December 2026),
and `scripts/wikidata-pictures.py` asks Wikidata for those not fetched yet or a month old, 50 at a time. Wikimedia
allows a client 10 requests a minute unless its User-Agent names a contact, so the script waits 6.5 s between
requests (about 50 minutes for all of them), or 1 s with `KANTE_WIKIDATA_UA` set to a User-Agent with a contact. A
deploy fetches the items not fetched yet for up to 10 minutes before each build (`deploy/deploy.sh`: all of them the
first time, after that those of places new in the map), the Monday refresh those and the ones a month old for up to
30 (`deploy/refresh-data.sh`), each going on where the last stopped, and a change to the file rebuilds the index. An
id that is none (`Q0`, a leading zero) is not wanted: Wikidata refuses a whole request of 50 that names one, which
once stopped every run at the same batch and left 128 items never fetched.
Without it the index is built as before, with OpenStreetMap's photos only.

## Germany and Austria

Each region searches its own station and map vocabulary, with its own corrections and shorter readings; the merge
weighs the country, town and postcode the query names and where the matches lie. With no location evidence every
region stands equal: no default country.

- **Stations.** Feeds of one region share one station vocabulary. A station is found by its shown name, by the
  names other feeds give it and by the name as its feed writes it together with its town
  ([JOIN.md](JOIN.md), "Names and towns"); "Hbf" is "Hauptbahnhof", "Bf" "Bahnhof". A town typed alone gives its
  rail hub before its bus platforms or a nearby attraction. Prominence uses a fixed calibration (the Swiss 2026
  busiest station's 16,134 weighted departures a day), so joining feeds does not reorder Swiss stations by
  rescaling.
- **Near a centre**, the nearest mapped points decide which maps answer; other regions contribute real matches
  within 25 km, or stations within 750 m of the leading local stop. A box filters each reading. A numbered street
  with a named town checks the regions that know that town; an exact number, street and locality beat a nearer
  partial match.
- **Addresses.** The German registers differ by state ([docs/regions.md](../../docs/regions.md), "Germany"): the
  index takes a missing postcode from a matching map point before merging the two, carries the state over,
  normalises "Str." and drops municipal titles. A register number keeps the map's spelling where the two are equal
  after case and space folding ("7A" and "7a"). Map and register points of one house are merged within 50 m.
- **Liechtenstein** is told from Switzerland by its OpenStreetMap boundary simplified to about 100 m
  (`search/src/country.rs`).

### Measuring

Cases come from the source files, not the index: reservoir samples of OpenStreetMap nodes (seed 20261214) and the
busiest stations of the joined timetable. Keep the generated files outside the repository. From the repository root,
one empty output directory per country:

```sh
uv run --no-project --python 3.12 --with osmium python -I tools/search-eval/dach.py de "$DE" \
  "$OSM/berlin-latest.osm.pbf" "$OSM/bremen-latest.osm.pbf" "$OSM/freiburg-regbez-latest.osm.pbf" \
  --gtfs "$RAW/de/gtfs/delfi.zip" --swiss "$RAW/gtfs/gtfs.zip"
uv run --no-project --python 3.12 --with osmium python -I tools/search-eval/dach.py at "$AT" \
  "$OSM/austria-latest.osm.pbf" --gtfs "$RAW/at/gtfs/mvo-rail.zip"
cd kante/engine
cargo run --locked --release -p kante-search --example dach-eval -- "$DE" \
  "$OSM/berlin-latest.osm.pbf" "$OSM/bremen-latest.osm.pbf" "$OSM/freiburg-regbez-latest.osm.pbf"
cargo run --locked --release -p kante-search --example dach-eval -- "$AT" "$OSM/austria-latest.osm.pbf"
```

`dach-eval` without map files uses the `search-places.bin` in the case directory (one made by `kante build` with
registers, say). A hit is an address in the top three with the exact number suffix within 60 m; reverse is asked
3 m north of a sampled house; kinds within 1.5 km, scored by OpenStreetMap id; station names grouped by the first
three id fields. `KANTE_EVAL_MISSES=1` prints each miss with its reason.

The station suite replays a frozen set of names for the busiest 300 German and 100 Austrian stations, expecting the
exact timetable station id (`station-eval`: `sample`, `isolated`, `owners`, `stations`, `measure`):

```sh
cargo build --locked --release -p kante-search --example station-eval
E=target/release/examples/station-eval
$E sample "$TT" > busy.tsv                       # $TT: a built timetable.bin
python3 ../../tools/search-eval/stations.py busy.tsv "$ZHV" > station.tsv   # $ZHV: raw/de/registry/zhv.zip
$E isolated "$TT" station.tsv                   # the stations alone
$E owners "$TT" station.tsv                     # the owning feeds' names only, for comparison
$E stations "$TT" "$OUT/search.bin"             # $OUT holds a search-places.bin of the sampled maps
$E measure "$OUT/search.bin" station.tsv        # the stations with the places
```

`compare A.bin B.bin queries.tsv` lists the answers that differ between two indexes; `memory` what an index adds.

Figures of December 2026 (search-v14, the three-country timetable of 320,553 stations):

| Suite | Germany | Austria |
|---|---:|---:|
| Addresses, variants, reverse, kinds, typos, stations (strict, top three) | 422/450 (93.8 %) | 396/440 (90.0 %) |
| Busiest stations, first | 1,552/1,585 | 458/458 |
| Busiest stations, top three | 1,585/1,585 | 458/458 |

The Swiss comparison (`same.py`, the 373 Search and 300 Reverse rows of `same-requests.jsonl`): an engine of Switzerland
alone gives 346 identical Search answers (356 the same first result) and all 300 Reverse; the 27 that differ from
`main` are deliberate (15 platform queries now answered by the station, 12 where dropped words keep the
destination). A three-country engine gives 311 identical (350 the same first) and 288 Reverse: the rest are matches
from the added maps and feeds near the border.
