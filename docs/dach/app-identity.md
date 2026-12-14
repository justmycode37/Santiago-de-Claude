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
| `src/app/board-widget.ts` | `#go=board&id=<7 digits>` | also `#go=board&id=st:…` (the stop's key) |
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
