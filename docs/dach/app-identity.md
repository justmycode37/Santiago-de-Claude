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
- In a browser: `tools/perf/app-session.mjs` runs a scripted session of the built app in Chromium (Playwright)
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

- `tools/fixtures/stored-forms.mts make` takes `src/` of the five commits above out of git and runs **their** writers on
  places as the reference engine names them (Swiss stations, Konstanz by its UIC number, a stop abroad with a Swiss
  SLOID, an address, a place, a house without an id): 27 forms in `tools/fixtures/stored-forms.json`.
- `tools/test_stored_forms.mts` (352 checks) reads every one of them with today's code: each opens, each station
  has its id, each id is what the trip planner sends, a `#r=` link written again is the same link, the engine's record
  kept again is the same bytes, reading leaves the storage as it was, an entry not touched stays byte for byte when
  others are added, and Berlin Hbf and Wien Hbf are kept beside them in the same form. Ids with a feed's prefix, an
  underscore, `~`, `+`, `%`, `/`, `&`, `#` go through `#r=` and the engine's record unchanged.
- `tools/fixtures/stored-forms.mts back` goes the other way: today's code writes (Berlin, Wien, München among the
  places), and the readers of each of the five earlier builds list what was kept: every entry, with its station, and
  none of them rewrites what it read. A build the service worker still serves keeps working on today's storage.
- In a browser (`tools/perf/app-session.mjs run dist --session stored --from <the build of cc27700a>`): a trip is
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
| the Swiss file | `src/platform-file.ts` (over `platforms.bin`, read by `src/app/platforms.ts` as before) | a station with a Swiss UIC number; once the file has loaded, one it has | the whole country, once, after the first view |
| the engine's tiles | `src/platform-tiles.ts` (a tile: `src/platform-tile.ts`) | any place inside the bounds of the set the engine's meta lists | the tile of a station, or the tiles of the view; at most 16 for an area, 48 kept |

`src/app/platforms.ts` holds both and asks the first that covers (`platformSources()`, `platformSourceOf()`,
`platformsOf()`, `platformsNow()`). **An engine that lists no tiles gives the file alone, and the app does what it
did**: the same requests in the same scripted session as before the change (below).

**Once an engine lists a set, the file comes first: a Swiss stop the file has is the file's, and the tiles are for
every other station** (stations abroad, a Swiss stop newer than the file). Stream T's comparison of its tiles with
the file on 20 Swiss stations ([tiles.md](tiles.md)) is why: the tiles have only the registry's own bearings (the
file's 16 850 guessed from the road are missing), the timetable's sector parts as points of their own (Luzern 41
where the file has 14), no stop that no trip calls at, and the sector signs, tram marks, Scan, AR and the 3D
stations go by the file's stops and edges. So with tiles listed nothing of a Swiss stop changes: its dots, their
order, its card and its edges' numbers are the file's (checked in a browser with T's own tile of Chur, below).

- **The dots**: the file's, all of them, as ever; and of the tiles the stations the file does not cover (a dot says
  which: `t`). A Swiss number waits for the file: if the tiles come first it is not drawn from them and swapped
  later. The tiles are asked for the view cut at 4 km from its centre plus half a view around, when the map is
  zoomed in far enough for dots (from zoom 15.5); while they load a moving map does no more work per frame; what
  comes is drawn as it comes. Tiles the map has left are let go (their requests cancelled, unless a station is
  waited for in one).
- **A view the file draws asks for no tile.** Where a stop of the file is on the screen (and, before the file has
  come, inside Switzerland's region as the engine's meta gives it), the tiles are not asked for with the view, so a
  Swiss view costs what it cost without tiles: nothing fetched, read or held (measured below). They are asked for
  there when something asks for a station the file has not: a tap on a stop of the map beyond the border, a board by
  key, the stops nearest to a place. What has been loaded is drawn, and of a tile read once the file is here, the
  file's own stations are not kept. Where the file has nothing on the screen the tiles are asked for at once, as
  before. What this leaves out: at a border crossing, a view at the dots' zoom (about 300 m across) that shows a
  Swiss stop and a station abroad whose tile has not been loaded shows the Swiss stop's dots alone, until the
  station is tapped or the view has been without a Swiss stop once.
- **A file that does not come** (it is asked for once) leaves the tiles as the source of the Swiss stops too,
  where an engine lists them: better their dots than none.
- **One dot per track** (`dotEdges()` in `src/platform-tile.ts`): a track the timetable has in the parts trains stop
  at (the same label with sectors "A-C", "D-F") is one dot, the part without sectors (the track as a whole), else
  the first; it stands for all its parts, so a departure from "5 A-C" is on track 5's card. Edges of one name that
  are no parts of each other (a bay "A" on either side of a street) stay a dot each, as in the Swiss file. T's
  rule says one dot per label; H keeps the second case apart because the file does, and T's tile of Chur has none.
- **Names as the timetable writes them**: a departure's boarding point is matched to a tile's edge by the engine's
  id of it, else by its label as written, and only then by `platformKey` ("41/42" and "41" have the same key);
  the search's "zürich hb 41/42" the same way (`edgeNamed()`). A stop of the file is matched by key and place as
  before (its edges carry no ids).
- **A journey** takes its boarding point's place from the engine's answer (`Quay.pos`, which is the sector part's
  own: where that train stops), not from a tile.
- **A stop's card** takes its stop from the dot's source. A station of which the engine knows no boarding point
  (`SourceStation.edges` empty) is one unlabelled dot at its own place and opens as a whole, as "Station" or "Stop".
  A boarding point the feed names but places at the station (`EDGE_AT_STATION`) is not drawn: its label is on each
  departure, where the engine says it.
- **A board by key** (`openBoardById(key, at)`: the widget's link, a search result's "Departures", a stop of the
  base map): a Swiss number from the file as ever (its card does not wait for a tile); a station the file has not
  from the tile of `at`; one without a known place, or that no tile has, as the engine's answer for that station
  describes it (`KANTE_BOARD.station()`: one `Departures` request that is also the board), which says its name,
  what stops there and where it is, and so which tile it is in.
- **The nearest stop** ("Departures" among the categories, the stops to switch to on a card): the file's stops and
  the tiles' stations the file has not, together, by distance. The file is not waited for where the tiles have come
  and show no Swiss stop within a kilometre (abroad).
- **A path that is gone** (the engine restarted with another build while the app is open: 404): the meta is asked
  again and the tile fetched under the path it lists; what was kept of the old set goes (`engineMeta()`).

What stays on the file, by design: the sector signs and tram marks (the file's head, read by the live vehicles), and
the features that go through every stop of the country or by a Swiss number: Scan (`src/stopvision.ts`), AR, the 3D
stations and their walks (`station-3d`, `station-walk.ts`, `station-ghost.ts`). They are Swiss data keyed by UIC
number; a German or Austrian station is none of theirs. So the file is still loaded when tiles are listed
(`?platforms=tiles` leaves it out and draws every station from the tiles, `?platforms=file` leaves the tiles out:
for measuring). Swiss stations can move to the tiles when the tiles have what the file has: bearings from the
links (T's proposal 4 in tiles.md) and the sector signs (once A keeps ATLAS's sector points).

Readers moved: the dots, the card, the board by key, the nearest stop, the base map's stop (`src/app/platforms.ts`),
the search's "bern 7" (`src/app/search-places.ts`: `platformsNow()`, `edgeNamed()`), the board's match of a
departure's boarding point to an edge (`src/engine-departures.ts`: for a tile's station by the engine's id of the
boarding point, then by its label as written; else by name and place as before).

**Line labels.** Stream I's proposal for `src/app/journey-steps.ts` ([line-modes.md](line-modes.md), "Labels") is
in: ECE, ECM, FLX, WB and D count as long-distance and MEX, CJX, REX and RS as fast regional for the colour of
their kind; "U2" is written like "S2", and a tram of category STR by its bare number. The
Swiss session shows the same lines as before (whether the Swiss feed uses one of these categories for something
else was not searched for).

**Line colours.** The engine will give a line's own colours on `Line` (`color`, `text_color`: German and Austrian
lines, filled by stream A; empty for Swiss ones; not in `engine.proto` yet). The reading side is in:
`engineLineColor()` (`src/kante-api.ts`) where a line is mapped for a ride (`lineOf()`), a departure and a vehicle,
and `lineColor()` (`src/app/journey-steps.ts`) takes the engine's colour when there is one, the colour table and
stream I's operator colours otherwise. A field that is absent, empty or no colour adds nothing to the line as the
app holds it (tested), so today's engines change nothing.

### Measured: the tiles against the file, on Swiss stations

For the same stations in both, the set is made from the file itself (`tools/dach/platform-tiles.mts`: the same
27 433 stops and 52 248 edges in `pf1`, 908 tiles at zoom 12; the engine's own Swiss set is measured by T in
[tiles.md](tiles.md): 2 415 tiles, Zürich HB's 14.3 kB brotli) and served by
`tools/dach/mock-engine.mjs` in front of the reference engine, zipped on the way out. `tools/perf/platform-sources.mjs`
opens the built app on a first visit (empty cache, no service worker) whose last location is Zürich HB and zooms in on
the station as soon as the map is there. Chromium on this PC while it was busy (2026-12-14).

**The source alone** (medians of an earlier build of the same day, 5 runs; the heap has since moved with `main`):

| | file | tiles (`?platforms=tiles`) |
|---|---|---|
| fetched for the platforms | 483 409 B (the file 481 876, its worker 1 533) | **14 539 B**, one tile |
| first platform drawn, from the navigation's start | 973 ms | 1 039 ms |
| the same at 9 Mbit/s, 60 ms, CPU ÷ 4 (3 runs) | 3 825 ms | 3 806 ms |
| held by the source | 27 433 stops, 52 248 edges; 1.6 MB of columns | 232 stations, 835 edges; 39 kB of tile |
| the page's heap after a collection, same view | 46.0 MB | 32.4 MB |

Read with care: the heap is the whole page's, and the difference includes what other parts build from the file once
it is there (the edges by square, the tram stops of the live vehicles, the sector table). The first dot is no faster
from a tile on a fast line, since both wait for the map; it does not depend on the country's size any more, which is
the point: Germany and Austria as a file would be several times Switzerland's 482 kB, and a view of them is still one
or two tiles. The whole Swiss set is 3.2 MB (1.34 MB zipped) across its 908 tiles, the largest 43 kB (15.7 kB
zipped, Zürich).

**The app as it runs ("both": tiles listed, nothing said) against the file alone (`?platforms=file`)**, which is
the gate's question: is a Swiss user's first load what it was. Before the rule above ("a view the file draws asks
for no tile") "both" fetched the view's tile besides the file (497 948 B) and its first dot on the slow line came
0.26 s later in three runs. Now, in turn (file, both, file, both …), 7 runs of each, median (lowest – highest):

| | file | both |
|---|---|---|
| first platform drawn | 1 421 ms (1 055 – 1 910) | 1 429 ms (1 099 – 1 726) |
| the same at 9 Mbit/s, 60 ms, CPU ÷ 4 | 4 391 ms (3 569 – 4 563) | 3 652 ms (3 483 – 4 542) |
| tiles asked for, before the first dot and after | 0 | 0 |
| fetched for the platforms before the first dot | 483 409 B in every run | 483 409 B in every run |
| everything fetched before the first dot | 2 364 189 B (2 285 529 – 2 364 197) | 2 285 583 B (2 285 538 – 2 364 189) |
| the same on the slow line | 2 285 559 B (2 285 522 – 2 285 579) | 2 285 570 B (2 285 465 – 2 285 626) |
| the page's heap after a collection | 44.18 MB (44.12 – 44.22) | 44.21 MB (44.16 – 44.22) |
| the same on the slow line | 44.13 MB (44.11 – 44.14) | 44.15 MB (44.12 – 44.19) |
| the machine during the runs: busy, memory free | 78 % (58 – 92), 5.0 GB (4.4 – 7.3) | 77 % (51 – 94), 4.6 GB (4.5 – 7.3) |
| the same on the slow line | 95 % (60 – 100), 1.6 GB (1.2 – 4.6) | 97 % (58 – 100), 1.6 GB (1.1 – 4.2) |

The requests are the same in both, so the times and the bytes are: "everything fetched" has two values in either
mode (one resource of 78.6 kB that is no platform's is done before the dot in 5 of the file's 7 runs and 3 of
both's, and never on the slow line), and tens of bytes that differ from run to run in either. The heap of "both" is
0.02 to 0.03 MB above the file's in both sets: inside the file's spread in the first, 0.01 MB above the file's highest
in the second, where the file's seven runs lie within 0.03 MB. A heap snapshot of each (one pair) has 7 kB more in
"both", all of it compiled code (eight functions more: the ones that decide not to ask), no tile and nothing read
from one.

**What was measured and not taken**: the tiles asked for after the file's dots are drawn and the map is idle, at
low fetch priority, the file's stations in them not kept. Seven pairs in turn (machine 93 – 95 % busy): no tile
before the first dot and the tile 395 ms (315 – 604) after it; first dot 1 561 ms (1 439 – 1 814) for the file,
1 640 ms (1 264 – 1 792) for both; the same platform bytes before the dot; but the heap 46.07 MB (46.05 – 46.10)
against the file's 45.98 MB (45.93 – 46.00), outside its spread, and as much (+0.10 MB) with a set whose tiles are
all empty: it is the tile path's compiled code, not what a tile holds. That, and 14.5 kB fetched on every Swiss
first view for a tile that draws nothing there, against nothing at all: so the tiles are not asked for until
something asks for a station the file has not.

### Proof

- `tools/test_platform_tiles.mts` (88 checks): a hand-made tile read back field by field; unknown fields passed
  over, a tile cut short refused; station-level and at-station boarding points; the tile source against a fake
  engine: one request per station, the cache and what it drops, cancelled requests, 204, 404 and the meta asked
  again, the back-off after a failure, the limit of tiles for an area; the file source against the file's own data;
  `sourceFor` with and without a listed set (a Swiss stop of the file: the file; Berlin, Konstanz, a Swiss number
  the file has not: the tiles); one dot per track and names as written; **stream T's tile of Chur**
  (`tools/fixtures/platforms-12-2156-1443.pf1`): 97 stations, 233 boarding points, 182 edges, every field as T
  lists it, Chur's 19 boarding points as 12 dots; the stations a host does not take (the app: those its file has),
  and whether the file has anything in a view (`anyEdgeIn()`).
- `tools/test_station_requests.mts`: a board's departures on a tile station's edges (a sector part on its track's
  dot; "41/42" and "41" each on its own; a stop of the file as before); a line's colours from the engine, and
  nothing added without them.
- In a browser, the scripted Swiss session (`tools/perf/app-session.mjs`): against the reference engine (no tiles)
  **the same requests as the build before stream H** (22 engine messages in 7 calls, and the same addresses of every
  other host). Against the mock engine with a tile set: the same engine messages step by step and **no tile request**
  (every view of the session has a stop of the file in it); every step shows the same stops, platforms and
  departures as the baseline, also with the tiles alone
  (`--query platforms=tiles`: the tapped dot is the tile's) and when the first meta lists a path that is gone
  (`--stale-first`: one 404, `GetMeta` again, the tile under the new path).
- **The file stays the Swiss source** (`--session sources`, against the mock engine with a set that has T's real
  tile of Chur in it): at Chur and at Zürich HB the dots the map is given are the same list, place by place, with
  the tiles listed and with `?platforms=file` (15 dots of the file in each view, none of the tiles, no stop drawn
  from both; **no tile asked for** in either view); a tap on Chur's track 11 opens the file's stop (`8509000`,
  edge 2). All 97 stations of T's tile are in the file: Chur is the file's alone. With the file's
  download refused, the same view is drawn from T's tile: Chur's tracks once each (5, 7 to 14 in the view), its
  sector parts in none of their own.

Not tested: an engine that serves its own tiles (T's are read from its fixture, and one is served by the mock at
its real address; no engine with tiles runs on this PC), a station abroad from a real tile (Konstanz and the 9 468
others the Swiss feed has abroad: the mock's tiles are made from the file and three constructed stations), a Swiss
stop newer than the file from a real tile, and a service worker keeping tiles (G's `src/sw/sw.ts`).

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
- **Which way a train goes at the platform** (from `main`, merged in ad47ab93: `trainAtRide()` in
  `src/app/station-walk.ts` takes it from the ride's own path, `pathBearing()`, and the 3D station draws two
  chevrons ahead of the train) needed no change for a ride outside Switzerland. It is drawn in a 3D station only,
  and a 3D station is a Swiss number's: for a foreign key (`stopUic()` gives the engine's id, never nothing) there
  is no view, no vehicle pose and no chevron. A ride that starts or ends abroad and is boarded or left in a Swiss
  3D station is drawn there from its own path as any other. Where the engine gives a ride no path, or says the hop
  at that end is straight (`straight_hops`), the heading is none rather than a guess: a train then has no
  chevron, a tram or a bus takes the line to the next stop as before. A call without a platform has no train drawn
  in the station, as before. The legs are always the engine's messages (a saved or shared journey is asked for
  again, not kept), so `straightHops` and `intermediate` are there on every one.

### Proof

No engine serves Germany or Austria on this PC yet (stream A's join is on the integration branch,
[join.md](join.md); `docs/dach/gate-log.md` has no run of a German or Austrian build and nothing attributed to H),
so the stations are of two kinds:

- **Real**: Konstanz (`st:Parent8014586`) and Basel Bad Bf (`st:Parentch:1:sloid:90`) as the reference engine of
  `main` answers for them. Konstanz there has its own stop (`STATION`) and platforms placed at it (`EDGE_AT_STATION`).
- **Constructed** (`tools/dach/world-dach.mjs`, served by `tools/dach/mock-engine.mjs --world` in front of the
  reference engine): Berlin Hbf with placed platforms on two floors, München Hbf as a station alone, Wien Hbf with
  platforms named and placed at the station; the meta lists three regions (Germany and Austria without coach order,
  crowding or fares); a trip to one of them is the reference engine's trip to Zürich HB with its last stop, the
  trip's feed (`delfi`, `oebb`) and `GetTrip` rewritten; a trip from a position near one of them is boarded there
  after a walk to the boarding point. Their ids have the registries' form; the real ones come with A's timetable.

`tools/perf/app-session.mjs run dist --session abroad --engine <the mock>` goes through, for each: found by the
search, "Departures" on the search row, the widget's link, the platforms on the map and a tap on one (Berlin: 14
labelled dots; München: one without a label), a trip there and its details, a trip boarded there after a walk; and
lists the hosts each step asked. 33 steps with tiles (`--tiles`) and 29 without (`--part no-tiles`), all as in the
table above, run again after the file became the first source (the three constructed stations have no Swiss number:
they are the tiles' still), and **no Swiss service asked** in any of them, but for Konstanz by a Swiss train, where the
Swiss boarding station's board and the Swiss trip's coach order are asked as they should be.
Unit tests: `tools/test_station_requests.mts` (the engine's answer as a station: Konstanz, Wien, Berlin; one
request, the board opened from it), `tools/test_train_formation.mts` (the feed's gate), `tools/test_platform_tiles.mts`
(station-level and at-station boarding points of a tile).

After the merge of `main` (ad47ab93) both runs again: 33 and 29 steps, no error of the page in either. They go
through the merged code with a ride that ends abroad: `fromStop()` for a train you are on at Bern that is left at
München Hbf (a call without a platform), Berlin Hbf (a platform of the tiles) and Wien Hbf. With the train that
is boarded at Bern after a walk chosen instead, and the 3D view of Bern opened on it (by hand, in the same session:
a step not kept in the tool), `trainAtRide()` for the station's walk and the view: for each of the three and for
the trips to Konstanz and Basel Bad Bf the view opens with no error of the page; looked at for München Hbf, the
train stands at its platform with its chevrons ahead of it.

The same session against an engine that has Germany and Austria: section 6 (here Berlin Hbf, München Hbf and Wien
Hbf are constructed). Not tested: fares and ticket links
(stream I's); a journey's map beyond what the sheet says (the constructed trip's line is the Swiss trip's), and so
a train's heading from a German or Austrian feed's own path and straight hops (the constructed trips have the Swiss
trip's path).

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
- A stop of the map is of a kind, and so is a station of the engine (`Place.modes` of the search's answer):
  `stopModes()` reads the map's class and subclass as the modes that stop there (a railway station or halt: trains,
  an underground, a funicular; a tram stop: a tram or an underground; an underground stop: that, a tram or a train; a
  bus stop: a bus). The nearest station of the stop's kind with the stop's name is taken; a station that does not say
  what stops there is of every kind. Between two railway stations "Bahnhof" is no difference: the map's "Konstanz"
  is the timetable's "Konstanz Bahnhof", and neither the pier "Konstanz Hafen" (which the first version opened: the
  nearest "Konstanz …" of any kind) nor the bus stop "Konstanz, Bahnhof".
- Without such a name: a station of the kind within 40 m (the map's "ZOB" on the timetable's "Busbahnhof"), then one
  of another kind whose name ends with the stop's (the map's tram stop "Hauptbahnhof" on a timetable that has one
  station "Wien Hbf" for everything), then any station within 40 m; where the platforms' tiles cover the place, the
  stop they have at that very spot is the fallback.
- One `Search` request and the station's board; nothing where the engine's regions do not reach (`inCoverage`), and
  the map draws no outside stops there in the first place.

Proof: `tools/test_stop_resolve.mts` (40 checks: the names above, the kinds, Konstanz as the three-country engine
answers it, distances, which of several is taken, what is asked).
In a browser (`--session abroad --part taps`), on the real OpenFreeMap tiles: the station's symbol tapped at Konstanz
("Konstanz", a station: the reference engine's own Konstanz opens), Berlin ("Hauptbahnhof", a halt: S+U Berlin
Hauptbahnhof), München ("München Hauptbahnhof": München Hbf) and Wien ("Hauptbahnhof", a tram stop: Wien
Hauptbahnhof), each with two engine requests (`Search`, `Departures`).

Against the three-country engine (section 6) the four symbols open Konstanz Bahnhof, S+U Berlin Hauptbahnhof,
München Hbf and Wien Hauptbahnhof, and Bregenz's opens Bregenz Bahnhof.

Not tested: a bus stop's symbol tapped in a browser (by the test alone), and the names of a whole country (the
rules were written from OpenStreetMap's and DELFI's naming habits and tried at the eight places of section 6).

## 6. The app against the three-country engine

The engine of `docs/dach/status.md` (Swiss 2027, DELFI, Austria's feeds; platform tiles; live data for Germany), on
this machine, with the build of the branch's head, on 2026-12-14 in the evening: the scripted session
(`tools/perf/app-session.mjs run <dist> --engine <it> --session abroad --real`: 33 steps, no error of the page, no
Swiss service asked for a station abroad) and by hand in a Chromium the same things at Berlin, München, Hamburg,
Wien, Innsbruck, Konstanz, Basel, Bregenz and Bern: a station and an address searched, the station's board and its
platforms on the map, a trip planned inside each country and across each border (Zürich–München, Zürich–Wien,
Berlin–Wien), its sheet and its walks opened, the trip saved, the page loaded again and the trip opened again.
All of it works, with no error of the page. `--real` is for what the script expected of the mock alone: the trains
of the Swiss feed a trip abroad starts with are asked their coach order as ever, and München Hbf has its tracks.

Two faults were the app's:

- **A line's name.** The engine's `Line.category` of a German or Austrian feed is the leading letters of the line's
  name, and an Austrian train's name is its category alone. The boards wrote "M M5", "K K", "IC IC 840", "NJ NJ 420",
  the journeys "M 5" and "N 60", and a train of a category the page does not know as a train ("FEX") became "R FEX".
  Now one place makes the page's line from the engine's (`src/shown-line.ts`: `lineParts()`, and `lineLabel()`
  moved there from `src/app/journey-steps.ts`), for the boards (`src/engine-departures.ts`), the journeys
  (`src/engine-journey.ts`) and the vehicles (`src/live.ts`): the category is written once, and a line whose
  category's kind is not its mode is written by its name. Swiss lines are written as before, but for a bus whose
  name starts with its category: the replacement buses "EV3" and "EV7" of the 2027 timetable were "EV EV3" on a
  board and "EV 3" in a journey, and are "EV3" in both. `tools/test_shown_line.mts` (62 checks: Swiss lines as
  before, and the lines the engine gave at the nine places).
- **The symbol of a railway station** opened another kind of stop (section 5: "Konstanz Hafen" for Konstanz; by the
  engine's answers also "Bregenz bus station" for Bregenz and a bus stop for Lindau-Insel).

### The word for a boarding point

An underground's platform was a "Bay" ("Bay 2" at Wien Hauptbahnhof, U1), as a tram's is: the word came from the
line's kind of vehicle, while the engine says what the boarding point is (`Quay.noun`: there a track, label "2").
Now one rule, in one place (`src/platform-word.ts`, `platformWordOf()`): a track is a "Platform", a bay a "Bay", a
pier a "Pier", in every country; where the engine gives no such noun (a boarding point it knows only as the stop, an
edge without a name, no quay at all), the kind of vehicle says it as before. Everything that writes the word goes
through it with the call's quay: a journey's stops (`quayOf()` in `src/app/sheet.ts`), what is copied, said and
notified of it (`journey-copy.ts`, `live-say.ts`, `live-line.ts`, `trip-reminders.ts`), the sign of a walk
(`journey-steps.ts`), and a board's rows (`BoardDeparture.noun`). The card of a platform tapped on the map says
what its stop is at first (the Swiss file and the tiles' edges have no noun), and what its departures' boarding
point is once the board has come.

Swiss boards and journeys read as before but in two places. Measured on the three-country engine's Swiss timetable
(2027): every Swiss stop of `platforms.js` with a named edge that the engine knows (5151; 240 more it does not know),
its departures from 2026-12-15 08:30, each line at each named boarding point once (17 759): the word of a journey
differs at Zürich, Hegibachplatz "A" and "B" (trams 4 and 5: "Platform A", was "Bay A": the Forchbahn's trains stop
at those edges too, so the engine calls them tracks) and at Renens VD, gare "61/62" (metro M1: "Platform", was "Bay"). On a board
the unseen word of a row (a screen reader's) was the stop's kind and is now the boarding point's: "Bay" for the
trams and the bus at Zürich Stadelhofen, Bahnhof, at Zürich, Römerhof and Hegibachplatz, and at Worb Dorf, stops the
Swiss file has as railway stations (15 of the 17 759), as their journeys always said.
`tools/test_platform_word.mts` (61 checks). Not changed: the words of the station models and the scanner
(`src/station-route.ts`, `src/stopvision.ts`), which have a stop of the Swiss file and no quay.

What is the engine's and shows in the app (reported to the streams that own it, not worked around): a Swiss train
at Konstanz has no platform though the tiles have the tracks, a night train of DELFI is on a board twice where two
operators publish it (Basel Bad Bf, Berlin Hbf),
"Konstanz" finds the bus stop "Konstanz, Bahnhof" before the station, an address at Konstanz finds a street of
Kreuzlingen, Hamburg Hbf has no platform numbers, and an Austrian board says it is live where no row is. The meta's
missing `walk` and `platforms` for Germany and Austria change nothing the page shows: walks and platforms are drawn
from what the answers and the tiles have.

Not tested there: the AR view and the scanner, tickets and fares (stream I's), a shared link (`#s=`), the service
worker, a bus stop's symbol tapped, and live vehicles followed over a border.
