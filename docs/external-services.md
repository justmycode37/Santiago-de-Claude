# External services and data sources (audit, 2026-12-09)

Every outside service the app, the Kante engine and the data builds reach, and what to do with each. Goal: fewer
outside dependencies without losing quality. "Runtime" means what a visitor's browser or the running engine calls;
"build" means what the tools in `tools/`, `kante/scripts/` and `deploy/` download to make the data files.

## Summary

| | Today | After the plan below |
|---|---:|---:|
| Hosts a visitor's browser calls (default config, no Google key) | 16 | 5–6 |
| Hosts the running engine calls | 1 (opentransportdata.swiss) | 1 |

## Runtime, browser

| Service | Used for | Where | Verdict |
|---|---|---|---|
| Kante engine `kante.omniroute.app` (ours, Cloudflare tunnel) | journeys, walks, live, departures, search, formation | `src/engine.ts` | **Keep**: the core |
| swisstopo vector tiles `vectortiles.geo.admin.ch` | base map, satellite, road/rail lines for live vehicles | `src/map-style.ts`, `src/app/live-vehicles.ts` | **Keep** |
| Mapterhorn `tiles.mapterhorn.com` | terrain for the tilted map | `src/app/terrain.ts` | **Keep**: swisstopo has no terrain tile set to switch to (its style has no DEM source; `ch.swisstopo.terrain.3d` answers 404) |
| Google Translate `translate.googleapis.com` (`client=gtx`) | UI in 249 languages | `src/translate.ts` | **Keep**, but it is an undocumented endpoint with no guarantee |
| Wikimedia Commons | place photos, scan photo credits | `src/places.ts`, `src/stopvision.ts` | **Keep** (it hosts the images) |
| transport.opendata.ch | ticket price (`/v1/connections` + `/v1/fare`); train occupancy (`/v1/stationboard`) | `src/app/journey-actions.ts`, `src/train-formation.ts` | **Consolidate** occupancy into the engine; keep for fares until there is a replacement |
| swisstopo search `api3.geo.admin.ch` | addresses, towns, postcodes, mountains, lakes | `src/app/search-places.ts` | **Consolidate** into engine search (measured below) |
| Photon `photon.komoot.io` | places by name and by kind | `src/places.ts` | **Consolidate** into engine search |
| OSM API `api.openstreetmap.org` | hours/website/phone/photo of Photon's results | `src/places.ts` `enrich()` | **Consolidate**: goes with Photon |
| Overpass `overpass-api.de` | fallback when the OSM API call fails | `src/places.ts` `enrich()` | **Remove** |
| Wikidata `www.wikidata.org` | photo (P18) and brand logo (P154) | `src/places.ts` `wikidataImages()` | **Consolidate**: resolve at engine build time |
| OSRM car `routing.openstreetmap.de/routed-car` + BRouter `brouter.de` | road/rail shape of a ride the engine sent without one | `src/app/routing.ts` `routeRide()` | **Remove**: the deployed engine sends shapes for every ride (`kante/engine/crates/shapes`) |
| OSRM foot `routing.openstreetmap.de/routed-foot` | walks outside the engine's map (abroad) | `src/app/routing.ts` `footWalk()` | **Consolidate**: build the engine's walk network with a border buffer |
| unpkg | three.js | `index.html`, `station3d-solid.html` import maps | **Self-host** (as MapLibre already is) |
| jsDelivr | onnxruntime-web; Tesseract.js and its language data | `src/util.ts`, `src/stopvision.ts` | **Self-host** ORT; Tesseract see below |
| Hugging Face | DINOv2 (24 MB, Scan), PP-OCRv5 det + rec (AR) | `stop-images/index.js`, `src/ppocr.ts` | **Self-host** (as YOLOX already is under `models/`) |
| Tesseract.js (second OCR engine) | Scan: reading stop signs | `src/stopvision.ts` | **Consolidate** onto PP-OCR if a sign bench holds up |
| Google Places + Maps Embed | optional richer place search | `src/places.ts` | **Remove** unless someone plans to turn it on: off on the live site (no `config.js` is deployed), and a billing risk |
| opentransportdata.swiss formation, direct from the browser | dev-only path with `formationKey` in `config.js` | `src/train-formation.ts` `formationOf()` | **Remove**: duplicate of the engine's `GetFormation` |

Outbound links (sbb.ch ticket pages, organiser sites, Mapillary/Panoramax photo pages) are links only, not data
calls, and are out of scope.

## Runtime, engine

| Service | Used for | Verdict |
|---|---|---|
| opentransportdata.swiss SIRI-ET + GTFS-RT | delays, platforms, cancellations | **Keep both**: same provider; SIRI-ET is richer, GTFS-RT fresher (32 s vs 60 s) |
| opentransportdata.swiss Train Formation | coaches, sectors | **Keep** (key stays on the server) |
| Cloudflare tunnel | public HTTPS for the engine | **Keep** |

## Build data

| Source | Used for | Verdict |
|---|---|---|
| opentransportdata.swiss: GTFS, ATLAS, Ist-Daten | timetable, platforms/stop edges, learned travel times | **Keep** |
| Geofabrik Switzerland extract | walk network, search, shapes, `extract_osm_stops.py` | **Keep**, and make it the one way OSM comes in |
| Overpass (`overpass-api.de`, `overpass.kumi.systems`, `overpass.osm.ch`, `overpass.private.coffee`), OSM API | `build_platforms.py`, `build_station3d.py`, `build-line-colors.mts`, `tools/lib.mts`, `build_station_layouts.py` | **Consolidate** onto the Geofabrik extract: same data, no rate limits, reproducible |
| swisstopo: building address register, swissALTIRegio, swissBUILDINGS3D | doors, hills, station exteriors | **Keep** |
| geodienste.ch (cadastral survey) | 3D station walls | **Keep** |
| ~20 cantonal/city open-data portals, data.sbb.ch, BAZL, BABS, Velospot | official toilets, fountains, AEDs, hospitals | **Keep** (snapshots). Note `bs.brunnen` is `by_ask`: commercial use needs Basel's permission |
| ~100 operator websites (`tools/line-colors-official.json`) | line colours | **Keep**: no open dataset has them |
| Mapillary, Panoramax, Commons, Wikidata SPARQL, data.sbb.ch | Scan's reference photos | **Keep** (build only) |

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

## Order of work

1. **Deletions, no quality change**: BRouter + OSRM car; the Overpass fallback; the browser formation path; Google
   Places if nobody needs it.
2. **Self-host the CDN files** (three.js, onnxruntime-web, DINOv2, PP-OCR) with the site, keeping the SHA-256 checks.
   Removes unpkg, jsDelivr (except Tesseract) and Hugging Face.
3. **Engine search takes over places**: a "kind near here, in this box" query, Wikidata photos/logos resolved at
   build time. Removes Photon, the OSM API and Wikidata. Gate on `search-eval --photon --group place,category`
   (against `baseline-photon.json`), `--suite kinds` (category lists) and `--suite reverse` (pin labels), each with
   `--kante <the new engine> --fresh --check`; the references were recorded on 2026-12-09
   ([tools/search-eval](../tools/search-eval/README.md)).
4. **Engine search takes over swisstopo**: gazetteer and postcodes in the index. Gate on `search-eval` and
   `search-eval --suite li`. Liechtenstein needs an input of its own: the engine's OpenStreetMap extract (Geofabrik's
   Switzerland) holds only a strip of it along the Rhine (75 of its about 12,600 addresses, none of its villages),
   and the building address register is Switzerland's.
5. **Measured swaps**: PP-OCR for stop signs (bench on sign photos against Tesseract; removes jsDelivr entirely);
   occupancy from opentransportdata.swiss into the engine (removes one of transport.opendata.ch's two uses); the
   walk network with a border buffer (removes OSRM foot).
6. **Build tools**: Overpass and the OSM API replaced by the Geofabrik extract.

What stays: the engine, opentransportdata.swiss, swisstopo (tiles and downloads), Geofabrik, Mapterhorn, Google
Translate, Wikimedia Commons, and transport.opendata.ch for fares until there is a replacement.
