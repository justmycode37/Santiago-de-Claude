# External services and data sources (audit, 2026-12-09)

Every outside service the app, the Kante engine and the data builds reach, and what to do with each. Goal: fewer
outside dependencies without losing quality. "Runtime" means what a visitor's browser or the running engine calls;
"build" means what the tools in `tools/`, `kante/scripts/` and `deploy/` download to make the data files.

## Summary

| | At the audit's start | Now (this branch) | When the live engine lists every feature |
|---|---:|---:|---:|
| Fixed hosts a visitor's browser calls, besides the engine | 35 (16 in the code, 6 in Scan's photos, 13 in the event cards) | 13 (LiftRadar added, December 2026) | 7 (swisstopo's two, Mapterhorn, Commons' two, Google Translate, LiftRadar) |
| Lift companies' and resorts' hosts of the piste maps' pictures (`ski/maps.json`), only when **Piste map** is tapped | 0 | 45 (56 pictures) | the same |
| Hosts in OpenStreetMap's `image=` links passed on | about 270 | about 140 that still load (OpenStreetCam dropped) | the same: dropping them would lose about 300 photos |
| Hosts the running engine calls | 1 (opentransportdata.swiss) | 1 | 1 |
| Hosts the data builds call besides opentransportdata.swiss, Geofabrik and swisstopo | Overpass (4), OSM API, Hugging Face, ckan.opendata.swiss, 29 official sources, Scan's photo sources | official sources 19, Scan's photo sources (Commons, Wikidata, Mapillary, Panoramax) | the same |

The six that go last are the app's fallbacks for an engine without a feature (OSRM foot, Photon, OSM API, Wikidata,
swisstopo search) and transport.opendata.ch, which goes when fares come from the engine and its formations match
(see "Order of work"). The engine side is in place; each fallback is deleted once the deployed engine lists its feature.

`tools/test_hosts.mts` (part of `npm test`) keeps the browser's list honest: every host the app's code names is
either one it contacts, with the reason, or a link or credit, and a host on neither list fails the tests. Hosts that
only data names (the map style's, Scan's photos) are listed in the table below by hand; the piste maps' are in `ski/maps.json`, counted below.

## Runtime, browser

| Service | Used for | Where | Verdict |
|---|---|---|---|
| Kante engine `kante.omniroute.app` (ours, Cloudflare tunnel) | journeys, walks, live, departures, search, formation | `src/engine.ts` | **Keep**: the core |
| swisstopo vector tiles `vectortiles.geo.admin.ch` | base map, satellite, road/rail lines for live vehicles | `src/map-style.ts`, `src/app/live-vehicles.ts` | **Keep** |
| OpenFreeMap `tiles.openfreemap.org` | the base map outside Switzerland and Liechtenstein, where swisstopo's tiles end: its TileJSON (which names this week's tiles) and vector tiles in OpenMapTiles' schema. Only when the engine covers more than Switzerland, and then only for tiles beyond the Swiss border: a map in Bern asks it nothing | `src/map-outside-source.ts` (the one place that names it), `src/map-tiles.ts`, `src/inline/early.ts` | **Added** (December 2026, Germany and Austria): no key, any origin allowed, no request limit stated, but run on donations with no guarantee ("may discontinue at any time"). Kept swappable: any tile set in OpenMapTiles' schema with a TileJSON takes its place by changing that one address (a self-hosted extract of Germany and Austria, say). The service worker keeps up to 250 of its tiles for 14 days ([map-terrain.md](map-terrain.md#beyond-the-border), "Beyond the border") |
| Mapterhorn `tiles.mapterhorn.com` | terrain for the tilted map | `src/app/terrain.ts` | **Keep**: swisstopo has no terrain tile set to switch to (its style has no DEM source; `ch.swisstopo.terrain.3d` answers 404) |
| swisstopo 3D Tiles `3d.geo.admin.ch` (swissBUILDINGS3D) | every building in 3D on the tilted map (Settings › *Buildings in 3D*) | `src/building-tiles.ts`, `src/app/buildings.ts` | **Keep**: swisstopo's own data, open to any origin; the service worker keeps up to 1,200 cells for 30 days ([map-terrain.md](map-terrain.md), "Buildings in 3D") |
| Google Translate `translate.googleapis.com` (`client=gtx`) | UI in 249 languages | `src/translate.ts` | **Keep**, but it is an undocumented endpoint with no guarantee |
| Wikimedia Commons | place photos, scan photo credits | `src/places.ts`, `src/stopvision.ts` | **Keep** (it hosts the images) |
| Panoramax instances (`panoramax.openstreetmap.fr`, `panoramax.multimodall.com`, `images.panoramax.basi.re`, `panoramax.mapcomplete.org`), data.sbb.ch | Scan: the picture of the closest reference photo | `src/stopvision.ts` `refLinks()` | **Self-hosted** (December 2026): a 112 × 84 WebP copy of each Panoramax photo (CC BY-SA 4.0, credit and licence shown as before), `stop-images/thumbs/`, made by `tools/stop_thumbs.py`; 2,064 copies, 3.8 MB, loaded one at a time when a result shows one. SBB's 20 station photos are no longer a source (each of those stations has 8-9 Commons photos). The links to the photos' pages stay ([scan.md](scan.md#the-photo-shown-with-a-result)) |
| LiftRadar `liftradar.eu` | whether each ski lift is open (infosnow's data, CC BY 4.0, credited on the lift's card), only with the ski add-on's Lift busyness switch on (off by default) | `src/extensions/ski/index.ts` | **Keep** (December 2026): the only open source of Swiss lift status the browser may call (any origin allowed); read at most once an hour per ski area, as it asks. No source of queue lengths exists, so the waits are estimated in the app ([ski.md](ski.md#lift-busyness-srcextensionsskibusyts)) |
| transport.opendata.ch | ticket price (`/v1/connections` + `/v1/fare`); train occupancy (`/v1/stationboard`) for trains the engine has no forecast for; a train's coaches (`/v1/formation`, by trip id) where the engine's formation request has none or cannot ask | `src/app/journey-actions.ts`, `src/train-formation.ts` | **Keep**, smaller: occupancy now comes from the engine where it has one (see "Measurement: occupancy" below); the station board only fills in the rest, which today is TPF's trains. Formations: the same Train Formation Service with transport.opendata.ch's own key, read from its stop-based view; the engine asked only `formations_full`, which answers 400 where the service's two sources do not both have a train, and so missed 181 of 2,173 trains on 2026-12-09 (half of SOB's and TPF's). The engine now asks the stop-based view for those; once that is deployed and `tools/formation_parity.mts` shows no misses against it, this fallback can go ([train-formation.md](train-formation.md#measurement-the-engine-against-transportopendatach)). Fares: Switzerland's only; no replacement usable today (see "Fares" below) |
| swisstopo search `api3.geo.admin.ch` | addresses, towns, postcodes, mountains, lakes | `src/app/search-places.ts` | **Consolidated** into engine search (December 2026): when GetMeta lists `search-register` and `search-names` the app asks only the engine, and swisstopo only when the engine's search does not answer ([measured below](#measurement-the-app-on-the-engine)). Engines without them (the deployed one today) keep swisstopo |
| swisstopo `api3.geo.admin.ch`, `wmts.geo.admin.ch` (hiking add-on) | SchweizMobil's hiking routes (`ch.astra.wanderland`: in view, by name, one route's line), a route's height profile (`profile.json`), the routes as map tiles | `src/extensions/hiking/index.ts` | **Keep**: only while the add-on is on and its sheet or a hike is open; free under the FSDI terms with the credit shown on the sheet ([hiking.md](hiking.md)) |
| Photon `photon.komoot.io` | places by name and by kind, a dropped pin's label | `src/places.ts` | **Consolidated** into engine search (December 2026): with `search-tags` a search by name or kind is the engine's `Search` (by tag, `near`, `radius_m` or `within`), with `reverse-poi` a pin's label its `Reverse` ([measured below](#measurement-the-app-on-the-engine)). Photon stays for engines without those features (the deployed one today) and when the engine's call fails |
| OSM API `api.openstreetmap.org` | hours/website/phone/photo of Photon's results | `src/places.ts` `enrich()` | **Consolidated**: goes with Photon. The engine's places carry the same details and enrich()'s score (`prominence`), so a list from the engine asks it nothing; it is asked only for Photon's results |
| Overpass `overpass-api.de` | fallback when the OSM API call fails | `src/places.ts` `enrich()` | **Removed** (December 2026): a type whose OSM API request fails is left without details, as for any other failed source |
| Wikidata `www.wikidata.org` | photo (P18) and brand logo (P154) | `src/places.ts` `wikidataImages()`, `fillPhotos()` in `src/app/search-places.ts` | **Consolidated**: resolved at engine build time (`image`, `logo`). With `search-pictures` (every picture fetched when the index was built) the app takes the engine's pictures as they are and asks Wikidata nothing; without it, it asks Wikidata for the engine's places that have an item and no picture, as before |
| OSRM car `routing.openstreetmap.de/routed-car` + BRouter `brouter.de` | road/rail shape of a ride the engine sent without one | `src/app/routing.ts` `routeRide()` | **Removed** (December 2026): the deployed engine sends shapes for every ride (`kante/engine/crates/shapes`). Measured first on the live engine: 479 plans (random station pairs at seven times of day, and random points within ten cities), 2,597 journeys, 7,792 ride legs, none without its way. A ride sent without one is now drawn through its stops |
| OSRM foot `routing.openstreetmap.de/routed-foot` | walks the engine has no path for | `src/app/routing.ts` `footWalk()` | **Not asked once the engine lists `walks-abroad`** (December 2026; the code stays as the fallback for an engine without the maps of the countries around: one from before them, or one whose border maps could not be fetched): the engine's network covers Liechtenstein and the land round the stops abroad (`kante/docs/CROSS-BORDER.md`), and an end with no way within 250 m, or only on a piece of the network no stop is on, now walks to the nearest way within 1 km (`kante/docs/WALK-ENDS.md`, "Off an island"). Measured on 1 150 plans (400 between addresses in Switzerland, 300 from pins near stops abroad, 150 to stations abroad, 300 from pins in Swiss towns; about 30 000 walks): walks with no path 18 before, 0 after, so none that OSRM routes plausibly and the engine does not; every walk routed before unchanged (29 580), and PlanWalk on 100 walks unchanged. A walk still without a path is the straight line with the engine's time |
| unpkg | three.js | `index.html`, `station3d-solid.html` import maps | **Self-hosted**: `three-<hash>/`, the import maps written by the build (as MapLibre) |
| jsDelivr | onnxruntime-web; Tesseract.js and its language data | `src/util.ts`, `src/stopvision.ts` | **Self-hosted**: `ort-<hash>/` (Tesseract.js is gone: row below) |
| Hugging Face | DINOv2 (24 MB, Scan), PP-OCRv5 det + rec (AR and Scan) | `stop-images/index.js`, `src/ppocr.ts` | **Removed**: self-hosted under `models/hf/`; the build downloads them from the repository's release `models` (`scripts/models.mts`, SHA-256 checked, cached by the deploy), so not even the build asks Hugging Face |
| Organisers' sites (10 hosts: www.plusport.ch, milchjugend.ch, sbv-fsa.ch, bfsug.ch and six with one picture each) | the event cards' pictures (`community-programmes.js`, `swiss-workshops.js`); Bern's events (`bern-events.js`) fell back to the organiser's copy (www.kob.ch, www.begh.ch, www.frauentreffkaribu.ch) when the site's did not load | `src/extensions/events/index.ts` | **Removed** (December 2026): the 79 pictures are in the site (`event-images/community/`, `event-images/workshops/`, 1.4 MB, at most 600 px wide, copied by `tools/event_images.py`), as Bern's already were; `imageSource` keeps where each came from, and a card whose copy fails shows its category instead of asking the organiser |
| Hosts in OpenStreetMap's `image=` tag | a place's photo when it is a direct link to a picture (`kante/engine/crates/search/src/cats.rs` `photo()`): about 930 Swiss places with a name or kind, on some 270 hosts | Kante places → `<img>` in the app | **Kept, but not the dead ones** (December 2026): OpenStreetCam (`storage*.openstreetcam.org`, about half of those links) loaded 0 of 70 sampled and is no longer passed on; of the other links 48 of 80 loaded, so dropping them would lose about 300 photos. Only 27 of the places have a Commons or Wikidata picture to fall back on |
| Ski lift companies' and resorts' own sites: the 45 hosts of the 56 pictures in `ski/maps.json` (e.g. `cdn.media.amplience.net` for Zermatt, `www.datocms-assets.com` for Corviglia); its link-only entries (PDFs, map pages) are links, not calls | Ski areas add-on: the area's official piste map, one picture, only when **Piste map** is tapped, sent without a referrer | `ski/maps.json`, `src/extensions/ski/index.ts` | **Keep**, linked to and not copied (the maps are the companies' artwork); a picture that does not load says so and links to it ([ski.md](ski.md#the-piste-maps-skimapsjson)) |
| Tesseract.js (second OCR engine) | Scan: reading stop signs | (removed) | **Done**: consolidated onto PP-OCR. On 162 stop-sign photos (`tools/scan-ocr-bench/`) Scan found the stop on 106 with PP-OCR against 77 with Tesseract, in each of de/fr/it, no wrong stop with either, in about the same time. PP-OCR reads in a worker as Tesseract.js did (`src/ppocr-worker.ts`): a reading no longer holds up the page's thread (0.6–1 s on a desktop, seconds on a phone, before) |
| Google Places + Maps Embed | optional richer place search | `src/places.ts` | **Removed** (December 2026): it was off on the live site (no `config.js` is deployed) and a billing risk; the place search and cards are OpenStreetMap's, unchanged (search-eval the same before and after) |
| opentransportdata.swiss formation, direct from the browser | dev-only path with `formationKey` in `config.js` | `src/train-formation.ts` `formationOf()` | **Removed** (December 2026): the browser no longer asks opentransportdata.swiss with a key of its own: the engine's `GetFormation` first, transport.opendata.ch's `/v1/formation` where it has none (row above); the tests' reader of the service's answer moved to `tools/formation-answer.mts` |

Outbound links (sbb.ch, bahn.de and ÖBB ticket pages, organiser sites, Mapillary/Panoramax photo pages) are links only, not data
calls, and are out of scope.

## Runtime, engine

| Service | Used for | Verdict |
|---|---|---|
| opentransportdata.swiss SIRI-ET + GTFS-RT | delays, platforms, cancellations | **Keep both**: same provider; SIRI-ET is richer, GTFS-RT fresher (32 s vs 60 s) |
| opentransportdata.swiss Train Formation | coaches, sectors | **Keep** (key stays on the server) |
| opentransportdata.swiss Occupancy Forecast (daily JSON ZIP, no key) | how full trains are expected to be, per class, on `StopCall.occupancy` | **Done**: fetched daily by `deploy/refresh-data.sh`, read by the running engine (`kante/engine/crates/server/src/occupancy.rs`) |
| Cloudflare tunnel | public HTTPS for the engine | **Keep** |
| MOTIS `germany.motis-project.org/gtfsrt` | Germany's delays and cancellations (DELFI's trips, no key), only with the German region built | **Added** (December 2026): the only open feed of German live data that matches DELFI's trip ids; off with `KANTE_RT_DELFI=0` ([regions.md](regions.md), "Germany") |

## Build data

| Source | Used for | Verdict |
|---|---|---|
| opentransportdata.swiss: GTFS, ATLAS, Ist-Daten | timetable, platforms/stop edges, learned travel times | **Keep** |
| Geofabrik Switzerland extract, and Liechtenstein and the regions around the border | walk network, search, shapes, `extract_osm_stops.py`; every data build that reads OpenStreetMap (`tools/osm_pbf.py`) | **Keep**: the one way OSM comes in |
| Overpass (`overpass-api.de`, `overpass.kumi.systems`, `overpass.osm.ch`, `overpass.private.coffee`), OSM API | `build_platforms.py`, `build_stop_images.py`, `tools/lib.mts` (amenities, places), `build-line-colors.mts`, `build_station3d.py`, `build_station_layouts.py` | **Removed** (December 2026): all read the Geofabrik extracts through `tools/osm_pbf.py` (the regions around the border too where they reach beyond it), with the same answers, measured below. No build tool asks Overpass or the OSM API |
| swisstopo: building address register, swissALTIRegio, swissBUILDINGS3D | doors, search addresses, hills, station exteriors | **Keep** |
| Germany and Austria (only for the regions built; [regions.md](regions.md), [kante/docs/BUILD.md](../kante/docs/BUILD.md), "Fetching"): `www.opendata-oepnv.de` (DELFI's GTFS and the stop register ZHV), `data.mobilitaetsverbuende.at` and `user.mobilitaetsverbuende.at` (Austria's national feeds, behind an account), `data.oebb.at` (ÖBB-Infrastruktur's tracks and change times, a file a timetable year), `raw.githubusercontent.com` (Träwelling's list of German line colours), `www.wienerlinien.at` (Wiener Linien's GTFS, for the colours of Vienna's lines), `download.geofabrik.de` (the Germany and Austria extracts), `data.bev.gv.at` (Austria's addresses), the German states' survey portals (`www.opengeodata.nrw.de`, `gdi.berlin.de`, `opengeodata.lgl-bw.de`, `geobasis-rlp.de`, `geocloud.landesvermessung.sachsen.de`, `www.lvermgeo.sachsen-anhalt.de`, `gdi2.geo.bremen.de`, `www.geodaten-mv.de`, `ogc-api.geobasis-bb.de`, `geoportal.saarland.de`, `suche.transparenz.hamburg.de`, `gds.hessen.de`, `geodaten.schleswig-holstein.de`), `download.mapterhorn.com`, `www.mvv-muenchen.de` (MVV's stops with their fare zones), `api.opendata-oepnv.de` (MVV's regional buses' loads) | timetables, stop registers, walk network, search, house coordinates, terrain beyond Switzerland | **Keep** (build only): each is the open source of its part; `kante/scripts/fetch/de.sh`, `at.sh`, `registers-terrain.sh` |
| swisstopo: directory of localities and postcodes, swissNAMES3D | search: postcodes, villages, hamlets, peaks, lakes | **Added** (optional build inputs, so swisstopo search can go) |
| OpenHolidays (`codeload.github.com/openpotato/openholidaysapi.data`, half a megabyte) | public and school holidays of every region (on the map's boundaries) | **Added** (December 2026, build only; replaces the app's own Swiss rules and its grid of stops): `kante/scripts/fetch/calendar.sh` |
| geodienste.ch (cadastral survey) | 3D station walls | **Keep** |
| ~10 cantonal/city open-data portals, data.sbb.ch, ATLAS (19 sources in `data/ch/official-ch.json`) | official toilets, drinking fountains, AEDs, pharmacies, post offices, SBB station amenities | **Keep** (snapshots): each has items OSM lacks, see "Measurement: official portals vs OpenStreetMap". **Dropped** (December 2026): the 10 sources nothing read (hospital lists, BAZL helipads, BABS meeting points, Luzern libraries, Basel's fountains, which were `by_ask`): hosts `files.geo.so.ch` and `api.geo.bs.ch` no longer contacted |
| ~100 operator websites (`tools/line-colors-official.json`) | line colours | **Not a dependency**: the colours were read by hand once and are kept in the file with where each was read; no tool fetches those sites |
| opendata.swiss catalogue `ckan.opendata.swiss` | finding the current address of an ATLAS file (`tools/lib.mts`, `build_platforms.py`, `build-line-colors.mts`) | **Removed** (December 2026): read from the dataset's page on `data.opentransportdata.swiss` (`otdFileUrl()` in `tools/lib.mts`), as `kante/scripts/fetch-data.sh` already did |
| Mapillary, Panoramax, Commons, Wikidata SPARQL | Scan's reference photos (and the copies of the Panoramax ones the site publishes) | **Keep** (build only). data.sbb.ch: **removed** as a source (December 2026) |
| Wikidata API `www.wikidata.org` (`wbgetentities`) | photos and brand logos of the engine's places (`kante/scripts/wikidata.py pictures`, `raw/wikidata/pictures.tsv`) | **Keep** (build only): 21 423 items for Switzerland, 50 a request; Wikimedia allows 10 requests a minute without a contact in the User-Agent (about 50 minutes for all; `KANTE_WIKIDATA_UA`) |
| Wikidata query service `query.wikidata.org` | railway station numbers (IBNR, P954) of Germany's and Austria's stations, for those the other station registries leave (`kante/scripts/wikidata.py ibnr`, `raw/<region>/registry/ibnr.tsv`; [regions.md](regions.md), "Station numbers") | **Keep** (build only, those regions only): one query a country, weekly at most, the same User-Agent as the API (no contact unless `KANTE_WIKIDATA_UA` is set), asked again only as the service says (429 with Retry-After, 5xx) |
| DB InfraGO OpenStation `bahnhof.de/daten/netex` (redirects to `mobilithek.info`, no account) | Germany's stations' EVA numbers (`raw/de/registry/openstation.xml.gz`) | **Keep** (build only, Germany only): CC0, one 19 MB download, by `kante/scripts/fetch/de.sh` |

## Measurement: can swisstopo search go today?

`npm run search-eval` (2,077 cases, recorded answers), once as is and once with swisstopo answering nothing:

| Group | top-3 now | without swisstopo |
|---|---:|---:|
| address | 97.6 | 89.8 |
| postcode | 56.0 | 46.0 |
| town | 90.7 | 82.6 |
| place | 87.6 | 81.6 |
| stop | 89.1 | 86.3 |
| **all** | **84.0** | **80.4** |

So not yet. The engine already reads the building address register; adding swisstopo's gazetteer (swissNAMES3D) and
the official postcode directory to the search index should close the gap. Remove the call once `search-eval` shows
no drop. Photon is left out of the recorded eval (it shuts out clients asking more than about once a second, which
is also why it is the weakest link in production); measure it with `--photon` before and after.

## Measurement: occupancy

The engine's `StopCall.occupancy` (GetTrip, at the boarding stop) against transport.opendata.ch's station board
(`capacity1st` / `capacity2nd`) for the same train and stop, 2026-12-09 (dataset of that day): 22 stations served by
SBB, BLS, SOB, Thurbo, zb, RhB, TPF, BOB, RBS, AB and others, today and 1–3 days ahead, three times of day; 8,669
train-stops (6,903 trains) found in both.

| | train-stops | station board has a figure | engine has one | both | the same (both classes) |
|---|---:|---:|---:|---:|---:|
| all | 8,669 | 7,756 (89.5%) | 7,599 (87.7%) | 7,599 | 7,599 (100%) |
| SBB / Thurbo / BLS / zb / SOB | 4,721 / 1,024 / 853 / 531 / 477 | 100% / 100% / 99.5% / 99.4% / 100% | the same | | 100% |
| TPF | 157 | 157 (100%) | 0 | 0 | |
| RhB, BOB, RBS, AB, others | 906 | 0 | 0 | | |

Where both have one they never differ, and the engine has one for every train of the five operators the open dataset
covers (operators 11, 33, 65, 82, 86; the SIRI variant has the same five). The gap is TPF: the station board gives
its trains a figure the open dataset has not. That figure is "low, low" every time (409 of 409 TPF departures with
one in a further sample at Fribourg, Romont and Bulle, rush hours included), so it looks like a default rather than a
forecast, but it is a figure the app showed, so the gate (engine coverage at least the station board's) is not met.
The app therefore takes the engine's forecast where it has one and asks the station board only for the other trains;
dropping the station board for occupancy would lose TPF's "low" and nothing else.

## Fares

No official source the engine could use today. opentransportdata.swiss's OJP 2.0 `TripRequest` does not return prices
(`IncludeFare` "not supported at the moment",
[cookbook](https://opentransportdata.swiss/cookbook/ojptriprequest-2-0/)). Prices come from a separate, NOVA-based
[OJPFare](https://opentransportdata.swiss/cookbook/open-journey-planner-ojp-landing-page/ojp-fare/) service
(`api.opentransportdata.swiss/ojpfare/`, free key, 50 requests a minute and 20,000 a day per key,
[limits](https://opentransportdata.swiss/limits-and-costs/)), but it is a beta on the integration system ("first
test system" with integration data, [dataset](https://data.opentransportdata.swiss/dataset/ojpfare)), not binding,
half-fare (HTA) the only reduction, and fed by OJP tariff codes the engine does not have. transport.opendata.ch's
`/v1/fare` is itself built on OJPFare ([docs](https://transport.opendata.ch/docs.html)). No key for OJPFare is set
up on the machine this was checked on, so it could not be tried or compared; fares stay with transport.opendata.ch.

Outside Switzerland the engine prices a journey itself where a region's network publishes its zones (`GetFare`, today
MVV around Munich): the zone file is fetched at build time and the prices are the network's published list, entered in
the region table ([regions.md](regions.md), "Fares and passes"). The app asks nothing outside for those.

## Measurement: can the data builds read the Geofabrik extract instead of Overpass?

`tools/osm_pbf.py` answers the builds' Overpass queries from `switzerland-latest.osm.pbf` (pyosmium and shapely, one
reading of the file for all of a build's queries). Each build was run both ways, the extract of 8 Dec 2026 21:21 UTC
against Overpass (`overpass.osm.ch`, `overpass-api.de`) on 9 Dec 2026, about 14 hours later, compared element by element
(type, id, tags, position):

| Build | Overpass | Extract | Verdict |
|---|---:|---:|---|
| `build_platforms.py`: platforms off street level | 146 | 146 | **Switched.** Same ids, tags and bounds; `platforms.js` is byte-identical (277 edges with a level) |
| `build_stop_images.py`: photo links on stops, Bern, Zürich, Geneva, Lugano | 1, 10, 20, 0 | 1, 10, 20, 0 | **Switched.** Identical. Over the whole country 771 against 672: the 99 others lie beyond the border, 2 of them tied to a Swiss stop number (Schaan Bahnhof, Annemasse), which only a `--bbox` across the border would ask for. `--all` never asked Overpass (it timed out) and now reads the extract |
| `tools/lib.mts` (amenities, places), Bern box and the cantons ZG and BS, 22 queries | 31,686 | 31,675 | **Switched.** 11 answers (7 elements) only on Overpass, all edits after the extract (4 new parking ways, a capacity tag added to one, 2 new nodes); 1 relation across the border (Buchswald bei Grenzach, in BS) has its centre 856 m away because the German part is missing; 4 tag edits |
| `tools/lib.mts` end to end, `--ch` | | | Amenities 94,351 against the committed 94,025 (21 Nov), places 352,037 against 352,487 (27 Nov): 0.2 % churn in the 11 to 18 days between |
| `build-line-colors.mts`: relations with a colour, the Swiss extract alone | 11,318 | 5,863 | 1,810 lines of 126 operators against 1,802: 8 lines lost, 0 changed. Südbadenbus 7302, 7307, 7309 (Germany), Sibra 4, 5, 11 (Annecy) and LIECHTENSTEINmobil N1, N4, all networks wholly beyond the border but in the Swiss timetable. Hence the extracts around (next table) |

Against `overpass.osm.ch` alone (8,193 line relations, it has no Annecy) the extract loses 5 of those lines, not 8.
Overpass was also unavailable several times during the work (HTTP 502 and 500 from three of the four servers, a
"permanently banned" answer from `overpass-api.de` to a plain `curl`), and `build_platforms.py` then built without
levels, saying no more than "no OSM levels". `tools/test_osm_pbf.mts` checks the adapter's rules (box,
area, crossing ways, `!=`, sets, regular expressions) on a small extract made on the spot.

### The last three, with the regions around the border

`tools/osm_pbf.py --around` reads Switzerland, Liechtenstein and the whole Geofabrik regions around the border (the
list of `kante/scripts/fetch-data.sh`, downloaded once to `~/.cache/osm-extracts/`, about 5 GB; the engine's own copies
are cut to the land round its stops, which keeps no relation whole), each element once. The extracts of 8 Dec 2026
21:21 UTC against Overpass asked for that same moment (`[date:"2026-12-08T21:21:32Z"]`) and against the OSM API on
9 Dec 2026 (it keeps no history), with the same timetable, ATLAS and kerb inputs on both sides:

| Build | Overpass / OSM API | Extracts | Verdict |
|---|---:|---:|---|
| `build-line-colors.mts`: relations with a colour | 11,318 | 11,318 | **Switched.** The same relations and tags; the same centre for 11,288, the other 30 reach beyond the regions read (ICE to Berlin and Hamburg, EuroVelo 5) and decide no line. the table (then `src/line-color-data.ts`) byte-identical: 1,842 lines of 126 operators (also against Overpass's live answer of 9 Dec) |
| `build_station3d.py`: `out body geom` in the box of each of the 10 stations | 32,825 | 32,825 | **Switched.** Element for element the same, in the same order (ids, tags, nodes, geometry, bounds, members). The 10 models are byte-identical but for their first line, which now gives the extract's date (8 Dec) where Overpass gave its server's (9 Dec) |
| `build_station_layouts.py`: the 45 stations it asks for a map of (across the border, or with sparse platform mapping) | 173,886 | 173,847 | **Switched.** 173,817 elements the same. The others are edits after the extract: one changeset at 03:41 on 9 Dec at Chemex (55 elements added, 10 changed, a way deleted with its 7 nodes, 8 nodes taken out of another) and 4 tag edits at three other stations. All 108 output files (1,790 layouts) byte-identical |

Overpass answered 502 for much of the afternoon of 9 Dec (`overpass-api.de`; `overpass.kumi.systems` gave no JSON at
all), so the ten station boxes took up to eight attempts each. Reading the extracts takes about two minutes for the line
colours, four for the station models and seventeen for the layouts' 45 boxes (once: they are cached per station).

Outside this work, two things the comparison turned up: `build_station3d.py` could not read `platforms.js` since
29 Nov (the file has more statements than `PLATFORM_DATA`; fixed), and `build_station_layouts.py` stops on Waldshut
(8500399) with today's map whatever the source: its tracks are `railway=construction` without `construction=rail`
since 27 Nov 2026, so it finds no railway there (the comparison skipped that one station on both sides).

### After the engine took them in

Same cases, scored against an engine whose index also reads the register's addresses, the directory of localities and
postcodes, and swissNAMES3D. "Before" is the engine as it was, built from the same timetable and map:

| Group | Engine search alone, before | Engine search alone, after | Page without swisstopo, after | Page today |
|---|---:|---:|---:|---:|
| address | 89.8 | 99.0 | 99.0 | 97.6 |
| postcode | 44.0 | 90.0 | 90.0 | 56.0 |
| town | 82.6 | 98.8 | 98.8 | 90.7 |
| place | 81.3 | 95.7 | 95.7 | 87.6 |
| stop | 72.5 | 94.2 | 94.8 | 89.1 |
| station | 76.2 | 95.7 | 95.7 | 91.9 |
| platform | 0.0 | 5.5 | 83.5 | 73.5 |
| category | 26.4 | 31.6 | 54.8 | 54.8 |
| **all** | **63.8** | **79.2** | **89.7** | **84.0** |

No case ranks worse than before. The page without swisstopo is now at least as good as today's page in every group,
so the call can go once the app uses the engine's answers when GetMeta lists `search-names` and `search-register`.

## Measurement: official portals vs OpenStreetMap

Which official portals could go because OpenStreetMap already has the same things. `node tools/official-vs-osm.mts`
reads the Geofabrik extract of 8 Dec 2026 (through `tools/osm_pbf.py`) and `data/ch/official-ch.json` as committed on
21 Nov 2026 (11,991 items, 29 sources; `--official FILE` for another copy). For each source:

- **unique**: items with no OSM element of the same kind within 30 m (the radius the builds use for city lists), or
  where the build matches wider: 75 m for pharmacies, post offices and libraries (`build-map-places.mts`), 100 m for
  ATLAS (its point is the station centre), 50 m ticket machines, 100 m waiting rooms and Wi-Fi (also station points).
  The same kind is what the app calls that kind: "drinking water" is `amenity=drinking_water` or a fountain or tap
  tagged `drinking_water=yes`, not any fountain; toilets `amenity=toilets`; AED `emergency=defibrillator`; hospitals
  `amenity|healthcare=hospital|clinic`.
- **attributes**: for matched items, what the source says that no OSM element nearby does: Eurokey, 24-hour access
  and other opening hours, wheelchair, fee, shut-off status, phone. Only what the map shows counts: toilets carry
  wheelchair, fee, Eurokey and hours into `toilets-ch.json`; the other lists their hours, wheelchair, phone and
  website (a phone number or web address the same on every item, like Geneva's `www.poste.ch`, is not counted).
- A source is droppable only when both are about zero; one unique defibrillator or accessible toilet is a loss.

### Ten sources nothing reads

`OFFICIAL_CH_KINDS` of `build-map-places.mts` keeps drinking water, defibrillators, ticket machines, waiting rooms,
Wi-Fi, pharmacies, post offices and libraries; `build-toilets.mts` takes only toilets. Hospitals, helipads, emergency
meeting points and fountains that are not drinking water never reach the map, and `enrich-addresses.mts` only
rewrites addresses inside the file. Searched every reader (`tools/`, `src/`, `scripts/`, `kante/`, `deploy/`): only
those three build scripts read `official-ch.json`, the engine and the app read `map-places/` and `toilets-ch.json`.
Removed from `official-ch.json` and `tools/build-official.mts`, with `map-places/` rebuilt: **byte-identical** to the
committed one (`git diff` empty, 450 tiles, 418,141 places), and the toilets rebuilt (`build-toilets.mts --ch`)
identical to the rebuild without the change (the committed `toilets-ch.json` differs from a plain rebuild only in the
address fields `enrich-addresses.mts` adds afterwards).

| Source | Items | On the map |
|---|---:|---:|
| babs.notfalltreffpunkte (emergency meeting points) | 2,944 | 0 |
| so.spitalstandorte (hospital sites, Solothurn's national list) | 447 | 0 |
| bs.brunnen (Basel fountains, **by_ask**) | 305 | 0 |
| zh.spital, zh.spitalnotaufnahme | 148, 5 | 0 |
| bazl.spitallandeplaetze (helipads) | 125 | 0 |
| kantonbern.spital | 72 | 0 |
| ge.hopitaux | 40 | 0 |
| bs.spital | 13 | 0 |
| lu.bibliothek | 2 | 2, both merged into OSM libraries within 75 m, nothing added |
| **10 sources** | **4,101 of 11,991** | |

`official-ch.json` is now 7,890 items from 19 sources. Basel's by_ask fountains are gone, so no remaining source asks
for permission for commercial use. Hosts no build contacts any more: `files.geo.so.ch` and `api.geo.bs.ch`. The BAZL
`api3.geo.admin.ch` identify call and BABS's `data.geo.admin.ch/api/stac` route are no longer called by
`build-official.mts` either, but both hosts stay (swisstopo search until the engine takes it over; the register and
swissNAMES3D downloads). `data.bs.ch`, `geofiles.be.ch`, `www.ogd.stadt-zuerich.ch`, SITG and `map.stadtluzern.ch`
stay for the other lists. The Bern build still reads the canton's hospital list for its own file (`kantonbern.spital_spitklin` in
`data/official-places.json`, 26 hospitals, all shown).

### The other 19: none is droppable

| Source | Items | On the map | Unique | Attributes OSM lacks (items) | Verdict |
|---|---:|---:|---:|---|---|
| atlas.toilet | 617 | 617 | 185 (@100 m; 366 @30 m) | wheelchair 123 | keep |
| zh.zueriwc | 139 | 139 | 23 | Eurokey 10, hours 6, fee 1, wheelchair 1 | keep |
| bs.wc | 155 | 139 (16 showers not) | 13 | Eurokey 30, wheelchair 18, fee 15, hours 4 | keep |
| ge.wc | 78 | 78 | 20 | hours 39, wheelchair 9 | keep |
| lu.wc | 60 | 60 | 16 | wheelchair 6, Eurokey 2 | keep |
| sg.wc | 33 | 33 | 5 | none | keep (5 toilets) |
| zg.stadtmobiliar | 127 | 37 toilets (90 fountains not) | 10 | none | keep (10 toilets) |
| zh.brunnen | 1,030 | 1,028 drinking water | 180 | shut-off status 53 | keep |
| sg.brunnen | 110 | 98 | 45 | none | keep |
| biel.brunnen | 222 | 127 | 30 | none | keep |
| kantonbern.aed | 1,906 | 1,906 | 265 | hours 294 (24 h 35) | keep |
| bs.aed | 235 | 235 | 140 | hours 5 (24 h 2) | keep |
| ge.aed | 570 | 570 | 496 | hours 55 (24 h 40) | keep |
| bl.apotheken | 48 | 48 | **3** (@75 m; 11 @30 m) | none | keep: 3 pharmacies OSM lacks |
| ge.pharmacies | 132 | 132 | 37 | phone 60 | keep |
| ge.poste | 70 | 70 | 35 | none | keep |
| sbb.wifistation | 73 | 73 | 7 (@100 m; 17 @30 m) | none | keep |
| sbb.billetautomat | 1,347 | 1,347 | 494 (@50 m; 573 @30 m) | none | keep |
| sbb.haltestelle-wartehallen | 938 | 938 | 527 (@100 m; 739 @30 m) | none | keep |

The unique counts are an upper bound where the official point is a building or station: `ge.aed` has 496 items with
no OSM defibrillator within 30 m, 353 with none within 250 m (Geneva's register is mostly not in OSM); `zh.brunnen`
has 180 with no OSM drinking-water point within 30 m but only 5 with no OSM water point of any kind within 250 m, so
those are fountains OSM has but does not tag as drinkable, and the official list is the only source of "drinkable".
Closest to droppable: `bl.apotheken` (3 unique: Central Apotheke Sissach, Coop Vitality Oberwil, Klinik Arlesheim),
`sg.wc` (5), `sbb.wifistation` (7), `zg.stadtmobiliar` toilets (10): each a loss of a few pins, no attribute gain.
What OSM lacks for toilets the sources match: Eurokey on 42 (Basel 30, Zürich 10, Luzern 2; OSM's is `centralkey=eurokey`),
wheelchair access on 157 (ATLAS 123), a fee on 16. For defibrillators: opening hours on 354 and 24-hour access on 77
(where OSM has no `24/7`).

### Redundancy between official sources

- `zh.spital` is 91 % inside `so.spitalstandorte` (135 of 148 within 150 m): moot, both are gone.
- The Bern lists (`data/official-places.json`) hold copies of Switzerland-wide datasets: `kantonbern.aedsto` 283 of
  283 within 30 m of `kantonbern.aed`, `sbb.billetautomat` 40 of 40, `sbb.haltestelle-wartehallen` 9 of 9,
  `sbb.wifistation` 2 of 2 (the Bern build could take these four from the Switzerland-wide file; no host goes with
  them, and `build-map-places.mts` already merges the twins).
- No other pair of Switzerland-wide sources overlaps by 90 % (the cities' lists do not cover each other's ground).

### The Bern-only lists (`data/official-places.json`, 37 of its 57 sources have an OSM kind to compare)

Run without `--ch-only`: none is droppable either. Three have no unique item at the build's radius (Mittelschule 10
items, Touristeninformation 1, Velostation 5) and each has phone, website or wheelchair OSM lacks; the other 35 have
between 1 and 293 unique items (Veloabstellplatz 293, Kunst im öffentlichen Raum 185, Behindertenparkplatz 94,
Velospot 88, Parkanlagen 75 of 117). The city's `wheelchair` is its layers' accessibility text, so the gains are
indicative only. Switch these off only after deciding the places they add (public art, bicycle parking, schools) are
not worth a map layer.

## Measurement: places by kind and pin labels on the engine

The engine's side of step 3 below, against what the app does today (Photon, the OSM API and Wikidata), with
`tools/search-eval` (`--suite kinds`: 300 kind × place pairs; `--suite reverse`: 500 pins; recorded answers) and the
Swiss extract of December 2026, all Wikidata pictures fetched:

| Places of a kind near a point | the app today | the engine's `Search` by tag |
|---|---:|---:|
| the app's places among the engine's 40 nearest: cities / towns / villages | | 96.8 / 88.6 / 94.7 % |
| the same, kinds other than the utility ones below (Liechtenstein aside) | | 98.5 % |
| the same, cash machines, toilets, drinking water, car parks, charging, bike rental, fuel | | 79.1 % |
| pairs with nothing found (Liechtenstein aside) | 17.6 % | 11.8 % |
| of the 2 144 places both find: photo / opening hours / website | 6.8 / 36.7 / 40.2 % | 6.8 / 36.6 / 40.2 % |

| A dropped pin's label, the same place or street as the app's | engine before | engine now |
|---|---:|---:|
| 420 pins on buildings | 88.6 % | 90.7 % |
| 50 pins on named places | 10 % | 82 % |

The engine's lists also hold places without a name (a cash machine, a toilet): for those kinds its nearest five
are mostly such places, so only 30 % of the app's five nearest (all named) are among them. Liechtenstein (45 pairs,
30 pins) is outside the extract: 30 % of the app's places there, no pin labelled alike. Text search is unchanged:
all 2 077 answers of `search-eval` (Kante alone) are the same as before. On a development machine a search by tag
took 0.7 ms (p95 1.0 ms) over gRPC-Web on localhost; type-ahead timings were within the noise of two runs of
`search-cli bench`; the index is 6 % larger (182 MB) and the search step's peak memory 2.31 GB (2.27 GB before).

## Measurement: the app on the engine

Steps 3 and 4 below, measured with the app's own code (`src/places.ts`, `src/app/search-places.ts`) on an engine
with `search-tags`, `reverse-poi`, `search-register` and `search-names`, built from Geofabrik's Switzerland and
Liechtenstein of December 2026, against the app today (Photon, the OSM API, Overpass, Wikidata, swisstopo, the live
engine), with `tools/search-eval` on recorded answers (2026-12-09).

**Text search** (top-3 %; `today` is the page with swisstopo and without Photon, as `baseline.json`; Photon's own
baseline only has the place and category groups):

| group | today | today with Photon | on the engine (first build) | on the engine |
|---|---:|---:|---:|---:|
| address | 97.6 | | 99.0 | 99.0 |
| category | 54.8 | 59.2 | 59.2 | 63.2 |
| place | 87.6 | 93.0 | 95.7 | 96.3 |
| platform | 73.5 | | 83.5 | 83.5 |
| postcode | 56.0 | | 90.0 | 90.0 |
| station | 91.9 | | 95.7 | 95.7 |
| stop | 89.1 | | 94.8 | 95.6 |
| town | 90.7 | | 98.8 | 98.8 |
| **all** | **84.0** | 85.3 | 90.3 | **91.1** |
| `li` (Liechtenstein) | 81.4 | 95.7 | 97.1 | **100** |
| `li` villages | 91.7 | | 83.3 | **100** |

The first build lost six main cases against today (two police posts, a library in Bern, Mörlialp three times) and
four Liechtenstein villages. The engine now finds them all, and no case leaves the top 3 (kante/docs/SEARCH.md):
"Polizeiposten" and English kind words ("library") are kind words; swissNAMES3D's cable car stations the timetable
lacks are places ("Mörlialp (Talstation)"); a town typed in full ("Eschen", "Steg") ranks above places that only
begin with it; and a country named after a place ("planken liechtenstein", "steg schweiz") says where it is.

**Places by kind** (`--suite kinds`, 300 kind × place pairs): the engine's lists are empty for 11.0 % of the pairs
(17.0 % today). The app asks for the 40 nearest and, past them, the nearest with a name until 40 have one (`named`),
and ranks the 30 nearest and the 30 nearest with a name: 97.7 % of the app's places are in the engine's answer (93.1 %
with the 40 nearest alone), 98.3 % of the ten it showed first (93.6 %), 97.0 % among the places the app ranks. Of the
2 467 places both list, the share with a photo / opening hours / website is 7.8 / 35.3 / 36.9 % (7.7 / 35.3 / 37.0
today). The engine's Wikidata cache lacked 128 of the 21 551 items its places name,
so it did not list `search-pictures`, and the app asked Wikidata for the photo of a place without one. The cause was
the fetch, not Wikidata's items: an id that is none (`Q0`, a leading zero) makes Wikidata refuse the whole request of
50, and the script stopped there every run. Such ids are no longer wanted, and an id refused anyway is cached without
a picture (as deleted items, redirects and items with neither P18 nor P154 already were), so the cache can be
complete and the engine list `search-pictures`; the app then asks Wikidata nothing.

The engine also lists places without a name (cash machines, toilets, car parks, charging points…), which Photon
never found. For the utility kinds (86 pairs) they are 12 of a list and would be most of its five nearest; the app
lists such a place as if it were 250 m further away:

| utility kinds: a penalty for no name | of the app's five nearest among the first five | first place listed (median) |
|---|---:|---:|
| today (Photon: named places only) | | 1 970 m |
| none | 36.2 % | 211 m |
| 100 m | 40.0 % | 211 m |
| **250 m** (chosen) | 46.4 % (89.6 % of the first five named; 73.7 % without `named`) | 229 m |
| all named ones first | 73.7 % (without `named`) | 1 357 m |

The nearest cash machine 229 m away rather than a named one 1.4 km away is what someone looking for one wants; the
named ones still come first when they are about as near, and with `named` the ones today's list shows are still
there further down (97.2 % of the utility kinds' places among those the app ranks; drinking water, mostly fountains
with a name, is the shortest at 90.5 %). The other kinds are unchanged: 98.9 % of the five nearest the same, the
first place 597 m away (595 today).

**Pin labels** (`--suite reverse`, 500 pins): the same place or street as today's app for 84.8 % of the pins (the
live engine 75.4 %): 83.8 % of 420 pins on buildings (88.6 %), 93.3 % of 30 in Liechtenstein (0 %), 88.0 % of 50 on
a named place (10 %), which both name 80 % of the time. Of the house pins labelled differently, most are a neighbouring
house: in 34 the two are within 5 m of each other's distance, the engine's house is nearer in 12 and Photon's in 19,
and in 30 Photon gave only the street. The building register's outbuilding numbers ("Schürmattstrasse 21.1") are
named as the house's number by the engine itself (the app strips them too, for an engine built before).


## Guards: the engine never loses a feature silently

The app's fallbacks above (OSRM foot, Photon and the OSM API, Wikidata, swisstopo search) are asked only while the
engine does not list the feature that replaces them. Before they can be deleted, a feature must not go missing
unnoticed: `deploy/deploy.sh` does not switch to a release whose `kante features` lacks one the running engine lists
(the deploy fails with an error; [deploy/README.md](../deploy/README.md#features)), on the two-minute deploys and the
nightly `refresh-data.sh` alike; on the host the maps of the countries around must be cut (`KANTE_REQUIRE_BORDER`, an
error rather than a warning), and every build fetches the Wikidata items new in the map first, so a map refresh does
not lose `search-pictures`. Losing `search-pictures` alone is a warning, not a refusal: it depends on Wikidata
answering at build time (an outage, or a refusal without `KANTE_WIKIDATA_UA`, would otherwise hold up every
timetable release), and the app asks Wikidata for the pictures meanwhile, so before that fallback is deleted the
release would need to keep the pictures it had.

## Order of work

1. **Deletions, no quality change**: BRouter + OSRM car; the Overpass fallback; the browser formation path; Google
   Places if nobody needs it.
2. **Self-host the CDN files** (three.js, onnxruntime-web, Tesseract.js, DINOv2, PP-OCR) with the site, keeping the
   SHA-256 checks. Removes unpkg, jsDelivr and Hugging Face. Done: `docs/development.md`, "Libraries and models";
   the release grows by 62 MB (models 37, Tesseract 12, onnxruntime 12, three.js 0.8), each file fetched only when used;
   50 MB once Tesseract.js went (step 5).
3. **Engine search takes over places**: a "kind near here, in this box" query, Wikidata photos/logos resolved at
   build time. Removes Photon, the OSM API and Wikidata. Gate on `search-eval --photon --group place,category`
   (against `baseline-photon.json`), `--suite kinds` (category lists) and `--suite reverse` (pin labels), each with
   `--kante <the new engine> --fresh --check`; the references were recorded on 2026-12-09
   ([tools/search-eval](../tools/search-eval/README.md)). Done in the app (December 2026), behind `search-tags` and
   `reverse-poi`; the Overpass fallback is gone ([measured above](#measurement-the-app-on-the-engine)).
4. **Engine search takes over swisstopo**: gazetteer and postcodes in the index. Gate on `search-eval` and
   `search-eval --suite li`. Liechtenstein needs an input of its own: the engine's OpenStreetMap extract (Geofabrik's
   Switzerland) holds only a strip of it along the Rhine (75 of its about 12,600 addresses, none of its villages),
   and the building address register is Switzerland's. Done in the app (December 2026), behind `search-register` and
   `search-names`; an engine that reads Geofabrik's Liechtenstein as well scores the `li` suite above today's page.
5. **Measured swaps**: PP-OCR for stop signs (done: `tools/scan-ocr-bench/`; Tesseract.js is gone);
   occupancy from opentransportdata.swiss into the engine (done; transport.opendata.ch's station board stays for
   TPF's trains, see "Measurement: occupancy"); the walk network with a border buffer is done, and OSRM foot is
   no longer asked by an engine that lists `walks-abroad` (row above).
6. **Build tools** (done): Overpass and the OSM API replaced by the Geofabrik extracts in every build
   (`build_platforms.py`, `build_stop_images.py`, `tools/lib.mts`, `build-line-colors.mts`, `build_station3d.py`,
   `build_station_layouts.py`), with the regions around the border where a build reaches beyond it.

What stays: the engine, opentransportdata.swiss, swisstopo (tiles and downloads), Geofabrik, Mapterhorn, Google
Translate, Wikimedia Commons, and transport.opendata.ch for fares until there is a replacement.
