# The engine and the app: what each may rely on

What the Kante engine promises the app about regions, feeds, stations and platform tiles, and what the app relies
on. The messages are in `kante/proto/kante/v1/engine.proto`; this page is the part of their meaning that spans both
sides. The regions themselves: [regions.md](regions.md).

## Swiss answers stay as they were

Everything added for more regions is additive: no field renamed or renumbered. An engine built for Switzerland alone
answers byte for byte as before, except that `GetMeta` also lists `regions` and `tiles`, and the feature `holidays`
with the holidays' credit line (below). That is why `feed` is empty for the first feed and a station's country and
key are read from its id (below). `kante/tools/compare/same.py` leaves exactly those two `GetMeta` fields out
(`ADDED`) and those two items of its lists (`ADDED_ITEMS`); a new field must be unset or empty on a Swiss-only
engine, or be added there with a reason.

## Holidays

`GetHolidays` (feature `holidays`, `FAILED_PRECONDITION` without `holidays.bin`) gives the regions' public and school
holidays and where each holds ([regions.md](regions.md), "Public and school holidays"): the areas (`code` ISO 3166-2,
or 3166-1 for a country without states; `country`; `name`) with their days as spans (days counted from 1970-01-01,
`part` where the day is a holiday in part of the area), and a grid of cells, each a set of areas (run-length coded,
row by row from the south). The request names the days wanted; the answer says which it has (`first_day` …
`last_day`), and a day outside them is not known. The app (`src/holidays.ts`, loaded by
`src/app/holidays-load.ts`) asks a year back and two ahead.

## Fares

`GetFare` (feature `fare`, `FAILED_PRECONDITION` without `fares.bin`) prices a journey inside a tariff of zones the
engine has ([regions.md](regions.md), "Fares and passes"). The request is the journey's rides in order, each a trip
(`RideLeg.trip_id`, `service_date`) with the calls boarded at and got off at (`StopCall.seq`); a ride stayed seated on
over several trips is one each. The answer is one ticket for the whole journey (`Fare`: `network`, `network_name`,
`product`, `amount` in the currency's minor unit, `currency`, `zones` as people say them, `zone_count`,
`price_source`; the cheapest ticket that holds: a short trip has `product` "short trip", `zones` "" and `zone_count`
0), or none with a `reason`: a trip the network's tickets do not hold on, a station without a zone, a day
before its first price list, a journey longer than its ticket holds, a trip not known or not running that day. A
request that is no journey (no ride, more than 32, a bad date, `from_seq` not before `to_seq`, past the trip's end) is
`INVALID_ARGUMENT`.

`Meta.regions[].fare_networks` names the tariffs the engine prices in the region (loaded ones only); the region lists
`fare` where one is loaded, and always where its fare is an outside service's (Switzerland: the app asks
transport.opendata.ch). The app asks the engine where every ride's two ends are in regions with networks, the
service where they are all in regions with the service, and nothing for a journey that mixes them.

## Regions in `GetMeta`

Coverage is said by the engine, not assumed by the app. `Meta.regions` lists the regions whose feeds the timetable
holds, in the table's order (Switzerland first):

- `id`, `name`, `countries` (lowercase ISO codes), `bounds` (`[[w, s], [e, n]]`; neighbours' boxes overlap).
- `valid_from` … `valid_to`: the earliest first day to the latest last day of its loaded feeds; `feeds` has each
  feed's own (`FeedInfo`: `id`, `name`, `version`, days, and `realtime`, absent where the feed has no live source).
- `features`: what the region has **and** the engine has loaded (`kante_core::region::feature`, `api.rs`
  `regions_of`): `live` (by its feeds' live sources), `platforms` (the engine serves platform tiles), `formation`,
  `occupancy` (one of the region's own occupancy inputs loaded: Switzerland's forecast, MVV's bus loads), `fare`
  (where the region can have them and the engine has them: "Fares" above), `walk`, `addresses` (the regions
  the walk and door caches were built with), `hills` (`terrain.json` says the region has heights), `search`.
  A missing name means "this region has none". `Meta.features` stays the list of the engine's own parts.
- `attribution`: the region's credit lines; `Meta.attribution` is every included region's, each line once. A zone
  file's line has its `SOURCE` after it (the file, its date, the day it was taken) while loaded, and is left out
  while not.
- `fare_networks`: the tariffs of zones the engine prices there ("Fares" above).

A serving timetable must have a feed table; the engine refuses one without.

**In the app** (`src/regions.ts`): `setRegions(regionsOfMeta(meta))`, else the built-in Switzerland and Liechtenstein
with every feature, so an engine that lists no region gives the app it always was. `inCoverage(ll)`,
`coverageBounds()`, `regionsAt(ll)`, `regionOfCountry`, `regionOfFeed(feed)` (empty: the first region),
`regionHas`, `feedHas(feed, 'formation')` and `creditLines()` are what the rest of the app asks. `toStored` /
`fromStored` keep the regions between visits (`mapRegions`, [storage.md](storage.md)) so the first view has them
before the meta answers. `src/stop-region.ts` (`hasAtStop`) asks by the country of a call's station; a station
whose country no region lists counts as the first region's, so the Swiss timetable's stations
abroad (Milano Centrale) keep what they had. Where a ride's `feed` is known, `feedHas(ride.feed, …)` decides
instead: a German feed's train boarded in Bern gets no Swiss coach order.

## Feeds in the answers

`Trip.feed`, `RideLeg.feed` and `Departure.feed` (field 100) name the trip's feed (`"ch"`, `"delfi"`,
`"mvo-rail"`). **Empty means the engine's first feed**, so a Swiss answer has the bytes it had. A feed id is
`[a-z0-9-]+` and never two letters alone for a feed other than the Swiss one, so it cannot be taken for a country.

Ids of the first feed are as delivered. In every other feed a trip, line or agency id is `<feed id>:<id>`; a stop or
station id that is a registry id (`de:…`, `at:…`) is kept as delivered, so the same quay in two feeds is one stop.

## Station ids

A station is `st:` and its `gtfs_id`, which for a German or Austrian station is its registry key:

| Station | Id |
|---|---|
| Swiss, with a parent row | `st:Parentch:1:sloid:7000` |
| Swiss stop without a parent row | `st:ch:1:sloid:91187` |
| German | `st:de:11000:900003201` |
| Austrian | `st:at:49:1349` |
| abroad in the Swiss feed, by UIC number | `st:Parent8014584` |

`Place.country` (100) and `Place.station_key` (101) are set only where the id does not say them; the app reads them
from the id (`countryOf`, `registryKeyOf` in `src/station-id.ts`). The engine also takes every id in its station
aliases: a station two feeds had under different ids is found by either, so links and saved journeys made before a
join keep working. What the app sends and keeps of a station: [storage.md](storage.md), "Station ids".

`Quay.station_number` (14) is the station's railway number (EVA: 8000105 for Frankfurt (Main) Hbf), set only where
`station_id` does not say it (a German or Austrian station; a Swiss one's SLOID says it): the ticket links take it
([regions.md](regions.md), "Station numbers").

`Quay.sloid` is a boarding point's registry id in any country (SLOID, DHID, IFOPT). `Quay.noun` (track, bay, pier)
must stay on the quays of `Plan`, `GetTrip` and `Departures`: the app names a boarding point by it
([stop-positions.md](stop-positions.md), "The word for a boarding point"). `Place.modes` must stay on the stations of
a `Search` answer: the app matches a stop of the base map by it ([map-terrain.md](map-terrain.md), "A stop beyond
the border").

## Lines

`Line.color` (120) and `Line.text_color` (121): six hex digits without "#": the feed's `route_color` /
`route_text_color` (never GTFS's default white), else the colour of the first list of the line's region that has it
(Switzerland's own, Träwelling's for Germany, Wiener Linien's for Vienna); empty where neither gives one. Swiss lines
have them since December 2026, from the list the app had as its own table. The app shows them, and a line without
one as its kind ([line-colours.md](line-colours.md)).

`Line.category` of a German or Austrian feed is the leading letters of the line's name ("M" for tram "M5", "FEX"),
and an Austrian train's `Line.name` is its kind alone ("IC"; the number is the departure's `number`). The app writes
a line from both without repeating the category ([line-colours.md](line-colours.md), "Germany and Austria").

## Platform tiles

Data that grows with the covered area is written by `kante build` as static tiles under a path named by their
content, so the app fetches what its screen shows and its first load does not grow with the countries. Until an
engine lists a kind of tile, the app uses the files it has for Switzerland. The engine side is in
[kante/docs/ARCHITECTURE.md](../kante/docs/ARCHITECTURE.md), "kante-tiles".

- **Listed** in `Meta.tiles` as `TileSet { kind, path, zoom, format, bounds }`, only when the set has a tile and
  belongs to the caches the engine loaded. One kind today: `platforms`, format `pf1`, zoom 12 (about 7 km across at
  47° N).
- **Address**: `<engine><path>/<zoom>/<x>/<y>.<format>`, x and y of the web map's grid. `path` is
  `/tiles/platforms/<hash>`, 16 hex digits of the engine's content hash over the set's non-empty tiles (the app
  takes it as a name). The same stops give the same bytes and path on every build.
- **Answers**: 200 with the tile (`Cache-Control: public, max-age=31536000, immutable`, brotli or gzip as accepted,
  compressed at build time); **204** for an empty tile of the set (cached as long); **404** with `no-store` for a
  path the engine does not serve now (another hash after a new build, another zoom, format or kind); 400 for an x
  or y outside the grid. `HEAD` as `GET`. There is no index file and nothing that lists a country.
- **What a tile holds**: every station whose own position (`Station::pos`, the position `Place` gives for its id)
  is in it, **whole**: all its boarding points that a trip calls at, wherever they lie. A station is therefore one
  request (`tileOfStation`); an area is the tiles its box touches once widened by 1 km (`tilesOfBox`).
- **Format `pf1`**: the message `PlatformTile` in `engine.proto`:

  ```proto
  message PlatformTile    { repeated PlatformStation stations = 1; }
  message PlatformStation { string id = 1; string name = 2; Coord pos = 3; repeated Mode modes = 4;
                            repeated PlatformEdge edges = 5; }
  message PlatformEdge    { string id = 1; string sloid = 2; string label = 3; string sectors = 4; Coord pos = 5;
                            optional float bearing = 6; optional float level = 7; QuayPrecision precision = 8;
                            string source = 9; repeated Mode modes = 10; }
  ```

  `sloid` is written even where it equals the id ("" none). `bearing` and `level` are absent when unknown; level 0
  is street level. `source` is a word (`atlas`, `zhv`, `feed`, `osm`, `override`; "" not said), so a new source
  needs no new app. Precision `STATION` (the feed names no platform) is not an edge to the app; `EDGE_AT_STATION`
  (named, placed at the station) is listed and not drawn. Adding a field keeps `pf1`; removing one or changing its
  meaning is a new format (`pf2`), which an older app passes over.
- **The app** (`src/platform-tiles.ts`, reading with `src/platform-tile.ts`): at most 16 tiles for one area (more
  means zoomed out too far: nothing is asked), at most 48 kept, least recently used dropped first but never those of
  the area on the map; a tile the map has left is cancelled unless a station is waited for in it. 204 is an empty
  tile and is kept. **404 or 410 means the path is gone**: `GetMeta` is asked once, the tile again under the path it
  lists, and what was kept of the old set is dropped (two sets are never mixed); with no set listed, the Swiss file.
  The same path again, or a network failure, is a failed tile, not asked for again for 15 s.

What the app does with the tiles beside the Swiss file: [stop-positions.md](stop-positions.md), "Platforms from the
engine's tiles".

## Changing the contract

A field added to an **existing** message takes the next free number from 100 up; new messages and enums number from
1. After a change run `npm run proto` and commit `src/gen/` and `kante/tools/pb/` (on Windows, run `buf generate`
with the plugin as `["node", "../../node_modules/@bufbuild/protoc-gen-es/bin/protoc-gen-es"]`, then
`node scripts/proto-enums.mts` and `npm run proto:py`). Keep the Swiss rule above.
