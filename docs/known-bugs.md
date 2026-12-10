# Known bugs (test round of 10 Dec 2026)

Found while testing branch `t3/engine-footprint` (the engine memory and disk cut, `kante/docs/FOOTPRINT.md`) against
main. None of them is fixed yet.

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

| # | Severity | Bug |
|---|---|---|
| R1 | minor (docs) | `FOOTPRINT.md` says the engine "answers everything down to 1 GB". That holds only for one request at a time. With 8 at once under `MemoryMax=1000M`, the branch was OOM-killed 13 s into the Plan requests. At 1.5 GB it answered both passes with no OOM and no differences. This is still far below main, which dies at 3 GB even with no requests. |

## Pre-existing bugs, major

| # | Where | Bug | Steps |
|---|---|---|---|
| M1 | app | **The journey list and the journey details disagree on the leave time, the walk and the duration.** The list uses the engine's walk. The details replace it with the walk through the station's 3D model or the street router (`src/app/routing.ts` `stationWalk()`), and the list is never updated. The gap is worst with step-free or slow walking: a 5 min walk with "Leave in 1 min" in the list is a 10 min lift route in the details, which says "Left 3 min ago". The traveller is told they can still catch a train they have already missed. | Onboarding: Slow and "can't take stairs". Then plan Zürich HB → Zürich Stadelhofen. More cases: Zürich HB → Bern (list 12:27, 1 h; details 12:29, 59 min); Zürich HB → Zürich Flughafen with wheelchair and slow walking (list 17:01; details start 16:57, before the requested time). |
| M2 | app | **"Less outside" counts nearly every minute as outside on a journey opened from a link.** The header says "247 min outside" instead of 5. A change in a waiting room says "No roof known at the stop". The list's figures change and its order can too, until you search again. Likely cause: the stop-shelter data is not loaded yet when the linked journey is worked out, and `outside()` in `src/outside.ts` keeps that first answer. | Turn on "Less outside". Plan Zürich HB → Lugano at 23:40, then open the page's `#r=` link in a new tab. |
| M3 | app | **The German, French and Italian texts are bad machine translations.** German: "Arrive by" → "Kommen Sie vorbei", "Leave now" → "Geh jetzt", "1 change" → "1 ändern", "Bay G" → "Bucht G", "Maximum walk" → "maximale Wanderung"; search result types stay English. French: "620 mois" for 620 m, "© OuvrirStreetMap", "Sans étape" for step-free. Italian: "Vattene adesso" ("get lost now") for "Leave now", "1 cambia" next to "1 modifica". | Settings › Language, then plan any journey. |

## Pre-existing bugs, moderate

| # | Where | Bug | Steps |
|---|---|---|---|
| P1 | app | A recent place picked in the destination search fills **Start**, and the destination stays empty. After the planner is closed, the recent list opens by itself, shows "No results" and won't close with Escape or a map tap. The list seems to keep the field it was last opened for (`src/app/search-history-ui.ts` renders with `searchState.field`). | Search once. Close the planner, tap "Search places", then pick a recent place. |
| P2 | app | A false "Connections could not be loaded. Check your internet connection." No request had failed, and a place card opened instead of journeys. | Move the map away from Bern (e.g. search in Zürich). Set the start to Matte and the destination to "Bundesplatz – Square · Bern", set a time, then Search. |
| P3 | app/data | Past the timetable's last day there is only "No public transport connection found". The app doesn't say the timetable ends, and the date picker has no limit. "Later" on the last evening does nothing. | Plan anything for Sun 13 Dec with the local data, whose feed ends on 12 Dec. |
| P4 | app/service | The coach order's "published … (from HH:MM)" time is wrong: "from 16:08" for a 13:08 train, "from 16:32" for a 15:32 one. It should be 3 h *before* the train starts. The time is transport.opendata.ch's `availableFrom`, shown by `src/app/boarding-strip.ts`. The cause, in the service's value or in its time zone, is not confirmed. "Try again" kept the message for minutes after the coach order was out. | Chur → Arosa R 16 at 13:08, or a Zürich HB EC more than 3 h ahead. Open the coach order. |

## Pre-existing, minor or not a code bug

- **No Basel → Freiburg ICE.** The Swiss GTFS feed (`gtfs.zip` of 21 Nov) has only 7 ICE trips at Freiburg(Breisgau)
  Hbf all year. The engine plans RE 7 (about 1 h 13 min) where the ICE takes about 40 min. This is a gap in the feed,
  not in the engine.
- **No stop within walking distance.** Five very remote addresses get "no public transport stop within walking
  distance": Tor 2 Muotathal, Hornegg 216 Eriz, Oberberga 54 Untervaz, and Glütsch 977a Kiental (twice).
- **Changes with 0 s to spare.** Slow or step-free journeys are offered with "0 s to spare" changes, even to another
  stand (Bern Zytglogge, tram 9 → 10).
- **Shared links change the walk.** A shared link rounds coordinates to 5 decimals, so the walk is replanned slightly
  differently ("↑ 50 m" becomes "↑ 55 m", a different first direction).
- **The sender's distance on a shared journey.** It shows the distance from the sender's map centre ("113.6 km").
- **Wrong location hint.** "Allow it in Settings › Safari › Location" appears on every browser. On a phone it sits
  under the top bar.
- **Wrong level on a bus stop.** Zürich, Bahnhofplatz/HB (bus) is labelled "Level −4".
- **Search oddities.**
  - "Lörrach" ranks Lörrach-Stetten above Lörrach Hbf.
  - Duplicate suggestions appear ("Engelberg Village" twice).
  - A pharmacy's distance is measured from the map centre, not from the start.
  - Opening hours show raw ("Sa,PH -1 day 07:30-17:00").
- **Walking speeds.** Onboarding offers five speeds; Settings offers three.
- **Repeated text in the follow banner.** "…at Saas-Fee, Busterminal at 15:20; at Saas-Fee, Busterminal 15:20".
- **Departures popup.** It stayed open showing buses that had already left.
- **Not confirmed.** A live departure board seemed to list "12:10 +4′" before 12:13. The engine and `toBoard()` both
  sort by live time, and there was no live data locally to reproduce it.
