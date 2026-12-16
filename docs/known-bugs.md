# Known bugs (test round of 10 Dec 2026)

Found while testing branch `t3/engine-footprint` (the engine memory and disk cut, `kante/docs/FOOTPRINT.md`) against
main. They are fixed on branch `t3/fix-known-bugs` (merged into `t3/engine-footprint`) except where an entry
says why not; each says by which commit.

## How it was tested

- **Engine, A/B.** 6,506 generated requests over Thu–Sat 10–12 Dec, whole days, 8 at a time, each sent twice.
  Main and branch gave the same answer to every one: Search, Reverse, Plan, PlanWalk, Reach, Departures, Due,
  GetTrip, Vehicles, Identify, Match and GetMeta. Only the search's own run time (`took_ms`) was left out of the
  comparison.
- **Under memory limits.** 2 × 2,172 requests, 8 at a time, with an idle minute between the two passes, under a
  systemd `MemoryMax`.
- **The app, by hand.** Four agents used the real app through computer use:
  - desktop Brave with the branch engine, checked against main;
  - a phone-size browser, replaying the app's own requests byte for byte to both engines;
  - two tabs side by side, one on main and one on the branch (33 scenarios plus boards, trips and search);
  - the public site with the production engine and live data.

**Result: the footprint branch caused no wrong answer anywhere.** The only regression is a documentation claim
(R1). Every other bug below is in main as well.

## Regressions from the footprint branch

| # | Severity | Bug | Status |
|---|---|---|---|
| R1 | minor (docs) | `FOOTPRINT.md` says the engine "answers everything down to 1 GB". That holds only for one request at a time. With 8 at once under `MemoryMax=1000M`, the branch was OOM-killed 13 s into the Plan requests. At 1.5 GB it answered both passes with no OOM and no differences. This is still far below main, which dies at 3 GB even with no requests. | Fixed, `8e270d1d`: the doc says 1 GB holds for one request at a time and 1.5 GB for eight; `KANTE_PLAN_SLOTS` caps the plans worked out at once (1 GB held eight at once with 2). |

## Pre-existing bugs, major

| # | Where | Bug | Steps | Status |
|---|---|---|---|---|
| M1 | app | **The journey list and the journey details disagree on the leave time, the walk and the duration.** The list uses the engine's walk. The details replace it with the walk through the station's 3D model or the street router (`src/app/routing.ts` `stationWalk()`), and the list is never updated. The gap is worst with step-free or slow walking: a 5 min walk with "Leave in 1 min" in the list is a 10 min lift route in the details, which says "Left 3 min ago". The traveller is told they can still catch a train they have already missed. | Onboarding: Slow and "can't take stairs". Then plan Zürich HB → Zürich Stadelhofen. More cases: Zürich HB → Bern (list 12:27, 1 h; details 12:29, 59 min); Zürich HB → Zürich Flughafen with wheelchair and slow walking (list 17:01; details start 16:57, before the requested time). | Fixed, `ffab09ea`: every row is timed by the same walk through the station as its sheet. |
| M2 | app | **"Less outside" counts nearly every minute as outside on a journey opened from a link.** The header says "247 min outside" instead of 5. A change in a waiting room says "No roof known at the stop". The list's figures change and its order can too, until you search again. Likely cause: the stop-shelter data is not loaded yet when the linked journey is worked out, and `outside()` in `src/outside.ts` keeps that first answer. | Turn on "Less outside". Plan Zürich HB → Lugano at 23:40, then open the page's `#r=` link in a new tab. | Fixed, `1a3a979a`. |
| M3 | app | **The German, French and Italian texts are bad machine translations.** German: "Arrive by" → "Kommen Sie vorbei", "Leave now" → "Geh jetzt", "1 change" → "1 ändern", "Bay G" → "Bucht G", "Maximum walk" → "maximale Wanderung"; search result types stay English. French: "620 mois" for 620 m, "© OuvrirStreetMap", "Sans étape" for step-free. Italian: "Vattene adesso" ("get lost now") for "Leave now", "1 cambia" next to "1 modifica". | Settings › Language, then plan any journey. | Fixed, `9593d0ec` (and `d67ea942`): the app's own German, French and Italian in the Swiss transport companies' words, Google only for what they lack; distances, times, names and codes stay as written. |

## Pre-existing bugs, moderate

| # | Where | Bug | Steps | Status |
|---|---|---|---|---|
| P1 | app | A recent place picked in the destination search fills **Start**, and the destination stays empty. After the planner is closed, the recent list opens by itself, shows "No results" and won't close with Escape or a map tap. The list seems to keep the field it was last opened for (`src/app/search-history-ui.ts` renders with `searchState.field`). | Search once. Close the planner, tap "Search places", then pick a recent place. | Fixed, `ff062baa`. |
| P2 | app | A false "Connections could not be loaded. Check your internet connection." No request had failed, and a place card opened instead of journeys. | Move the map away from Bern (e.g. search in Zürich). Set the start to Matte and the destination to "Bundesplatz – Square · Bern", set a time, then Search. | Fixed, `c947875f`. |
| P3 | app/data | Past the timetable's last day there is only "No public transport connection found". The app doesn't say the timetable ends, and the date picker has no limit. "Later" on the last evening does nothing. | Plan anything for Sun 13 Dec with the local data, whose feed ends on 12 Dec. | Fixed, `356f1965`: the message says where the timetable ends, the date picker stops there, and "Later" says so. |
| P4 | app/service | The coach order's "published … (from HH:MM)" time is wrong: "from 16:08" for a 13:08 train, "from 16:32" for a 15:32 one. It should be 3 h *before* the train starts. The time is transport.opendata.ch's `availableFrom`, shown by `src/app/boarding-strip.ts`. The cause, in the service's value or in its time zone, is not confirmed. "Try again" kept the message for minutes after the coach order was out. | Chur → Arosa R 16 at 13:08, or a Zürich HB EC more than 3 h ahead. Open the coach order. | Fixed, `2b7cc712`: the service answers "pending" with the start plus three hours; the app turns it back to three hours before, and "Try again" asks afresh. |

## Pre-existing, minor or not a code bug

- **No Basel → Freiburg ICE.** The Swiss GTFS feed (`gtfs.zip` of 21 Nov) has only 7 ICE trips at Freiburg(Breisgau)
  Hbf all year. The engine plans RE 7 (about 1 h 13 min) where the ICE takes about 40 min. This is a gap in the feed,
  not in the engine.
  **Skipped:** a gap in the timetable data, not in the code.
- **No stop within walking distance.** Five very remote addresses get "no public transport stop within walking
  distance": Tor 2 Muotathal, Hornegg 216 Eriz, Oberberga 54 Untervaz, and Glütsch 977a Kiental (twice).
  **Skipped:** these addresses are farther from every stop than the longest walk allowed; a matter of where they
  are, not of the code.
- **Changes with 0 s to spare.** Slow or step-free journeys are offered with "0 s to spare" changes, even to another
  stand (Bern Zytglogge, tram 9 → 10).
  **Fixed,** `1c013eb5`: a minute in hand at every change for slow, step-free and wheelchair journeys.
- **Shared links change the walk.** A shared link rounds coordinates to 5 decimals, so the walk is replanned slightly
  differently ("↑ 50 m" becomes "↑ 55 m", a different first direction).
  **Fixed,** `deefd4ad`: places are kept to 6 decimals (about 10 cm).
- **The sender's distance on a shared journey.** It shows the distance from the sender's map centre ("113.6 km").
  **Fixed,** `deefd4ad`: the link leaves distances out, also when an older link has them.
- **Wrong location hint.** "Allow it in Settings › Safari › Location" appears on every browser. On a phone it sits
  under the top bar.
  **Fixed,** `f0c68eee` (Safari only on an iPhone or iPad) and `7ef88f30` (the toast never higher than where the
  top card ends; it went to the very top while the card was hidden).
- **Wrong level on a bus stop.** Zürich, Bahnhofplatz/HB (bus) is labelled "Level −4".
  **Fixed in the builder,** `27854ee7`: a stop pole without a number no longer takes the level of a numbered
  platform of another stop. `platforms.js` still needs rebuilding (`tools/build_platforms.py`, with the ATLAS and
  OpenStreetMap downloads) for the label to change.
- **Search oddities.**
  - "Lörrach" ranks Lörrach-Stetten above Lörrach Hbf.
    **Fixed,** `d492514b` (engine search): a town's main station comes before its other stops.
  - Duplicate suggestions appear ("Engelberg Village" twice).
    **Fixed,** `01fcc6de`: a settlement listed twice with the same name and detail shows once.
  - A pharmacy's distance is measured from the map centre, not from the start.
    **Fixed,** `01fcc6de`: while picking a destination, from the trip's start when it is on the map.
  - Opening hours show raw ("Sa,PH -1 day 07:30-17:00").
    **Fixed,** `fc513a7f`: the days before and after holidays are understood and get their own line.
- **Walking speeds.** Onboarding offers five speeds; Settings offers three.
  **Not a bug:** both offer the same five. Settings names only the two ends and the one chosen, and in light mode
  its white stop dots hardly showed on the rail: they have an outline now (`7ef88f30`).
- **Repeated text in the follow banner.** "…at Saas-Fee, Busterminal at 15:20; at Saas-Fee, Busterminal 15:20".
  **Fixed,** `4eb40cbc`: when you board where the trip starts, the stop is named once.
- **Departures popup.** It stayed open showing buses that had already left.
  **Fixed,** `9d1a0f02`: while it is open, a departure goes once it has left, and the board is asked afresh every
  half minute.
- **Not confirmed.** A live departure board seemed to list "12:10 +4′" before 12:13. The engine and `toBoard()` both
  sort by live time, and there was no live data locally to reproduce it.
  **Not a bug:** the departures card shows the expected time with the delay beside it ("12:10 +4′" leaves at 12:10,
  planned 12:06), and lists by that time, so 12:10 before 12:13 is in order.

## Germany and Austria

Known gaps in the three-country planner ([regions.md](regions.md)); CH-only unaffected unless noted.

- **Timetable & join ([JOIN.md](../kante/docs/JOIN.md))**:
  - Some cross-border bus/on-demand pairs (300 m–1 km apart or needing a cut on a CH trip) and night trains cut outside DACH can show twice.
  - Many AT rail calls (Salzburg, Innsbruck, etc.) and DE station-level calls (Hamburg, Köln, Frankfurt Hbf) lack platform codes.
  - Line 49B and ~1,742 Wiener Linien trips are missing from MVO's Eastern Region set.
  - DELFI stop-to-stop type-1 guarantees overruled by line-pair type-2 rows stay guaranteed (line-pair type-2 rows are not imported).
  - 10 piece patterns (54 trips) have two calls inside CH on days the CH feed lacks; a vehicle leaving and re-entering CH can be boarded again as two rides.
  - Liechtenstein search boundary is simplified to ~100 m (`search/src/country.rs`) rather than using `kante_core::region::Territory`.
- **Live data**:
  - Cancelling a losing alias stretch marks stops skipped rather than ending the ride on the winning trip (needs per-hop cancellation).
  - Impossible calls dropped during DELFI import cannot be matched by call-numbered RT updates; carried platforms have no source field and `Due` still shows the trip's own stop.
- **Routing**:
  - Pattern scan keeps only the earliest vehicle even if a later one continues seated (`a_later_vehicle_goes_on_where_the_earlier_does_not`, ignored; also in `main`).
  - `LmRow` `u16` 1 s landmark distances saturate at 18.2 h (4 s units + main SCC landmarks would fit DACH).
  - Long cross-network plans (Zürich HB → Wien Hbf, 4 h window) take 530–685 ms single-threaded; `raptorindex.bin` build peaks at 5.2 GB heap.
- **Search ([SEARCH.md](../kante/docs/SEARCH.md))**:
  - `search-places` build peaks at 8.3 GB heap (11.6 GiB RSS); 33/1,585 busy DE station names rank 2nd/3rd when multiple stations share a name; country list is hardcoded in `search/src/country.rs`; Bavaria lacks official address registers; CH warm latency +~8% on combined index.
- **Terrain, walks, links & shapes**:
  - DE+AT `terrain.bin` is 2.4 GB of `f32` (lossless `i16` half-metres would be 1.5 GB); 3-country builds must include CH DEM URL; CH slopes from 3-country store differ in bytes from CH-only.
  - `LatLon::xy()` still used in `link/src/doors.rs`, `osm/src/build.rs`, and 2 QA tools (17–19% east–west skew in north DE).
  - 41 shape hops detour (> 5x straight + 6 km) because matcher caps time, not distance; `shapes-net`/`shapes`/`links` build heaps can be ~halved.
- **Serving & deploying**:
  - 3-country served set is 18 GB (CH grew 2.7 → 3.5 GB); `doors.bin` loads 67 MB on heap; cold build 74 min near 12 GB cap; 1 GB host needs lower `KANTE_PLAN_SLOTS` for 8 concurrent `Plan`s; `deploy/` is still CH-only; 4 Swiss border-walk side-of-street flips and `Vehicles` ordering diffs with DE/AT loaded.
- **App**:
  - DE/AT platform tiles lack inferred bearings, sector signs, and outlines; Swiss stops stay on `platforms.bin`; border views wait for tap before loading missing foreign tiles.
  - Metro shares `tram` in `kindOfMode` (`src/vehicle-kind.ts`); needs its own kind/icon/word.
  - Outside map ([map-terrain.md](map-terrain.md)): satellite lacks 3 plain-style icons and falls back to plain map silently where swisstopo has no photos; `glTexSubImage2D` offset warning on map↔satellite toggle (also in CH); ~215–240 ms first border-join frame at 4x CPU; no rock/scree, flat block buildings, sparse low zooms, border relief tiles go through main thread, untested on real phone.
