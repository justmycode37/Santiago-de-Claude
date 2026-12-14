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
