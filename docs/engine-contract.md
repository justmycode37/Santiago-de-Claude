# Engine–app contract

Cross-boundary rules for `kante/proto/kante/v1/engine.proto` across regions ([regions.md](regions.md)). All multi-region fields are additive (field numbers `100+`; new messages/enums from `1`), keeping Swiss-only responses byte-for-byte compatible except `GetMeta.regions`, `GetMeta.tiles`, and `holidays` (`kante/tools/compare/same.py`).

## RPCs and metadata

- **`GetMeta.regions`**: Loaded regions (CH first) with `id`, `name`, `countries`, `bounds`, `valid_from`/`valid_to`, `feeds`, `features` (`live`, `platforms`, `formation`, `occupancy`, `fare`, `walk`, `addresses`, `hills`, `search`), `attribution`, `fare_networks`. `src/regions.ts` falls back to `SWITZERLAND`, persists to `localStorage` (`mapRegions`), and gates per-trip (`feedHas`) and per-stop (`hasAtStop`) features.
- **`GetHolidays`** (feature `holidays`): Area public/school spans (days since 1970-01-01, `part`) + RLE grid. `src/app/map.ts` fetches 1 year back / 2 ahead into `src/holidays.ts`; unknown/border days return `'some'`.
- **`GetFare`** (feature `fare`): Prices ordered `RideLeg` slices within a loaded zone tariff, returning cheapest `Fare` or `reason`. App uses `GetFare` for regions with `fare_networks`, transport.opendata.ch for service-fare regions, and none for mixed journeys.

## Feeds, station ids and lines

- **Feeds**: `Trip`/`RideLeg`/`Departure.feed` (100) is `""` for the first feed, else `[a-z0-9-]+`. Non-first feeds prefix trip/line/agency ids with `<feed>:`; registry stop ids (`de:…`, `at:…`) stay unprefixed so stops join across feeds.
- **Station ids**: `st:` + `gtfs_id` (`st:Parentch:1:sloid:7000`, `st:ch:1:sloid:91187`, `st:de:11000:900003201`, `st:at:49:1349`, `st:Parent8014584`; `src/station-id.ts`). `Place.country` (100) / `station_key` (101) set only when not encoded in id; `Quay.station_number` (14) carries DE/AT EVA numbers; `Quay.noun` names track/bay/pier; `Place.modes` matches outside stops.
- **Lines**: `Line.color` (120) / `Line.text_color` (121) are 6-hex without `#` (feed `route_color` excluding white, else region list, else empty).

## Platform tiles (`pf1`)

Content-addressed zoom-12 `PlatformTile` protobufs listed in `Meta.tiles` (`path: "/tiles/platforms/<16-hex>"`, `format: "pf1"`), served at `<engine><path>/<z>/<x>/<y>.pf1` (`200` immutable, `204` empty, `404` `no-store`, `400` out of range). Stations are placed whole by `pos`; `STATION` precision is omitted as an edge, `EDGE_AT_STATION` is undrawn. `src/platform-tiles.ts` (hand-decoded via `Pbf` in `src/vector-lines.ts`) caches ≤48 tiles (LRU, viewport pinned, ≤16/area), aborts stale fetches, refreshes `GetMeta` once on `404`/`410`, and backs off 15 s on error.

## Updating protos

Run `npm run proto` and commit `src/gen/` and `kante/tools/pb/` (Windows: pass `["node", "../../node_modules/@bufbuild/protoc-gen-es/bin/protoc-gen-es"]` to `buf generate`, then `node scripts/proto-enums.mts` and `npm run proto:py`).
