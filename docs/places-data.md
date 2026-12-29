# Places, amenities and official location data

What the map shows and the search looks through: OpenStreetMap places and amenities, official lists of cities,
cantons, SBB and the federal offices, and the toilets merged from all of them, for Bern (the box S,W,N,E = 46.9,
7.34, 46.99, 7.5: the City of Bern and the edges of Köniz, Muri, Ostermundigen, Ittigen) and for all of Switzerland
(`data/places/ch/`). `tools/build-map-places.mts` makes `data/map-places/`, the compact tiled copy the page loads, from all of them.

| File | Items | What | Built by |
|---|---:|---|---|
| `data/places/amenities.json` | 7,916 | Bern: OSM amenities, raw tags included | `build-osm.mts amenities` |
| `data/places/places.json` | 6,685 | Bern: OSM places (restaurants, shops, hotels, culture, sport, services, health, worship) | `build-osm.mts places` |
| `data/places/official-places.json` | 5,418 | Bern: Stadt Bern geoportal, Kanton Bern, SBB, Velospot | `build-official.mts` |
| `data/places/toilets.json` | 176 | Bern: OSM + ATLAS station toilets + the Nette Toilette restaurants | `build-toilets.mts` |
| `data/places/ch/osm-amenities.json.gz` | 97,956 | CH: OSM basic needs in 30 categories and the places with a WC, with canton | `build-osm.mts amenities --ch` |
| `data/places/ch/osm-places.json.gz` | 190,124 + 162,363 | CH: OSM places of the eight groups, and the amenities the file above leaves out | `build-osm.mts places --ch` |
| `data/places/ch/official-ch.json` | 7,890 | CH: 19 official sources (city toilets and fountains, AED registers, pharmacies and post offices of BL and GE, SBB) | `build-official.mts --ch` |
| `data/places/ch/toilets-ch.json` | 9,403 | CH: OSM merged with station toilets, six cities' lists, the Nette Toilette restaurants, and the WCs of places and mountain huts | `build-toilets.mts --ch` |
| `data/map/street-slopes.geojson` | 4,569 | Stadt Bern's street slopes, the reference the walking network's grades are checked against ([walking-routes.md](walking-routes.md)) | once, by `archive/tools/build-streets.mts` |

## Rebuilding

Node 24, no npm packages; `unzip` on PATH for the first address run; Python with `osmium` and `shapely` for OSM. The shared code (OSM queries, downloads, Swiss
coordinates, the address register, the OSM categories) is `tools/lib.mts`. Downloads are cached in `data/raw/`
(git-ignored): the ATLAS CSVs and the address register are fetched when missing; delete a file to fetch it again.

```sh
node tools/build-osm.mts places             # data/places/places.json                (OSM, ~1 min)
node tools/build-osm.mts amenities          # data/places/amenities.json             (OSM)
node tools/build-osm.mts enrich         # addresses for both, in place
node tools/build-official.mts           # data/places/official-places.json       (~1 min)
node tools/build-toilets.mts            # data/places/toilets.json               (needs the four above)

node tools/build-osm.mts amenities --ch     # data/places/ch/osm-amenities.json.gz   (~3 min, one query per canton)
node tools/build-osm.mts places --ch        # data/places/ch/osm-places.json.gz      (~3 min; --cache <dir> keeps each answer for a re-run)
node tools/build-official.mts --ch      # data/places/ch/official-ch.json        (~30 s)
node tools/build-toilets.mts --ch       # data/places/ch/toilets-ch.json         (<1 s, needs data/places/toilets.json)
node tools/build-osm.mts enrich --ch    # addresses for the three data/places/ch files above but the places, in place (~40 s)

node tools/build-map-places.mts         # data/map-places/
```

Re-running a build resets the addresses of its output, so run the enrichment again afterwards (`build-toilets.mts --ch`
carries `address_source` over, so it may also run after it). Every builder checks its output and writes nothing when a
check fails: unique ids, every point inside its box, minimum counts, the LV95 formula against points published in
both systems (worst error 2.6 m), file sizes.

## On the map

`node tools/build-map-places.mts` (run after refreshing any of the files in `data/` or `data/places/ch/` it reads) writes `data/map-places/` (build of 2026-12-10: 421,326 places in 450 tiles, 23.1 MB, 7.2 MB gzipped). It sorts every category into one of the groups in `map-layers.ts` (toilets, drinking water, health, help, food, shops, money, benches, accessibility, tickets, bikes, kids, schools, sport, culture, places to stay, worship, recycling, other businesses) with an icon and a rank from 1 (hospitals, stations) to 5 (benches, bike racks). Its sources, in this order:

- Bern: `data/places/amenities.json`, `data/places/places.json` (an OSM object in both is kept once, the amenity's record filled in from the place's);
- all of Switzerland: `data/places/ch/osm-amenities.json.gz` and `data/places/ch/osm-places.json.gz` (OSM). An OSM object Bern's files have too keeps Bern's record, which gets the fields it lacks;
- the same named place mapped twice in OSM (a point and a building) within 60 m is kept once;
- toilets from `data/places/ch/toilets-ch.json` (below);
- official items: `data/places/official-places.json` (Bern) and, from `data/places/ch/official-ch.json`, drinking water, defibrillators, SBB ticket machines, waiting rooms and Wi-Fi, pharmacies, post offices and libraries (its toilets are in `toilets-ch.json` already; fountains whose water may not be drinkable are left out. Hospital lists, helipads, emergency meeting points and Basel's fountains were dropped from the build in December 2026 because nothing read them). An official item is dropped when OSM has the same kind of thing within 25 m (75 m for pharmacies, post offices and libraries), filling in OSM's missing details from it; a Swiss one also when an official item of Bern's has it (the canton's defibrillators are in both lists under other ids).

**Tiles.** `data/map-places/index.json` has the tables every row points into (`cats`: group, glyph, rank, label; `sources`), a `version` naming those tables, and the tiles: `[file name, west, south, east, north, places]`. A tile is a cell of a 1/8° grid (about 9.5 × 14 km) cut into four, again and again down to 1/128°, while it has more than 5,000 places, so a city centre comes in several small files (the biggest 0.31 MB) and the countryside in a few. Its rows are `[lon, lat, category, name or 0, details?]` (`MapPlaceRow` in `apps/web/src/types/data.d.ts`), in a stable order (category, latitude, longitude), so a rebuild from the same data gives the same files. Its file (`data/map-places/<level>-<column>-<row>.c.json`, e.g. `5-273-1516.c.json` = west 273/32°, south 1516/32°) has them in columns, which zip about a fifth smaller than the rows (`apps/web/src/places.ts`, `MapPlaceTileFile`): `{ v: version, x, y, c, n, d }`, the positions in millionths of a degree, each less the row before (`x`, `y`), the categories as runs (`c`: category, how many rows, …), the names (`n`), and per detail field the rows that have it and its values (`d`). The page reads a tile only when its `v` is the index's, and turns it back into rows. A page of the builds before asks for `<key>.json`, which is gone: its places fail to load as on any missing file, rather than being read wrongly.

Toilets are the exception: they cover all of Switzerland and come from `data/places/ch/toilets-ch.json` (9,403 toilets: OSM merged with station toilets, six cities' own lists, the WCs of places and mountain huts and the Nette Toilette restaurants, see [Toilets](#toilets)), not from the OSM toilets in `amenities.json`. Bern's `data/places/toilets.json` only adds the notes the Swiss file leaves out, and the build fails if it has a toilet the Swiss file lacks. Who may use a toilet:

- The 101 toilets that are not for the public (`access` private, no, military, employees) are left off the map. Where a city's own list has such a toilet it is shown as public (3), and where only the station list has it, it is shown with the warning below (4).
- Toilets for customers or guests are labelled "Customer toilet", a Nette Toilette "Public toilet (Nette Toilette)". A Nette Toilette is recognised by its source, its notes or its name.
- The card says Key needed (`access` key, centralkey), Permit needed, Wheelchair users only (`access=wheelchair` or `wheelchair=only`) or May be closed or locked. The last one is for toilets whose notes say they are locked or shut ("Der Schlüssel muss am Billettschalter abgeholt werden"), found with a short list of German and French phrases in `build-map-places.mts`, so it misses other wordings.
- A search for the nearest toilet offers none of these restricted ones; "customer toilet" lists those for customers.

The card shows `paid` as Free, Fee (with the price) or Partly free (`mixed`), with the city's own fee text where there is one, and "Free for customers" where OpenStreetMap says so. Online search results (Photon) that lie within 50 m of one of our toilets are dropped as duplicates; other online toilets, for example in Liechtenstein, stay in the list.

In the app, the icons are the **Places on the map** add-on's (`apps/web/src/extensions/places/`, [extensions.md](extensions.md)) and the cards the **Community events** add-on's: the ••• menu's button shows them together, for the groups switched on under Settings › Events and places (community events, toilets and drinking water at first). `apps/web/src/app/map-places.ts` loads the index (for the search too, with or without the add-ons) and the add-on, from zoom 12.5 while places are shown, the tiles in and around the view (a quarter of the view more on each side) each time the map settles; the map's source gets only the places of those tiles, in one update, and a view left before its tiles came is not drawn. Two seconds after the platform data, once the browser is idle and the map has no tiles on their way, the page loads the tiles a search needs (in view and within 10 km) ahead of it (`prefetchPlaces`), so the first view never shares the connection with them; on a connection that saves data or is slow (2g/3g) only the index (13 kB). The search, when its field is focused, loads the tiles within 10 km of the middle of the map and in view (`loadPlaces`), and a search those within 10 km of where it measures from (`ensurePlacesNear`) as well, those within 2 km (`PLACES_NEAR_KM`) asked for first, so the places close by join the list before the rest; "Search this area" loads those of the part of the map in view, and a category waits for them only when the online search finds nothing. Since the index and the tiles may come long after the page, they can be of a later deploy than it: a tile of another build than the index, or one no longer there, asks for a reload (a toast), and the index is read as the page knows it. Every row loaded stays, under the same index, for the page's life (the cards and the search refer to rows by it). The map keeps the same spacing between icons at every zoom: where they would crowd, higher ranks are shown first and the rest appear as you zoom in. Tap an icon for its details (opening hours, fee, wheelchair access, Eurokey, address, website) and directions. OpenStreetMap lists several phone numbers or websites in one tag separated by `;`: the builder keeps the first phone number, and the page (`firstValue` and `telHref` in `apps/web/src/places.ts`) shows and dials only the first number and links only the first website, which also covers tiles built before; a number without digits gets no Call button.

## OpenStreetMap

Source: the Geofabrik extract of Switzerland (`switzerland-latest.osm.pbf`, the one the engine downloads), read by
`tools/osm_pbf.py`, which answers the builds' Overpass queries from the file (header and rules: its docstring). All
queries of a build are answered in one reading of the file (about two minutes). Bern asks once in its box; the Swiss
builds ask once per canton (`area["ISO3166-2"="CH-XX"][admin_level=4]`), which drops Büsingen, Campione and
Liechtenstein and gives every item its `canton`; a way crossing a canton border is kept with the first canton.
The extract is found by `$OSM_PBF`, `data/raw/osm/switzerland-latest.osm.pbf`, `~/.cache/osm-extracts/` or `~/.cache/station3d/`. Needs
`pip install osmium shapely`. The files say "Geofabrik extract" as their source; before December 2026 they were asked
of `overpass.osm.ch`, which gave the same elements (see "Checks" in `docs/external-services.md`).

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

- `data/places/amenities.json` = `{ generated, source, items }`, an item `{ id: "node/123", lat, lon, category, name,
  opening_hours, fee, wheelchair, website, address ("street nr, postcode city"), level, access, operator, phone,
  description, changing_table, unisex, male, female, toilets_wheelchair, toilets_disposal, drinking_water, covered,
  backrest, capacity, indoor, check_date, tags }` (`tags`: every OSM tag but source*/note*/fixme*/created_by).
- `data/places/places.json` = `{ generated, source, bbox, counts: { [group]: { [category]: n } }, items }`, an item `{ id, lat,
  lon, group, category, name, brand, operator, address, street, housenumber, postcode, city, phone, email, website,
  opening_hours, wheelchair, wheelchair_description, toilets_wheelchair, cuisine, diet: {vegan: "yes", …}, outdoor_seating,
  takeaway, delivery, payment: {cash: "yes", …}, level, internet_access, wikidata, description, check_date, tags }`;
  `category` is the raw OSM value (a few renamed: `tourist_information`, `coworking`, `embassy`, `recycling_centre`).
  The big categories lose their `tags` if the file would pass 15 MB.
- `data/places/ch/osm-amenities.json.gz` = `{ generated, source, licence, counts, categories: { [category]: items } }`, an item
  `{ id, lat, lon (6 decimals), name, address ("street nr"), postcode, city, canton, opening_hours, fee, access,
  wheelchair, toilets_wheelchair, changing_table, unisex, operator, phone, website, level, indoor, drinking_water,
  check_date }`; toilets and showers also `charge`, `fee_conditional`, `payment_coins` and `paid`: `free` when fee=no/0
  or the charge is 0, `paid` when fee=yes or the charge is not 0 (`fee` wins), else null.
- `data/places/ch/osm-places.json.gz` = `{ generated, source, licence, groups: { [group | "amenities"]: { counts, items } } }`:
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

**Bern** (`data/places/official-places.json`) = `{ generated, sources: [{ key, name, url, licence, count, fetched_ok, error? }],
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

**Switzerland** (`data/places/ch/official-ch.json`) = `{ generated, sources, items }`, an item `{ id, source, category, lat, lon,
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
| sg.brunnen | St.Gallen Brunnenkataster | by | 110 | `trinkwasse=Ja` → drinkable |
| biel.brunnen | Biel/Bienne fountains (LV95 GeoJSON) | open | 222 | `potable=1` → drinkable; `gourde` kept |
| kantonbern.aed | Kanton Bern AED (GPKG), whole canton | open | 1906 | `telefon` dropped |
| bs.aed | Basel-Stadt defibrillators ([100019](https://data.bs.ch/explore/dataset/100019/)) | by | 235 | |
| ge.aed | Geneva public defibrillators (SITG) | open | 570 | unlock codes and phones dropped; `H24=OUI` → 24/7 |
| sbb.wifistation, sbb.billetautomat, sbb.haltestelle-wartehallen | SBB Wifi@Station, ticket machines, waiting rooms | data.sbb.ch | 73, 1347, 938 | rows without position skipped; repeated ids get `#n` |
| bl.apotheken, ge.pharmacies | pharmacies of Basel-Landschaft; Geneva's that vaccinate | by; open | 48, 132 | the pharmacist's name dropped |
| ge.poste | Geneva post offices | open | 70 | |

Dropped in December 2026 (nothing read them: the map shows no hospital lists, helipads, meeting points or non-drinkable fountains, and Luzern's two libraries are OSM's too): `bs.brunnen` (305, by_ask), `so.spitalstandorte` (447), `bazl.spitallandeplaetze` (125), `kantonbern.spital` (72), `zh.spital` (148), `zh.spitalnotaufnahme` (5), `bs.spital` (13), `ge.hopitaux` (40), `babs.notfalltreffpunkte` (2,944), `lu.bibliothek` (2). The builds' code is in the history before this change.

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

**Bern** (`data/places/toilets.json` = `{ generated, bbox, sources, items }`): 165 OSM + 12 ATLAS + 12 Nette Toilette = 176
toilets. A record of another source within 30 m of one already there is the same toilet (ATLAS: 100 m, as it gives
the station centre and its WCs are 30–80 m away); OSM values win, the other source fills nulls, a disagreeing wheelchair
value goes into `notes`. The 12 Nette Toilette restaurants come from the city's 2018 flyer, geocoded exactly with the
address register, and take wheelchair access and opening hours from the restaurant in `places.json` (10 found). ATLAS
`operator` is the station's operator; its edition dates are bulk edits, so not `check_date`.

**Switzerland** (`data/places/ch/toilets-ch.json`, items `{ id, lat, lon, name, address, postcode, city, canton, sources,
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

`tools/build-osm.mts enrich` fills the addresses the sources lack from swisstopo's *Amtliches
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

## Place search

Type a name ("Einstein Kaffee") or what you want ("pizza", "pharmacy open now", "coffee"); Enter, "See results" or
a category chip opens a list (photo, name, kind, open or closed until when, distance, address) with a pin per place,
kept in step (`apps/web/src/app/place-sheet.ts`, loaded on first use). A row or pin opens the place's card: a photo, hours
for the week, address, phone, website, wheelchair access, **Directions** (the journey planner) and **Start here**.
Parts the data lacks are left out.

Places come from the Kante engine and `data/map-places/`: names, kinds of place near the map (`Search` by tag), and
each place's hours, website, phone and photo (resolved from Wikidata when the index was built). On an engine whose
GetMeta lacks `search-tags`, `search-register` or `search-names`, or when its search fails, the app asks Photon
(OpenStreetMap) and swisstopo as before, and a card then adds OpenStreetMap's tags (one OSM API request per type for a
whole list) and a Wikidata photo. Places of a kind are listed nearest first, one without a name (a cash machine, a
toilet) as if 250 m further away, so the nearest named ones are not pushed out of sight (`nearestFirst` in
`apps/web/src/places.ts`). In the search's list a well-known one counts as nearer: each 15 points of the engine's
`prominence` over 50 halve its distance (`fameKey()` in `apps/web/src/app/search-places.ts`; a row of our own places takes
the prominence of the engine's row for the same place, same name within 200 m; a place the engine's search by kind
found online carries its own). "zoo" lists
Zoo Zürich (86, 2.8 km) before an aviary (72, 1.7 km) and "museum" the Landesmuseum first; pharmacies (38–47 in
Zürich), supermarkets, toilets and cash machines stay nearest first. A bike rental station named "Landesmuseum"
beside the museum no longer stands in for it: a stop, or a place to take or leave a bike or a car (`getThere()`), is
never the same place as one that is not. Other kinds are not compared by their words, which the sources word
differently ("Place of worship" and "Church", "Parking" and "Car park"), so each church is listed once. A kind named
by exactly the words typed ("parking": Parking) leaves out its kinds that the map shows only close up (rank 5: bike,
EV and disabled parking, so many and so near that no car park was listed), unless their own words are typed ("bike
parking"); a word with no larger kind ("charging", "recycling", "toilet") keeps them all (`searchPlaces()`). "Open now" comes from OSM `opening_hours` (`apps/web/src/opening-hours.ts`: day ranges, times, past midnight, `off`,
rules after `;` or `,`, and public holidays (`PH`): used on the days that are holidays in every canton, nothing said
on a day that is one in some cantons only, since a place does not say which canton it is in. On a holiday in every canton, a place without a `PH` rule (unless
open 24/7) says "Public holiday · hours may differ": neither open nor closed. Anything else such as
months or `sunrise` is shown as mapped, never guessed (in the list's card and in the card of a place tapped on the map); 91% of the places' hours are understood). No reviews or
ratings: OSM has none. (Google Places and its Maps Embed card, once an option with a key in `config.js`, were
removed in December 2026: the app asks no paid or keyed place service.)

**While typing** (`search()` in `apps/web/src/app/search-places.ts`): the sources are asked after a pause in typing (200 ms)
and each joins the list when it answers. The list opens with the engine's rows, which lead it,
without waiting for swisstopo, and has only those until swisstopo has answered; the others then join below them.
Without the engine's rows, or for a kind of place ("pharmacy"), it waits for swisstopo as well. It waits up to
250 ms for the places online (the engine's `Search` by tag, or Photon), but only when its last answer came within
that. With an engine that has `search-register` and `search-names`, swisstopo is asked only when the engine's search
does not answer. The answers of swisstopo and the engine are kept for ten minutes: a text searched again (a letter deleted and
typed again, the field opened again) asks them nothing and waits only 60 ms for a pause in typing.

The engine is also asked as you type (`typeAhead()`): each key narrows the rows listed to those that still fit the
longer text (a row found by a typo or another name stays), and the engine is asked at once when nothing is listed yet and after a short pause for the text typed
last (a little longer than you take between two keys, 120–160 ms), one request at a time, at most two while you type
on; its rows are listed as soon as they are in. Typing quickly, the engine is asked about twice as often as by
`search()` alone. A request made ahead that fails or is too slow does not mark the engine down (`search()`'s own do).
