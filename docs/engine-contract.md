# The engine and the app: contract

Cross-boundary promises between the Kante engine and web app (`kante/proto/kante/v1/engine.proto`; region details in
[regions.md](regions.md)).

## Swiss compatibility

All multi-region additions are additive (no renamed/renumbered fields). A Swiss-only engine answers byte-for-byte as
before except `GetMeta` also populates `regions`, `tiles`, feature `holidays`, and the holidays credit line.
`kante/tools/compare/same.py` excludes only those (`ADDED`, `ADDED_ITEMS`); any new field must stay unset/empty on a
Swiss-only engine unless explicitly added there.

## `GetHolidays` and `GetFare`

- **`GetHolidays`** (feature `holidays`, `FAILED_PRECONDITION` without `holidays.bin`): returns areas (`code` ISO
  3166-2/3166-1, `country`, `name`) with public/school day spans (days since 1970-01-01, `part` for partial areas) and
  a run-length-coded grid (south-to-north rows) of area sets, plus `first_day`..`last_day`. The app (`src/holidays.ts`)
  requests 1 year back and 2 ahead.
- **`GetFare`** (feature `fare`, `FAILED_PRECONDITION` without `fares.bin`): prices ordered `RideLeg`s (`trip_id`,
  `service_date`, `from_seq`, `to_seq`; one leg per trip when seated through). Returns cheapest valid `Fare`
  (`network`, `network_name`, `product`, minor-unit `amount`, `currency`, `zones`, `zone_count`, `price_source`; short
  trips have `product: "short trip"`, `zones: ""`, `zone_count: 0`), or none with `reason`. Malformed requests (0 or
  >32 rides, bad date, `from_seq >= to_seq`, out of range) return `INVALID_ARGUMENT`.
- `Meta.regions[].fare_networks` lists loaded engine zone tariffs; `fare` is listed when a tariff is loaded or the
  region uses an external fare service (CH: `transport.opendata.ch`). The app queries the engine iff all ride ends are
  in regions with networks, the service iff all use the service, and neither on mixed journeys.

## Regions in `GetMeta`

`Meta.regions` lists regions present in the loaded timetable (table order, CH first):
- `id`, `name`, `countries` (lowercase ISO), `bounds` (`[[w,s],[e,n]]`, may overlap), `valid_from`..`valid_to`,
  `feeds` (`FeedInfo`: `id`, `name`, `version`, days, optional `realtime`), `fare_networks`, and `attribution`
  (`Meta.attribution` deduplicates across regions; MVV `SOURCE` lines appear only while loaded).
- `features`: intersection of region capability and loaded data (`live`, `platforms`, `formation`, `occupancy`, `fare`,
  `walk`, `addresses`, `hills`, `search`). Missing means unavailable. A serving timetable must include a feed table.
- **App (`src/regions.ts`)**: `setRegions(regionsOfMeta(meta))`, defaulting to built-in `SWITZERLAND` (all features),
  persisted in `localStorage` (`mapRegions`, [storage.md](storage.md)). `hasAtStop` falls back to region 0 for
  uncovered countries (e.g. Milano Centrale); when `ride.feed` is set, `feedHas(ride.feed, …)` decides instead.

## Feeds, station ids and lines

- **Feeds**: `Trip.feed`, `RideLeg.feed`, `Departure.feed` (field 100) name the feed (`"ch"`, `"delfi"`, `"mvo-rail"`),
  with **empty = first feed** (preserving Swiss bytes). Feed ids are `[a-z0-9-]+` (never 2 letters except `"ch"`).
  Non-first-feed trip/line/agency ids are `<feed>:<id>`; registry stop/station ids (`de:…`, `at:…`) stay unprefixed.
- **Station ids (`st:<gtfs_id>`)**: Swiss parent `st:Parentch:1:sloid:7000`, Swiss non-parent `st:ch:1:sloid:91187`,
  DE `st:de:11000:900003201`, AT `st:at:49:1349`, foreign UIC in CH feed `st:Parent8014584`.
  `Place.country` (100) and `Place.station_key` (101) are set only when not inferable from the id (`src/station-id.ts`).
  Engine resolves `station_aliases`. `Quay.station_number` (14) carries EVA when not in `station_id`. `Quay.sloid` is
  the registry id (SLOID/DHID/IFOPT); `Quay.noun` stays populated on `Plan`/`GetTrip`/`Departures`; `Place.modes`
  stays populated on `Search` stations.
- **Lines**: `Line.color` (120) and `Line.text_color` (121) are 6 hex digits without `#` (feed `route_color`, else
  region list, else empty; never GTFS default white). For DE/AT, `Line.category` is the leading letters; Austrian train
  `Line.name` is the category alone (number in `Departure.number`).

## Platform tiles (`pf1`)

Built statically by `kante build` (`kante/docs/ARCHITECTURE.md`, `kante-tiles`) and listed in `Meta.tiles` as
`TileSet { kind: "platforms", path: "/tiles/platforms/<16-hex-hash>", zoom: 12, format: "pf1", bounds }`.
- **URL & HTTP**: `<engine><path>/<z>/<x>/<y>.<format>` (Web Mercator). `200` (`immutable`, 1 yr, pre-compressed
  br/gzip), `204` empty tile (cached 1 yr), `404` (`no-store`) stale/unknown path, `400` out-of-range coords (`HEAD`
  supported).
- **Contents**: every station whose `Station::pos` lies in the tile, whole (all called boarding points). One station =
  1 tile (`tileOfStation`); an area widens its box by 1 km (`tilesOfBox`).
- **Wire format `pf1`** (`engine.proto`):
  ```proto
  message PlatformTile    { repeated PlatformStation stations = 1; }
  message PlatformStation { string id = 1; string name = 2; Coord pos = 3; repeated Mode modes = 4; repeated PlatformEdge edges = 5; }
  message PlatformEdge    { string id = 1; string sloid = 2; string label = 3; string sectors = 4; Coord pos = 5;
                            optional float bearing = 6; optional float level = 7; QuayPrecision precision = 8;
                            string source = 9; repeated Mode modes = 10; }
  ```
  Absent `bearing`/`level` = unknown (level 0 = street); `source` is a free string (`atlas`, `zhv`, `feed`, `osm`,
  `override`). `STATION` is excluded from app edges; `EDGE_AT_STATION` is listed but not plotted. Breaking changes bump
  to `pf2`.
- **App cache (`src/platform-tiles.ts`)**: max 16 tiles/area, LRU 48 tiles (never evicting active viewport), aborts
  left-behind area tiles unless held by `station()`. Caches `204`; on `404`/`410`, refreshes `GetMeta` once, clears
  old path, and retries; backs off failed tiles for 15 s. See [stop-positions.md](stop-positions.md).

## Changing the contract

New fields on **existing** messages number from `100` up; new messages/enums number from `1`. Run `npm run proto` and
commit `src/gen/` and `kante/tools/pb/` (on Windows, invoke `buf generate` with plugin
`["node", "../../node_modules/@bufbuild/protoc-gen-es/bin/protoc-gen-es"]`, then `node scripts/proto-enums.mts` and
`npm run proto:py`). Preserve Swiss-only compatibility above.
