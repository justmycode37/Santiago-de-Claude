# The join: several feeds, one timetable

How `kante-gtfs` (`engine/crates/gtfs/`) reads the feeds of the selected regions into one `Timetable`, and what it
does where they overlap. The code says the same at more length (`src/join/`, `src/ifopt.rs`, `src/registry.rs`,
`src/import.rs`). The timetable's fields for several feeds are in
[ARCHITECTURE.md](ARCHITECTURE.md), "Several feeds in one timetable"; how to run it is in [BUILD.md](BUILD.md).

## Order

Feeds are read one after the other in the order of the region table: the Swiss feed first. Each brings its stops,
lines, patterns and trips after those already there. So with Switzerland alone the file is byte for byte what the
importer of one feed made, and with more feeds the Swiss feed's stops, stations, patterns and trips keep their
numbers and ids: answers, links and saved journeys stay as they were. `tests/join.rs` holds it to that.

Stop times are read trip by trip into compact runs, never as one table; Germany's 76 million fit in memory that
way. More than 2³² rows, or a trip of more than 65,535 calls, is an error that names the feed.

## Stops and stations of a feed with registry ids (`ifopt.rs`)

German and Austrian feeds name stops by DHID / IFOPT: `de:08335:6554:1:2` is quay 2 of area 1 of station
`de:08335:6554`.

- **A station** is the stops that share the first three fields (`station_key_of`). A stop without such an id belongs
  to its parent's station, else is a station of its own, and its id gets the feed's prefix (`delfi:000320`). A
  registry id is kept as delivered, so two feeds' same quay is one stop.
- **`<id>_G`** is DELFI's second row for an id. Within 250 m of the row without the suffix it is the same stop;
  further away (regions that number their stops alike) it is a stop of its own under its id as delivered
  (`delfi:000000111101_G`), with no registry id, and of the same station only within 2 km (`ifopt::twin_of`).
- **A boarding point** is a stop with five fields, or a platform code, or one the registry has as a quay. Its label
  is the track the registry names ("Gleis 2" is "2"), else the platform code ("Bstg. 3" is "3"). The registry comes
  first because some feeds' codes are not what the signs say (Memmingen's track 2 has the code "52"). Its place is
  the registry's (`PosSource::ZhvQuay`), else the feed's, and the feed's where the two are more than 2 km apart.
- **A stop named at the level of the station** (three fields, no platform) is the station's point with
  `Precision::Station` and no label. Nothing is invented: a train whose feed says "Singen" shows no platform.
- **The registry** is an interface (`registry::Registry`): ATLAS for Switzerland, zHV for Germany (a `;`-separated
  table with decimal commas), the national stop register for Austria (`Zhv::parse_at`). A quay the feed has under
  one area and the registry under another is found by its station and last field when that is unique within 120 m.

**Stop times that cannot be calls**, both counted in the report: a stop time at an entrance or passage is a call at
its station; a call no vehicle can make (more than 20 km from the call before at over 400 km/h: DELFI has rows at
0° N 25° W, and Harz buses with a stop in Einbeck, 56 km off) is left out, keeping the longest run of calls that
can be made (`runs::possible_calls`). Never for the Swiss feed, whose trips are not altered. A trip of DELFI's may
therefore have fewer calls than its feed gives it.

Also: route types of the extended table map in `mode_of`; frequencies keep the 300 s minimum headway;
`transfers.txt` rows restricted to a route or trip are counted and left out; `pathways.txt` is not read.

**Lines.** A feed that gives no category gets one (`assemble::category_of`): the letters the line's name begins with
("RE 5", "S3", "U6"), else route type 101 is ICE and 102 is IC, else the mode's plain one. An Austrian train's route
name is an internal code, so its trips are split into lines by the train's kind, named by it ("RJX").

## In-seat continuations

Besides `transfers.txt` type 4, a feed's blocks give them (the block's next trip from the same station within 15
minutes on a common day), and a train a feed gives in parts under one number is tied end to end where one part ends
and the next begins within 30 minutes (`Builder::chain_trains`). `FeedSource::infer_continuations` says whether a
feed may have them inferred.

## Guaranteed connections

Every feed's `transfers.txt` type 1 rows (GTFS's timed transfer: the departing vehicle waits for the arriving one)
are read by one rule, Switzerland's 292 as DELFI's and the Austrian sets' (`Timetable::guarantees`, `kante-gtfs`
`import.rs`; the router: `kante-raptor` `plan.rs`, "Guaranteed connections"):

- **Between two trips** (Switzerland, Austria, and any such row of DELFI's): the change needs no walk, no margin and
  no change time; it holds when the second trip departs at or after the first arrives.
- **Between two stops, or two lines** (most of DELFI's): the margin, the change time and `stop_change_secs` are
  waived, the walk between the two stops is kept (none at one stop). For a line, any trip of it counts: the earliest
  of each of its patterns that serves the second stop at or after the arrival.
- **Live times decide**, never an assumption that the vehicle waits: the second trip's live departure must be at or
  after the first's live arrival.
- For a pair of trips the most specific row counts (trip before line before stop). A type 1 row that a more specific
  type 2 or 3 row of the feed speaks against for some pairs is counted in the import's report and kept: in December
  2026 DELFI's 22, all from stop to stop, against 64 type 2 rows for line pairs (none of type 3). Leaving those
  pairs out would take a stop-to-stop row past the stop's `ready` label, which knows no vehicle, to the boarding of
  each one (docs/known-bugs.md).
- The API marks the change (`Walk.guaranteed`), and the app says "Guaranteed connection" on it. The engine gives
  such a change no tight-change warning and no word on the official change time.

A journey says such a change is guaranteed (`Leg::Transfer::guaranteed`). Switzerland's 396 compared journeys are
unchanged by it (`kante/tools/compare`, December 2026).

## Which stations are the same (`join/stations.rs`)

A station of the feed being added is one already there when

| Rule | When |
|---|---|
| key | both have the same registry key (`ch:1:sloid:10` in DELFI is Basel SBB) |
| override | `src/join/overrides.tsv` says `same` (and never when it says `differ`) |
| name | the same name, compared as words ("Wien Hauptbahnhof" is "Wien Hbf"), within 250 m, or 3 km for two train stations. A train station is never, by name, a stop without trains |
| place | two train stations within 200 m whose names share a word of four letters or more, when neither has another such station that close |
| calls | trips that are the same journey call at both at the same minute in the same place of their order: twice or more within 3 km (trains) or 400 m, once within 150 m |

Names are compared both as shown and as the feed writes them ("Names and towns" below). One station of a feed is
one station at most. The calls rule runs up to three rounds, since journeys need stations.

**Whose station it is.** A joined station keeps its number and is known by the record of the feed that owns its
country (id, name, place, key): Konstanz is `de:08335:6554`, and the Swiss feed's `Parent8003400` stays a
`station_alias` that still finds it. Its UIC number, which only the Swiss feed gives, stays in `Station::didok`.

## Which trips are the same journey (`join/pairs.rs`)

- **Trains by number**: two rail trips of two feeds with the same number (digits only, leading zeros dropped) that
  call at two or more of the same stations within ten minutes on a common day. A number of more than five digits is
  not a train number. One shared call is enough when one of the two ends or begins there.
- **Twice in one feed**: DELFI has some trains from two operators with the same number, calls and times; the later
  one loses the days both run.
- **Everything else by time**: the same mode, two or more of the same stations within two minutes in the same order
  on a common day, and the same line by name or at least four shared calls that are most of the shorter trip.
- A run past midnight that one feed counts to the day before is found a day apart.
- Stations of different feeds within 300 m that are not one station count as the same call when the times are within
  45 seconds (the bus stop in front of a station that the other feed has as a bay of it).

## Who carries what (`join/cut.rs`)

Per pair, stretch and day one feed's trip is kept; times are never mixed, every call is one feed's.

- **The Swiss feed's trips are never touched**: they win wherever they run, also abroad.
- **Between two other feeds** the feed that owns the country the stretch is in wins (a hop belongs to the country it
  leaves; where neither owns that, the one it enters; else the earlier feed).
- **The loser keeps** the days the winner does not run, and the stretches it does not cover as a *piece*: a trip of
  its own with the flag `TRIP_PIECE` and the id `<feed>:<trip id>#<from>-<to>`.
- **One ride**: an in-seat continuation ties a piece to the trip that carries on, so a traveller sees one train.
- **Aliases**: the losing trip id is an alias on every trip that stands for a stretch of it and on its pieces, so
  live data that names the losing id finds the trip.
- A pair is cut only where a continuation can tie it. Where neither ends, the loser's end beyond the shared stretch
  is still dropped when it lies on the winner's way within its run (trains with the same number), or, for a pair
  found by times, when every call of it is at a place the winner calls at.
- What is left (two journeys that share a middle stretch and part at both ends) stays as it is and is counted.

**The loser's platform.** A trip that wins abroad often names no platform there (the Swiss feed at Feldkirch or
München Hbf). Where the loser's copy named one, its boarding point goes with the winner's call as
`Timetable::call_stops`: only where the winner names none, the loser's feed owns the country and the winner's does
not, and both stops are of one station. The router does not read it; `kante serve` shows it at that call
(`App::call_quay`: journeys, trip views, departures; a live change of platform comes first).

## Changes at a station without platforms

A stop that stands for a whole station whose platforms the feed does not name (`Precision::Station`, in a country a
feed other than the Swiss one owns) gets `stop_change_secs`: the least time between arriving there and leaving
again, in place of the 0 m the map gives two trains at one point. It is the feed's own minimum transfer time for
that stop, else the longest generic one between stops of its station, else 300 s where trains call and 180 s
elsewhere (DELFI's medians), never more than 900 s. The router takes a change at such a stop with that time.

Where the railway's infrastructure manager names its tracks and gives the least change time between two of them
(ÖBB-Infrastruktur in Austria: docs/regions.md, "Austria"), it is applied once the feeds are one timetable, to the
stops under those registry ids that a train of any feed calls at (`Builder::add_infra`; a bus that stops under a
track's id gets nothing): the track is the stop's label, with its sectors, over a feed's own; the time is the
official one of the two stops, over any feed's own row for the pair, longer or shorter. It counts for the
station's longest above, and for what a journey says about a tight change.

## Names and towns

- **The town** is the municipality of the station's row in its country's registry (zHV's `Municipality` without what
  follows a comma; Austria's register locality, `hst_gem_name`). Swiss stations have none: their names say the place.
- **The name shown** is the owning feed's, with the town in front **unless the name says it already**: "Stuttgart
  Hauptbahnhof" for DELFI's "Hauptbahnhof"; "München Hbf", "S+U Berlin Hauptbahnhof" stay. A name says its town when
  (`registry.rs`, `says_town`) the town stands in it as whole words (the town being what comes before "am", "an der",
  a bracket or a slash), or the last word of a town of several names, or an abbreviation of it with a full stop, or
  it begins with a neighbouring town's name (within 10 km, 20 km for a town of 100 stops). Austria's sets write the
  locality in front themselves; where they do not, the register's own name of the station is shown if it does.
- **Other names** (`station_names`, to find a station by): `NAME_OTHER_FEED`, what a feed that does not own the
  station calls it ("Wien Hbf" in DELFI for "Wien Hauptbahnhof"), as good to search by as the name shown; and
  `NAME_AS_WRITTEN`, the owning feed's own name where the town was put in front, which matches together with the town.

## Rides inside a region

Switzerland does not let a foreign coach carry passengers between two places inside the country (cabotage). DELFI
has such coaches with every stop (Munich, Chur, Lugano, Milan). So a region can say that rides wholly inside it are
offered only on trips of its own feeds (`Region::inland`; Switzerland with Liechtenstein says it, Germany and Austria
do not). Nothing in the importer or the router names a region: they read the table.

**The rule** (`kante_core::inland_ride`, the one place it is said): a seated ride is the stretch from boarding a
vehicle to getting off it, across every trip the traveller stays seated through. Such a ride that boards and gets
off inside a region is offered only if every trip it rides is of the region's own feeds.

- On at Basel Bad Bf in DELFI's train, seated on into the Swiss trip at Basel SBB, off at Zürich: refused. On
  abroad and off inside, or on inside and off abroad: offered, whatever the trips. A traveller found already in a
  vehicle (a plan from on board) is not judged for that ride.
- **Inside is the country's ground**: swisstopo's national outline (swissBOUNDARIES3D, every point kept), in the
  binary as `core/src/region/ch.territory`, written by `kante/scripts/territory.py`. A call is inside when its
  station is, so every boarding point of a station is on one side and a live change of track keeps the side.
  Büsingen and Campione d'Italia are holes in it (outside); Basel Bad Bf is inside; Liechtenstein is inside.
- **Not** the timetable's station country (that is registry numbering: the Swiss registry numbers stops abroad, and
  DELFI's coach stops in Switzerland have no registry id), **not** the regions' boxes (they overlap), **not** the
  stop's feed.
- **What the import writes** (`import.rs`, `mark_inland`): the region's number in the upper four bits of each such
  call's flags, and `PATTERN_INLAND` on the pattern; the same on the region's own trips that are tied to another
  feed's by in-seat continuations (on any day), since a seated ride is judged whole. No trip is made twice:
  departures, vehicles, live matching and ids are unchanged.
- **Who keeps it**: the router in every search (`raptor/src/plan.rs`, "Rides inside a region"), the server's other
  ways and change stops (`server/src/alternatives.rs`, `SeatedRide`) and `raptor-query continuations`. Whoever picks
  the two calls of a ride without the router asks `inland_ride` or `Timetable::ride_offered`.
- The rule holds between the regions that are built; with Switzerland alone nothing is marked.
- Getting off abroad and on again is two rides, each judged alone (known-bugs).

On the feeds of 14 December 2026, 6,204 trips of 1,671 patterns call inside Switzerland or Liechtenstein; the join
report lists them by feed and operator.

## The report and its limits (`join/report.rs`)

`built/join-report.txt` gives, per feed, its days (`EXPIRED` when its last day is before the build's), the stations
and boarding points it brought, stations joined by each rule, trips read, kept, cut and gone, and calls taken as
station calls or left out; then stations with a UIC number per country, pairs found and left by rule with examples,
and busy stations left unjoined: a feed's stations in another feed's country with ten or more train departures a
day within 2 km of that feed's train station. A station of a feed that owns the country itself is not counted.

`JoinReport::check` fails the build when more busy stations are left unjoined, or more pairs of trains with the same
number left as they are, than `LIMITS` allows (set from the feeds of December 2026). A feed that changed its ids or
where it cuts its trains shows up there; a single station is mended by a line in `overrides.tsv`.

## Austria's national feeds

- No set repeats another's trains: the associations' sets carry only local railways, none of whose numbers is in the
  railways' set. The railways' set has its own replacement buses, which the regions have too (joined by time).
- **Vorarlberg's buses are in the Swiss feed too**; the Swiss trips win, so most of Vorarlberg's set is gone to them,
  and at those calls the loser's platform shows the bay Vorarlberg names.
- The stop register gives every station its locality, its own name and whether it has tracks; its rows for stops
  abroad are not read. Its `extids_obb` (ÖBB's numbers of a stop) gives a station its railway number where it is
  one (docs/regions.md, "Station numbers").
- Timed connections (`transfers.txt` type 1) are guaranteed connections ("Guaranteed connections" above). The Flex sets (on-demand areas) and the portal's
  transfer points are not fetched.
