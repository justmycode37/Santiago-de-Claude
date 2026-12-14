# The join of the feeds, measured (stream A, 14 December 2026)

What [join.md](join.md) describes, run on the real files. `kante build` writes the full report of its own run to
`built/join-report.txt`, prints its summary, and fails when the join is worse than the limits at the end of this
page.

## The run

| | |
|---|---|
| Feeds | Switzerland (opentransportdata.swiss, timetable year 2027, with ATLAS), DELFI (file of 14 Dec 2026, with zHV), ÖBB (the open file of 2026: **run out on 12 Dec 2026**, none for 2027 yet), Wiener Linien |
| Command | `gtfs-import --regions ch,de,at` (the importer `kante build`'s `timetable` step runs), release build, WSL on the shared PC, other streams' jobs running |
| Time | 16–30 s wall, by what else the PC does (29–68 s in earlier runs under more load); the join itself 2.6–3.2 s |
| Peak memory | 2.87 GB resident (limit 8 GB). Switzerland alone: 1.85 GB, 6 s |
| `timetable.bin` | 595.5 MB (`timetable-v5`). Switzerland alone: 346.6 MB |
| Whole | 291,680 stations, 539,409 boarding points, 380,343 patterns, 5,013,618 trips (1,056,286 run on Wed 20 Jan 2027), 36,084 lines, 1,668 agencies, 445,812 continuations, 31,041 trip aliases, 4,164 station aliases |

Per feed, read and in the timetable:

| | Switzerland | DELFI | ÖBB (run out) | Wiener Linien |
|---|---:|---:|---:|---:|
| Days | 2026-12-13 – 2027-12-11 | 2026-11-28 – 2027-03-31 | 2025-12-14 – 2026-12-12 | 2026-12-13 – 2027-12-11 |
| Trips read | 1,135,461 | 3,637,513 | 15,165 | 141,490 |
| Trips in the timetable | 1,229,871 | 3,626,916 | 15,341 | 141,490 |
| … running on 20 Jan 2027 | 241,089 | 780,583 | 0 | 34,614 |
| Trips gone (another feed carries them) | 0 | 12,854 | 5 | 0 |
| Trips cut (pieces left) | 0 | 2,031 (2,033) | 183 (183) | 0 |
| Kept whole on fewer days | 0 | 7,143 | 39 | 0 |
| Stop times at an entrance, taken as calls at the station | 0 | 347 | 0 | 0 |
| Calls no vehicle can make, left out (trips) | – | 855 (811) | 0 | 0 |
| Patterns | 47,479 | 325,504 | 5,383 | 1,977 |
| Stations new | 34,631 | 254,443 | 888 | 1,718 |
| Stations joined: by key / name and place / calls | – | 170 / 2,359 / 1,569 | 193 / 56 / 1 | 49 / 0 / 0 |
| Boarding points new | 66,694 | 466,289 | 2,228 | 4,198 |
| … with a platform of their own / named but at the station / station only | 42,828 / 4,734 / 19,132 | 390,130 / 51,458 / 24,803 | 2,242 / 14 / 8 | 3,802 / 396 / 0 |
| … placed by the registry | 44,383 (ATLAS) | 429,084 (zHV) | – | – |

(Trips in the timetable are more than read where frequencies are written out: 96,121 Swiss and 2,172 German trips.
No Swiss trip, stop, station or pattern changes: Switzerland's feed is first and never altered; the Swiss-only file is
byte for byte what it was, plus the arrays `timetable-v5` adds.)

Also kept: a colour for 1,080 lines (DELFI's and Wiener Linien's `route_color`; never for Swiss lines), a floor for
186,371 boarding points (4,612 of them not at street level), 4,079 Swiss sector signs. A UIC number (for ticket
links) only where a station met the Swiss feed's: 263 of Germany's 7,480 stations with trains, 12 of Austria's 1,029.

## Stops that are not where the trips go

The first journeys planned on this timetable rode a bus from Immendingen to Itzehoe in two minutes. Three things in
DELFI's file were behind it, and the importer now deals with each ([join.md](join.md)):

| | In the file | Now |
|---|---:|---|
| `<id>_G` rows that are another stop than `<id>` (two regions number alike) | 1,784 used | stops of their own; were taken for the stop of the id, up to 456 km off |
| Stop times at a stop that is not on the trip's way (a row at 0° N 25° W; a stop in Einbeck in the stop times of buses in the Harz) | 855 calls in 811 trips | left out; the trip keeps its other calls |
| Quays the registry has more than 2 km from the feed's stop of the same id | 41 | the feed's place |
| Stop times at an entrance (`location_type` 2) | 347 at 4 rows | calls at the station |

Measured by the hops no vehicle makes, more than 20 km at more than 400 km/h, by the first trip of each pattern:
17,723 in DELFI's part before, **0** after; 0 in ÖBB's and Wiener Linien's. The Swiss feed has 10, all at one stop
("St. Anton a. A., Hotel Alpenhof", 39 km from its neighbours): they are in the Swiss-only timetable too, and the
Swiss feed's trips are not altered.

Not dealt with: 1,608 hops of buses and taxis on call of more than 5 km at more than 200 km/h. These are stops in
the right place with the same time at several stops in a row (services on call), not wrong places.

## Journeys two feeds have

| Rule, feeds, mode | Joined | Left as they are |
|---|---:|---:|
| Same number, Switzerland / DELFI, trains | 7,179 | 31 |
| Same number, DELFI / DELFI (a train the feed has twice), trains | 2,071 | – |
| Same number, DELFI / ÖBB, trains | 723 | 31 |
| Same times, Switzerland / DELFI, trains (no usable number) | 639 | – |
| Same times, Switzerland / DELFI, buses | 18,201 | 1,136 |
| Same times, Switzerland / DELFI, on-demand | 137 | 76 |

Besides: 113 ends of a train that only one feed calls at went to the feed that runs through; 3,289 in-seat
continuations tie a kept trip to the piece that carries on; 1,365 trains a feed gives in parts are chained.

**Left as they are** means: both trips stay, whole. The two share calls but neither begins or ends where the shared
stretch does, so a cut would lose calls. What they are:

- Switzerland / DELFI trains (31): RE6a Tübingen–Aulendorf against the same number to Sigmaringen (two portions of
  one train, each feed has one), and the like. A rider sees both; each is a real train.
- DELFI / ÖBB (31): number 90 Wien–Salzburg in one feed, Wien–Simbach in the other: one number, two trains.
- Buses (1,136 of 19,337, 6 %): the two feeds differ in the first or last stop (Stockach ZOB against Stockach
  Schulzentrum, Krauchenwies Bahnhof against Busbahnhof), which are not one station. These show as two departures a
  minute apart on such lines near the border. Not solved: it needs the stops in front of a station to count as it.

Stations of one feed in another feed's country that did not meet that feed's, with ten or more train departures a
day and within 2 km of one of its train stations: **0**. (Reutte, Lermoos and Bichlbach are in DELFI and not in
ÖBB's file: the Außerfern railway. No station to meet, so not counted.)

## Austria with a feed in force

The same import with the Swiss timetable of 2026, ÖBB 2026 and Wiener Linien (10 March 2026): 14.5 s, 1.91 GB,
347.9 MB. Switzerland / ÖBB trains with the same number: 1,172 joined, 0 left, 30 ends given; 989 continuations; no
busy station unjoined.

## Trains checked by hand

Each read in the timetable with `gtfs-import --train <number> --date <day>`: once a day, whole, no call twice, no
call lost, the times of one feed on each stretch, the platform of the feed that owns the ground.

On 20 Jan 2027 (Switzerland, DELFI): EC 95 Zürich–München (Swiss trip to Bregenz, DELFI's piece to Lindau-Reutin
and on); EC 150 Milano–Frankfurt (DELFI's piece Milano–Como, Swiss Como–Basel Bad Bf, DELFI on); EC 4 and ICE 76
Zürich/Chur–Hamburg (Swiss to Basel Bad Bf, DELFI's piece on); EC 458 Praha–Zürich (DELFI to Děčín and to Basel
Bad Bf, Swiss on); IC 1181, IC 1184 Zürich–Stuttgart (Swiss whole with DELFI's id as alias; Swiss then DELFI's
piece from Singen); S6 87800, S62 19774, S14 23802 (Basel, Schaffhausen), IR75 2107, S9 18919, RE7 17008, RE55 3200
(Swiss trips with DELFI's ids as aliases); RB46 8044 (DELFI numbers it 1100077: joined by its times); EC 196, EC
197, EC 98, ICE 371.
On 10 Mar 2026 (Switzerland, ÖBB): RJX 162, RJX 369 Zürich–Wien (Swiss to Feldkirch, ÖBB's piece to Kufstein, ÖBB
on), EC 196.

Seen and not mended: a Swiss trip's call abroad has no platform (the other feed's is not carried over: contracts.md,
"Not there yet"); DELFI names stations in its own way ("Lindau, Reutin Bahnhof", "Mannheim, Hauptbahnhof").

## The limits

`JoinReport::check` (`K/gtfs/src/join/report.rs`, `LIMITS`), set at about five times the above:

| | Measured | Limit |
|---|---:|---:|
| Busy stations left unjoined | 0 | 10 |
| Trains with the same number left as they are, in a thousand pairs (of at least 1,000) | 6 (62 of 10,035) | 30 |

A feed that changes its station ids leaves Basel, Schaffhausen, Salzburg and their like unjoined by the dozen; one
that numbers or cuts its trains anew leaves pairs by the hundred. Either stops the build, and the timetable there is
stays in use. The bus pairs are not under a limit: their share left as they are depends on a few lines.

## Journeys planned on it

`kante build --regions ch,de,at --only timetable,ttindex,links,raptorindex,tiles` on stream D's map caches (walk
graph, doors; no slopes, no search index, no shapes): 1 min 55 s. The timetable step 13 to 16 s with a heap peak of
2.6 GB; the whole build's peak is the links step's (6.7 GB heap, 11.7 GB resident). `raptorindex.bin` 2.71 GB
(380,343 patterns, 928,429 day variants, 128 million departures), `links.bin` 192 MB (6.57 million footpaths),
`ttindex.bin` 126 MB, platform tiles 86 MB. The engine answers 16 s after its start (15 s of that the walk index,
made at start because the cache was built with slopes this folder has not), with 8.8 GB resident (5.3 GB its own,
3.2 GB of that the walk index), 10.5 GB after the journeys below.

Wednesday 20 January 2027, leaving from 08:00; `Plan` as `scripts/plan.py` asks it, the engine's own time, three
runs, the PC busy with other builds (load 6 to 10):

| | First journeys | Time |
|---|---|---:|
| Zürich HB → München Hbf | EC 09:32 through Bregenz and Lindau-Reutin, 13:05, no change (the Swiss trip, then DELFI's pieces, in one seat) | 0.24–0.31 s |
| Basel SBB → Freiburg Hauptbahnhof | ICE 08:16, in one seat at Basel Bad Bf into DELFI's ICE, 08:52 | 0.05–1.0 s |
| Zürich HB → Wien Hauptbahnhof | EC 09:32 to München, 13:28 on to Salzburg and Wien, 17:32 (8 h: ÖBB's file has run out, so no train over the Arlberg) | 1.9–2.6 s |
| Berlin Hauptbahnhof → München Hbf | ICE 08:36, 12:37, no change | 0.2–1.2 s |
| Hamburg Hbf → Köln Hbf | ICE 08:01, change in Hannover, 12:12; ICE 09:45 direct, 13:47 | 0.17–0.26 s |
| Wien Hauptbahnhof → Salzburg Hauptbahnhof | 08:28 direct, 10:53 (DELFI's train 90); by tram or underground to Wien Westbahnhof and the private railway from there, 12:38 | 0.05–0.5 s |
| Krün, Ortsmitte → Bayrischzell (two villages in Upper Bavaria) | bus 328 08:42 to Kochel, RB66, S5, RB55, 12:25 | 0.04 s |

Also: Itzehoe → Immendingen (9 h 12 min by four trains, 1.1 s), Gardelegen → Halle (Saale), Konstanz → Innsbruck.

Seen in them, and not mended here:

- A station has the name its owner's feed gives it, and only that one: "Freiburg Hauptbahnhof", "Wien
  Hauptbahnhof", "S+U Berlin Hauptbahnhof". The engine's search (stations only, in this build) does not find "Wien
  Hbf", "Berlin Hbf" or "Freiburg (Breisgau) Hbf", the Swiss feed's names: the timetable keeps the other feed's id
  of a joined station (`station_aliases`), not its name.
- DELFI names many stops without their town: Stuttgart's main station is "Hauptbahnhof", München's underground
  one "Hauptbahnhof (U, Tram)". zHV has the town in a column of its own; the timetable has no field for it.
- Some of DELFI's trips have no headsign (the pieces of train 90, ICE 43 from Hamburg): the answer's is empty.
- A train named at the level of the station changes to another one there in 0 s and 0 m (Hannover, Erfurt,
  Magdeburg): there is no platform to walk between, only the station's own time to change.
- DELFI calls ÖBB's railjet "IC 90" and the private railway from Wien Westbahnhof "DRF": its categories, as
  [line-modes.md](line-modes.md) reads them.

## Not measured

- Austria's national feeds (Mobilitätsverbünde Österreich): behind an account, never fetched, never imported
  ([join.md](join.md), "Feeds that have never been imported").
- ÖBB's file for 2027: not published on 14 Dec 2026. Until it is, Austria's trains in a build of today are the
  ones DELFI and the Swiss feed carry across the border, and the build warns that ÖBB's has run out.
