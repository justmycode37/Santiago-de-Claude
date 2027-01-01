# The files the apps show

Map, 3D, ski, bike, station and picture files, made by the programs in `tools/` from open data. What each folder holds: [docs/repository.md](../docs/repository.md).

**Their addresses do not change.** The website publishes these folders without `data/` in front (`data/ski/areas.json` is `…/ski/areas.json`), and
apps already on people's phones fetch them there. A folder can move here; its address stays (`STATIC_DIRS` in `apps/web/scripts/build.mts`).

## Making them anew

Run from the top of the repository. Raw downloads go to `data/raw/`, which git ignores.

- **Platforms & stop edges (`data/stops/platforms.js`)** from opentransportdata.swiss ATLAS + OSM floor levels, stop poles and road directions (`tools/extract_osm_stops.py` first; see [docs/stop-positions.md](../docs/stop-positions.md)):
  ```bash
  python3 tools/build_platforms.py
  ```
- **Line colours (`engine/rust/crates/line/src/line-colors.json`)** from OpenStreetMap, ATLAS and the timetable (see [docs/line-colours.md](../docs/line-colours.md)):
  ```bash
  node tools/build-line-colors.mts
  ```
- **Places & amenities (`data/map-places/`)** from `data/places/` (see [docs/places-data.md](../docs/places-data.md)):
  ```bash
  node tools/build-map-places.mts
  ```
- **3D station models (`data/stations3d/`)** from OSM + ATLAS, and the cantons' cadastral survey for the first-person walls (requires `pip install shapely pyproj`):
  ```bash
  python3 tools/build_station3d.py
  python3 tools/station3d_av.py all
  python3 tools/station3d_clear.py zurich   # per station: keeps the walking graph out of wells, lift shafts and walls
  ```
- **Stations' buildings (`data/map/station-buildings.json`)**, the swisstopo buildings the iPhone's world shades as a station's (requires `pip install DracoPy shapely numpy`; see [world-stations.md](../apps/ios/docs/world-stations.md)):
  ```bash
  python3 tools/build_station_buildings.py
  ```
- **Stop scan database (`data/stop-images/`)** from GTFS + open photo sources (requires `pip install onnxruntime pillow numpy osmium shapely`; optional `MAPILLARY_TOKEN`):
  ```bash
  python3 tools/build_stop_images.py --area bern     # or --all --fast --resume
  python3 tools/build_stop_images.py --gtfs GTFS.zip # lines & destinations per stop edge
  ```
- **Walking network** — part of the Kante engine's data, built from OpenStreetMap and swisstopo's building address register by `kante build` (see [engine/README.md](../engine/README.md) and [docs/walking-routes.md](../docs/walking-routes.md)).
