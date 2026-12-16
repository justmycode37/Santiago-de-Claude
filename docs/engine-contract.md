# The engine and the app: contract

Cross-boundary contract between Kante and the web app (`kante/proto/kante/v1/engine.proto`; [regions.md](regions.md)).

## Swiss compatibility & RPCs (`GetHolidays`, `GetFare`)

- **Swiss gate**: multi-region additions are additive (no renamed/renumbered fields). A CH-only engine answers
  byte-for-byte as before except `GetMeta` adds `regions`, `tiles`, feature `holidays`, and its credit
  (`kante/tools/compare/same.py` `ADDED`/`ADDED_ITEMS`). Any other new field must stay unset/empty on CH-only.
- **`GetHolidays`** (feature `holidays`, `FAILED_PRECONDITION` without `holidays.bin`): returns areas (`code` ISO
  3166-2/1, `country`, `name`) with public/school day spans (days since 1970-01-01, `part` for partial areas) and
  run-length grid (south-to-north rows) + `first_day`..`last_day`. `src/holidays.ts` requests 1 yr back, 2 yr ahead.
- **`GetFare`** (feature `fare`, `FAILED_PRECONDITION` without `fares.bin`): prices ordered `RideLeg`s (`trip_id`,
  `service_date`, `from_seq`, `to_seq`; 1 leg/trip when seated through). Returns cheapest valid `Fare` (`network`,
  `network_name`, `product`, minor-unit `amount`, `currency`, `zones`, `zone_count`, `price_source`; short trips:
  `product: "short trip"`, `zones: ""`, `zone_count: 0`) or none with `reason`. Malformed (0 or >32 rides, bad date,
  `from_seq >= to_seq`, out of range) -> `INVALID_ARGUMENT`. Engine queried iff all ride ends have `fare_networks`,
  external service (CH `transport.opendata.ch`) iff all use service, neither on mixed journeys.

## Regions, feeds, station ids and lines

- **`Meta.regions`** (table order, CH first): `id`, `name`, `countries`, `bounds` (`[[w,s],[e,n]]`), `valid_from`..`valid_to`,
  `feeds` (`FeedInfo`), `fare_networks`, `attribution` (`Meta.attribution` deduplicates; MVV `SOURCE` only when loaded),
  and `features` = capability ∩ loaded data (`live`, `platforms`, `formation`, `occupancy`, `fare`, `walk`, `addresses`,
  `hills`, `search`). Serving timetables must have a feed table. App (`src/regions.ts`) persists `mapRegions`
  ([storage.md](storage.md)), defaults to `SWITZERLAND`; `hasAtStop` falls back to region 0 for uncovered countries,
  while `ride.feed` delegates to `feedHas()`.
- **Feeds**: `Trip.feed`/`RideLeg.feed`/`Departure.feed` (field 100) name the feed (`""` = first feed). Feed ids match
  `[a-z0-9-]+` (never 2 letters except `"ch"`). Non-first-feed trip/line/agency ids use `<feed>:<id>`; registry stop ids
  stay unprefixed.
- **Station ids (`st:<gtfs_id>`)**: CH parent `st:Parentch:1:sloid:7000`, CH non-parent `st:ch:1:sloid:91187`, DE
  `st:de:11000:900003201`, AT `st:at:49:1349`, foreign UIC in CH `st:Parent8014584`. `Place.country` (100) and
  `Place.station_key` (101) set only when not inferable (`src/station-id.ts`). Engine resolves `station_aliases`.
  `Quay.station_number` (14) carries EVA when absent from `station_id`; `Quay.sloid` = registry id; `Quay.noun` stays
  set on `Plan`/`GetTrip`/`Departures`; `Place.modes` stays set on `Search` stations.
- **Lines**: `Line.color` (120) / `Line.text_color` (121) are 6 hex digits without `#` (feed `route_color`, else region
  list, else empty; never GTFS default white). DE/AT `Line.category` = leading letters; AT train `Line.name` = category
  alone (number in `Departure.number`).

## Platform tiles (`pf1`) & proto evolution

- **Tiles (`kante-tiles`, `Meta.tiles`)**: `TileSet { kind: "platforms", path: "/tiles/platforms/<16-hex>", zoom: 12, format: "pf1", bounds }`.
  URL `<engine><path>/<z>/<x>/<y>.<format>` (Web Mercator): `200` (`immutable` 1 yr, br/gzip), `204` empty (1 yr), `404`
  (`no-store`) stale, `400` bad coords (`HEAD` supported). Contains every station whose `Station::pos` lies in the tile
  whole (1 station = 1 tile; area widens box by 1 km).
- **Wire format `pf1`**: `PlatformTile { repeated PlatformStation stations = 1; }`, `PlatformStation { id, name, pos, modes, edges }`,
  `PlatformEdge { id, sloid, label, sectors, pos, optional bearing, optional level, precision, source, modes }` (absent
  `bearing`/`level` = unknown, level 0 = street; `STATION` excluded from app edges; `EDGE_AT_STATION` listed, not
  plotted; breaking changes -> `pf2`).
- **App cache (`src/platform-tiles.ts`)**: max 16 tiles/area, LRU 48 (never evicting active viewport), aborts stale area
  tiles unless held by `station()`; caches `204`; refreshes `GetMeta` once on `404`/`410`; 15 s error backoff ([stop-positions.md](stop-positions.md)).
- **Changing the contract**: new fields on existing messages number `>= 100`; new messages/enums start at `1`. Run
  `npm run proto` and commit `src/gen/` and `kante/tools/pb/` (on Windows: `buf generate` with plugin
  `["node", "../../node_modules/@bufbuild/protoc-gen-es/bin/protoc-gen-es"]`, then `node scripts/proto-enums.mts` and
  `npm run proto:py`). Preserve Swiss-only compatibility.
