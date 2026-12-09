# Places, amenities and official location data

What the map shows and the search looks through: OpenStreetMap places and amenities, official lists of cities,
cantons, SBB and the federal offices, and the toilets merged from all of them, for Bern (the box S,W,N,E = 46.9,
7.34, 46.99, 7.5: the City of Bern and the edges of Köniz, Muri, Ostermundigen, Ittigen) and for all of Switzerland
(`data/ch/`). `tools/build-map-places.mts` makes `map-places/`, the compact tiled copy the page loads, from all of them.

| File | Items | What | Built by |
|---|---:|---|---|
| `data/amenities.json` | 7,916 | Bern: OSM amenities, raw tags included | `build-amenities.mts` |
| `data/places.json` | 6,685 | Bern: OSM places (restaurants, shops, hotels, culture, sport, services, health, worship) | `build-places.mts` |
| `data/official-places.json` | 5,418 | Bern: Stadt Bern geoportal, Kanton Bern, SBB, Velospot | `build-official.mts` |
| `data/toilets.json` | 176 | Bern: OSM + ATLAS station toilets + the Nette Toilette restaurants | `build-toilets.mts` |
| `data/ch/osm-amenities.json.gz` | 97,956 | CH: OSM basic needs in 30 categories and the places with a WC, with canton | `build-amenities.mts --ch` |
| `data/ch/osm-places.json.gz` | 190,124 + 162,363 | CH: OSM places of the eight groups, and the amenities the file above leaves out | `build-places.mts --ch` |
| `data/ch/official-ch.json` | 11,991 | CH: 29 official sources (city toilets and fountains, AED registers, hospitals, BABS meeting points, SBB) | `build-official.mts --ch` |
| `data/ch/toilets-ch.json` | 9,403 | CH: OSM merged with station toilets, six cities' lists, the Nette Toilette restaurants, and the WCs of places and mountain huts | `build-toilets.mts --ch` |
| `data/street-slopes.geojson` | 4,569 | Stadt Bern's street slopes, the reference the walking network's grades are checked against ([walking-routes.md](walking-routes.md)) | once, by `archive/tools/build-streets.mts` |

## Rebuilding

Node 24, no npm packages; `unzip` on PATH for the first address run. The shared code (Overpass, downloads, Swiss
coordinates, the address register, the OSM categories) is `tools/lib.mts`. Downloads are cached in `data/raw/`
(git-ignored): the ATLAS CSVs and the address register are fetched when missing; delete a file to fetch it again.

```sh
node tools/build-places.mts             # data/places.json                (OSM, ~1 min)
node tools/build-amenities.mts          # data/amenities.json             (OSM)
node tools/enrich-addresses.mts         # addresses for both, in place
node tools/build-official.mts           # data/official-places.json       (~1 min)
node tools/build-toilets.mts            # data/toilets.json               (needs the four above)

node tools/build-amenities.mts --ch     # data/ch/osm-amenities.json.gz   (~10 min, one query per canton)
node tools/build-places.mts --ch        # data/ch/osm-places.json.gz      (~10 min; --cache <dir> keeps each answer for a re-run)
node tools/build-official.mts --ch      # data/ch/official-ch.json        (~30 s)
node tools/build-toilets.mts --ch       # data/ch/toilets-ch.json         (<1 s, needs data/toilets.json)
node tools/enrich-addresses.mts --ch    # addresses for the three data/ch files above but the places, in place (~40 s)

node tools/build-map-places.mts         # map-places/
```

Re-running a build resets the addresses of its output, so run the enrichment again afterwards (`build-toilets.mts --ch`
carries `address_source` over, so it may also run after it). Every builder checks its output and writes nothing when a
check fails: unique ids, every point inside its box, minimum counts, the LV95 formula against points published in
both systems (worst error 2.6 m), file sizes.

## On the map

`node tools/build-map-places.mts` (run after refreshing any of the files in `data/` or `data/ch/` it reads) writes `map-places/` (build of 2026-12-10: 421,326 places in 450 tiles, 23.1 MB, 7.2 MB gzipped). It sorts every category into one of the groups in `map-layers.ts` (toilets, drinking water, health, help, food, shops, money, benches, accessibility, tickets, bikes, kids, schools, sport, culture, places to stay, worship, recycling, other businesses) with an icon and a rank from 1 (hospitals, stations) to 5 (benches, bike racks). Its sources, in this order:

- Bern: `data/amenities.json`, `data/places.json` (an OSM object in both is kept once, the amenity's record filled in from the place's);
- all of Switzerland: `data/ch/osm-amenities.json.gz` and `data/ch/osm-places.json.gz` (OSM). An OSM object Bern's files have too keeps Bern's record, which gets the fields it lacks;
- the same named place mapped twice in OSM (a point and a building) within 60 m is kept once;
- toilets from `data/ch/toilets-ch.json` (below);
- official items: `data/official-places.json` (Bern) and, from `data/ch/official-ch.json`, drinking water, defibrillators, SBB ticket machines, waiting rooms and Wi-Fi, pharmacies, post offices and libraries (its toilets are in `toilets-ch.json` already; fountains whose water may not be drinkable, hospitals listed per department, helipads and emergency meeting points are left out). An official item is dropped when OSM has the same kind of thing within 25 m (75 m for pharmacies, post offices and libraries), filling in OSM's missing details from it; a Swiss one also when an official item of Bern's has it (the canton's defibrillators are in both lists under other ids).

**Tiles.** `map-places/index.json` has the tables every row points into (`cats`: group, glyph, rank, label; `sources`), a `version` naming those tables, and the tiles: `[file name, west, south, east, north, places]`. A tile is a cell of a 1/8° grid (about 9.5 × 14 km) cut into four, again and again down to 1/128°, while it has more than 5,000 places, so a city centre comes in several small files (the biggest 0.31 MB) and the countryside in a few. Its rows are `[lon, lat, category, name or 0, details?]` (`MapPlaceRow` in `src/types/data.d.ts`), in a stable order (category, latitude, longitude), so a rebuild from the same data gives the same files. Its file (`map-places/<level>-<column>-<row>.c.json`, e.g. `5-273-1516.c.json` = west 273/32°, south 1516/32°) has them in columns, which zip about a fifth smaller than the rows (`src/map-places-file.ts`, `MapPlaceTileFile`): `{ v: version, x, y, c, n, d }`, the positions in millionths of a degree, each less the row before (`x`, `y`), the categories as runs (`c`: category, how many rows, …), the names (`n`), and per detail field the rows that have it and its values (`d`). The page reads a tile only when its `v` is the index's, and turns it back into rows. A page of the builds before asks for `<key>.json`, which is gone: its places fail to load as on any missing file, rather than being read wrongly.

Toilets are the exception: they cover all of Switzerland and come from `data/ch/toilets-ch.json` (9,403 toilets: OSM merged with station toilets, six cities' own lists, the WCs of places and mountain huts and the Nette Toilette restaurants, see [Toilets](#toilets)), not from the OSM toilets in `amenities.json`. Bern's `data/toilets.json` only adds the notes the Swiss file leaves out, and the build fails if it has a toilet the Swiss file lacks. Who may use a toilet:

- The 101 toilets that are not for the public (`access` private, no, military, employees) are left off the map. Where a city's own list has such a toilet it is shown as public (3), and where only the station list has it, it is shown with the warning below (4).
- Toilets for customers or guests are labelled "Customer toilet", a Nette Toilette "Public toilet (Nette Toilette)". A Nette Toilette is recognised by its source, its notes or its name.
- The card says Key needed (`access` key, centralkey), Permit needed, Wheelchair users only (`access=wheelchair` or `wheelchair=only`) or May be closed or locked. The last one is for toilets whose notes say they are locked or shut ("Der Schlüssel muss am Billettschalter abgeholt werden"), found with a short list of German and French phrases in `build-map-places.mts`, so it misses other wordings.
- A search for the nearest toilet offers none of these restricted ones; "customer toilet" lists those for customers.

The card shows `paid` as Free, Fee (with the price) or Partly free (`mixed`), with the city's own fee text where there is one, and "Free for customers" where OpenStreetMap says so. Online search results (Photon, Google) that lie within 50 m of one of our toilets are dropped as duplicates; other online toilets, for example in Liechtenstein, stay in the list.

In the app, the icons are the **Places on the map** add-on's (`src/extensions/places/`, [extensions.md](extensions.md)) and the cards the **Community events** add-on's: the ••• menu's button shows them together, for the groups switched on under Settings › Events and places (community events, toilets and drinking water at first). `src/app/map-places.ts` loads the index (for the search too, with or without the add-ons) and the add-on, from zoom 12.5 while places are shown, the tiles in and around the view (a quarter of the view more on each side) each time the map settles; the map's source gets only the places of those tiles, in one update, and a view left before its tiles came is not drawn. Two seconds after the platform data, once the browser is idle and the map has no tiles on their way, the page loads the tiles a search needs (in view and within 10 km) ahead of it (`prefetchPlaces`), so the first view never shares the connection with them; on a connection that saves data or is slow (2g/3g) only the index (13 kB). The search, when its field is focused, loads the tiles within 10 km of the middle of the map and in view (`loadPlaces`), and a search those within 10 km of where it measures from (`ensurePlacesNear`) as well, those within 2 km (`PLACES_NEAR_KM`) asked for first, so the places close by join the list before the rest; "Search this area" loads those of the part of the map in view, and a category waits for them only when the online search finds nothing. Since the index and the tiles may come long after the page, they can be of a later deploy than it: a tile of another build than the index, or one no longer there, asks for a reload (a toast), and the index is read as the page knows it. Every row loaded stays, under the same index, for the page's life (the cards and the search refer to rows by it). The map keeps the same spacing between icons at every zoom: where they would crowd, higher ranks are shown first and the rest appear as you zoom in. Tap an icon for its details (opening hours, fee, wheelchair access, Eurokey, address, website) and directions.

## OpenStreetMap

Source: `https://overpass.osm.ch/api/interpreter` (the Swiss instance; overpass-api.de times out from here). Each query
carries a nonce comment and is tried six times with growing backoff on HTTP errors, XHTML error pages (overload,
`duplicate_query`) and any `remark` (a timeout or out-of-memory: a partial answer). Bern asks once in its box; the
Swiss builds ask once per canton (`area["ISO3166-2"="CH-XX"][admin_level=4]`), which drops Büsingen, Campione and
Liechtenstein and gives every item its `canton`; a way crossing a canton border is kept with the first canton.

**Categories** (`categorizeAmenity()`, `categorizePlace()` in `tools/lib.mts`, the same for Bern and Switzerland), first
match wins, so a library with free wifi stays a library:

- Amenities: toilets (`amenity=toilets`), drinking_water (`amenity=drinking_water`; a fountain or water tap with
  `drinking_water=yes`), pharmacy, hospital, clinic, doctors, library, atm, community_centre, supermarket
  (`shop=supermarket`), wifi (`internet_access=wlan` + `internet_access:fee=no`), aed (`emergency=defibrillator`),
  emergency_phone, then the `amenity=*` values kept as they are (bench, shelter, shower, post_office, post_box, bank,
  bureau_de_change, money_transfer, police, townhall, social_facility, place_of_worship, dentist, veterinary, telephone,
  public_bookcase, bicycle_repair_station, bicycle_parking, recycling, water_point, internet_cafe, car_sharing, taxi,
  bicycle_rental, food_sharing, give_box, embassy), embassy (`office=diplomatic`), lockers, phone_charging
  (`device_charging_station`), ev_charging, baby_changing, ticket_machine (vending public transport tickets),
  disabled_parking (`parking_space=disabled`, or parking with `capacity:disabled` > 0), playground, elevator. The 30
  basic needs (`CH_BASIC`) are `osm-amenities.json.gz`; the rest of Switzerland's are under `amenities` in
  `osm-places.json.gz`. Waste baskets are left out. Switzerland only: drinking water and showers that belong to another
  object are added as items of their own (id `node/1#drinking_water`, `node/1#shower`, with `host` and a `description`
  such as "Drinking water of this campsite.") where that category has nothing within 50 m, and the object is not
  `access=no|private|employees|military|closed`: `drinking_water=yes` on a
  campsite or caravan site (for guests), picnic site, shelter, rest area, well, spring, watering trough or water point
  (435 added), `shower=yes` on a campsite, hut, marina, lido, public bath or toilet block (209; guests only but at a toilet
  block or bathing place). Not a mountain hut's `drinking_water=yes`: most came from a 2025 import that took "sells
  drinks" for it, and huts say their tap water is not drinkable (Gspaltenhornhütte, Rifugio Föisc); not a toilet block's
  (a washbasin). Build of 2026-12-09: high hiking signposts (≥ 1,000 m) with drinking water within 1 km 53.1 % → 54.3 %
  (2 km: 83.0 % → 84.0 %), with showers within 2 km 9.5 % → 15 %. Two web checks of the same 40 random ones (toilets,
  water, showers): showers 9–10 of 10 confirmed or likely; the water at both huts that say were wrong (now left out), the
  unnamed wells and springs cannot be checked from afar (mapped by survey or local knowledge, one from aerial images).
- Places, by group: lodging (`tourism=hotel|hostel|…`) > health (`amenity=doctors|dentist|pharmacy|…`) > food_drink
  (restaurants, cafés, bars; food shops) > attractions_culture (theatres, cinemas, museums, viewpoints, tourist
  information) > worship > shopping (marketplace) > services (parking with a name or capacity, recycling centres,
  coworking, embassies, schools, banks, fuel, …; `shop=car|car_repair`) > leisure_sport (`leisure=*` that is not
  private) > shopping (any other `shop`) > health (`healthcare=*`) > services (`office=*`, `craft=*`) >
  attractions_culture (`historic=*`). Named places only, except parking, fuel and EV charging; the queries ask for
  named objects only where the rest would be dropped anyway.

**Doubles.** Amenities: the same category within ~1 m, or the same category and name within 15 m, is kept once, the node
before the way. Places: the same name and category within 25 m (a shop as a point and as its building) is kept once,
the one with more tags. An object can be both (a bank: a place in `services` and the amenity `bank`):
`build-map-places.mts` keeps it once.

**Formats.** Untagged fields are `null` in the Bern files and the CH amenities, and left out in `osm-places.json.gz`.

- `data/amenities.json` = `{ generated, source, items }`, an item `{ id: "node/123", lat, lon, category, name,
  opening_hours, fee, wheelchair, website, address ("street nr, postcode city"), level, access, operator, phone,
  description, changing_table, unisex, male, female, toilets_wheelchair, toilets_disposal, drinking_water, covered,
  backrest, capacity, indoor, check_date, tags }` (`tags`: every OSM tag but source*/note*/fixme*/created_by).
- `data/places.json` = `{ generated, source, bbox, counts: { [group]: { [category]: n } }, items }`, an item `{ id, lat,
  lon, group, category, name, brand, operator, address, street, housenumber, postcode, city, phone, email, website,
  opening_hours, wheelchair, wheelchair_description, toilets_wheelchair, cuisine, diet: {vegan: "yes", …}, outdoor_seating,
  takeaway, delivery, payment: {cash: "yes", …}, level, internet_access, wikidata, description, check_date, tags }`;
  `category` is the raw OSM value (a few renamed: `tourist_information`, `coworking`, `embassy`, `recycling_centre`).
  The big categories lose their `tags` if the file would pass 15 MB.
- `data/ch/osm-amenities.json.gz` = `{ generated, source, licence, counts, categories: { [category]: items } }`, an item
  `{ id, lat, lon (6 decimals), name, address ("street nr"), postcode, city, canton, opening_hours, fee, access,
  wheelchair, toilets_wheelchair, changing_table, unisex, operator, phone, website, level, indoor, drinking_water,
  check_date }`; toilets and showers also `charge`, `fee_conditional`, `payment_coins` and `paid`: `free` when fee=no/0
  or the charge is 0, `paid` when fee=yes or the charge is not 0 (`fee` wins), else null.
- `data/ch/osm-places.json.gz` = `{ generated, source, licence, groups: { [group | "amenities"]: { counts, items } } }`:
  places with the fields of `places.json` but `tags`, plus `canton`; amenities `{ id, lat, lon, category, canton, name,
  address, opening_hours, fee, access, wheelchair, website, operator, phone, level, description, changing_table,
  covered, backrest, capacity, check_date }`.

Build of 2026-11-21/28: the largest Swiss amenity categories are bench 106,814, drinking_water 17,902, aed 17,443,
bicycle_parking 16,997, playground 14,520; 6,834 toilets (165 in the Bern box, as many as the Bern build; `paid`:
free 3,187, paid 405, unknown 3,242). Street addresses in OSM are common for staffed places (library 80 %, police 75 %,
pharmacy 59 %) and rare for street furniture (toilets 3 %, drinking water and playgrounds 0 %), which is what the
address register fills in (below).

Licence: © OpenStreetMap contributors, ODbL 1.0. An app or derived database must credit "© OpenStreetMap
contributors" and keep derived data under the ODbL.

## Official data

`tools/build-official.mts`. A source that fails is listed in `sources` with `fetched_ok: false` and an `error`, and
the build goes on. Polygons are reduced to their centroid (Bern: `props.geometry_bbox = [W,S,E,N]`); LV95 sources
are converted with swisstopo's approximate formulas (~1 m).

**Bern** (`data/official-places.json`) = `{ generated, sources: [{ key, name, url, licence, count, fetched_ok, error? }],
items }`, an item `{ id: "<source key>/<native id>", source, lat, lon, category, name, address, opening_hours,
wheelchair_or_accessibility, phone, website, email, description, geometry_type, props }` with raw German values ("ja",
"nein", "unbekannt") and every source attribute in `props`. Sources: the Stadt Bern geoportal (`stadtbern.*`, 44
layers read through the ArcGIS REST query: map.bern.ch wants a browser User-Agent, and several layers have no WFS),
Kanton Bern GPKG downloads (`kantonbern.*`: AED, hospitals, elderly and disability care), SBB data.sbb.ch
(`sbb.*`; `mobiliar-im-bahnhof` has latitude and longitude swapped) and the Velospot GBFS v3 feed (`velospot`, ex-PubliBike;
a status snapshot in `props`). Categories include `aed, hospital, elderly_care, disability_services, disabled_parking,
acoustic_crossing_signal, tactile_paving, transit_stop, ticket_machine, wifi, bike_share, playground, sports, school,
city_office`. The city publishes no toilets, fountains, WiFi, pharmacies, doctors, libraries, ATMs or supermarkets:
for those OSM is the only machine-readable source.

**Switzerland** (`data/ch/official-ch.json`) = `{ generated, sources, items }`, an item `{ id, source, category, lat, lon,
name, address, postcode, city, canton, opening_hours, fee, paid, price, wheelchair (yes | limited | no | null), phone,
website, props }`. `fee` is the raw fee text; `paid` (`free | paid | null`) and `price` (as written, "Fr. 1.--") are set
for toilets and showers when the source states a fee. `free` means at least one WC of the site can be used without
paying, even if another cabin or time costs ("Behinderten-WC Fr. 1.-- oder Eurokey, Multifunktions-WC gratis"); "free
only with Eurokey" and "free pissoir only" do not count. `props` is the source record trimmed: blank, `n.a.` and `-`
values and geometry copies removed, strings cut at 300 characters, and never any private data (person names, `mobile`,
staff logins, Geneva's AED box unlock codes and contact phones, Kanton Bern AED host phones). `drinking_water` is a
fountain the source says is drinkable, `fountain` one where that is unknown or not so.

Licences: **open** = [opendata.swiss terms_open](https://opendata.swiss/terms-of-use#terms_open), **by** = terms_by
(cite the source), **by_ask** = terms_by_ask (commercial use needs the publisher's permission), **geo.admin** = the
[FSDI terms](https://www.geo.admin.ch/en/general-terms-of-use-fsdi).

| key | what | licence | count | quirks |
|---|---|---|---:|---|
| atlas.toilet | ATLAS station toilets ([toilet-v2](https://opentransportdata.swiss/de/dataset/toilet-v2) joined to service points) | opentransportdata.swiss | 617 | versions valid today; "Keine Toiletten verfügbar" dropped; the position is the **station centre**; no fee field |
| zh.zueriwc | Stadt Zürich Züri WC, fixed and mobile (WFS `Zueri_WC`) | open | 139 | the CKAN JSON links return an HTML page, so the WFS with GeoJSON/EPSG:4326; wheelchair from `kategorie`, fee from `gebuehren` |
| bs.wc | Basel-Stadt Sanitäre Anlagen ([100031](https://data.bs.ch/explore/dataset/100031/)) | by | 155 | `typ=Dusche` → shower; closed rows dropped, seasonal ones noted in `opening_hours`; pissoirs wheelchair=no |
| ge.wc | Ville de Genève WC publics (SITG `VDG_WC_PUBLIC`) | open | 78 | wheelchair yes when `USAGER` lists "Handicapés"; one record states a fee |
| lu.wc | Stadt Luzern WC-Anlagen (GPKG) | open | 60 | `IN_BETRIEB=1` only; includes Nette Toilette restaurants; no fee; last updated 2022 |
| sg.wc | Stadt St.Gallen POI "Öffentliche WC" | by | 33 | names only; ids are row numbers and can shift |
| zg.stadtmobiliar | Stadt Zug WC-Anlagen (37) and water points (90) | by | 127 | category and inventory number only; water points are `fountain` |
| zh.brunnen | Stadt Zürich fountains (WFS `wvz_brunnen`) | open | 1030 | private ones dropped; Züriwasser/Quellwasser drinkable; `abgestellt=ja` → `opening_hours`; `foto` (intranet) dropped |
| bs.brunnen | Basel fountains ([100008](https://data.bs.ch/explore/dataset/100008/)) | **by_ask** | 305 | drinking, decorative and paddling pools mixed, all `fountain`; ids are row numbers |
| sg.brunnen | St.Gallen Brunnenkataster | by | 110 | `trinkwasse=Ja` → drinkable |
| biel.brunnen | Biel/Bienne fountains (LV95 GeoJSON) | open | 222 | `potable=1` → drinkable; `gourde` kept |
| kantonbern.aed | Kanton Bern AED (GPKG), whole canton | open | 1906 | `telefon` dropped |
| bs.aed | Basel-Stadt defibrillators ([100019](https://data.bs.ch/explore/dataset/100019/)) | by | 235 | |
| ge.aed | Geneva public defibrillators (SITG) | open | 570 | unlock codes and phones dropped; `H24=OUI` → 24/7 |
| so.spitalstandorte | hospital and clinic sites of all cantons (Kanton Solothurn, Nov 2023) | open | 447 | the best national list found; no emergency flag |
| bazl.spitallandeplaetze | BAZL hospital helipads | geo.admin | 125 | `hospital_helipad`, a proxy for emergency capability; the point is the helipad |
| kantonbern.spital | Kanton Bern hospitals and clinics | open | 72 | acute/birth/psychiatric/rehab flags in `props.types` |
| zh.spital, zh.spitalnotaufnahme | Stadt Zürich hospital POIs, emergency departments | open | 148, 5 | one row per department |
| bs.spital | Basel-Stadt hospitals (STAC, zip64) | by | 13 | `props.emergency_department` |
| ge.hopitaux | Geneva hospitals and clinics (SITG) | open | 40 | |
| babs.notfalltreffpunkte | BABS emergency meeting points | geo.admin | 2944 | LV95; FL and DE dropped |
| sbb.wifistation, sbb.billetautomat, sbb.haltestelle-wartehallen | SBB Wifi@Station, ticket machines, waiting rooms | data.sbb.ch | 73, 1347, 938 | rows without position skipped; repeated ids get `#n` |
| bl.apotheken, ge.pharmacies | pharmacies of Basel-Landschaft; Geneva's that vaccinate | by; open | 48, 132 | the pharmacist's name dropped |
| ge.poste, lu.bibliothek | Geneva post offices; Luzern libraries | open | 70, 2 | |

Checked and not used: the Zentralschweiz AED layer and the Schwyz AED WFS (OSM exports, ODbL); First Responder and Swiss
AED registries (not open); the BAG hospital list (HTTP 500, no coordinates, by_ask); Swiss Post (portal closed);
Winterthur, Lausanne, Lugano and Bern city toilets (no open data); Glarus and Jura (Shapefiles only); a national library
list (none found); the Eurokey map of Pro Infirmis (no open licence: Eurokey comes from OSM `centralkey` and the city
lists only). Second search, 2026-12-09 (every opendata.swiss title): no further open list of drinking fountains or AEDs
(Fribourg's "eau potable" is the mains, the cantons' spring inventories say nothing of drinkability); Winterthur's WC
layer is a WMS only; Glarus' WFS `ch.gl.structure.rollstuhl-wc` (107) is wheelchair WCs inside offices, schools and
restaurants, not public ones. Open but not taken, as OSM has more or the map has no such category: playgrounds (Zürich,
Winterthur, Luzern, Bern, Basel, Biel), benches (Zürich, Winterthur, Luzern, Biel, Geneva), bike pumps (Zürich, Basel,
Luzern, Bern, Biel), fire places (Glarus 113, Luzern, Basel) and picnic places (Zürich 95, Geneva).

## Toilets

`tools/build-toilets.mts`. Every field but `id, lat, lon, sources` may be null (= unknown); OSM `"unknown"` becomes null.

- `toilets_wheelchair`: a wheelchair-accessible WC exists. OSM `toilets:wheelchair`, else `wheelchair` (on a standalone
  toilet it describes the toilet); ATLAS `wheelchairToilet` YES/PARTIALLY/NO → yes/limited/no; the city's normalised
  value. `wheelchair`: step-free access to the place.
- `eurokey = "yes"`: OSM `centralkey=eurokey` (known for Bern only; the slim Swiss file has no raw tags) or
  `access=centralkey`, Basel `eurokey`, Luzern `EUROKEY`, "Eurokey" in a Zürich fee text. null = unknown, not "no".
- `sources`: `osm:<id>`, `atlas:<sloid> (d m)` / `atlas.toilet/<sloid> (d m)`, `<city source>/<id> (d m)`,
  `nette:<n>` / `nette/<n>`, `osm-place:<id>` (the restaurant record of a Nette Toilette).

**Bern** (`data/toilets.json` = `{ generated, bbox, sources, items }`): 165 OSM + 12 ATLAS + 12 Nette Toilette = 176
toilets. A record of another source within 30 m of one already there is the same toilet (ATLAS: 100 m, as it gives
the station centre and its WCs are 30–80 m away); OSM values win, the other source fills nulls, a disagreeing wheelchair
value goes into `notes`. The 12 Nette Toilette restaurants come from the city's 2018 flyer, geocoded exactly with the
address register, and take wheelchair access and opening hours from the restaurant in `places.json` (10 found). ATLAS
`operator` is the station's operator; its edition dates are bulk edits, so not `check_date`.

**Switzerland** (`data/ch/toilets-ch.json`, items `{ id, lat, lon, name, address, postcode, city, canton, sources,
access, paid, price, wheelchair, toilets_wheelchair, eurokey, changing_table, unisex, opening_hours, operator, level,
check_date, notes, address_source?, address_distance_m? }`): 6,849 OSM + 486 city + 616 ATLAS + 12 Nette − 808 matched
+ 2,248 places with a WC = 9,403 toilets (build of 2026-12-10).

- Matching is one-to-one, the best pair first: a city WC and an OSM toilet within 30 m (382 of 486 matched); ATLAS and
  OSM within 100 m, where an OSM toilet that looks like a station's (Bahnhof/gare/SBB/BLS/… in its name or operator, a
  word of the station's name, or a `level`) gets 50 m of bonus (419 of 616); a Nette Toilette by the OSM id Bern matched
  it to, else within 30 m. The unmatched stay as items of their own; an unmatched ATLAS item says that its position is
  the station centre.
- Precedence: the city's data (and Nette) over OSM for `paid`, `price`, `wheelchair`, `toilets_wheelchair`, `eurokey`,
  a disagreement noted ("OSM says paid=free"; yes and designated count as the same); ATLAS only fills gaps. OSM wins for
  `name`, `opening_hours` (machine-readable), `access`, `operator`. The address moves as one unit: a stated one beats
  one derived from the register, OSM's beats the other source's.
- `paid`: `free` (OSM fee=no, charge 0 or fee=donation; "gebührenfrei", "kostenlos", "gratuit"; every Nette Toilette),
  `paid` (fee=yes, a charge, a price or "kostenpflichtig"; "Eurokey gratis" or "Pissoir gratis" alone is not free),
  `mixed` (a free and a paying WC by cabin or time of day: "06:00-22:00 Gratis. Nachts 1.- oder Eurokey", "Gratuit de 8h
  à 20h, payant de 20h à 8h"; typically the accessible WC costs CHF 1, free with a Eurokey), or null. Build of
  2026-11-21: free 3,217, paid 379, mixed 65, unknown 3,478; `toilets_wheelchair` known for 53 %; `eurokey=yes` 144.
- `price`: "CHF 1.00" (EUR only without a CHF amount), for paid and mixed when an amount is known (211).
- Places with a WC (`toilets_on_site` of `osm-amenities.json.gz`), for the mountains above all, where few toilets are mapped
  on their own: an OSM place tagged `toilets=yes`, or whose `toilets:wheelchair` is yes/designated/limited or that has a
  `toilets:access` (restaurant, campsite, hut, mall; 1,681 added; from the `toilets:*` tags not a shop but a mall or
  department store, nor from `toilets:wheelchair=no`, which mappers also set where there is no toilet; never a school,
  kindergarten, prison, church or pool basin, nor a closed place, `disused:*`) and every staffed mountain hut
  (`tourism=alpine_hut`, not `toilets=no`, not a bivouac or a `shelter_type`; 567 added, its WC assumed). One is added at the
  place's point where no toilet above, nor another such place, is within 50 m. Who may use it: `toilets:access`, else the
  place's own `access` but `yes` (`restricted` → permit, `Kunde` → customers, `closed` → no, anything else unknown is
  ignored), else anyone at a public place (parking, rest area, wilderness hut or a hut named bivouac, a station or toilet
  building) and customers everywhere else, also where the place is unknown (an office, a hospital or apartment building).
  This raised toilets inside ski areas from 459 to 585, and the hiking signposts above 1,000 m with a toilet within 1 km
  from 39 % to 48 % (2 km: 68 % → 79 %). Two independent web checks of the same 35 random ones (2026-12-09):
  every place at its point, one restaurant closed since; a WC stated for 10 / 23, likely for 22 / 8 (restaurants rarely say
  so). The cases they found wrong (a weather shelter and a bivouac taken for huts, a permit-only forest hut, an adult venue)
  are now left out or relabelled. Left as they are: club huts rented to groups (a WC, but for renters), and seasonality: many
  are open in summer or winter only, and the place's `opening_hours` is the only hint.
- Nothing is excluded: customers-only, private and permit toilets stay, flagged by `access` (city WCs get `yes`, ATLAS
  null). The map leaves out those not for the public (above).

## Addresses from the register

`tools/enrich-addresses.mts` fills the addresses the sources lack from swisstopo's *Amtliches
Gebäudeadressverzeichnis* (national CSV in LV95, open government data: "Source: swisstopo / Amtliches
Gebäudeadressverzeichnis"). The first run downloads the zip and caches the 3.18 million real addresses with a street
and a number as `data/raw/gebaeudeadressen-ch.csv.gz` (`E;N;street;nr;zip label`, 0.1 m; delete it to re-read the
zip); each run keeps only the addresses in the 50 m cells around the items it looks up.

- An item without an address takes the nearest register address within **25 m**: `address_source = "derived:gwr"`,
  `address_distance_m`. Bern: `address = "Street Nr, PLZ City"` (and `street/housenumber/postcode/city` in
  `places.json`); Switzerland: `address = "Street Nr"`, `postcode`, `city`. Values derived on an earlier run are redone,
  so the script can run again. A derived address is the nearest building entrance, not a verified postal address: for
  street furniture it means "next to this building"; a large area (a park) often gets none.
- Bern only: an OSM address whose street (`addr:street`, else `addr:place`) the register does not have within 50 m
  gets `address_check = "street_mismatch"` and `address_official` = the nearest register address. The comparison
  ignores case, accents (ß = ss), punctuation, `str.` = `strasse` and a number typed into the street. Read it as
  "check this": there are real errors (Flughafenstrasse 57 for Flugplatzstrasse 57; Hühnerbühlstrasse for
  Hühnerhubelstrasse), but most flags are businesses in big buildings whose register entrance is on another street.

Run of 2026-11-21: Bern places 29 % → 89 % with an address, amenities 11 % → 70 % (median 8–13 m to the derived
address; 40 street mismatches); Switzerland 20 % → 79 % over 113,155 items (OSM amenities 15 % → 77 %, official
68 % → 93 %, toilets 8 % → 82 %; median 6–13 m).

## Place search and Google Places

The search bar works like Google Maps: type a name ("Einstein Kaffee") or what you want ("pizza", "pharmacy open
now", "coffee"); Enter, "See results" or a category chip opens a list (photo, name, rating, price, open or closed
until when, distance, address) with a pin per place, kept in step (`src/app/place-sheet.ts`, loaded on first use).
A row or pin opens the place's card: photos, rating, hours for the week, address, phone, website, reviews where
Google has them, **Directions** (the journey planner) and **Start here**. Parts the data lacks are left out.

**Without a key (default, free):** places come from the Kante engine, swisstopo, `map-places/` and Photon
(OpenStreetMap); a card adds OpenStreetMap's tags (one OSM API request per type for a whole list) and a Wikidata
photo. "Open now" comes from OSM `opening_hours` (`src/opening-hours.ts`: day ranges, times, past midnight, `off`,
rules after `;` or `,`, and public holidays (`PH`): used on the days that are holidays in every canton, nothing said
on a day that is one in some cantons only, since a place does not say which canton it is in. Anything else such as
months or `sunrise` is shown as mapped, never guessed; 91% of the places' hours are understood). No reviews or
ratings: OSM has none.

**While typing** (`search()` in `src/app/search-places.ts`): the sources are asked after a pause in typing (200 ms,
350 ms with Google) and each joins the list when it answers. The list opens with the engine's rows, which lead it,
without waiting for swisstopo, and has only those until swisstopo has answered; the others then join below them.
Without the engine's rows, or for a kind of place ("pharmacy"), it waits for swisstopo as well. It waits up to
250 ms for the places online, but only for a source (Photon, Google's predictions) whose last answer came within
that. The answers of swisstopo and the engine are kept for ten minutes: a text searched again (a letter deleted and
typed again, the field opened again) asks them nothing and waits only 60 ms for a pause in typing (with Google, the
usual 350 ms).

The engine is also asked as you type (`typeAhead()`): each key narrows the rows listed to those that still fit the
longer text (a row found by a typo or another name stays), and the engine is asked at once when nothing is listed yet and after a short pause for the text typed
last (a little longer than you take between two keys, 120–160 ms), one request at a time, at most two while you type
on; its rows are listed as soon as they are in. Typing quickly, the engine is asked about twice as often as by
`search()` alone. A request made ahead that fails or is too slow does not mark the engine down (`search()`'s own do).

**With `googlePlacesKey` in `config.js`** (`src/places.ts`), Google is asked only for what each step needs, to
stay inside the free monthly caps (since March 2025 per SKU: Essentials 10,000, Pro 5,000, Enterprise 1,000; a
request is billed at the highest SKU of any field it asks for). The app's own limits are per device: only the
project's daily quotas (below) make sure all visitors together stay inside the caps:

| Step | Request | SKU (free/month) | Per device per day |
| --- | --- | --- | --- |
| Typing (from 3 letters, debounced 350 ms) | Autocomplete (New) with a session token; OSM keeps giving the rows with points | Autocomplete Requests, Essentials (10,000): free when the session ends in the Details of a place opened; a session without a pick, one ended by a place already opened on the page, or by a start (Essentials Details: its first 12) is billed per request | 300 |
| Results list | Text Search, Pro fields only (`id, displayName, shortFormattedAddress, location, primaryType(DisplayName), types, businessStatus`) | Text Search Pro (5,000) | 150 |
| Opening a place | Place Details with rating, price, hours, phones, website, photos, reviews, summary | Place Details Enterprise + Atmosphere (1,000) | 30 |
| A prediction picked as the start | Place Details `id,location` | Place Details Essentials (10,000) | 300 |
| Each Google photo shown | Photo media (first photo of a card; the others on tap) | Place Details Photos (1,000) | 30 |
| Google's own card | Maps Embed API iframe, only on tap | free, no limit | — |

- Ratings, price and hours are Enterprise fields, so the list does not ask for them; a place's rating shows in the
  list once you have opened it. List thumbnails are only free photos (OSM, Wikimedia, the engine's).
- Every Google answer is kept in memory for the page's life (the same text from about the same spot, ~1 km, or the
  same place is never asked twice). Nothing of Google's content is stored on the device: Google's terms allow
  storing place IDs (and coordinates for 30 days) only. `localStorage` holds just the day's request counts.
- Over the per-device daily limit (`DAILY` in `places.ts`, about a 31st of each cap; `googleDailyLimits` in
  `config.js` lowers it), or after Google answers 429 (quota) or 403, that kind of request switches to OSM for the
  rest of the day, and a card offers Google's free Embed card instead of Google's details.
- `googlePlacesMode: 'embed'` never calls the Places API: OSM everywhere, Google's Embed card on request. It costs
  nothing at any volume and needs only the Maps Embed API.

### Setting up the key so it can never cost anything

1. Google Cloud console: a project with a **billing account attached** (Google requires one even when usage stays
   within the free caps).
2. APIs & Services → enable **Places API (New)** and **Maps Embed API**.
3. Credentials → API key → restrict it to those two APIs and to the site's HTTP referrers
   (`https://justmycode37.github.io/*`, `http://localhost:8000/*`). The page sends the key from the browser.
4. APIs & Services → **Places API (New)** → **Quotas & System Limits**: set the per-day limits (Edit quota) of
   `SearchText` to 160, `GetPlace` to 32 (it covers both Details SKUs, so this keeps the Enterprise + Atmosphere one
   under 1,000 a month), `AutocompletePlaces` to 320 and `GetPhotoMedia` to 32. Where a method only offers a
   per-minute limit, the Google path cannot be guaranteed free (the per-device limits do not add up across
   visitors: two of them opening 30 places a day pass 1,000 a month): use `googlePlacesMode: 'embed'` instead.
   Over a quota Google answers 429, which the app treats as "OSM for today". These quotas are the only hard stop
   for all visitors together; the device limits spread them out.
5. Billing → Budgets & alerts: a budget of 1 CHF with an alert, to hear of any charge at once (a budget alone does
   not stop spending).

Rough cost beyond the caps (USD per 1,000, first tier): Autocomplete 2.83, Text Search Pro 32, Place Details
Enterprise + Atmosphere 25, Place Details Essentials 5, photos 7. With the quotas above none of it is reached.

**Terms:** Google's Maps Platform terms restrict showing Places API content (names, ratings, reviews, photos) on or
next to a non-Google map, which the MapLibre map is (`googlePlacesKey` has done this since the first Google
search). Check the terms for your billing country before publishing with a key. The Maps Embed card (Google's own
map) and the OSM data are not affected: `googlePlacesMode: 'embed'` is the safe choice for a public site.
