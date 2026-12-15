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

What is known to be missing or wrong in the three-country planner ([regions.md](regions.md)), by topic. Figures are
from the feeds and builds of 14 December 2026. Switzerland alone is not affected unless an entry says so.

### Timetable and join ([kante/docs/JOIN.md](../kante/docs/JOIN.md))

- **Buses shown twice.** 1,072 bus pairs of the Swiss feed and DELFI, 820 of the Swiss feed and Vorarlberg's set,
  and 76 on-demand pairs (Krauchenwies) are left as they are. About half are two real buses (their own calls more
  than 1 km apart); 795 lie 300 m to 1 km apart and need a finer rule than distance; 110 would need a cut at a call
  the two do not share, and a Swiss trip is never cut.
- **Trains left as they are**: 212 pairs DELFI / Austria's railways (night trains cut outside the three countries),
  31 Swiss feed / DELFI, 3 Swiss feed / Austria. A night train two operators publish can show twice on a board.
- **Austrian platforms**: the railways' set names a track at about a third of its calls, none at Salzburg Hbf,
  Innsbruck Hbf, Wels, Wörgl, Kufstein, Villach, Klagenfurt or Bregenz; no other set has them. Many German calls at
  station-level ids show no platform either (Hamburg Hbf, Köln Hbf, Frankfurt (Main) Hbf).
- **Station numbers (UIC/EVA) for ticket links** exist only where a station met the Swiss feed's: 263 of 7,483
  German stations with trains, 15 of 1,806 Austrian. Not yet read: the Austrian register's `extids_obb`,
  OpenStreetMap's `uic_ref`, DB's station data. Without them a German journey links bahn.de's empty search.
- **Line 49B**: the Eastern Region's set lacks 1,742 of Wiener Linien's trips, line 49B among them. (Vienna's line
  colours come from Wiener Linien's own file: [regions.md](regions.md), "Austria".)
- **A guaranteed connection that a more specific row overrules stays guaranteed**: DELFI has 22 stop-to-stop type 1
  rows that 64 type 2 rows for certain line pairs speak against (kante/docs/JOIN.md, "Guaranteed connections"); the
  router keeps the guarantee for those pairs too, and a type 2 row for a line pair is not imported at all.
- **`tools/build_holiday_grid.py`** still takes ÖBB's own file, which is no longer fetched, and Wiener Linien's
  timetable; the grid of December 2026 was made from them. It should read the national sets.
- **Rides inside a region, left open**: ten patterns (54 trips) are pieces with two calls inside Switzerland,
  stretches of Swiss trains and buses the Swiss feed does not have itself on those days. And a vehicle that leaves
  the region and comes back (438 trips, none a coach) can be left abroad and caught again there, as two rides; the
  router could refuse to board the vehicle a traveller has just left.
- **Liechtenstein in the search** is a hand-drawn outline to 100 m (`search/src/country.rs`); the region's own
  ground (`kante_core::region::Territory`, to a metre) could replace it.

### Live data

- **A cancelled stretch of an alias does not end the ride.** When a losing feed cancels its trip that stands for a
  stretch of a kept trip (DELFI cancels its B–C train; the Swiss feed's A–B–C–D train stands for it from B to C),
  the matcher marks B and C skipped on the kept trip, and the router rides past skipped calls: A–D stays on offer.
  It needs "this hop does not run" as live data, read by every scan that rides a trip.
- **Calls left out as impossible** (855 DELFI calls in 811 trips) cannot be matched by live data that numbers
  calls; a table of them would let them be.
- **The carried platform** (another feed's platform shown at a call) has no source field in the API, and the live
  board (`Due`) still shows the trip's own stop.

### Routing

- **A pattern's earliest vehicle stands for later ones with other continuations**: the scan boards the earliest
  vehicle of a pattern and drops later ones, though a later one may go on seated as another trip where the earlier
  does not. `main` has it too; test `a_later_vehicle_goes_on_where_the_earlier_does_not` (`raptor/src/tests.rs`,
  ignored).
- **Landmark distances saturate**: `LmRow` stores 1-second `u16` distances (at most 18.2 h); Switzerland's first
  landmark already reaches 65,280 s and three of eight are one-way terminal stops. Four-second units and landmarks
  from the main strongly connected component would hold across all three countries.
- **Long journeys across the network** (Zürich HB → Wien Hauptbahnhof, a four-hour range) take 530–685 ms on one
  thread; lower-bound pruning on the three-country network is to be checked.
- **`raptorindex.bin`'s build** holds the whole index in memory (5.2 GB heap for three countries); streaming it in
  chunks would bring that to about 560 MB.

### Search ([kante/docs/SEARCH.md](../kante/docs/SEARCH.md))

- The national places build peaks at 8.3 GB of heap (11.6 GiB resident).
- 33 of 1,585 busy German station names rank second or third, mostly where several timetable stations share a name
  (Erfurt Hbf and "Erfurt, Hauptbahnhof").
- The search crate has its own country list (`Country`, `STATION_CODES` in `search/src/country.rs`, and the match in
  `region_indexes`): a fourth region needs a change there and a new index format. It should read the region table.
- 53,681 German address points have no town or postcode after map matching. Bavaria, Lower Saxony and Thuringia
  have OpenStreetMap's addresses only.
- Swiss warm latency on the combined index was about 8 % slower at p50 and p95 in the first paired run; to recheck.

### Terrain and addresses

- The kept heights for Germany and Austria are 2.4 GB of 4-byte floats (`raw/de/dem/terrain.bin`,
  `raw/at/dem/terrain.bin`). All are multiples of 0.5 m, so 16-bit half metres would be lossless at 1.5 GB, with a
  format change.
- A three-country build without the Swiss terrain URL misses about half of Switzerland's pixels, just under the rule
  that drops the model: name the Swiss URL in three-country builds (`fetch-data.sh --elevation`).
- Swiss-map slopes made from the wider store of a three-country build differ in their bytes from those made from
  Switzerland's own store; not explained.
- Thuringia's house coordinates are not read (bot challenge on its portal).

### Walking, links and shapes

- **`LatLon::xy()` is still used** by `link/src/doors.rs` (the plan grid, `through_building`, the 2 m merge and 15 m
  distance) and `osm/src/build.rs` (the lift overlap), and by two QA tools, which are 17–19 % off east–west in north
  Germany. Moving them changes Swiss caches, so it waits for a Swiss check.
- **Shapes' detours**: 41 hops of the three-country network are longer than five times the straight line plus 6 km
  (loops of up to 56 km in Cologne, Düsseldorf, Munich, Göttingen, Halle), because the matcher caps time, not
  metres. A length cap in `matcher.rs` `hop()` is ready once checked on Switzerland, which has none such.
- **Build memory**: `shapes-net` reads every PBF block three times and holds the grid's chunks and entries together
  (13 min, 7.2 GB heap); `shapes` keeps about 120 MB of scratch per thread (6.5 GB heap); `links` holds the map
  extract on the heap (about 880 MB). Each could be roughly halved.

### Serving and deploying

- **Serving size**: the three-country set is 18 GB; the Swiss set grew from 2.7 to 3.5 GB with the new indexes.
  `doors.bin` is the one cache read onto the heap at start (67 MB).
- **Swiss `Plan` latency** rose by up to 19 % in the work's middle runs; `raptorindex-v10` aimed to undo most of it
  and is to be measured again on Switzerland.
- **Small hosts**: with eight `Plan` requests at once, 1 GB of memory leaves too little page cache (p95 of 16 s);
  1.5 GB is fine. Fewer plan slots (`KANTE_PLAN_SLOTS`) on such hosts.
- **The cold build** (74 min) runs close to its 12 GB cap in `osm`, `doors`, `walkindex` and `search-places`.
- **`deploy/` serves Switzerland only**: it does not fetch or build other regions (`KANTE_REGIONS`), has no memory
  caps or longer start timeouts for a three-country build, and does not hard-link unchanged map caches between
  releases.
- Seen on the three-country engine and not looked into since: four Swiss requests whose boarding point's side of
  the street flips when the walk graph is built with Germany and Austria (`GetTrip/0091`, `Plan/0025`, `0176`,
  `0311` of `same-requests.jsonl`), and `Vehicles` lists in another order once German and Austrian trips are near.

### The app

- **Platform tiles**: German and Austrian boarding points have no bearing (only ATLAS gives one); a rule from the
  links' side of the street is proposed, not built. Swiss stations stay on the Swiss file until the tiles have the
  bearings guessed from the road and the sector signs (`Timetable::sector_points` has them; no `PlatformEdge` field
  yet). The tiles have no platform outlines. At a border crossing, a view that shows a Swiss stop and a station
  abroad whose tile has not loaded shows the Swiss stop's dots only, until the station is tapped.
- **Metro is drawn as tram**: `kindOfMode` (`src/vehicle-kind.ts`) has one kind for both, so a station only
  underground lines call at (Vienna's U-Bahn) is headed "Stop" with a tram icon. It needs a kind, icon and words of
  its own.
- **The map beyond the border** ([map-terrain.md](map-terrain.md), "Beyond the border"):
  - the satellite view lacks three icons beyond the border (`circle_dark_grey_12`, `dot_dark_grey_6`,
    `vinyard_green` are in the plain style's icon sheet only; MapLibre says so in the console);
  - where swisstopo has no photos (Berlin) the satellite view is the plain map, with nothing telling the user why;
  - `GL_INVALID_VALUE: glTexSubImage2D… Offset overflows texture dimensions` in the console when switching between
    map and satellite (seen in Bern with Switzerland alone too); cause not looked for;
  - the first time a visit comes near the border, one frame of the move takes 215–240 ms (at four times CPU
    slowdown) while the outside layers are made;
  - beyond the border there is no rock and scree drawing, buildings are blocks without roof shapes or station
    models, and low zooms are sparse;
  - swisstopo's relief tiles on the border still go through the page's thread;
  - not timed on a real phone, nor since the merge of the map bar.
