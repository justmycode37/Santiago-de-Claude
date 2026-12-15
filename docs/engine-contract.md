# Engine–app contract

Cross-boundary rules for `kante/proto/kante/v1/engine.proto` across regions ([regions.md](regions.md)).

## Swiss answers stay as they were

Everything added for more regions is additive: no field is renamed or renumbered. An engine built for Switzerland alone answers byte for byte as before, except that `GetMeta` also lists `regions` and `tiles`, plus the feature `holidays` and the holidays credit line. `kante/tools/compare/same.py` excludes only those two `GetMeta` fields (`ADDED`) and those two list items (`ADDED_ITEMS`); any new field must stay unset or empty on a Swiss-only engine, or be added to `same.py` with a reason.

## Holidays

`GetHolidays` (feature `holidays`, `FAILED_PRECONDITION` without `holidays.bin`) returns each region's public and school holidays: areas (`code` ISO 3166-2, or 3166-1 without states; `country`; `name`) with day spans counted from 1970-01-01 (`part` when a holiday holds in only part of the area), and a run-length-coded grid (row by row from the south) mapping each cell to a set of areas. The response states its covered range (`first_day` … `last_day`); any day outside that range (or before holidays load) is unknown (`'some'`). For a cell with one or more areas (including border cells), a day is `'all'` if it is a full holiday in every area of the cell, `'some'` if it holds in only some of them or has `part`, and `''` if in none. `src/app/map.ts` requests one year back and two ahead into `src/holidays.ts`.

## Fares

`GetFare` (feature `fare`, `FAILED_PRECONDITION` without `fares.bin`) prices a journey inside a loaded zone tariff ([regions.md](regions.md)). The request passes the journey's ordered rides, each a trip (`RideLeg.trip_id`, `service_date`) with boarding and alighting calls (`StopCall.seq`); a ride stayed seated across multiple trips sends one leg each. The response is either the cheapest valid `Fare` (`network`, `network_name`, `product`, `amount` in minor units, `currency`, `zones`, `zone_count`, `price_source`; a short trip has `product` `"short trip"`, `zones` `""`, `zone_count` `0`) or no fare with a `reason`:

- a trip the network's tickets do not hold on,
- a station without a zone,
- a day before the tariff's first price list,
- a journey longer than the ticket's validity,
- a trip not known or not running that day.

Invalid requests — no ride, more than 32 rides, a bad date, `from_seq` not before `to_seq`, or `seq` past the trip's end — return `INVALID_ARGUMENT`.

`Meta.regions[].fare_networks` lists loaded zone tariffs priced by the engine; a region lists feature `fare` whenever a zone tariff is loaded or an external fare service applies (Switzerland: transport.opendata.ch). The app calls `GetFare` when every ride's ends lie in regions with `fare_networks`, the external service when all lie in service-fare regions, and neither for mixed journeys.

## Regions in `GetMeta`

`Meta.regions` lists the regions whose feeds the timetable holds (Switzerland first) with `id`, `name`, `countries`, `bounds` (`[[w, s], [e, n]]`; neighbour boxes overlap), `valid_from`/`valid_to`, `feeds` (`FeedInfo` with `realtime` absent when there is no live source), `features` (`live`, `platforms`, `formation`, `occupancy`, `fare`, `walk`, `addresses`, `hills`, `search` — missing means unavailable in that region), `attribution` (deduplicated into `Meta.attribution`, with zone-file `SOURCE` lines included only while loaded), and `fare_networks`. A serving timetable must have a feed table; the engine refuses one without.

In the app (`src/regions.ts`), `setRegions(regionsOfMeta(meta))` falls back to `SWITZERLAND` (every feature enabled), persists via `toStored`/`fromStored` (`mapRegions`, [storage.md](storage.md)), and gates per-trip features via `feedHas(ride.feed, …)` and per-stop features via `hasAtStop()` (stations whose country no region lists fall back to the first region, keeping Swiss-timetable stops abroad working; where a ride's `feed` is known, `feedHas` decides).

## Feeds in the answers

`Trip.feed`, `RideLeg.feed`, and `Departure.feed` (field `100`) name the trip's feed (`""` for the first feed so Swiss answers keep their bytes; otherwise `[a-z0-9-]+`, never two letters alone except `"ch"`). Non-first feeds prefix trip, line, and agency ids with `<feed>:`; registry stop/station ids (`de:…`, `at:…`) stay unprefixed so stops join across feeds.

## Station ids

A station id is `st:` + `gtfs_id`:

| Station | Id |
|---|---|
| Swiss, with parent row | `st:Parentch:1:sloid:7000` |
| Swiss stop without parent row | `st:ch:1:sloid:91187` |
| German | `st:de:11000:900003201` |
| Austrian | `st:at:49:1349` |
| Abroad in Swiss feed (UIC) | `st:Parent8014584` |

`Place.country` (`100`) and `Place.station_key` (`101`) are set only when not encoded in the id; the app reads them from the id (`countryOf`, `registryKeyOf` in `src/station-id.ts`). Station aliases are accepted by the engine so links and saved journeys survive joins ([storage.md](storage.md), "Station ids").

`Quay.station_number` (`14`) carries German/Austrian EVA railway numbers (e.g. `8000105` for Frankfurt (Main) Hbf) when not encoded in `station_id`. `Quay.sloid` holds a boarding point's registry id in any country (SLOID, DHID, IFOPT). `Quay.noun` (track, bay, pier) must stay populated on `Plan`, `GetTrip`, and `Departures` ([stop-positions.md](stop-positions.md)). `Place.modes` must stay populated on `Search` stations so the app can match outside base-map stops ([map-terrain.md](map-terrain.md)).

## Lines

`Line.color` (`120`) and `Line.text_color` (`121`) are six hex digits without `#`: the feed's `route_color` / `route_text_color` (excluding GTFS default white), else the region's colour list, else empty ([line-colours.md](line-colours.md)).

## Platform tiles

Static zoom-12 `PlatformTile` protobufs listed in `Meta.tiles` (`kind: "platforms"`, `path: "/tiles/platforms/<16-hex>"`, `format: "pf1"`, `bounds`) and served at `<engine><path>/<z>/<x>/<y>.pf1` (`HEAD` as `GET`): `200` (`immutable`, pre-compressed brotli/gzip), `204` (empty tile, cached immutable), `404` (`no-store` for unknown/rotated hash, zoom, format, or kind), `400` (out-of-range x/y). Each tile contains every station whose own `pos` falls in it, whole (all its boarding points), so a station is one request (`tileOfStation`) and an area widens its box by 1 km (`tilesOfBox`).

In `PlatformEdge`, `sloid` is written even when equal to `id`; `bearing` and `level` are absent when unknown (`0` is street level); `source` is a word (`atlas`, `zhv`, `feed`, `osm`, `override`, or `""`). `STATION` precision is omitted as an edge; `EDGE_AT_STATION` is listed on departures and not drawn. Adding fields keeps `pf1`; removing or changing meaning requires a new format (`pf2`), which older apps ignore.

The app (`src/platform-tiles.ts`, hand-decoded with `Pbf` from `src/vector-lines.ts`) requests at most 16 tiles per area, keeps at most 48 tiles (LRU, pinning active viewport tiles), aborts stale viewport fetches unless a station caller awaits them, keeps `204` as empty, refreshes `GetMeta` once on `404`/`410` and drops the old set (never mixing two sets, falling back to the Swiss file if none is listed), and backs off 15 s on repeated failure.

## Changing the contract

A field added to an **existing** message takes the next free number from `100` up (`Quay.station_number` is field `14` on `Quay`); new messages and enums number from `1`. Keep the Swiss-only rule above. After changing `engine.proto`, run `npm run proto` and commit `src/gen/` and `kante/tools/pb/` (on Windows: pass `["node", "../../node_modules/@bufbuild/protoc-gen-es/bin/protoc-gen-es"]` to `buf generate`, then run `node scripts/proto-enums.mts` and `npm run proto:py`).
