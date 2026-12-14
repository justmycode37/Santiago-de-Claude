# App inventory for Germany + Austria (read-only audit, 2026-12-14)

Working notes for the DACH expansion: what in the app (`src/`, `tools/`, `scripts/`, the data files, the pages) is
Switzerland-specific, and what a client loads that grows with the area. Line numbers are of commit 31b4cd9f. Sizes
are on disk; gz with `gzip -c | wc -c`.

## 1. Map, tiles, terrain, buildings
- `src/map-start.ts:6` `CH_BOUNDS = [[5.7,45.6],[10.7,48.0]]`; `cleanLocation()` (`:14-16`) drops a remembered location
  outside it; used by `src/inline/early.ts:73`, `src/app/map.ts:12`. `FALLBACK` Bern, zoom 13 (`map-start.ts:8`).
- `src/app/map.ts:43` `maxBounds [[4.5,44.9],[12.2,48.6]]`, `minZoom 6` (`:41`).
- `src/app/location.ts:65-67` `inSwitzerland()`; `:121-122` a fix outside is dropped ("You are outside Switzerland");
  `map-controls.ts:42`; `pins.ts:60,163,188` ("Pins can only be placed in Switzerland."); `extensions/events/index.ts:314`.
- Base map (`src/map-style.ts:12,14`): swisstopo `vectortiles.geo.admin.ch` light base map and SWISSIMAGE; the URL again
  in `src/inline/early.ts:58` (fetched in `<head>`); dark theme by recolouring swisstopo's style (`:79-107`); road plates
  `box_white_grey_casing_*` are swisstopo sprite names (`:108`).
- `src/tilejson.ts:19` rewrites `vectortiles\d.` hosts; `src/sw/sw.ts:111-121` keeps only `vectortiles*.geo.admin.ch`,
  SWISSIMAGE, `tiles.mapterhorn.com`, `3d.geo.admin.ch/…swissbuildings3d…`.
- The app reads swisstopo's tile layers: `transportation` with `brunnel` (`live-vehicles.ts:175`, `lines-worker.ts:55`,
  `journey-map.ts:197`, `xray.ts:106,130`); `building` (`station-ghost.ts:190,210`, `onboarding.ts:249`); `poi` with
  `station_id` = Swiss UIC number (`src/app/platforms.ts:609-616`: tapping a stop of the base map). Fonts from swisstopo's
  glyphs: `Frutiger Neue Bold/Regular` (`platforms.ts:218`, `hiking/index.ts:143`, mtb, ski, places).
- Live vehicles' lines: `src/app/live-vehicles.ts:81` `BASE_TILES` = swisstopo base tiles at zoom 14, decoded by
  `src/vector-lines.ts`, `src/live-lines.ts`. Per tile.
- Terrain (`src/app/terrain.ts:24-29`): Mapterhorn (global already); the credit names swissALTI3D.
- 3D buildings: `src/building-tiles.ts:21,26` swissBUILDINGS3D, leaf addresses from swisstopo's quadtree; used by
  `src/app/buildings.ts`, `ghost-worker.ts`. Switzerland only.
- Hosts: allow-list `tools/test_hosts.mts:17-33`, reasons in `docs/external-services.md`.

## 2. Platforms and stop edges
- `tools/build_platforms.py`: ATLAS (`OTD` `:44`; `:326-334`), `uicCountryCode == '85'` (`:176,341,352`), keyed by the
  7-digit UIC number; Basel tram bars from `data.bs.ch` (`:195-205`); floors from OSM (`tools/extract_osm_stops.py`).
- `platforms.js` 2 577 105 B (860 523 gz): about 27 000 stops, 52 000 edges; packed to `platforms-<hash>.bin`, 470 kB
  (`scripts/build.mts:133`, `scripts/pack-platforms.mts`).
- `src/platform-pack.ts:77` ids must be `/^\d+$/`; `:70` at most 256 edge names; `uic: Float64Array`;
  `src/platform-index.ts:36-55` binary search on the number.
- Loading: the whole country in one file. `src/inline/early.ts:93-108` starts the download; `src/app/platforms.ts:116-199`
  reads it in a worker after the first view. Dot index over all edges (`platforms.ts:55-65`); `station-ghost.ts:37`
  loops over all stops; Scan passes over all every 3 s.
- `src/util.ts:6` `platformKey`: `GLEIS|GL.|KANTE|QUAI|VOIE|BINARIO|STEG|PERRON` (no Bahnsteig, Bstg., Steig); the same
  in `build_station3d.py:26422`.

## 3. Engine client and time
- `src/engine.ts:332-341` `uicOf`, `stationIdOf`: `st:Parentch:1:sloid:<n>` → `8500000+n`, null outside 8500000–8600000.
  Used for platforms (`journey-steps.ts:250`), 3D models, the SBB ticket link, fares, the board widget
  (`#go=board&id=<UIC>`), search results (`search-pins.ts:383`).
- Kept ids: share links and saved journeys hold `st:8507000` (`layer-rule.ts:111`, `shared-journey.ts:116`,
  `saved-journeys.ts:39`).
- `src/swiss-time.ts`: `Europe/Zurich`, CET/CEST by hand (`:5-35`; right for Germany and Austria); `'de-CH'` in
  `boarding-strip.ts:41`, `journey-actions.ts:121`, `fares/pricing-panel.ts:15`, `ski/busy.ts:107`, `ski/index.ts:203`.
- `src/opening-hours.ts:145-160` Swiss holidays. `src/compass.ts:93` `swissDeclination` (no latitude term).
  `src/indoorloc.ts:503` pressure constant.
- `src/places.ts:147` `COUNTRIES = {'CH','LI'}` (Photon, `:248`).
- Outside services while the engine lacks a feature: Photon (`places.ts:146`), OSM API (`:575`), Wikidata (`:537`),
  OSRM (`routing.ts:131`), swisstopo SearchServer (`search-places.ts:206-213`), transport.opendata.ch
  (`journey-actions.ts:264`, `train-formation.ts:384`).

## 4. Search and places
- `src/app/search.ts:17-18,73-83,148-162` swisstopo result types; `/^(\d{4})\s*-/`; 26 cantons (`:127-131`);
  `search-history.ts:43`.
- Four-digit postcodes: `search-fill.ts:34`, `shared-place.ts:93,104`. `search-places.ts:276` platform words; `:370`
  76 km a degree.
- `tools/build-map-places.mts` (Bern first, `:155-180,317-358`; `OFFICIAL_CH_KINDS` `:166`); `build-places.mts:21`,
  `build-amenities.mts:12`, `build-toilets.mts:194` box `CH`; `tools/lib.mts:19,21,105,272,320` (`BERN_BBOX`, `CANTONS`,
  LV95, the address register); `enrich-addresses.mts`; `build-official.mts` (19 Swiss portals, `:359,475`);
  `tools/osm_pbf.py:60-83`.
- Runtime `map-places/`: 450 tiles, 24 MB, adaptive z3–z6: per area already. `index.json` (53 707 B, 12 943 gz) lists
  every tile and is fetched whole; `src/app/map-places.ts:37-126` keeps every row loaded.
- `data/` (44 MB) is build input only.

## 5. 3D stations
- In the page (`index.html:2755-2756`): `stations3d/layouts/index.js` (15.6 kB), `stations3d/index.js` (12.5 kB).
- On demand: 235 models `stations3d/<key>.js`, `.solid.js` (26 MB, up to 635 kB); `solid-index.js`; `exterior/*.json`
  (6.6 MB, 291) and `index.json`; `layouts/<5 digits>.json` (2.9 MB, 108 packs).
- Ids: `src/station-layout.ts:20` `/^rail-85\d{5}$/`; packs by `uic[:5]` (`build_station_layouts.py:474`).
- Swiss inputs: ATLAS and its platform lengths (`build_station_layouts.py:132`), the cadastral survey
  (`station3d_av.py:52`), SBB sector signs and kerbs (`station3d_sbb_layers.py:41,59`), swissBUILDINGS3D
  (`build_station_exteriors.py:32`), the `STATIONS` table (`build_station3d.py:217`). The OSM indoor part is generic.

## 6. Formation, coaches, vehicles
- `src/train-formation.ts:154-172` `EVU` table (ÖBB mapped to `''`); OTD's service; `:384` transport.opendata.ch.
- `src/train-layout.ts:14` `COACH_M 26.5`; `src/station-view.ts:1160` first class yellow band;
  `src/live-layout.ts:15-87` fleets' lengths, `LONG_DISTANCE` (`:17`).

## 7. Tickets and fares
- `src/app/journey-actions.ts:114-154` sbb.ch link (`sbbStopId` `/^0?(\d{7})$/`); `:246-360` fares from
  transport.opendata.ch, only `CHF` (`:321`), "CHF …" (`:267`).
- `src/extensions/fares/`: SBB offers, GA, Half Fare, Saver Day Pass (`pricing-panel.ts:4-11`, `index.ts:27-28`).
  `index.html:2436` Half Fare setting.

## 8. Add-ons (none on by default)
- Events: `bern-events.js`, `community-programmes.js`, `swiss-workshops.js` (522 kB, whole when on),
  `events/index.ts:72-114`, `event-images/` 6 MB.
- Hiking: `hiking/index.ts:21-23,74-80,124-128` (`api3.geo.admin.ch`, `ch.astra.wanderland`, `profile.json`, WMTS),
  `hikes.ts:182,197`. Wholly Swiss.
- Ski: `ski/areas.json`, `ski/<id>.json` (3.6 MB, 233 areas, per area), `maps.json`; LiftRadar/infosnow; `busy.ts:120`
  Swiss holidays; `tools/build_ski.py:51`.
- MTB: `mtb/areas.json`, 126 area files (7.9 MB); `tools/build_mtb.py:90,515`.
- Scan and AR: `stop-images/index.js` (225 kB: every 0.02° tile), packs `stop-images/p/` 22 MB, thumbs 8.7 MB;
  `tools/build_stop_images.py` from `platforms.js`; `signloc.ts:5-9,118-124` SBB sector signs; `arcore.ts:145`.
- "New to Switzerland": `settings-store.ts:60,114`, `app/categories.ts:5,46,129`, `index.html:2441`.

## 9. Line colours and modes
- `src/line-color-data.ts` (39 kB, in the main bundle): by Swiss GTFS operator name, then line. Built by
  `tools/build-line-colors.mts` (`:36` box) and `tools/line-colors-official.json`.
- `src/line-colors.ts:9-15` `categoryMode`: unknown categories (STR, U, MEX, FLX, CJX, WB, D) fall to bus;
  `SBB_RED` (`:36,73`). `src/app/journey-steps.ts:174-175,231`.

## 10. Less outside
`shelter.js` 137 kB, `tools/build_shelter.py` (`:13-23,33`), keyed by SLOID; `src/outside.ts:96-118`. Whole country in one
file, loaded when used.

## 11. Wording
- `src/i18n/{de,fr,it}.json` are Swiss (Billett 15, Velo 13, Halbtax 10, Perron 6, no ß). `src/translate.ts:7-9,239-244`
  `FIXES` turns Google's German into Swiss words.
- "You are outside Switzerland", "Swiss time" (`index.html:2645`), credits (`index.html:2355,2739`).
- Onboarding (`src/onboarding.ts:53-177,524`): a Bern tram ride with `stations3d/bern.js`. `src/main.ts:120-122`.

## 12. Tests that hold Swiss assumptions
`test_hosts`, `test_location_outside`, `test_platform_pack`, `test_station_layouts`, `test_station_route*`,
`test_board_recent`, `test_saved_*`, `test_shared_journey`, `test_shared_place`, `test_search_labels`,
`test_train_formation`, `test_coach_plan`, `test_outside`, `test_building_tiles`, `test_clock`, `test_categories`,
`test_tilejson`; `tools/search-eval/`.

## 13. What a client loads that grows with the area

| Loaded | When | Size raw / gz | Grows |
|---|---|---|---|
| `platforms-<hash>.bin` | fetched from `<head>`, read after the first view | 470 kB | linearly: columns, cell index, full passes |
| `stations3d/index.js`, `layouts/index.js` | `<script>` | 12.5 + 15.6 kB | yes |
| `line-color-data.ts` | main bundle | 39.5 / 15.5 kB | strongly |
| `map-places/index.json` | 2 s after platforms | 53.7 / 12.9 kB | yes |
| map-places tiles | 10–15 km round the view, kept for good | 0.3–226 kB a tile | with use |
| `shelter.js` | Less outside | 137 / 50 kB | yes |
| `stop-images/index.js` | Scan | 225 / 123 kB | yes |
| `stations3d/exterior/index.json`, `solid-index.js` | on demand | 40.5 / 13.4 kB | yes |
| ski / mtb `areas.json` | add-on on | 19.7 / 11 kB | a little |

## Hardest to generalise
1. The base map and the layers the app reads from it. 2. Station identity (7-digit `85…` numbers, kept in links).
3. Platform data (no ATLAS for Germany and Austria; not one file for all). 4. 3D buildings and exteriors.
5. 3D station models. 6. Fares and tickets. 7. Formation and occupancy. 8. Search (postcodes, cantons, registers).
9. Hiking, ski and MTB inputs. 10. Wording, holidays, onboarding.
