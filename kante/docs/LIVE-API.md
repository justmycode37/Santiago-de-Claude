# Live data API

How the engine tells where vehicles are, how sure it is, and what the app and the camera can ask it.

The engine's API is protobuf: `../proto/kante/v1/engine.proto` is the contract (every call, request and answer, and
the conventions for times, ids and errors), served over gRPC and gRPC-Web (`https://<engine>/kante.v1.Engine/<Call>`)
on the same address as the app's files. `../proto/README.md` says how to generate code from it and how to try a call
by hand (`buf curl`). This page explains what the live parts of the answers mean; field names are the proto's
(`live_info`, `next_seq`), which the generated code turns into `liveInfo`, `nextSeq` in TypeScript. Enum values are
written here without their prefix (`OBSERVED` for `LIVE_STATE_OBSERVED`). Errors are gRPC statuses, as the proto's
header lists them. A position (`Coord`) is `lat_e7`/`lon_e7`, degrees × 10⁷; a path is a Google encoded polyline, at
precision 7 but for `way.path` (precision 5).

Switzerland publishes no live GPS positions of vehicles. Every position here is placed from stop times:
measured ones where a vehicle has already been, the operators' forecasts for the rest, the timetable
where there is no live data. `live_info` says which, so a page never shows an estimate as a fact.

`GetMeta` lists in `features` which of the parts below this engine has (`match`, `due`, `stream`,
`extras`, `gtfs-rt`, `push`). A page checks it and falls back to what it did before when one is missing. `commit` names
the commit the engine was built from (absent for a build that was not given `KANTE_COMMIT`), `release` the folder its
executable is in (for a deployed engine, the release; the same commit can be built into several).

## Where the data comes from

| Feed | Polled | What it adds |
|---|---|---|
| SIRI-ET (opentransportdata.swiss) | every 60 s | measured times at stops already served, forecasts, cancellations, platform changes, extra journeys |
| GTFS-RT TripUpdates | every 32 s | forecasts; fresher for trips it updated after SIRI-ET did |
| SIRI-SX (opentransportdata.swiss) | every 2 min | the operators' service alerts: works, strikes, closures ([`Situations`](#situations--the-operators-service-alerts)) |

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
`Plan` leaves out any journey that would still go back in time — a ride reaching a stop before the one
before it, or a ride or walk starting before the ride before it has arrived (`keep_forward()`,
`server/src/plan.rs`; it logs when it does) — and the app does too. A change walk that ends after the next ride
has left is not time travel: the engine times it so on purpose, with a `missed-connection` alert.

`rt-inspect` reports how many times a feed document had dropped and how many trips would go back in time
(`with a time before the one before it`, 0 since; 151 trips in the document of 25 Nov 2026, 21:22, before).

Keys: `data/secrets/otd.json` as `{"siri-et": "…", "gtfs-rt": "…", "siri-sx": "…"}` (or `KANTE_OTD_KEY` /
`KANTE_OTD_GTFS_RT_KEY` / `KANTE_OTD_SX_KEY`). Either of the first two may be missing; the engine then runs with the
other or on the timetable alone. Without `"siri-sx"` the SIRI-ET key is tried for the alerts. `KANTE_RT_SX_FILE`
loads a saved SIRI-SX document instead of the feed (offline, tests).

When a feed fails: after a passing error (network, server, a broken document) it is asked again within
two minutes, so the data is fresh again soon after the feed is back; a rejected key or a quota limit waits
longer (up to 15 minutes, or what the feed asks for). Its last data stays in use, marked `stale` after
5 minutes; after 30 minutes without an answer it is dropped and the engine runs on the timetable (and the
other feed) until the feed answers again. `GetMeta` then says so: `realtime.source` names only feeds whose
data is in use (UNSPECIFIED when none), `realtime.error` and the feed's `error` say it was dropped, and with no feed
in use `realtime.updated_at` is absent and `Departures` answers `realtime: false`.

## `LiveInfo`: how sure a trip's times are

On `GetTrip`, `Vehicles`, `Due`, `Identify` and `StreamVehicles`.

```text
live_info {
  state: LIVE_STATE_OBSERVED
  source: LIVE_SOURCE_SIRI_ET
  observed_seq: 4
  observed_kind: OBSERVED_KIND_DEP
  updated_at: 1795262000
  age_s: 74
}
```

| Field | Meaning |
|---|---|
| `state` | `OBSERVED`: a time was measured at a stop of this trip. `PREDICTED`: forecasts only. `TIMETABLE`: no live data. `STALE`: no feed that contributed to this trip has been fetched in the last 5 minutes (judged by the clock, also when `t` asks about another moment) |
| `source` | `SIRI_ET`, `GTFS_RT` or `SIRI_ET_AND_GTFS_RT` (forecasts from GTFS-RT on top of SIRI-ET); UNSPECIFIED for `TIMETABLE` |
| `observed_seq` / `observed_kind` | the last stop with a measured time, and whether it was the arrival (`ARR`), the departure (`DEP`) or both there. An arrival does not mean the vehicle has left |
| `updated_at` / `age_s` | when the source last updated this trip, and how long ago |
| `inaccurate` / `congestion` | the operator flags the forecast as unreliable / the vehicle is in a traffic jam |

## `GetTrip` (`id`, `date`, `t`)

A trip's calls and its way, plus:

- `live_info` (above), `extra` (true for a journey that is not in the timetable, e.g. a replacement bus).
- `position`: where the vehicle is at `t` (default now):

```text
position { state: POSITION_STATE_BETWEEN  seq: 4  next_seq: 5  from { lon_e7: 74300000 lat_e7: 469500000 }  to { lon_e7: 74400000 lat_e7: 469500000 }
           frac: 0.37  basis: BASIS_OBSERVED_STOP  t: 1795262074  dep: 1795262040  arr: 1795262130 }
```

`state` is `BEFORE_START`, `AT` (standing at stop `seq`), `BETWEEN` (left `seq`, heading for `next_seq`,
which is later than `seq + 1` when stops are skipped) or `ENDED`. `dep`/`arr` are the times the position is
timed by (leaving `seq`, reaching `next_seq`; for `AT`, arriving at and leaving `seq`): to move the vehicle on
between two requests, start from `frac` at `t` and go on at the pace of `dep`→`arr`.
After a measured departure, the time to the next stop comes from measured runs between the same stations.
On a weekday service it uses runs at the same scheduled local hour on other weekdays. On weekends and where the
hour has fewer than five samples it uses the all-day median. Where that too is missing it keeps the feed or timetable time.
After a measured bus or tram arrival the same rule uses the scheduled arrival hour for dwell, keeping a later forecast departure
where the vehicle is to wait. Old all-day profile files still work. `basis` is `OBSERVED_STOP` (timed from the last
measured stop), `FORECAST` or `TIMETABLE`. `from` and `to` are the stops' boarding points (the changed one when
the platform changed).

Where the vehicle drives between them (see [The way vehicles take](#the-way-vehicles-take) below):

```text
position { …  way { path: "s~p}GsxgaA…"  motion { accel: 1.2 brake: 1.2 cruise: 11.5 len_m: 412 } }
           point { lon_e7: 74321000 lat_e7: 469502000 }  heading: 84 }
```

| Field | |
|---|---|
| `way.path` | `BETWEEN`: the way from `seq` to `next_seq` on the rails and roads, as a [Google encoded polyline](https://developers.google.com/maps/documentation/utilities/polylinealgorithm) (precision 5), from where the vehicle stands at `seq` to where it stands at `next_seq` (beside the boarding points, on the track or road). Absent where only the straight line is known |
| `way.straight` | some of `way.path` is a straight line: a stop is off the map |
| `point` | where the vehicle is at `t` on its track or road: `BETWEEN`, as far along `way.path` as `way.motion` takes it in `frac` of the hop's time; `AT`, where it stands at `seq`. Absent where not known |
| `heading` | `BETWEEN`: the direction it drives in at `point`, degrees from north |
| `way.motion` | `BETWEEN`: `accel`, `brake`, `cruise` (m/s², m/s², m/s): it leaves `seq` at `dep` speeding up at `accel` to `cruise`, runs at it and brakes at `brake` into `next_seq` at `arr`; `len_m` is the hop's length on its way. Always given for a hop of some length and time (absent, an even pace, only for a kind of vehicle with no motion: lifts) |

To move it on between two requests, go on at the pace of `dep`→`arr` as before (`frac` of the time), and place it as
`motion` has it: τ = `frac`·(`arr` − `dep`) seconds in, it has gone ½·accel·τ² while speeding up (τ < cruise/accel),
then on at `cruise`, and `len_m` − ½·brake·(`arr` − `dep` − τ)² while braking.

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
(`Vehicles` for the box 7.39,46.92 – 7.48,46.98, 29 Nov), and replay the held-out runs of the same mode between them.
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
`AT`/`BETWEEN` they decide; `crates/server/src/motion.rs`) are made something a vehicle does:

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
`Due` keeps the times as the feeds and profiles give them.

Each call in `calls` has `live` set where its times come from a feed (reported, or carried on from an
earlier report); elsewhere they are the timetable's, and a page should keep any forecast it has from
elsewhere. A trip that does not run on `date` is NOT_FOUND.

Extra journeys have ids `extra:<journey ref>` and are only valid while the feed carries them (and only
with their own operating day as `date`).

## `Vehicles` (`bbox`, `t`)

Every vehicle has `live_info`, `extra`, `frac` and `basis`. `from`, `to`, `dep`, `arr`,
`next_seq` and `frac` all come from the vehicle's `position`, so they always describe the same hop; so do
`way`, `point` and `heading`. Of a long hop (an express train's 60 km) `way.path` is only the part
within 1.5 km of the box, and `way.span` (`start`, `end`) says which: the shares of the whole way's length it starts
and ends at. The vehicle is at `frac` of the whole way, so on the part at (`frac` − start) / (end − start) (with
`motion`, the share of the way it has gone, as above).

`behind` is the way of the hop before, into the stop it stands at (or has left, `seq`), so a page draws all of a
vehicle's length on its way, its tail too. `onward` is the hop after this one, so a page can drive the vehicle on
through the stop it stands at (or is heading for) until the next answer comes: `next_seq`, `to`, `dep`, `arr` and
`way`, the stop after and its boarding point, when it leaves the stop and reaches that one, and its way. The app's map
does: past `arr` the vehicle stands at `next_seq`, from `onward.dep` it drives the onward hop. A newer answer is glided to, not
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

Times outside about a year from now (`t`, `dep`, `arr`) are refused with INVALID_ARGUMENT.

## The way vehicles take

The Swiss timetable has no `shapes.txt`. `kante build` lays every pattern of the timetable onto the rails, tram
tracks, roads buses may use, ferry lines and aerialways of OpenStreetMap (`crates/shapes`, `data/built/shapes.bin`).
`GetTrip` and the ride legs of `Plan` give the result for the whole trip or leg:

| Field | |
|---|---|
| `path` | the way, an encoded polyline (precision 7), from where the vehicle stands at the first call to where it stands at the last (`geometry` stays the straight line through the boarding points) |
| `path_at` | per call: its vertex in `path` (a stop the line passes twice is still the right pass) |
| `straight_hops` | the hops, by the index of the call they start at, where `path` is a straight line |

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

## `Match` — find the engine's trip for a ride planned elsewhere

For pages that plan with transport.opendata.ch and want this engine's live data for the ride.

| Field | |
|---|---|
| `from` | boarding station: UIC number (`8507000`) or engine station id (`st:…`) |
| `dep` | scheduled departure there, unix seconds |
| `to`, `arr` | alighting station and scheduled arrival (optional, but they make the answer much safer) |
| `line` | line as shown (`S1`, `10`, `IC 8`, `S 1`); optional |
| `number` | train or course number (`21234`); optional |

```text
match { trip_id: "…"  service_date: "2026-11-21"  from_seq: 3  to_seq: 9 }  candidates: 1  reason: MATCH_REASON_UNIQUE
```

`reason` is `UNIQUE`, `AMBIGUOUS` (several trips fit: `match` is absent, never a guess) or `NONE`.

When the ride stays seated into another trip, `to_seq` is absent and `then` lists the trips it rides on in
order, the last one with `to_seq`: `then { trip_id: "…"  service_date: "…"  to_seq: 7 }`. Such a
trip is one the timetable links to this one, or — for a train that divides, which the timetable does not
link (RhB RE13/RE24 at Klosters) — the one trip that leaves the same platform within ten minutes of this
one's arrival towards one of the parts the arriving train names in its destination ("St. Moritz | Davos
Platz"), and reaches the ride's destination at the ride's arrival time. Only for trains, only when `arr` is
given, and when not exactly one trip fits, nothing is assumed.

Tested on 106 rides between 21 pairs of places planned with transport.opendata.ch (21 Nov 2026), including
the RhB trains that divide: 106 unique, none ambiguous, none missing. Example: RE24 1053 Landquart → Scuol-Tarasp
is `then` RE4 1253 from Klosters Platz platform 3; RE13 1055 → Zernez is `then` RE3 1355.

## `Departures`

`station` may also be a UIC number. Extra journeys leaving in the same window are included.

With `station` and `top_up: n` (meta feature `departures-top-up`), each of its quays with fewer than `n`
departures on the board (not counting cancelled ones) also gets its own next ones in `top_ups`: what `Departures`
with that `quay`, `limit: n` and the same `time` answers, less those already on the board. The app's board of one
platform takes them from there rather than asking each quay by itself (`src/engine-departures.ts`, `addOwn`); an
engine without the feature ignores the field, and the app asks the quays as before.

`situations`: the operators' alerts for the station and the lines on the board, in force within the hour from
`time` (`SituationRef`: id, severity, summary in `lang`, version; see [`Situations`](#situations--the-operators-service-alerts)).
Each ride leg of `Plan` (`lang` there too) has its own: those naming no line, of its boarding or alighting station;
those naming lines, of its line (and where they name stations too, one it boards at, leaves at or passes). Empty without the feed; an older engine has no such field.

## `Situations` — the operators' service alerts

From SIRI-SX (`https://api.opentransportdata.swiss/la/siri-sx`, every 2 minutes; the portal publishes no rate
limit of its own for it, so the engine keeps to SIRI-ET's). Parsed in `rt/src/situations.rs`, answered by
`server/src/situations.rs`; the app's side is in [docs/disruptions.md](../../docs/disruptions.md).

```text
SituationsRequest { stations: ["8507000"]  lines: ["S1"]  bbox { … }  from: 1797411600  to: 1797415200  lang: "fr"  limit: 50 }
```

- `stations` (engine ids or UIC numbers), `lines` (names as shown, e.g. `IC 8`, `S1`, `31`) and `bbox` (a station of
  the situation in it; naming none, a station of its lines) are OR'd; none of them: all situations. An unknown
  station, or a box missing a corner or upside down, is INVALID_ARGUMENT.
- `ids`: these situations (`SituationRef.id`), whenever they hold; the filters and the window are then not looked at.
  How the app gets the whole text of alerts a board or a ride carried.
- `from` / `to`: the window a situation must be in force in (default now, and `to` = `from`); at most 400 days.
- `lang`: `de`, `fr`, `it` or `en`; a situation without it falls back to German, then its first language. The
  answer's `lang` says which one each came in.
- `limit`: default 50, at most 200. Most severe first, then by priority, then id.

`SituationsResponse`: `situations`, `available` (false: the engine has no alerts, no feed or none yet; not "no
disruptions") and `updated_at` (the feed document's time). Each `Situation`: `id`, `version` (SIRI-SX's; the texts
change with it), `severity` (`SITUATION_SEVERITY_…`: `UNSPECIFIED` (not given), `NO_IMPACT`, `SLIGHT`, `NORMAL`,
`SEVERE`, `VERY_SEVERE`; a consequence's raises the situation's), `summary`, `description`, `reason`, `consequence`, `recommendation`, `duration` (each may be
empty), `periods` (`start`, `end`; no `end`: until further notice), `station_ids` / `station_names`, `lines`,
`cause`, `planned` and `priority`.

How a situation finds its stations and lines: a stop ref by its SLOID number (`ch:1:sloid:7000[:…]`), its UIC
number or the timetable's stop id; a line by `ch:1:Line:<agency>:<name>`, or by its name and operator (`sboid`),
which SIRI-ET's journeys tie to the timetable's agency; a line named without a known operator only where it calls at
the situation's stations. `GetMeta` lists the feature `situations` whether or not the feed is set up; the feed's
status is `FEED_SIRI_SX` in `realtime.feeds` (`journeys`: how many situations the last document has, `matched`: how
many of them are tied to a station or line). An answer that is no SIRI-SX delivery, or whose delivery says `Status`
false, is an error in that status and keeps the situations there were. Its data is dropped after 30 minutes
without an answer, like the other feeds'.

## `Due` — what is about to stop here (for the camera)

Every trip due at a boarding point in a time window, with what a vehicle's display would show and where
the vehicle comes from. Meant for matching a bus seen by a camera against the services that can actually
be there.

| Field | |
|---|---|
| `quay`, or `station`, or `near` (+`radius`, metres, ≤ 400, default 150) | where (one of them: `oneof at`) |
| `t` | default now |
| `before`, `after` | seconds before/after `t` to include (defaults 120 and 900) |
| `limit` | default 30 |
| `to` | the rider's stop, as `station`: each entry then has `serves_to` |

`quay` is the engine's quay id or the **ATLAS SLOID** of the boarding edge (what a journey from `Plan`
gives as `quay.sloid`, and what the app's stop data knows). The two are the same string for nearly every
boarding point; a platform whose sectors the timetable splits has extra quays for its parts
(`ch:1:sloid:7000_gen:ch:1:sloid:7000:3:5_pf:5A-C` for Bern platform 5), and its SLOID covers all of them.
`Departures` with a `quay` takes the same. Example: `Due` with `quay: "ch:1:sloid:7000:3:5"` — Bern, platform 5;
`quay: "ch:1:sloid:76646:0:13"` — Bern, Bahnhof, bay E.

```text
t: 1795262074  complete: true
due {
  trip_id: "…"  service_date: "2026-11-21"  seq: 5
  line { name: "10" category: "T" mode: MODE_TRAM operator: "BERNMOBIL" }
  headsign: "Ostermundigen, Rüti"  vias: ["Zytglogge", "Kursaal", "Brunnadernstrasse"]
  quay_id: "…"  quay_label: "C"
  arr: 1795262100  dep: 1795262130  delay_s: 60
  approach_bearing: 92  depart_bearing: 110
  state: DUE_STATE_APPROACHING  eta_s: 26
  live_info { … }
  profiled: true  pickup: true  serves_to: true
  prev_stop { lon_e7: 74391000 lat_e7: 469484000 }  next_stop { lon_e7: 74474000 lat_e7: 469479000 }
}
```

`complete`: nothing is missing from the list. It is false when more trips were due than `limit` (`truncated`; also
when the engine's own scan of the departures stopped at its cap), for a window longer than two hours, when the engine has no live data yet, or when a live
feed the engine reads has not answered for 5 minutes (a replacement bus or a changed platform could
be missing). The AR camera never calls a vehicle "yours" on an incomplete board.

`profiled`: after a measured stop, `arr`/`dep` (and `eta_s`, `state`) come from the learned hop and dwell
profiles, as `position` does on `GetTrip`, not from the forecast; the window applies to those final times.
`aimed_arr`/`aimed_dep`: as timetabled; `forecast_arr`/`forecast_dep` (only where `profiled`): the forecast's own
times before the profiles, so the two can be compared later (`livemap/measure/due_archive.py`, `due_compare.py`).
`pickup`: riders may board here (false where the timetable allows only setting down, or the stop is skipped
today). `serves_to` (with `to`): whether the run calls at that station after this stop, not skipped today, and
lets riders off there; an express and a local with the same display differ here. `complete` is about runs that
can be boarded here and those that only set down here and are under way within 4 km at some moment of the window
(looked at every two minutes; a window longer than two hours is looked at more sparsely, 61 times in all, and its board
is never `complete`). `prev_stop`/`next_stop`: the boarding points of the stops before and after, where it comes from and goes to.

`state`: `APPROACHING` (not yet there), `AT_STOP` (between live arrival and departure), `DEPARTED`.

Included: departures from the asked boarding points, counting the platform in use (a train moved from 4 to
5 shows at 5, not at 4); vehicles already under way that only set down here (e.g. at the end of their run;
`dep` is absent); extra journeys. Vehicles that only set down here are found among those under way within 4 km at some moment of the window (looked at every two minutes, or more sparsely over two hours); one that never is, is missing.
`delay_s` is only given where the time is live.
`approach_bearing` is the direction the vehicle drives in when it arrives (from the stop before);
`depart_bearing` when it leaves (to the next stop). Either is absent where there is no such stop.

## `Identify` — which trip is the vehicle a camera sees?

For a camera (or a person) that sees a bus, tram or train and could read some of its display. The answer is
chosen among the vehicles that can actually be there at that moment — those due at the boarding points
around (as `Due`) and those under way nearby (as `Vehicles`) — so a reading only has to tell them
apart, not find the trip in the whole country.

| Field | |
|---|---|
| `pos` | where the camera is |
| `t` | when it saw the vehicle, default now |
| `line` | the line number as read (`10`, `S1`, `S 1`, `IC 8`, `EV`); optional |
| `headsign` | the destination text as read (any part of it, may contain misread letters); optional |
| `bearing` | the direction the vehicle drives in, degrees from north; optional |
| `radius` | how far away the vehicle can be, metres (20–400, default 120): boarding points within it, and vehicles between stops whose estimated position is within it |
| `quay` | only vehicles due at this boarding point (engine quay id or ATLAS SLOID); then no vehicle between stops is considered; optional |

```text
Identify { pos { lat_e7: 469488600 lon_e7: 74397900 }  line: "10"  headsign: "Ostermundigen Rüti"  bearing: 95 }
→ t: 1795262074  result: IDENTIFY_RESULT_MATCH  confidence: 0.93
  candidates { trip_id: "…"  service_date: "2026-11-21"  score: 0.93
    line { name: "10" category: "T" mode: MODE_TRAM operator: "BERNMOBIL" }
    headsign: "Ostermundigen, Rüti"  seq: 5  quay_id: "ch:1:sloid:76646:0:13"
    downstream { seq: 5 station: "Bern, Bahnhof" quay_id: "…" arr: 1795262040 }
    downstream { seq: 6 station: "Bern, Zytglogge" quay_id: "…" arr: 1795262160 }
    evidence { line: LINE_EVIDENCE_EXACT text: 1.0 distance_m: 18 bearing_diff: 7 }
    live_info { … } }
```

`result` is `MATCH` (the first candidate, clearly ahead of every other), `AMBIGUOUS` (several fit about as
well — the candidates are listed, best first; read more of the display, or add the direction) or `NONE`.
`confidence` is the winner's score: a ranking (0–1), not a probability.

How a candidate is scored: the line read (`EXACT`, `CONFUSABLE` — O/0, I/1, S/5, B/8, Z/2, G/6 —, or
`UNSEEN`), how well the destination text fits its destination or one of its next stops (accents and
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

The script, `archive/livemap/measure/identify_sim.py`, is kept as a record: it asked the old JSON API, which the
engine no longer serves.

## `StreamVehicles` (`bbox`) — vehicles as a server stream

A server-streaming call: a `VehiclesResponse`, the same answer as `Vehicles` for now, sent at once, whenever the live
data changes, and when 15 s have passed without one (which also keeps proxies from closing the connection; the
answer is worked out then, so two can be a little more than 15 s apart). At most 200 streams are
open at once; beyond that the call ends with RESOURCE_EXHAUSTED and a page should ask `Vehicles` instead. Streams end
when the engine shuts down. Each message is complete, so nothing needs to be pieced together; a client opens the
stream again when it ends. The app (`src/app/live-vehicles.ts`) does so after 2 s, doubling the wait up to a minute
while it keeps failing, asks `Vehicles` every 15 s from the moment it fails until the stream answers again, and
treats 40 s without a message as a stream that has died.

## `WatchTrip` and `UnwatchTrip` — notifications on the web

A page cannot follow a trip with the screen off, so the engine does it for the browser and tells it by Web Push
(RFC 8030, encrypted as RFC 8291 says, signed with the engine's VAPID key, RFC 8292). Only an engine with a VAPID key
(`kante vapid`, [deploy/README.md](../../deploy/README.md#web-push)) does: `GetMeta` then lists `push` and gives the
key's public half in `push_key` (base64url, the `applicationServerKey` a page subscribes with); without one both are
absent and `WatchTrip` answers FAILED_PRECONDITION.

`WatchTrip` takes the browser's push subscription (`endpoint`, `p256dh`, `auth`, as `PushSubscription.toJSON()` gives
them; the endpoint must be at Google's, Mozilla's, Apple's or Microsoft's push service), the trip's rides (`WatchedRide`:
trip id and service day as `GetTrip` takes them, the `seq` where each is boarded and left, and the words the page shows
for it), and what to say: `leave_before_s` (remind to leave this long before the departure; absent: no reminder),
`alight` ("your stop next"), `changes` (cancelled, another platform, `delay_min` or more late, 5 if absent), in `lang`
(`en`, `de`, `fr`, `it`). One subscription has one watch: a second replaces the first. The answer names the watch
and when it ends (`expires_at`): an hour after the last ride arrives, two days after it was made at the latest; it
moves with the live arrival. INVALID_ARGUMENT for a request that does not hold together (no rides, more than 8, a
subscription that is not one), RESOURCE_EXHAUSTED when 10 000 watches are kept or one client has made 120 calls in the
past hour (20 000 from all).

The engine checks every watch every 15 s against the same live data `GetTrip` answers with, and sends what has come
due as one push message, a JSON object `{title, body, tag, url}` (`tag` is `trip-<id>`, `url` the page's `link`). What
it says and when: [docs/notifications.md](../../docs/notifications.md). A push service's 404 or 410 ends the watch.

`UnwatchTrip` (`endpoint`) ends the subscription's watch; it answers OK whether there was one or not. Watches are kept in
`<data>/state/push-watches.json`, so a restart keeps them.

## Live trip sharing (`CreateLiveShare`, `UpdateLiveShare`, `EndLiveShare`, `GetLiveShare`)

A traveller following a journey shares a link that follows the trip ("Follow my trip": the app's side is
[docs/live-share.md](../../docs/live-share.md)). The engine relays it (`crates/server/src/liveshares.rs`); meta
feature `live-share`.

| Call | Takes | Gives |
|---|---|---|
| `CreateLiveShare` | `journey` (a `SharedJourney`, checked as `SaveShare` checks it), `progress` | `id` (12 characters of [0-9A-Za-z]), `token` (32, the secret), `app`, `ends_at` |
| `UpdateLiveShare` | `id`, `token`, `progress` | `ends_at` |
| `EndLiveShare` | `id`, `token` | nothing (ended already: the same) |
| `GetLiveShare` | `id` | `journey`, `progress`, `started_at`, `updated_at`, `ended`, `ends_at`, `eta` |

`progress` (`LiveProgress`) is what the traveller's phone works out: `phase` (`WALKING`, `ON_BOARD`, `ARRIVED`),
`ride` (0 the first), on board `last_stop_index` (its place in the ride's stops) and `last_stop`, `next_stop`, `arr`
and `aimed_arr` (the destination, expected and as planned), `tail_s` (the last walk), and `near` only when the
traveller chose to share a rough position: the engine rounds it to 0.005° (some 500 m) whatever it is sent.

**The token.** Only it updates or ends a share: compared in constant time (`same_secret()`), PERMISSION_DENIED when
it is not the share's. It is made from the operating system's random numbers, like the ids (about 190 bits), and is
never sent back by `GetLiveShare`.

**Limits.** A request of 64 kB at most (the server's own limit); text of 200 characters, times within two days of now,
a ride that is one of the journey's (INVALID_ARGUMENT otherwise). Updates at most every 10 s and 3,000 a share; 20
shares started per address an hour and 2,000 in all; 5,000 kept at once (RESOURCE_EXHAUSTED).

**The end.** A share ends with `EndLiveShare`, 30 min after the arrival (the first update that says `ARRIVED`, else
the later of `arr` and the last update), and 12 h after it started at the latest; then `UpdateLiveShare` is
FAILED_PRECONDITION and `GetLiveShare` says `ended`. An hour after it ended it is gone (NOT_FOUND).

**In memory.** Live shares are not written to disk: an engine that restarts (a deploy) has none, and the app tells
the traveller the share has stopped. Nothing about the traveller is kept beyond what the app sends.

**The engine's own arrival** (`eta`): the journey's last ride's trip (`GetTrip`'s calls) at the stop where it is
left, expected (`arr` + live delay) and as planned, plus `tail_s`; `live` when that call's time is from a live feed.
Worked out at most every 20 s per share, however many follow; absent for a walk only, a trip the engine does not have,
a cancelled trip or one that no longer stops there, or an ended share. It keeps the one following right when the traveller's phone stops sending; the app shows the
traveller's own arrival while their last update is under 2 minutes old, else this one.

**The link** `GET /s/{id}` with a 12-character id: a page for link previews ("Live trip: Bern → Zürich HB") that goes
on to `{app}#live={id}` while the share is on, else says it is not found (404). `Cache-Control: no-store`, `noindex`.

