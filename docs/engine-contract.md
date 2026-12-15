# Engine–app contract

Cross-boundary rules for `kante/proto/kante/v1/engine.proto` across regions ([regions.md](regions.md)).

## Additive Swiss compatibility

All multi-region fields are additive (existing messages add fields from `100` up; new messages/enums start at `1`). A Swiss-only engine answers byte-for-byte as before except `GetMeta.regions`, `GetMeta.tiles`, and `holidays` feature/attribution (`ADDED` / `ADDED_ITEMS` in `kante/tools/compare/same.py`). Empty `feed` means the first feed; country/key are derived from station ids unless set explicitly.

## RPCs and metadata

- **`GetMeta.regions`**: Loaded regions in table order (CH first) with `id`, `name`, `countries`, `bounds`, `valid_from`/`valid_to`, `feeds` (`FeedInfo` + `realtime`), active `features` (`live`, `platforms`, `formation`, `occupancy`, `fare`, `walk`, `addresses`, `hills`, `search`), `attribution`, and `fare_networks`. A serving timetable requires a feed table. In the app (`src/regions.ts`), `setRegions(regionsOfMeta(meta))` falls back to built-in `SWITZERLAND`; cached in `localStorage` (`mapRegions`). `feedHas(feed, …)` gates per-trip features (e.g. a DELFI train boarded in Bern gets no Swiss coach order); `hasAtStop` falls back to the first region for foreign stops in the Swiss feed.
- **`GetHolidays`** (feature `holidays`): Area spans (days since 1970-01-01, `part` flag) + RLE grid of area sets. App (`src/holidays.ts`, `src/app/holidays-load.ts`) requests 1 year back and 2 ahead; unknown/unloaded days evaluate as `'some'`.
- **`GetFare`** (feature `fare`): Prices ordered `RideLeg` slices (`trip_id`, `service_date`, `from_seq`, `to_seq`) within a loaded zone tariff, returning the cheapest valid `Fare` (single/short trip) or a `reason` (`INVALID_ARGUMENT` for malformed requests). App uses `GetFare` when all ride ends are in regions with `fare_networks`, transport.opendata.ch when all are in service-fare regions, and none for mixed journeys.

## Feeds, station ids and lines

- **Feeds**: `Trip`/`RideLeg`/`Departure.feed` (field 100) is `""` for the first feed, else `[a-z0-9-]+` (never 2 letters for non-CH). Non-first feeds prefix trip/line/agency ids with `<feed>:`; registry stop ids (`de:…`, `at:…`) stay unprefixed so stops join across feeds.
- **Station ids**: `st:` + `gtfs_id` (`st:Parentch:1:sloid:7000`, `st:ch:1:sloid:91187`, `st:de:11000:900003201`, `st:at:49:1349`, `st:Parent8014584`). `Place.country` (100) and `station_key` (101) are set only when the id does not encode them (`src/station-id.ts`). Engine resolves station aliases. `Quay.station_number` (14) carries EVA numbers for DE/AT; `Quay.sloid` carries any registry id; `Quay.noun` names track/bay/pier; `Place.modes` is used for outside map stop matching.
- **Lines**: `Line.color` (120) and `Line.text_color` (121) are 6-hex strings without `#` (feed `route_color` excluding default white, else region colour list, else empty).

## Platform tiles (`pf1`)

Static content-addressed protobuf tiles (`PlatformTile` in `engine.proto`, zoom 12, format `pf1`), listed in `Meta.tiles` as `TileSet { kind: "platforms", path: "/tiles/platforms/<16-hex>", zoom, format, bounds }`.
- **URL**: `<engine><path>/<z>/<x>/<y>.<format>`. Returns `200` (immutable, pre-compressed), `204` (empty tile, cached), `404` (`no-store`, stale hash/build), `400` (out of range).
- **Contents**: Every station whose own `pos` falls in the tile, whole (all called quays). `STATION` precision is ignored as an edge; `EDGE_AT_STATION` is listed but not drawn on the map. Removing/redefining fields requires `pf2`.
- **Client** (`src/platform-tiles.ts`, hand-decoded via `src/pbf.ts` to avoid loading generated protobuf on first paint): ≤16 tiles per area, ≤48 cached (LRU, active viewport pinned), aborts stale requests, caches `204`, refreshes `GetMeta` once on `404`/`410` (never mixing sets), backs off 15 s on failure.

## Updating protos

Run `npm run proto` and commit `src/gen/` and `kante/tools/pb/` (on Windows pass `["node", "../../node_modules/@bufbuild/protoc-gen-es/bin/protoc-gen-es"]` to `buf generate`, then `node scripts/proto-enums.mts` and `npm run proto:py`).
