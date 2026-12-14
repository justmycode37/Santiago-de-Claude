# App identity and platforms (stream H)

Working notes of stream H of [plan.md](plan.md): how the app names a station, what it keeps of one, and where its
platforms come from. They become proper documentation (or go) before the branch is merged.

## 1. One station identity

A station is named by the engine's id (`st:…`), and everything that reads, compares, keeps or builds one goes through
`src/station-id.ts` ([contracts.md](contracts.md), section 4). Stream H added four functions to X's module:

| Function | What it gives | Why |
|---|---|---|
| `engineIdOf(x)` | the id to send the engine: an id it gave, **untouched**; any other spelling as `stationId(x)` | `stationId()` spells a Swiss stop without a parent row (`st:ch:1:sloid:91187`) with `Parent`, which the engine does not know (checked on the reference engine: `unknown station`). An id the engine gave is never respelled |
| `engineIdsOf(key)` | the ids to ask by, in order: a Swiss number's two (`st:Parentch:1:sloid:N`, then `st:ch:1:sloid:N`), else the one id | what `src/engine-departures.ts` always did for a Swiss stop; a station abroad is asked once |
| `stopKeyOf(x)` | the key the app's lists go by: the UIC number of a Swiss station, else the engine's id | `platforms.bin`, the 3D stations, Scan and the board widget are keyed by the number; `stopUic()` already fell back to the engine's id |
| `isStation(x)`, `isStationId(x)` | whether it names a station; whether it is an engine's id of one (`st:…`) | the second in place of `startsWith('st:')` on a kept `kanteId` |

Where the Swiss parsing was, and what is there now:

| Where | Before | Now |
|---|---|---|
| `src/engine.ts` | its own `uicOf`, `stationIdOf` (two regular expressions) | `KANTE.uicOf`, `stationIdOf`, `stopKeyOf`, `engineIdOf`, `engineIdsOf` are `src/station-id.ts`'s |
| `src/engine.ts` `formation()` | always asked | takes the trip's `feed`; a feed whose region has no coach order is refused without a request (`feedHas`) |
| `src/engine-departures.ts` | `stationIdOf(uic)`, then the id without `Parent` | `engineIdsOf(key)`: the same two requests for a Swiss number, one for any other station |
| `src/engine-journey.ts` (a trip's end) | `kanteId.startsWith('st:')`, sent as kept | `engineIdOf(kanteId)`: the same bytes for every id an engine gave |
| `src/app/journey-steps.ts` `stopUic()` | `KANTE.uicOf(id) \|\| id` | `stopKeyOf(id)` |
| `src/saved-journeys.ts`, `src/search-history.ts`, `src/app/trip-ends.ts` | `a.kanteId === b.kanteId` | `sameStation()` (two spellings of one station are one) |
| `src/shared-journey.ts`, `src/app/saved-journeys-ui.ts` | `startsWith('st:')` | `isStationId()` |
| `src/board-link.ts` (was in `src/app/board-widget.ts`) | `#go=board&id=<7 digits>` | also `#go=board&id=st:…` (the stop's key) |
| `src/app/search-pins.ts`, `search-places.ts`, `platforms.ts` | `KANTE.uicOf`, `KANTE.stationIdOf` | `stopKeyOf`, `engineIdsOf` |

Two things change for Swiss stations, both on purpose:

- A Swiss stop without a parent row (`st:ch:1:sloid:91187`) now has its number (8591187) where the app keys by one
  (X's `uicOf`, said in `tools/test_station_id.mts`): a journey's boarding point finds the stop's edges in
  `platforms.bin`. No request to the engine changes by it.
- `st:8507000` (a number after `st:`) is sent as `st:Parentch:1:sloid:7000`. No build ever wrote that form (it is in
  tests and comments only; `git log -S"st:85" -- src`), and the engine refuses it; it is read all the same.

Left as they are (not H's files, and Swiss by their data): `src/outside.ts` (`ch:1:sloid:` of the shelter data),
`src/station-layout.ts` (`rail-85…`), `src/extensions/{ski,mtb}/index.ts` (`kanteId?.startsWith('st:')`, an "is it
a station" test that holds for every country).

### Proof

- `tools/test_station_id.mts` (X's, with H's additions): 80 checks.
- `tools/test_station_requests.mts`: with a recording engine, a Swiss stop's board is asked exactly as before
  (`st:Parentch:1:sloid:7000`; for a stop without a parent row that id, then `st:ch:1:sloid:N`, then known), a
  station abroad once by its own id, and a trip's end by the id kept with it.
- In a browser: `tools/dach/app-session.mjs` runs a scripted session of the built app in Chromium (Playwright)
  against the reference engine of `main` (127.0.0.1:8101, clock set to 2026-12-10 10:00) and writes down every
  request. Steps: first view; a board by the widget's link (`#go=board&id=8507000`); a platform dot tapped at Zürich
  HB; a stop of the base map tapped (Bern, Zytglogge); a search; a trip to Zürich HB; "Departures" of a search row; a
  shared link (`#r=` with `st:Parentch:1:sloid:3000`); a link to Konstanz (`st:Parent8014586`). `compare` reads each
  message with the API's schema and compares them field by field (not the "now" of a request, nor the box the live
  vehicles are asked for, which differ between two runs of the same build).

  | Compared | Result |
  |---|---|
  | integration branch at cc27700a against itself | the same requests |
  | cc27700a against stream H's goal 1 | the same requests: 22 engine messages in 7 calls (GetMeta, Departures, Search, Plan, PlanWalk, GetTrip, Vehicles), and the same addresses of every other host |

## 2. Nothing saved breaks

What a browser or a link holds of a station is the engine's id of it, as the engine gave it (`kanteId`), beside the
place's name and position. No form changed, and nothing kept is rewritten: there is no migration.

| Form | Since | What it holds of a station |
|---|---|---|
| `#journey=` + JSON | 3c712103 (2026-12-02) | the destination's `kanteId` whatever it is (`st:…`, `addr:…`, `poi:…`) |
| `#r=` and eleven fields | 8510459e (2026-12-03) | field 7: the destination's id when it is a station's (`st:…`), else empty |
| `#s=` + an id (the engine keeps the journey) | 9ed67e7e (2026-12-03) | both ends' `kante_id` (at most 120 characters, `shares.rs`) |
| `search-history-v1` | 373e7a21 (2026-11-27) | `kanteId` of a place and of a trip's two ends (at most 80 characters) |
| `saved-places-v1` (Home, Work, starred) | ce0e2d22 (2026-11-29) | the same place form |
| `saved-journeys-v1` | d6f0ba73 (2026-12-13) | the journey as a link has it, with both ends' `kanteId` |
| a plan's history entry (`history.state`) | b9eb67fe (2026-12-06) | the trip's ends as places, with `kanteId` |
| `#go=board&id=` (the widget) | | a Swiss stop's UIC number; from now on also an engine id (`st:de:…`) |
| `#go=recent&id=`, `#go=home`, `#go=work` | | an entry of the lists above |

The ids in them are the ones the engine has given since the first of these builds (`st:Parentch:1:sloid:7000`,
`st:Parent8014586` for a station abroad, `addr:…`, `poi:…`): they go back to the engine as they are kept
(`engineIdOf()`). A German or Austrian id (`st:de:11000:900003201`, `st:at:49:1349`) fits every form as it is: no
reader ever looked inside an id, and the writers escape whatever a feed puts into one.

One thing was added: **a station kept under an id the engine does not know** (a link made with another timetable, a
station two feeds named apart before they were joined and whose losing id is in no alias) is asked for by its id,
and when the engine answers `unknown station` the trip is planned to the place's position, which every form holds
(`src/engine-journey.ts`, `ask()`). Before, such a trip ended in "no route".

### Proof

- `tools/dach/stored-forms.mts make` takes `src/` of the five commits above out of git and runs **their** writers on
  places as the reference engine names them (Swiss stations, Konstanz by its UIC number, a stop abroad with a Swiss
  SLOID, an address, a place, a house without an id): 27 forms in `tools/dach/stored-forms.json`.
- `tools/test_stored_forms.mts` (352 checks) reads every one of them with today's code: each opens, each station
  has its id, each id is what the trip planner sends, a `#r=` link written again is the same link, the engine's record
  kept again is the same bytes, reading leaves the storage as it was, an entry not touched stays byte for byte when
  others are added, and Berlin Hbf and Wien Hbf are kept beside them in the same form. Ids with a feed's prefix, an
  underscore, `~`, `+`, `%`, `/`, `&`, `#` go through `#r=` and the engine's record unchanged.
- `tools/dach/stored-forms.mts back` goes the other way: today's code writes (Berlin, Wien, München among the
  places), and the readers of each of the five earlier builds list what was kept: every entry, with its station, and
  none of them rewrites what it read. A build the service worker still serves keeps working on today's storage.
- In a browser (`tools/dach/app-session.mjs run dist --session stored --from <the build of cc27700a>`): a trip is
  planned with the earlier build, then the page is loaded again under this build: the plan's history entry, the
  search history and the tab's storage are the earlier build's, and the trip is planned again to the same id. Then
  the earlier builds' storage (from the file above) is put into the browser: a saved journey tapped, a recent trip by
  the app icon's shortcut, Work by its shortcut, `#journey=` and `#r=` links of three builds, each checked for the
  station the engine was asked to. 13 of 13 steps ask what is expected (reference engine, 2026-12-14).

Not tested: a `#s=` link end to end (it needs the engine that kept the journey; its record is read in the test), and
the Android widget's own code, which is not in this repository (it must write `#go=board&id=` with the stop's key
and may escape it).

## 3. Platforms from a source, not a file

The platforms and stop edges come from a `PlatformSource` (`src/platform-source.ts`), of which there are two:

| Source | Module | Covers | Loads |
|---|---|---|---|
| the Swiss file | `src/platform-file.ts` (over `platforms.bin`, read by `src/app/platforms.ts` as before) | a station with a Swiss UIC number | the whole country, once, after the first view |
| the engine's tiles | `src/platform-tiles.ts` (a tile: `src/platform-tile.ts`) | any place inside the bounds of the set the engine's meta lists | the tile of a station, or the tiles of the view; at most 16 for an area, 48 kept |

`src/app/platforms.ts` holds both and asks the first that covers (`platformSources()`, `platformsOf()`,
`platformsNow()`). **An engine that lists no tiles gives the file alone, and the app does what it did**: the same
requests in the same scripted session as before the change (below). Once an engine lists a set:

- **The dots** come from the tiles inside the set's bounds and from the file outside them (a dot says which: `t`).
  The tiles are asked for the view cut at 4 km from its centre plus half a view around, when the map is zoomed in far
  enough for dots (from zoom 15.5); while they load a moving map does no more work per frame; what comes is drawn as
  it comes. Tiles the map has left are let go (their requests cancelled, unless a station is waited for in one).
- **A stop's card** takes its stop from the dot's source. A station of which the engine knows no boarding point
  (`SourceStation.edges` empty) is one unlabelled dot at its own place and opens as a whole, as "Station" or "Stop".
  A boarding point the feed names but places at the station (`EDGE_AT_STATION`) is not drawn: its label is on each
  departure, where the engine says it.
- **A board by key** (`openBoardById(key, at)`: the widget's link, a search result's "Departures", a stop of the
  base map): the tile of `at` where the tiles cover it; a Swiss number from the file as ever; for any other station,
  and for a Swiss number the file has not when tiles are listed, the engine's answer for that station
  (`KANTE_BOARD.station()`: one `Departures` request that is also the board), which says its name, what stops there
  and where it is, and so which tile it is in.
- **The nearest stop** ("Departures" among the categories, the stops to switch to on a card) is the tiles' where
  they cover and are loaded, else the file's.
- **A path that is gone** (the engine restarted with another build while the app is open: 404): the meta is asked
  again and the tile fetched under the path it lists; what was kept of the old set goes (`engineMeta()`).

What stays on the file, by design: the sector signs and tram marks (the file's head, read by the live vehicles), and
the features that go through every stop of the country or by a Swiss number: Scan (`src/stopvision.ts`), AR, the 3D
stations and their walks (`station-3d`, `station-walk.ts`, `station-ghost.ts`). They are Swiss data keyed by UIC
number; a German or Austrian station is none of theirs. So the file is still loaded when tiles are listed
(`?platforms=tiles` leaves it out, `?platforms=file` leaves the tiles out: for measuring). Whether Swiss stations
keep the file once T's tiles carry sectors is open between T and H (contracts.md, "Tiles").

Readers moved: the dots, the card, the board by key, the nearest stop, the base map's stop (`src/app/platforms.ts`),
the search's "bern 7" (`src/app/search-places.ts`: `platformsNow()`), the board's match of a departure's boarding
point to an edge (`src/engine-departures.ts`: by the engine's id of the boarding point first, which a tile's edge
carries, then by name and place as before).

### Measured: the tiles against the file, on Swiss stations

T has written no tiles yet, so the set is made from the file itself (`tools/dach/platform-tiles.mts`: the same
27 433 stops and 52 248 edges in the proposed `pf1`, 908 tiles at zoom 12) and served by
`tools/dach/mock-engine.mjs` in front of the reference engine, zipped on the way out. `tools/perf/platform-sources.mjs`
opens the built app on a first visit (empty cache, no service worker) whose last location is Zürich HB and zooms in on
the station as soon as the map is there. Medians, Chromium on this PC while it was busy (2026-12-14):

| | file | tiles | both (the default when tiles are listed) |
|---|---|---|---|
| fetched for the platforms | 483 409 B (the file 481 876, its worker 1 533) | **14 539 B**, one tile | 497 948 B |
| first platform drawn, from the navigation's start (5 runs) | 1 412 ms | 1 543 ms | 1 380 ms |
| the same at 9 Mbit/s, 60 ms, CPU ÷ 4 (3 runs) | 4 165 ms | 3 740 ms | 3 869 ms |
| held by the source | 27 433 stops, 52 248 edges; 1.6 MB of columns | 232 stations, 835 edges; 39 kB of tile | both |
| the page's heap after a collection, same view | 43.9 MB | 30.3 MB | 44.1 MB |

Read with care: the heap is the whole page's, and the difference includes what other parts build from the file once
it is there (the edges by square, the tram stops of the live vehicles, the sector table). The first dot is no faster
from a tile on a fast line, since both wait for the map; it does not depend on the country's size any more, which is
the point: Germany and Austria as a file would be several times Switzerland's 482 kB, and a view of them is still one
or two tiles. The whole Swiss set is 3.2 MB (1.34 MB zipped) across its 908 tiles, the largest 43 kB (15.7 kB
zipped, Zürich).

### Proof

- `tools/test_platform_tiles.mts` (68 checks): a hand-made tile read back field by field; unknown fields passed
  over, a tile cut short refused; station-level and at-station boarding points; the tile source against a fake
  engine: one request per station, the cache and what it drops, cancelled requests, 204, 404 and the meta asked
  again, the back-off after a failure, the limit of tiles for an area; the file source against the file's own data;
  `sourceFor` with and without a listed set.
- In a browser, the scripted Swiss session (`tools/dach/app-session.mjs`): against the reference engine (no tiles)
  **the same requests as the build before stream H** (22 engine messages in 7 calls, and the same addresses of every
  other host). Against the mock engine with the Swiss tile set: every step shows the same stops, platforms and
  departures with tiles and file together, with the tiles alone (`--query platforms=tiles`), and when the first meta
  lists a path that is gone (`--stale-first`: 404, `GetMeta`, the tile under the new path).

Not tested: tiles written by the engine (none exist; the reader goes by the numbers proposed in contracts.md), and a
service worker keeping tiles (G's `src/sw/sw.ts`).

## 4. A station outside Switzerland, in every view

A station the app has no Swiss number for is known by the engine's id (`stopKeyOf()`), and every view takes what the
engine says of it, at the precision the engine says it (`QuayPrecision`):

| The engine knows | A stop's card and the map | A journey |
|---|---|---|
| boarding points with places of their own (`EDGE`) | a dot per platform, labelled; the card of a platform ("Platform 4 · Level −2") or of the station | "Pl. 1", the walk leads to the platform ("Walk to Platform 1 · down to level −2") |
| platforms the feed names and places at the station (`EDGE_AT_STATION`) | one dot for the station (the platforms have no place of their own to draw); each departure says its platform | "Pl. 7" as the feed says; the walk leads to the station's point |
| the station alone (`STATION`) | one dot without a label; the card says "Station"; no platform on any departure | "Get off at München Hbf" and nothing more; boarded there: "Walk to München Hbf", "Platform or bay unknown. Map pin shows the stop." |

Nothing is made up: no platform, no sector, no floor that the engine did not give. Where it comes from:

- **With platform tiles** the station is the tile's (`src/platform-tiles.ts`), opened by a tap on its dot, by the
  search's "Departures", by the widget's link (`#go=board&id=st:at:49:1349`).
- **Without tiles** (or for a station no tile has) the card is made from the engine's own answer for the station
  (`KANTE_BOARD.station()` in `src/engine-departures.ts`: one `Departures` request, which is also the board that
  opens): its name, what stops there and its place from `DeparturesResponse.station`, no edges. Before, such a
  station (Konstanz, which the Swiss timetable has by its UIC number) had no card: "Departures" on its search row
  opened the nearest Swiss stop within a kilometre, or nothing.
- **No Swiss service for a train that is not the Swiss feed's.** The coach order (the engine's `GetFormation` and
  transport.opendata.ch's `/v1/formation`) and the crowding forecast (transport.opendata.ch's station board) are
  asked only where the station's region has them (`hasAtStation`, stream I) **and** the trip's feed has them
  (`feedHas(ride.feed, …)`, added here: `Station3DTrain.feed` from `RideLeg.feed`). The session below found the
  gap: a train of the German feed boarded at Bern asked both. The 3D stations, Scan and AR go by Swiss numbers and
  find none for a foreign key, so they ask nothing.

### Proof

No engine serves Germany or Austria yet (stream A's joined timetable is not on the integration branch, and
`docs/dach/gate-log.md` does not exist), so the stations are of two kinds:

- **Real**: Konstanz (`st:Parent8014586`) and Basel Bad Bf (`st:Parentch:1:sloid:90`) as the reference engine of
  `main` answers for them. Konstanz there has its own stop (`STATION`) and platforms placed at it (`EDGE_AT_STATION`).
- **Constructed** (`tools/dach/world-dach.mjs`, served by `tools/dach/mock-engine.mjs --world` in front of the
  reference engine): Berlin Hbf with placed platforms on two floors, München Hbf as a station alone, Wien Hbf with
  platforms named and placed at the station; the meta lists three regions (Germany and Austria without coach order,
  crowding or fares); a trip to one of them is the reference engine's trip to Zürich HB with its last stop, the
  trip's feed (`delfi`, `oebb`) and `GetTrip` rewritten; a trip from a position near one of them is boarded there
  after a walk to the boarding point. Their ids have the registries' form; the real ones come with A's timetable.

`tools/dach/app-session.mjs run dist --session abroad --engine <the mock>` goes through, for each: found by the
search, "Departures" on the search row, the widget's link, the platforms on the map and a tap on one (Berlin: 14
labelled dots; München: one without a label), a trip there and its details, a trip boarded there after a walk; and
lists the hosts each step asked. 35 steps, all as in the table above, with tiles (`--tiles`) and without
(`--part no-tiles`), and **no Swiss service asked** in any of them, but for Konstanz by a Swiss train, where the
Swiss boarding station's board and the Swiss trip's coach order are asked as they should be.
Unit tests: `tools/test_station_requests.mts` (the engine's answer as a station: Konstanz, Wien, Berlin; one
request, the board opened from it), `tools/test_train_formation.mts` (the feed's gate), `tools/test_platform_tiles.mts`
(station-level and at-station boarding points of a tile).

Not tested: any of this against an engine that has Germany or Austria (Berlin Hbf, München Hbf, Wien Hbf are
constructed; when A's timetable is served, the same session runs against it with `--engine`); fares and ticket links
(stream I's); a journey's map beyond what the sheet says (the constructed trip's line is the Swiss trip's).

## 5. A stop of the map beyond the border

The base map outside Switzerland is OpenStreetMap's (stream G: `src/map-outside.ts`), whose stops have a name and a
place and no id. A tap on one (`openOutsideStop()` in `src/app/platforms.ts`) asks the engine's search for the name
around the place, inside a box that reaches 400 m, and opens the nearest station whose name is the stop's
(`src/stop-resolve.ts`); the seam with G is in contracts.md, 4. Inside Switzerland nothing changed: swisstopo's stops
carry the station's number, and the Swiss session sends the same requests as before.

- The names differ between a map and a timetable, so they are compared as words: lower case, without accents, "ß"
  as "ss", "Hbf" as "Hauptbahnhof", "Bf" and "Bhf" as "Bahnhof", "Str." as "Straße"; marks of the kind of stop ("S",
  "U", "S+U", "(Tram)", "ZOB") are passed over; the stop's words must all be the station's or the other way round,
  and a word that says which place it is ("…straße", "…platz", "Bahnhof", "Haupt", "Ost", "tief") may not be the
  difference: "Rathaus" is not "Rathausstraße", "Bahnhof" is not "Hauptbahnhof".
- A station of another name is taken only within 40 m (the map's "ZOB" on the timetable's "Busbahnhof"); where the
  platforms' tiles cover the place, the stop they have at that very spot is the fallback.
- One `Search` request and the station's board; nothing where the engine's regions do not reach (`inCoverage`), and
  the map draws no outside stops there in the first place.

Proof: `tools/test_stop_resolve.mts` (31 checks: the names above, distances, which of several is taken, what is asked).
In a browser (`--session abroad --part taps`), on the real OpenFreeMap tiles: the station's symbol tapped at Konstanz
("Konstanz", a station: the reference engine's own Konstanz opens), Berlin ("Hauptbahnhof", a halt: S+U Berlin
Hauptbahnhof), München ("München Hauptbahnhof": München Hbf) and Wien ("Hauptbahnhof", a tram stop: Wien
Hauptbahnhof), each with two engine requests (`Search`, `Departures`).

Not tested: bus stops (the engine behind the mock has none abroad), and names in an engine's German and Austrian
timetable (the rules were written from OpenStreetMap's and DELFI's naming habits, not measured against A's data).
