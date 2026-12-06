# Live data API

How the engine tells where vehicles are, how sure it is, and what the app and the camera can ask it.
The other endpoints are listed in `../README.md`; the parameters of all of them are in
`engine/crates/server/src/api.rs`. The same calls are served over gRPC and gRPC-Web as `kante/proto/kante/v1/engine.proto`
describes them (the JSON endpoints go once nothing uses them).

Switzerland publishes no live GPS positions of vehicles. Every position here is placed from stop times:
measured ones where a vehicle has already been, the operators' forecasts for the rest, the timetable
where there is no live data. `liveInfo` says which, so a page never shows an estimate as a fact.

`GET /api/meta` lists in `features` which of the parts below this engine has (`match`, `due`, `stream`,
`extras`, `gtfs-rt`). A page checks it and falls back to what it did before when one is missing. `commit` names
the commit the engine was built from (null for a build that was not given `KANTE_COMMIT`), `release` the folder its
executable is in (for a deployed engine, the release; the same commit can be built into several).

## Where the data comes from

| Feed | Polled | What it adds |
|---|---|---|
| SIRI-ET (opentransportdata.swiss) | every 60 s | measured times at stops already served, forecasts, cancellations, platform changes, extra journeys |
| GTFS-RT TripUpdates | every 32 s | forecasts; fresher for trips it updated after SIRI-ET did |

The two are merged stop by stop, never trip against trip: SIRI-ET's measured times and platform changes
always stay; GTFS-RT only replaces SIRI-ET's *forecasts* for stops not yet reached, and only when it
updated that trip later than SIRI-ET did. Trips that only one feed knows come from that feed.

Measured on 21 Nov 2026 (`archive/livemap/measure/compare_feeds.py`, `forecast_compare.py`): the Swiss GTFS-RT
carries no update time per trip (0 of 12,642), so in practice it **only fills in trips SIRI-ET lacks**.
That is little but real: of 3,834 vehicles under way, 85.8 % have live data with both feeds against
84.9 % with SIRI-ET alone (33 trips, most of them SNCF trains near Geneva and Basel, 16 % → 39 %, and
Fribourg's TPF buses, 93 % → 100 %). Its forecasts are not better: on 891 arrivals measured later, both
feeds' forecasts were off by 42 s on average (median 30 s). It has no measured times, no platform names
and no names for the journeys it adds. GTFS-RT on its own matches 96 % of its journeys (all but the 506 it
adds); SIRI-ET 99 %.

### What is not taken from the feeds

The router boards and leaves by the live times, so a time that cannot be true would let a journey go back in
time (seen on 25 Nov 2026: a tram "leaving" Rentenanstalt at 21:17 and reaching Bürkliplatz at 20:48, and a
journey changing onto a tram that had left before the first one arrived). The matcher (`kante-rt`,
`Matcher::overlay`) therefore drops, per stop, as no data:

| Dropped | Why |
|---|---|
| a time more than 10 min before its own aimed time (the timetable's where the feed has none) | a vehicle logged onto a later run than the one it drives reports that run's times 15 to 60 min early (VBZ); real early running stays within about 5 min (measured on the national feed, nearly nothing between 10 and 15 min early) |
| a time that covers a hop planned to take a minute or more in under 10 s, or in negative time (several shorter hops in a row that add up to a minute count as one) | a frozen clock or forecast: sixteen stops of a VBZ bus "passed" at the same second, four ASm stations a second apart |
| more than 3 h late or 30 min early against the timetable | stale journeys and forecasts a day off |

Then every trip's times run forward, arrival and departure at each stop in turn: a guessed time (carried on
from an earlier report) is never later than the next time the feed reports, and no time is before the one
before it. Extra journeys (not in the timetable) keep the same order, and take their aimed time where the feed's
is far earlier. A trip the vehicle goes on as (the traveller stays seated) takes its lateness along: without live
data of its own it gets the delay the vehicle arrives with, less the time it was to stand there; with its own,
it does not leave before the vehicle arrives (by the timetable where the trip before has no live data; measured
times stay; not for a trip that skips its first stop, which the router does not ride on either). Last,
`/api/plan` leaves out any journey that would still go back in time — a ride reaching a stop before the one
before it, or a ride or walk starting before the ride before it has arrived (`keep_forward()`,
`server/src/plan.rs`; it logs when it does) — and the app does too. A change walk that ends after the next ride
has left is not time travel: the engine times it so on purpose, with a `missed-connection` alert.

`rt-inspect` reports how many times a feed document had dropped and how many trips would go back in time
(`with a time before the one before it`, 0 since; 151 trips in the document of 25 Nov 2026, 21:22, before).

Keys: `data/secrets/otd.json` as `{"siri-et": "…", "gtfs-rt": "…"}` (or `KANTE_OTD_KEY` /
`KANTE_OTD_GTFS_RT_KEY`). Either one may be missing; the engine then runs with the other or on the
timetable alone.

When a feed fails: after a passing error (network, server, a broken document) it is asked again within
two minutes, so the data is fresh again soon after the feed is back; a rejected key or a quota limit waits
longer (up to 15 minutes, or what the feed asks for). Its last data stays in use, marked `stale` after
5 minutes; after 30 minutes without an answer it is dropped and the engine runs on the timetable (and the
other feed) until the feed answers again. `/api/meta` then says so: `realtime.source` names only feeds whose
data is in use (null when none), `realtime.error` and the feed's `error` say it was dropped, and with no feed
in use `updatedAt` is null and `/api/departures` answers `realtime: false`.

## `liveInfo`: how sure a trip's times are

On `/api/trip`, `/api/vehicles`, `/api/due` and the stream.

```json
"liveInfo": {
  "state": "observed",
  "source": "siri-et",
  "observedSeq": 4,
  "observedKind": "dep",
  "updatedAt": 1795262000,
  "ageS": 74,
  "inaccurate": false,
  "congestion": false
}
```

| Field | Meaning |
|---|---|
| `state` | `observed`: a time was measured at a stop of this trip. `predicted`: forecasts only. `timetable`: no live data. `stale`: no feed that contributed to this trip has been fetched in the last 5 minutes (judged by the clock, also when `t` asks about another moment) |
| `source` | `siri-et`, `gtfs-rt` or `siri-et+gtfs-rt` (forecasts from GTFS-RT on top of SIRI-ET); absent for `timetable` |
| `observedSeq` / `observedKind` | the last stop with a measured time, and whether it was the arrival (`arr`) or the departure (`dep`) there. An arrival does not mean the vehicle has left |
| `updatedAt` / `ageS` | when the source last updated this trip, and how long ago |
| `inaccurate` / `congestion` | the operator flags the forecast as unreliable / the vehicle is in a traffic jam |

## `GET /api/trip?id=&date=`

As before, plus:

- `liveInfo` (above), `extra` (`true` for a journey that is not in the timetable, e.g. a replacement bus).
- `position`: where the vehicle is at `t` (default now):

```json
"position": { "state": "between", "seq": 4, "nextSeq": 5, "from": [7.43, 46.95], "to": [7.44, 46.95], "frac": 0.37,
              "basis": "observed-stop", "t": 1795262074, "dep": 1795262040, "arr": 1795262130 }
```

`state` is `before-start`, `at` (standing at stop `seq`), `between` (left `seq`, heading for `nextSeq`,
which is later than `seq + 1` when stops are skipped) or `ended`. `dep`/`arr` are the times the position is
timed by (leaving `seq`, reaching `nextSeq`; for `at`, arriving at and leaving `seq`): to move the vehicle on
between two requests, start from `frac` at `t` and go on at the pace of `dep`→`arr`.
After a measured departure, the time to the next stop comes from measured runs between the same stations.
On a weekday service it uses runs at the same scheduled local hour on other weekdays. On weekends and where the
hour has fewer than five samples it uses the all-day median. Where that too is missing it keeps the feed or timetable time.
After a measured bus or tram arrival the same rule uses the scheduled arrival hour for dwell, keeping a later forecast departure
where the vehicle is to wait. Old all-day profile files still work. `basis` is `observed-stop` (timed from the last
measured stop), `forecast` or `timetable`. `from` and `to` are the stops' boarding points (the changed one when
the platform changed).

Where the vehicle drives between them (see [The way vehicles take](#the-way-vehicles-take) below):

```json
"position": { …, "hopPath": "s~p}GsxgaA…", "point": [7.4321, 46.9502], "heading": 84 }
```

| Field | |
|---|---|
| `hopPath` | `between`: the way from `seq` to `nextSeq` on the rails and roads, as a [Google encoded polyline](https://developers.google.com/maps/documentation/utilities/polylinealgorithm) (precision 5), from where the vehicle stands at `seq` to where it stands at `nextSeq` (beside the boarding points, on the track or road). Absent where only the straight line is known |
| `hopStraight` | some of `hopPath` is a straight line: a stop is off the map |
| `point` | where the vehicle is at `t` on its track or road: `between`, as far along `hopPath` as `motion` takes it in `frac` of the hop's time; `at`, where it stands at `seq`. Absent where not known |
| `heading` | `between`: the direction it drives in at `point`, degrees from north |
| `motion` | `between`: `[accel, brake, cruise]` (m/s², m/s², m/s): it leaves `seq` at `dep` speeding up at `accel` to `cruise`, runs at it and brakes at `brake` into `nextSeq` at `arr`. Always given for a hop of some length and time (absent, an even pace, only for a kind of vehicle with no motion: lifts) |
| `hopLen` | with `motion`: the hop's length on its way, metres |

To move it on between two requests, go on at the pace of `dep`→`arr` as before (`frac` of the time), and place it as
`motion` has it: τ = `frac`·(`arr` − `dep`) seconds in, it has gone ½·accel·τ² while speeding up (τ < cruise/accel),
then on at `cruise`, and `hopLen` − ½·brake·(`arr` − `dep` − τ)² while braking.

### How close that puts it

Profiles learned on 6–18 Nov 2026 were tested on 19–20 Nov. Starting from each measured departure, compare
the predicted arrival at the next stop with its measured arrival. The table gives mean absolute error in seconds on the same hops.

| Mode | Test hops | Timetabled duration | Station pair, all day | Station pair, hourly |
|---|---:|---:|---:|---:|
| All (including other modes) | 4,523,234 | 33.5 | 11.4 | 11.0 |
| Bus | 3,788,651 | 33.6 | 11.4 | 10.9 |
| Tram | 444,789 | 24.6 | 10.9 | 10.8 |
| Rail | 280,102 | 46.2 | 12.6 | 12.2 |

The original 10.6 s result used the archive's stop numbers. The server looks up the **station**, which puts more
boarding points together. The largest remaining timing errors are on longer hops: on the 538,788 scheduled over two
minutes the all-day median was off by 20.6 s, the hourly one by 19.6 s. For dwell alone, the bus estimate fell from
9.8 to 9.0 s and tram from 8.3 to 8.0 s, before applying the wait for a later forecast departure. Five broader time
bands gave 9.6 s across all dwells against 9.4 s hourly. The two hourly files together take 9.7 MB gzipped.

With Saturday and Sunday (14–15 Nov) held out after training on 6–13 Nov, splitting the hours made arrivals
slightly worse (3,323,611 hops, 9.85 s all day, 9.89 s hourly). The Bern distance gap at 60 s also grew from
33.3 to 33.6 m. The engine therefore keeps the all-day profiles on weekends. Giving the all-day median the
weight of five extra hourly samples also left weekend tram and rail arrivals worse than all day alone
(9.52 to 9.61 s and 11.72 to 11.74 s). These windows cover ordinary November service.
[Archive and method](../../livemap/measure/IST-DATEN.md).

What that means along the track or road: take 66 directed station pairs with a shaped hop in the Bern area
(`/api/vehicles?bbox=7.39,46.92,7.48,46.98`, 29 Nov), and replay the held-out runs of the same mode between them.
Drive the hop once in its predicted time and once in its measured time, with the same length, acceleration and braking. Compare the two
distances from the start at the same instant, only while the measured run is still between stops.

| Seconds since measured departure | Runs still on the hop | All-day mean gap | Hourly mean gap |
|---:|---:|---:|---:|
| 15 | 22,915 | 11.5 m | 11.2 m |
| 60 | 15,713 | 44.8 m | 43.1 m |
| 120 | 2,794 | 113.4 m | 108.1 m |

These metres measure the contribution from timing. Each pair uses the sampled route's length and vehicle category.
The archive has no intermediate GPS fixes, platform stopping marks or signal waits to check either trajectory
against. The later rows also contain proportionally more long hops.
[Replay by age and mode](../tools/accuracy/position_error.py).

For stops further ahead, on 29 Nov six sets of live Bern-area trip answers were compared with later measured
arrivals. Take the first prediction within ten minutes of a call, only if a later answer names that very arrival as
measured and it happened after the prediction. On 102 such calls the feed's mean error was 22.3 s. Carrying the
last measured departure delay straight through gave 33.5 s, the timetable alone 70.3 s. When the last measured
departure was 60–179 s ago (99 calls), the feed and carried delay were off by 21.9 and 31.9 s. At 180 s or more
(3 calls) they were off by 36.3 and 84.7 s. On the 79 forecasts within 30 s of truth, carrying delay raised the error from 13.6
to 24.7 s. On the 23 further off, it rose from 52.2 to 63.5 s. That quality split can only be made afterwards. None of
these calls had the operator's congestion or inaccurate flag. In a separate comparison with a later measurement
of the very next arrival after a measured departure, only nine calls had a matching profile. All nine departures were over 90 s old at
the time of asking. On these the feed, all-day and hourly arrivals were off by 30.0, 37.0 and 37.1 s respectively.
This small Sunday sample leaves stale feeds, unobserved trips and vehicle standing positions uncalibrated.
[Matched calls](../tools/accuracy/bern-forecasts.csv).

To replay the timing benchmark from its reduced daily files:

```sh
python -I livemap/measure/ist_daten_hops.py --cached-only --days 15 --end 2026-11-20 --cache DIR --out OUT
python -I kante/tools/accuracy/position_error.py DIR OUT/profile_hop.csv.gz 2026-11-19 2026-11-20
python -I livemap/measure/ist_daten_hops.py --cached-only --calendar-holdout --days 10 --end 2026-11-15 --cache DIR --out WEEKEND
```

### Times a vehicle can keep

Published times are whole minutes, so a short hop is often given no time at all (leaving one stop and reaching the
next in the same minute), and a stop no time to stand. The times positions are worked out from (`dep`, `arr`, and the
`at`/`between` they decide; `crates/server/src/motion.rs`) are made something a vehicle does:

- every hop has at least the time to be driven no faster than its kind of vehicle runs (trams 70 km/h, buses 80,
  regional trains 160, long-distance 200, metros 80, rack railways 72, funiculars and cableways 43, boats 54), taken
  from its time standing at the stop it leaves (unless that is a wait of more than a minute: a timing point it leaves on
  time from) and by arriving later, up to a minute;
- it stands at every stop between its first and last for a moment at least (trams 15 s, buses 12, regional trains 25,
  long-distance 45, metros 20, rack railways 25, funiculars and cableways 20, boats 45), arriving earlier and leaving
  later, as far as the hops beside it can give that (staying no faster than it runs);
- a hop with far more time than it needs (a long wait written into it) is not crawled: the vehicle stands at the stop it
  leaves from until it can go at half its usual speed at least (trams 9 m/s usually, buses 9, regional trains 18,
  long-distance 30, metros 12, rack railways 7, funiculars and cableways 5, boats 7).

Measured times are never moved, and the times after a moved one keep their order. For a run on its pattern's own way
this is worked out over the whole run, so a hop's times are the same whichever moment is asked about; for an extra
journey or a changed platform, over the quarter of an hour around `t`.

Each hop then speeds up away from the stop and slows down into the next (`motion`): at the service rates where its time
allows them (trams 1.2 m/s² both ways: Siemens Combino Plus and Avenio, Bombardier Flexity datasheets, 1.2–1.3 m/s²
starting, 1.1–1.3 m/s² service braking; buses 1.0 / 1.1 m/s², passenger comfort; regional trains 0.9 / 0.8 m/s², Stadler
FLIRT 1.2–1.3, KISS 0.95–1.1 m/s² starting; long-distance trains 0.5 / 0.6 m/s²; metros 1.1 m/s²; rack railways,
funiculars and cableways 0.5 m/s²; boats 0.2 / 0.3 m/s²), else speeding up for the first quarter of its time and
braking for the last, as hard as that takes. Never at an even pace: a vehicle always leaves a stop from standing and
comes to a stand at the next.
`/api/due` keeps the times as the feeds and profiles give them.

Each call in `calls` has `live: true` where its times come from a feed (reported, or carried on from an
earlier report); elsewhere they are the timetable's, and a page should keep any forecast it has from
elsewhere. A trip that does not run on `date` is a 404.

Extra journeys have ids `extra:<journey ref>` and are only valid while the feed carries them (and only
with their own operating day as `date`).

## `GET /api/vehicles?bbox=w,s,e,n`

As before; every vehicle also has `liveInfo`, `extra`, `frac` and `basis`. `from`, `to`, `dep`, `arr`,
`nextSeq` and `frac` all come from the vehicle's `position`, so they always describe the same hop; so do
`hopPath`, `hopStraight`, `point` and `heading`. Of a long hop (an express train's 60 km) `hopPath` is only the part
within 1.5 km of the box, and `hopSpan: [start, end]` says which: the shares of the whole way's length it starts and
ends at. The vehicle is at `frac` of the whole way, so on the part at (`frac` − start) / (end − start) (with
`motion`, the share of the way it has gone, as above).

`behind` is the hop before: `{ hopPath, hopSpan }`, the way it came along into the stop it stands at (or has left,
`seq`), so a page draws all of a vehicle's length on its way, its tail too. `onward` is the hop after this one, so a page can drive the vehicle on through the stop it stands at (or is heading
for) until the next answer comes: `{ nextSeq, to, dep, arr, hopPath, hopSpan, hopStraight, motion, hopLen }`, the stop
after and its boarding point, when it leaves the stop and reaches that one, and its way. The app's map does: past
`arr` the vehicle stands at `nextSeq`, from `onward.dep` it drives the onward hop. A newer answer is glided to, not
jumped to (`src/live.ts`, `showVehicle`): at up to twice the vehicle's pace to catch up, slowing down to let it come;
only a gap of more than a minute of travel ahead is jumped. A vehicle shown never goes back along its way: an answer
that has it further back (a delay, or an answer worked out a moment before the last) is waited for where it is.
`tools/vehicle_replay.mts` replays this engine's answers as the page gets them (every 15 s, a little late, for a view
panned now and then) through the page's layout (`src/live-layout.ts`) at 60 frames a second and counts drawn vehicles
going backwards, sideways off their way, or leaping more than 3 m in a frame.

A vehicle is found in the box when the way of its hop passes through it, not only the straight line between its
stops (a train on a bend).
Cancelled trips are left out; extra journeys are included. The lists are computed a few at a time; a
request may wait briefly when many arrive at once.

Times outside about a year from now (`t`, `dep`, `arr`) are refused with 400.

## The way vehicles take

The Swiss timetable has no `shapes.txt`. `kante build` lays every pattern of the timetable onto the rails, tram
tracks, roads buses may use, ferry lines and aerialways of OpenStreetMap (`crates/shapes`, `data/built/shapes.bin`).
`/api/trip` and the ride legs of `/api/plan` give the result for the whole trip or leg:

| Field | |
|---|---|
| `path` | the way, `[lon, lat]` points, from where the vehicle stands at the first call to where it stands at the last (`geometry` stays the straight line through the boarding points) |
| `pathAt` | per call: its vertex in `path` (a stop the line passes twice is still the right pass) |
| `straightHops` | the hops, by the index of the call they start at, where `path` is a straight line |

How it is found: all the stops of a pattern are laid onto the network at once (a hidden Markov model over a few
candidate places per stop: each way of the mode within a radius, in each direction it can be driven, plus the stop
itself for when none fits; Viterbi with one multi-source Dijkstra per hop). So one stop that happens to be nearer
another track or another street does not move the line there when the stops around it say otherwise, and the line
never switches track or road for a single stop. The search runs on directed edges: a vehicle never turns back on
the way it came, a train never takes a switch from one branch into the other (a turn sharper than 100° at a
junction), and turning back at a stop costs five to ten minutes (trains do so in stub stations). The OSM route
relation of the pattern's own line (same kind and `ref`, its ways passing the most stops in order, which tells the
two directions apart) makes its ways cheaper, so the line follows the route as mapped; the platform number on a
track (`railway:track_ref`) tells which of a station's tracks a train stands on.

Measured on the national timetable fetched 21 Nov 2026 (`kante build --only shapes` on 25 Nov: about 150 s on 8 threads, 0.85 GB at most: it keeps only the stops and patterns of the timetable; the engine then needs about 80 MB more): all 108,100 patterns that are not
lifts laid out; 70 % of them along their own route relation. Of 1.2 million hops, 85 % are on the network; of the
182,347 straight ones, 179,347 have a stop with no way of its mode near it (abroad: the map is Switzerland's) and
3,000 (0.3 % of all hops) do not (mostly lines crossing the border and back, such as Bülach–Schaffhausen through
Germany). A boarding point is 1.8 m from where its vehicle stands (median; 95 % within 12.4 m). `shapes.bin` is
47 MB. What came out can be looked at with `cargo run --release -p kante-shapes --example shape_stats -- data` and
`--example shape_debug -- data tram 'pattern:14:Cornavin>Lyon'`.

A run that keeps to its boarding points takes its pattern's way; where a platform changed, or for an extra journey,
each hop is taken from a pattern that makes the same one (between the same two boarding points); failing that, the
pattern's own (for a changed platform: the right line, a track off) or the straight line.

## `GET /api/match` — find the engine's trip for a ride planned elsewhere

For pages that plan with transport.opendata.ch and want this engine's live data for the ride.

| Parameter | |
|---|---|
| `from` | boarding station: UIC number (`8507000`) or engine station id (`st:…`) |
| `dep` | scheduled departure there, unix seconds |
| `to`, `arr` | alighting station and scheduled arrival (optional, but they make the answer much safer) |
| `line` | line as shown (`S1`, `10`, `IC 8`, `S 1`); optional |
| `number` | train or course number (`21234`); optional |

```json
{ "match": { "tripId": "…", "serviceDate": "2026-11-21", "fromSeq": 3, "toSeq": 9 }, "candidates": 1, "reason": "unique" }
```

`reason` is `unique`, `ambiguous` (several trips fit: `match` is null, never a guess) or `none`.

When the ride stays seated into another trip, `toSeq` is absent and `then` lists the trips it rides on in
order, the last one with `toSeq`: `"then": [{ "tripId": "…", "serviceDate": "…", "toSeq": 7 }]`. Such a
trip is one the timetable links to this one, or — for a train that divides, which the timetable does not
link (RhB RE13/RE24 at Klosters) — the one trip that leaves the same platform within ten minutes of this
one's arrival towards one of the parts the arriving train names in its destination ("St. Moritz | Davos
Platz"), and reaches the ride's destination at the ride's arrival time. Only for trains, only when `arr` is
given, and when not exactly one trip fits, nothing is assumed.

Tested on 106 rides between 21 pairs of places planned with transport.opendata.ch (21 Nov 2026), including
the RhB trains that divide: 106 unique, none ambiguous, none missing. Example: RE24 1053 Landquart → Scuol-Tarasp
is `then` RE4 1253 from Klosters Platz platform 3; RE13 1055 → Zernez is `then` RE3 1355.

## `GET /api/departures`

As before; `station` may also be a UIC number. Extra journeys leaving in the same window are included.

## `GET /api/due` — what is about to stop here (for the camera)

Every trip due at a boarding point in a time window, with what a vehicle's display would show and where
the vehicle comes from. Meant for matching a bus seen by a camera against the services that can actually
be there.

| Parameter | |
|---|---|
| `quay`, or `station`, or `lat`+`lon` (+`radius`, metres, ≤ 400, default 150) | where |
| `t` | default now |
| `before`, `after` | seconds before/after `t` to include (defaults 120 and 900) |
| `limit` | default 30 |
| `to` | the rider's stop, as `station`: each entry then has `servesTo` |

`quay` is the engine's quay id or the **ATLAS SLOID** of the boarding edge (what a journey from `/api/plan`
gives as `quay.sloid`, and what the app's stop data knows). The two are the same string for nearly every
boarding point; a platform whose sectors the timetable splits has extra quays for its parts
(`ch:1:sloid:7000_gen:ch:1:sloid:7000:3:5_pf:5A-C` for Bern platform 5), and its SLOID covers all of them.
`/api/departures?quay=` takes the same. Example: `GET /api/due?quay=ch:1:sloid:7000:3:5` — Bern, platform 5;
`GET /api/due?quay=ch:1:sloid:76646:0:13` — Bern, Bahnhof, bay E.

```json
{ "t": 1795262074, "complete": true, "truncated": false, "due": [ {
  "tripId": "…", "serviceDate": "2026-11-21", "seq": 5,
  "line": { "name": "10", "category": "T", "mode": "tram", "operator": "BERNMOBIL" },
  "headsign": "Ostermundigen, Rüti", "number": null,
  "vias": ["Zytglogge", "Kursaal", "Brunnadernstrasse"],
  "quayId": "…", "quayLabel": "C", "plannedLabel": null,
  "arr": 1795262100, "dep": 1795262130, "delayS": 60, "cancelled": false,
  "approachBearing": 92, "departBearing": 110,
  "state": "approaching", "etaS": 26,
  "liveInfo": { … }, "extra": false,
  "profiled": true, "pickup": true, "servesTo": true, "prevStop": [7.4391, 46.9484], "nextStop": [7.4474, 46.9479]
} ] }
```

`complete`: nothing is missing from the list. It is false when more trips were due than `limit` (`truncated`)
or when a live feed the engine reads has not answered for 5 minutes (a replacement bus or a changed platform could
be missing). The AR camera never calls a vehicle "yours" on an incomplete board.

`profiled`: after a measured stop, `arr`/`dep` (and `etaS`, `state`) come from the learned hop and dwell
profiles, as `position` does on `/api/trip`, not from the forecast; the window applies to those final times.
`aimedArr`/`aimedDep`: as timetabled; `forecastArr`/`forecastDep` (only where `profiled`): the forecast's own
times before the profiles, so the two can be compared later (`livemap/measure/due_archive.py`, `due_compare.py`).
`pickup`: riders may board here (false where the timetable allows only setting down, or the stop is skipped
today). `servesTo` (with `to=`): whether the run calls at that station after this stop, not skipped today, and
lets riders off there; an express and a local with the same display differ here. `complete` is about runs that
can be boarded here and those that only set down here and are under way within 4 km at some moment of the window
(looked at every two minutes). `prevStop`/`nextStop`: the boarding points of the stops before and after, where it comes from and goes to.

`state`: `approaching` (not yet there), `at-stop` (between live arrival and departure), `departed`.

Included: departures from the asked boarding points, counting the platform in use (a train moved from 4 to
5 shows at 5, not at 4); vehicles already under way that only set down here (e.g. at the end of their run;
`dep` is null); extra journeys. Vehicles that only set down here are found among those under way within 4 km at some moment of the window (looked at every two minutes); one that never is, is missing.
`delayS` is only given where the time is live.
`approachBearing` is the direction the vehicle drives in when it arrives (from the stop before);
`departBearing` when it leaves (to the next stop). Either is null where there is no such stop.

## `GET /api/identify` — which trip is the vehicle a camera sees?

For a camera (or a person) that sees a bus, tram or train and could read some of its display. The answer is
chosen among the vehicles that can actually be there at that moment — those due at the boarding points
around (as `/api/due`) and those under way nearby (as `/api/vehicles`) — so a reading only has to tell them
apart, not find the trip in the whole country.

| Parameter | |
|---|---|
| `lat`, `lon` | where the camera is |
| `t` | when it saw the vehicle, default now |
| `line` | the line number as read (`10`, `S1`, `S 1`, `IC 8`, `EV`); optional |
| `headsign` | the destination text as read (any part of it, may contain misread letters); optional |
| `bearing` | the direction the vehicle drives in, degrees from north; optional |
| `radius` | how far away the vehicle can be, metres (20–400, default 120): boarding points within it, and vehicles between stops whose estimated position is within it |
| `quay` | only vehicles due at this boarding point (engine quay id or ATLAS SLOID); then no vehicle between stops is considered; optional |

```json
GET /api/identify?lat=46.94886&lon=7.43979&line=10&headsign=Ostermundigen%20R%C3%BCti&bearing=95
{ "t": 1795262074, "result": "match", "confidence": 0.93,
  "candidates": [ { "tripId": "…", "serviceDate": "2026-11-21", "score": 0.93,
    "line": { "name": "10", "category": "T", "mode": "tram", "operator": "BERNMOBIL" },
    "headsign": "Ostermundigen, Rüti", "seq": 5, "quayId": "ch:1:sloid:76646:0:13",
    "downstream": [ { "seq": 5, "station": "Bern, Bahnhof", "quayId": "…", "arr": 1795262040 },
                    { "seq": 6, "station": "Bern, Zytglogge", "quayId": "…", "arr": 1795262160 } ],
    "evidence": { "line": "exact", "text": 1.0, "distanceM": 18, "timeOffS": 0, "bearingDiff": 7 },
    "liveInfo": { … } } ] }
```

`result` is `match` (the first candidate, clearly ahead of every other), `ambiguous` (several fit about as
well — the candidates are listed, best first; read more of the display, or add the direction) or `none`.
`confidence` is the winner's score: a ranking (0–1), not a probability.

How a candidate is scored: the line read (`exact`, `confusable` — O/0, I/1, S/5, B/8, Z/2, G/6 —, or
`unseen`), how well the destination text fits its destination or one of its next stops (accents and
digit-for-letter readings folded), how close it is in place and time, and how well its direction of travel
fits `bearing`. Ruled out: another line read, or driving the other way (more than 120° off). A destination
that was read and does not fit is never a match. Each candidate carries `downstream` (its next stops with
boarding points), so a page can bind the vehicle to the trip and check it serves where the traveller goes.

Tested by a simulated camera at 186 real situations in 12 cities (a vehicle due at a boarding point, read at
its arrival time a few metres away, timetable data, 21 Nov 2026):

| What was read | correct match | ambiguous (right trip listed) | wrong match |
|---|---|---|---|
| line + destination | 98 % | 2 % | 0 |
| line + destination with a misread letter | 99 % | 1 % | 0 |
| line + destination + direction | 99 % | 1 % | 0 |
| line + direction | 96 % | 4 % | 0 |
| destination only | 85 % | 15 % | 0 |
| line only | 60 % | 40 % (same line both ways) | 0 |

The script: `archive/livemap/measure/identify_sim.py` (`python3 -I identify_sim.py [engine]`).

## `GET /api/stream?bbox=w,s,e,n` — vehicles as server-sent events

`event: vehicles` with the same body as `/api/vehicles`, sent at once, whenever the live data changes, and
at least every 15 s. At most 200 streams are open at once; beyond that the answer is 503 and a page should
poll `/api/vehicles` instead. Streams end when the engine shuts down. A `: ping` comment every 15 s keeps proxies from closing the connection. Reconnect
when it closes (the browser's `EventSource` does this by itself); each event is complete, so nothing
needs to be pieced together.
