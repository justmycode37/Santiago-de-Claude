# The join: several feeds, one timetable

How `kante-gtfs` (`kante/engine/crates/gtfs/`) reads the feeds of the regions an engine is built for into one
`Timetable`, and what it does where they overlap. The code says the same at more length (`src/join/`, `src/ifopt.rs`,
`src/registry.rs`, `src/assemble.rs`); what the feeds of December 2026 gave is in [join-report.md](join-report.md).

`kante build --regions ch,de,at` runs it (the `timetable` step), prints a line, writes `built/join-report.txt` and
fails when the report is past its limits. `gtfs-import --data DIR --regions ch,de,at --out FILE` does the same by
hand, and `--train N --date D` prints every train with that number on that day, call by call, for checking.

## Building the three countries

One command from the raw files, in `kante/` (the engine built: `cd engine && cargo build --release -p kante-server`):

```sh
KANTE_REGIONS=ch,de,at KANTE_REQUIRE_REGIONS=1 scripts/fetch-data.sh && engine/target/release/kante build --data data --regions ch,de,at
```

`fetch-data.sh` brings every region's inputs under `data/raw` (a file that is there is kept, `--refresh` asks its
source again, a feed that runs out within two weeks is asked for by itself); `kante build` makes `data/built` from
those files and nothing else, and `kante serve --data data` serves it. `kante regions --regions ch,de,at` prints
every input of every step; the fetch writes each where it says (the maps `raw/de/osm/germany-latest.osm.pbf` and
`raw/at/osm/austria-latest.osm.pbf`, the registers, the terrain tiles' URL), but for those it is asked for by name:
Switzerland's terrain (`--elevation`) and every region's Wikidata pictures (`--wikidata`, the engine built). The
timetable's, which is all the `timetable` step reads:

| Under `data/` | What | From | Fetched by |
|---|---|---|---|
| `raw/gtfs/gtfs.zip` | Switzerland's timetable (GTFS, the timetable year in force) | opentransportdata.swiss, open | `scripts/fetch-data.sh` |
| `raw/atlas/` | Switzerland's boarding points | opentransportdata.swiss, open | `scripts/fetch-data.sh` |
| `raw/de/gtfs/delfi.zip` | Germany's timetable (DELFI, 30 million stop times) | opendata-oepnv.de, open | `scripts/fetch/de.sh` |
| `raw/de/registry/zhv.zip` | Germany's stops and platforms (zHV) | opendata-oepnv.de, open | `scripts/fetch/de.sh` |
| `raw/at/gtfs/mvo-rail.zip`, `mvo-vor`, `-stmk`, `-sbg`, `-ktn`, `-ooe`, `-tirol`, `-vbg`, `-linz` | Austria's timetable: the railways' set and the eight associations' (data sets 66, 52 to 58, 69) | data.mobilitaetsverbuende.at, with an account | `scripts/fetch/at.sh` (`mvo.py`) |
| `raw/at/registry/mvo-stops.csv.zip` | Austria's stop register (data set 46) | data.mobilitaetsverbuende.at, with an account | `scripts/fetch/at.sh` (`mvo.py`) |

Austria has this one source. Its account is the host's: `data/secrets/mvo.json` (`{"user": "…", "password": "…"}` or
`{"token": "…"}`), or `KANTE_MVO_USER` and `KANTE_MVO_PASSWORD`, or `KANTE_MVO_TOKEN`; it must have accepted the
portal's data licence once (`scripts/fetch/README.md`). Without it the fetch says so and fails for the region.

`--only timetable` runs the join alone: on the files of 14 December 2026, 11 feeds in half a minute and 3 GB of
memory, 5.3 million trips, `built/timetable.bin` of 642 MB and `built/join-report.txt`. The build fails when the
report is past its limits (below), and names a feed whose last day has passed.

## Order

Feeds are read one after the other in the order of the region table (`kante_core::region`): the Swiss feed first.
Each brings its stops, lines, patterns and trips after those that are there. So with Switzerland alone the file is,
byte for byte, what the importer of one feed made, and with more feeds the Swiss feed's stops, stations, patterns and
trips keep their numbers and ids. `tests/join.rs` holds it to that on a small pair of feeds; the Swiss gate does on
the real one.

Stop times are read trip by trip into compact runs (a trip is a sequence of stops, a run of times from its start
and a start: each kept once), never as one table. Germany's 30 million stop times fit in memory that way.
Widths are checked: more than 2³² rows of stop times, stops or trips, or a trip with more than 65,535 calls, is an
error that names the feed.

## Stops and stations of a feed with registry ids (`ifopt.rs`)

Germany's and Austria's feeds name stops by DHID / IFOPT: `de:08335:6554:1:2` is quay 2 of area 1 of station
`de:08335:6554`.

- **A station** is the stops that share the first three fields (`station_key_of`). A stop without such an id belongs
  to its parent's station, else it is a station of its own; its id gets the feed's prefix (`delfi:000320`), a
  registry id is kept as delivered so that two feeds' same quay is one stop.
- **`<id>_G`** is what DELFI names the second row that has an id. Where the two rows are within 250 m they are one
  stop from two sources (32,000 of them), under the id without the suffix. Where they are not (1,800: regions that
  number their stops alike, "Lochow, Abzweig" and "Grimburg, Mühlenstraße" 456 km apart), the `_G` row is a stop of
  its own under its id as delivered (`delfi:000000111101_G`), with no registry id, and of the same station only
  within 2 km (`ifopt::twin_of`).
- **A boarding point** is a stop with five fields, or with a `platform_code`, or one the registry has as a quay. Its
  label is the track the registry names the quay by ("Gleis 2" is "2"), else the platform code ("Gl. 1" is "1",
  "Bstg. 3" is "3"), else what else the registry's name says ("Steig 7" is "7"; a quay named "Bus Nord" has no
  label). The registry's track comes first because Bavaria's feed codes are not what the signs say (Memmingen's
  track 2 has the code "52"; the December 2026 feed has 765 such). Its place is the registry's where the registry
  has the quay (`PosSource::ZhvQuay`), else the feed's; and the feed's too where the registry's is more than 2 km
  from it (41 stops: an id the feed uses for something else than the registry does).
- **A stop named at the level of the station** (three fields, no platform) is the station's point with
  `Precision::Station` and no label. Nothing is invented: a train whose feed says "Singen" and no more shows no
  platform.
- **The registry** is an interface (`registry::Registry`): the Swiss atlas exports are one implementation, Germany's
  zHV (`raw/de/registry/zhv.zip`, a `;`-separated table with decimal commas) another. A quay the feed has under one
  area and the registry under another is found by its station and its last field when that is unique and within
  120 m. Without the registry's file the import says so and keeps the feed's places.

**Stop times that cannot be calls.** Two kinds, both counted in the report's lines of the feed:

- *At an entrance or a passage* (`location_type` 2, 3, 4; DELFI: 347 stop times, taxis on call that stop at
  "Taxi"): a call at its station, with the precision that says so; left out where the row has no station.
- *Where no vehicle can be* (`runs::possible_calls`): more than 20 km from the call before at more than 400 km/h.
  The feed's stop row is not where the trip goes: DELFI has rows at 0° N 25° W, and buses in the Harz with a stop
  time at a stop in Einbeck, 56 km off, a minute from the stops before and after (855 calls in 811 trips). Such a
  call is left out: the trip keeps the most calls it can make one after the other, with their times; with fewer
  than two left it is no trip. Never for the Swiss feed, whose trips are not altered.

`gtfs-import` prints what is left of such hops in the timetable it made ("hops of more than 20 km at more than
400 km/h"): none in DELFI's, ÖBB's and Wiener Linien's part.

Other things a German or Austrian feed needs: non-numeric agency ids and route types of the extended table are read
as they are (`mode_of` covers all of DELFI's); frequencies keep the 300 s minimum (DELFI's 60 s headways become
departures every five minutes, the last real one kept); `transfers.txt` rows restricted to a route or trip are counted
and left out, never turned into general ones; `pathways.txt` is not read.

**Lines.** A feed that gives no category gets one (`assemble::category_of`, [line-modes.md](line-modes.md)): the
letters the line's name begins with ("RE 5", "S3", "ICE 71", "U6"), else 101 is ICE and 102 is IC, else the mode's
plain one. ÖBB names its routes by internal codes ("A11") and the train's kind in the trip ("RJX 162"): there the
trips of a route are split into lines by kind, named by it ("RJX").

**In-seat continuations.** Besides `transfers.txt` type 4, a feed's blocks (`block_id`) give them: the block's next
trip from the same station within 15 minutes on a common day. And a train a feed gives in parts under one number
(ÖBB: RJX 162 to Kufstein, and from Kufstein on) is tied end to end where one part ends and the next begins within
30 minutes (`Builder::chain_trains`).

## 1. Which stations are the same (`join/stations.rs`)

A station of the feed being added *is* one that is there when

| Rule | When |
|---|---|
| key | both have the same registry key (`ch:1:sloid:10` in DELFI is Basel SBB) |
| override | `src/join/overrides.tsv` says `same` (and never when it says `differ`) |
| name | the same name ("Freiburg(Breisgau) Hbf" is "Freiburg (Breisgau) Hbf", "Wien Hauptbahnhof" is "Wien Hbf") within 250 m; for two train stations within 3 km, and "Feldkirch Bahnhof" is then "Feldkirch", "Böblingen Südbahnhof" is "Böblingen Süd". A train station is never, by name, a stop without trains |
| place | two train stations within 200 m of each other whose names share a word of four letters or more, when neither has another such station that close: "Weil i. S. Troppel" is "Weil im Schönbuch Troppel", "FN Stadtbahnhof" is "Friedrichshafen Stadt". Counted with the names |
| calls | trips that are the same journey call at both at the same minute, in the same place of their order: twice or more within 3 km (trains) or 400 m, once within 150 m. Finds "Basel Bad Bf" / "Basel Badischer Bahnhof" and the bus stops whose names differ |

A train station is one trains call at, or one whose registry names a quay as a track. The place rule runs before the
calls and once more after them: DELFI has one station for the trains and the buses in front of them where the Swiss
feed has two, and the buses' calls would otherwise give it to the bus stop and leave the trains' station alone.

One station of a feed is one station at most. Two keys of the same country are two stations when both come from
feeds of that country; what a feed calls a station abroad is its own (ÖBB's `ch:23016:20309` is St. Margrethen).
The calls rule needs journeys and journeys need stations: it runs up to three rounds, in which trains with the same
number may meet at stations that are only near each other (3 km).

**Whose station it is** ([contracts.md](contracts.md), 1). A joined station keeps its number. It is known by the
record of the feed that owns its country (id, name, place, key): Konstanz is `de:08335:6554` and "Konstanz", and
`Parent8003400`, the Swiss feed's id, is a `station_alias` that still finds it. Its UIC number, which only the Swiss
feed gives, stays in `Station::didok`: that is where German and Austrian stations have one (see the report for how
many).

## 2. Which trips are the same journey (`join/pairs.rs`)

- **Trains by number**: two rail trips of two feeds with the same number (digits only, zeros in front dropped: "IC
  480", "00480" and "480" are one) that call at two or more of the same stations at the same time (ten minutes'
  tolerance: feeds are not always of the same day's planning) on a common day. A number of more than five digits is
  not a train number (DELFI's "1100077" on the Schönbuchbahn): such a train is told by its times.
- **One shared call** is enough for trains with the same number when one of the two ends or begins there, within
  two minutes: a train one feed cuts where the other does not call. Such a pair only ever gives the end of one to
  the other (below).
- **Twice in one feed**: DELFI has some trains from two operators, with the same number, calls and times (2,071
  pairs in December 2026). The later one loses the days both run; the one that names more platforms is kept.
- **Everything else by time**: two trips of the same mode that call at two or more of the same stations within two
  minutes, in the same order, on a common day, and are the same line by name or share at least four calls that are
  most (60 %) of the shorter one. Trains come here only when one of the two has no number.

A run past midnight that one feed counts to the day before is found a day apart.

**One place, two stations.** Stations of different feeds within 300 m of each other that are not one station (the
bus stop in front of a station, which the other feed has as a bay of the station; a bus station one feed has as two)
count as the same call when the times are within 45 seconds. That does not join the stations; it lets two journeys
that begin there be seen to begin together. On the December 2026 feeds it took the bus pairs left as they are from
4,800 to 1,100 (and "An end within the other's run", below, took them on to 1,072).

## 3. Who carries what (`join/cut.rs`)

Per pair, stretch and day one feed's trip is kept.

- **The Swiss feed's trips are never touched**: they win wherever they run, also abroad.
- **Between two other feeds** the feed that owns the country the stretch is in wins (a hop belongs to the country it
  leaves; where neither owns that, the one it enters; else the earlier feed).
- **The loser keeps** the days the winner does not run (it runs whole on those, under its own id) and the stretches
  the winner does not cover: a *piece*, a trip of its own with the flag `TRIP_PIECE` and the id
  `<feed>:<trip id>#<from>-<to>` (the calls in the feed's trip). `Timetable::trip_raw_id` gives the feed's id back.
- **One ride**: where a piece meets the trip that carries on, an in-seat continuation ties them on the days both
  hold. RJX 162 is ÖBB's trip to Feldkirch and the Swiss feed's from there, and a traveller sees one train.
- **Aliases**: the losing trip id is an alias on every trip that stands for a stretch of it (`from`..`to` in that
  trip, on the days it does: the service date of the trip that is kept) and on its pieces. Live data that names the
  losing id finds the trip.
- **Times are never mixed**: every call is one feed's.
- A pair is cut only where a continuation can tie it: at each end of what the two share, one of them begins or ends.
- **An end within the other's run.** Where neither ends, trains with the same number are still one when the
  loser's end beyond what they share lies within the winner's run: the winner runs through that time, and the
  loser's stations there lie on its way (between the two calls of the winner around their time, the way by them no
  more than half as long again, and 5 km). The losing trip is then gone to its end, with the call the winner does not
  make. EC 197 is the Swiss feed's Zürich to Bregenz without a call at St. Margrethen; DELFI's Zürich to St.
  Margrethen is that train, and of DELFI's St. Margrethen to Lindau only Bregenz to Lindau is left, tied to the Swiss
  trip at Bregenz.
- **… of a journey found by its times** (a bus: no number says the two are one). The same, more narrowly: the
  loser's end is the winner's when every call of it is at a place the winner calls at on that side of what they
  share (the same station, or one within 300 m), whatever the minute. That is the bus the Swiss feed ends at
  "Bregenz, Bahnhof" at 08:04 and Vorarlberg's at "Bregenz Bahnhof", 18 m away, at 08:05; or the one DELFI has three
  minutes earlier than the Swiss feed at its first three stops in Waldshut and at the same minute from the fourth.
  On the feeds of December 2026 that is 300 pairs (235 of the Swiss feed's with Vorarlberg's, 64 with DELFI's).
- What is left (two journeys that share a stretch in the middle of both and go different ways at both ends) stays
  as it is and is counted. For buses that is 1,072 pairs of the Swiss feed's with DELFI's, 76 on-demand ones and
  820 with Vorarlberg's. Each was measured on 14 December 2026 by how far the calls only one of the two has lie
  from the other's calls at that end (of the two trips the nearer, of the two ends the worse):
  - **more than 1 km: 755 of DELFI's, 232 of Vorarlberg's.** Two buses. One comes from Meßkirch and the other from
    Pfullendorf, 13 km apart, and they run the last stops into Wald at the same minutes; school buses from two
    villages; a line's two branches.
  - **300 m to 1 km: 269 of DELFI's, 526 of Vorarlberg's, the 76 on-demand ones.** Open. Some are one bus whose
    feeds place its end apart (all 76 on-demand pairs: Krauchenwies "Bahnhof" and "Busbahnhof", 875 m, lines 103
    and 106), some a short run beside a long one (Vorarlberg's ends at "Rankweil LKH", the Swiss feed's runs on to
    Feldkirch). Telling them apart needs more than a distance.
  - **within 300 m: 48 of DELFI's, 62 of Vorarlberg's.** The Swiss trip begins or ends inside the other's run,
    minutes off its times there. The other trip would have to be cut at a call the two do not share at the same
    time, and a Swiss trip is never touched.

**The loser's platform.** A trip that wins abroad often does not say where it stops: the Swiss feed names Feldkirch
and München Hbf without a platform, and the other feed's copy of the train, which is gone, named it. Where a
stretch is lost, the calls the two share are kept with it, and the loser's boarding point goes with the winner's
call as `Timetable::call_stops` (trip, position, stop, days): only where the winner names none there, the loser's
feed is the country's own and the winner's is not, and the two stops are of one station. The trip's own stop stays
what the route begins and ends at; `kante serve` shows the other one at that call (`App::call_quay`: journeys, a
trip's calls, departures). RJX 162 arrives at Feldkirch on track 5 as Austria's railways say. 36,133 calls on the
feeds of December 2026; on days the other feed's trip does not run, the call says nothing.

## Rides inside a region (`assemble.rs`, `mark_inland`)

Switzerland does not let a foreign international coach carry passengers on a route wholly inside the country
(cabotage; the Federal Office of Transport's page on international coach services). DELFI has those coaches with
every stop: Munich, Lindau, Chur, Lugano, Milan. The Swiss national timetable is the list of what may be ridden
inside Switzerland. So:

**A region can say that rides wholly inside it are offered only on trips of its own feeds** (`Region::inland` in
the region table; Switzerland with Liechtenstein says it, Germany and Austria do not). On a trip of another
region's feed a passenger may get on outside and off inside, on inside and off outside, or ride through; not get
on and off inside. Nothing in the importer or the router names a region: they read the table.

- **Inside is the country's ground**: the national outline, swisstopo's swissBOUNDARIES3D (January 2026, layer
  `TLM_LANDESGEBIET`: Switzerland's 52,084 points with its two holes, Liechtenstein's 2,541), in the binary as
  `core/src/region/ch.territory` (440 kB; `kante/scripts/territory.py` writes it from swisstopo's archive, every
  point kept, about a metre off). A call is inside when its station is (its stop's position where the station
  has none): every boarding point of a station is on one side, so a change of track in live data, which keeps the
  station, keeps the side. On the feeds of 14 December 2026 this decides 5 boarding points otherwise than their
  own positions would (of 4 stations by the line, at Thayngen and Geneva among them). No download at build time.
- **Why not the stop's country as the timetable has it** (`station_country`): that is the registry's numbering,
  not ground, and right for what reads it (search, the join's owner of a station). The Swiss registry numbers
  13,742 stops abroad that the Swiss feed serves (`ch:1:sloid:…` for Zell im Wiesental, Tirano, Jestetten,
  Büsingen, Campione d'Italia) and every stop in Liechtenstein; and the stops this rule is about, DELFI's coach
  stops in Switzerland, have no registry id at all ("Zurich Bus Station", "Basel SBB (Meret Oppenheim-Street)",
  "Chur train station", "Lugano (Via Ciani)": 18 of them, and "Vaduz, Rheinparkstadion"). **Not the regions'
  bounding boxes**: they overlap by design. **Not the stop's feed**: the coach stops are DELFI's.
- **At the border**, each from the stops' real positions (`territory.rs`, tests):
  - *Basel Badischer Bahnhof* is on Swiss ground, run by Germany's railway: inside. DELFI's leftover copy of a
    train does not carry from Basel SBB to Basel Bad Bf; from Basel Bad Bf to Freiburg it does.
  - *Konstanz and Kreuzlingen*: Konstanz outside, Kreuzlingen inside, the stop "Kreuzlingen, Hauptzoll" 54 m from
    the line inside. A DELFI bus from Konstanz carries to Kreuzlingen, and not between two stops of Kreuzlingen.
  - *Büsingen* is Germany with Switzerland all around: a hole in the outline, outside, whatever its Swiss numbers
    say. So is *Campione d'Italia*.
  - *Liechtenstein* is in the region and inside: Vorarlberg's set does not carry from Buchs to Schaan, or within
    Liechtenstein (the lines are in the Swiss feed). From Feldkirch to Schaan it does.
  - Positions a feed has wrong by the border decide as they are: one German stop lies 171 m inside (Lörrach,
    Königsberger Straße, in the Eiserne Hand), two Swiss-numbered ones of DELFI's just outside (Randegg, Murbach).
- **The rule holds between the regions that are built.** A timetable without Switzerland has no trip of
  Switzerland's to ride instead: nothing is marked. A timetable of Switzerland alone has no other feed: nothing is
  marked, and the file is the old one but for the schema's digit.
- **What the import writes** ([contracts.md](contracts.md), "Rides inside a region"): the region's number on each
  such call, a mark on the pattern; and the same on the calls inside of the region's own trips that are tied to
  another feed's by in-seat continuations (on any day), since a seated ride is judged whole. No trip or pattern
  is made twice: departures, vehicles, live matching and ids see what they saw.
- **The rule**: A seated ride is the stretch from boarding a vehicle to getting off it, across every trip the
  traveller stays seated through. Such a ride that boards and gets off inside a region is offered only if every
  trip it rides is of the region's own feeds.
  (`kante_core::inland_ride`, the one place it is said.) So on at Basel Bad Bf in DELFI's train, seated on at
  Basel SBB into the Swiss trip, off at Zürich: refused, as off at Basel SBB is. On at Zürich in the Swiss train,
  seated on at Basel SBB into DELFI's trip, off at Basel Bad Bf: refused too. On at Basel Bad Bf in DELFI's
  train, seated on into a trip that ends abroad, off there: offered, the ride does not end inside. On abroad and
  off inside, or on inside and off abroad, it is offered whatever the trips.
- **A traveller found in a vehicle** (a plan from on board): nobody knows where they got on, so the ride they sit
  in is not judged. Every ride after it is.
- **A duplicate the join did not pair is harmless inside**: the Swiss feed's trips always win ("Who carries
  what"), so what is left of another feed's copy of a Swiss train is its days the Swiss trip does not run (all of
  DELFI before the Swiss year begins) and the pairs left as they are. Those carry across the border, and not
  between two Swiss stations.
- **Off abroad and on again is two rides.** Lugano to Como and Como to Chur on two coaches is across the border
  twice, and offered: that is what the rule says. It also lets a vehicle be left abroad and caught again there,
  where it waits as long as a change at the stop takes. 438 trips of 40 patterns go in, out and in again (the
  Schaffhausen buses by Büsingen, the S9 by Jestetten and Lottstetten): all of them lines the Swiss feed has
  itself, whose own trip is the better journey. No coach does: their Swiss stops follow one another.

On the feeds of 14 December 2026, 6,204 trips of 1,671 patterns call inside (of 5.3 million trips), 3,875 trips of
875 patterns twice or more: those lose rides. By operator, trips that call inside twice or more: Lörrach's buses
882, SBB 787 (DELFI's copies of Swiss trains on days the Swiss feed has none), DB Fernverkehr 472, Landkreis
Konstanz 273, THURBO 226, Schaffhausen's buses 217, ÖBB 199 in DELFI and 28 in Austria's railways' set,
SBG-Waldshut 184, SBB GmbH 155, LIECHTENSTEINmobil 123 (Vorarlberg's set), FlixBus 109, DB's code-share trains 90,
SBG-Villingen 85, European Sleeper 29, DB Regio 14. The join's report lists them
(`rides inside ch are its own feeds' alone`), and `gtfs-import --check timetable.bin --inland OPERATOR|all` prints
the patterns with the calls inside in brackets.

Ten of those patterns (54 trips) are pieces: the stretch of a train or bus of the Swiss feed that only the other
feed has, with two calls inside (DELFI's S6 from Basel Bad Bf to Basel SBB on days the Swiss trip ends at the Bad
Bf; LIECHTENSTEINmobil's 12 from Buchs to Gams). Who stays seated from the Swiss trip rides them, and gets off
inside if they got on abroad; who got on inside, on the Swiss trip or on the piece, gets off outside.

What the rule changes in Swiss answers, measured: the 396 Plan requests of `kante/tools/compare/same-requests.jsonl`
on a three-country timetable with the Swiss 2026 year, the same files served with the router's rule off and on.
379 answers are the same, one differs in `realtime` alone, 16 change. In eleven the answer without the rule had a
ride inside Switzerland on a DELFI trip (FlixBus N106, N76, 076, N401 and N508, and one train, DELFI's "DRF" from
Aarau to Göschenen on its way to Milan, which the Swiss feed does not have); in five such a ride had only decided
which journeys were kept (Plan/0078, 0102, 0124, 0201, 0338), and with the rule those five have the rides of the
engine that has Switzerland alone. With the rule no ride of the 396 answers gets on and off inside on another
feed's trip. One answer goes abroad to get on: Thurgau to Bregenz by train and from there on the night coach to
Lausanne (Plan/0248), an international ride.

## The report and its limits (`join/report.rs`)

Per feed: its days (and `EXPIRED` when its last day is before the build's: the build warns, and the country is not
silently empty of trains), stations and boarding points it brought, stations joined by rule, trips read and in the
timetable, stop times taken as calls at the station or left out, trips gone, cut and kept on fewer days. Then: stations with a UIC number per country; pairs found, joined
and left by rule, feeds and mode, with examples; stations of one feed in another feed's country that did not meet
that feed's, have ten or more train departures a day and lie within 2 km of a train station of that feed (without
one, that feed does not have the line: the Außerfern railway is in DELFI and not in Austria's railways' set). A
station of a feed that owns the country itself is not counted (Austria's local railways, below).

`JoinReport::check` fails the build when more busy stations are left unjoined, or more pairs of trains with the same
number are left as they are, than `LIMITS` allows. A feed that changed its ids or where it cuts its trains shows up
there; a single station is mended by a line in `overrides.tsv`.

## Austria's national feeds (imported on 14 December 2026)

Mobilitätsverbünde Österreich publishes the country in ten files behind an account that has accepted its data
licence (`scripts/fetch/at.sh`, `mvo.py`; `region/at.rs` lists them): the railways' set (`mvo-rail`: ÖBB, WESTbahn,
Raaberbahn, Montafonerbahn and the foreign railways' trains in Austria; 20,318 trips, every train with its number,
"RJX 162"), eight sets of the transport associations (`mvo-vor` 171,663 trips, `-stmk` 138,052, `-tirol` 28,972,
`-vbg` 23,673, `-sbg` 20,950, `-ktn` 16,743, `-ooe` 16,415, `-linz` 13,601) and the stop register they are all made
from. All run from 13 December 2026 to 11 December 2027. What the files are, and what follows:

- **Ids are IFOPT** (`at:49:1349:0:4`, five fields for a quay; rows with four are entrances and passages), the same
  quay under the same id in every set and in Wiener Linien's own feed. A station an earlier feed has is met by key
  (1,351 stations of the eight regional sets), and where two sets of the country both have a key, the key decides
  (`keys_differ`).
- **No set repeats another's trains.** The associations' sets have trains, but only the local railways': Stern &
  Hafferl (928 trips, Upper Austria), Graz-Köflacher Bahn (552) and Steiermarkbahn (261), Salzburger and Pinzgauer
  Lokalbahn (303), NÖVOG (283), Zillertalbahn (56); none of their numbers is in the railways' set. So nothing has to
  win between `mvo-rail` and a regional set, and one pair of trains in all was found twice (in `mvo-rail` itself).
  The railways' set has 2,352 bus trips of its own (buses in place of trains, "SV 113"), which the region has too:
  368 pairs joined, 24 left. Between two associations a handful of buses that cross a province's border are in
  both (6 pairs joined, 17 left).
- **The check of busy unjoined stations** counts a feed's stations *in another feed's country*. A station of a
  feed that owns the country itself is not one: Gmunden Seebahnhof (the Traunseetram) or Salzburg Itzling (the
  Lokalbahn) have 100 trains a day, lie within 2 km of an ÖBB station and are in no other set. Counted as before,
  they were 32 "unjoined" stations and stopped the build.
- **ÖBB's open file and Wiener Linien's own are not read** (since 14 December 2026: not in the region table, not
  fetched). One source for one thing: their journeys are in the national sets.
  - ÖBB's file of 2026 ran out on 12 December 2026 and none for 2027 is published; the railways' set is this
    week's.
  - Wiener Linien's 141,490 trips are in the Eastern Region's set but for 1,742 (139,748 there: every underground
    trip, 1,545 fewer tram trips, 197 fewer bus trips, the line 49B not at all). The two name 4,129 quays alike, at
    the same places to the metre. The region's set alone has the signs of 374 platforms in Vienna ("1" and "2" at
    the underground, "A"–"K" at the bus stations), a floor for every row, 5,986 ways inside the stations and the
    entrances; its names say the town ("Wien Karlsplatz"). Wiener Linien's own has none of that, and what it has
    more is the colours of its lines (276 routes against 5) and nine bus stops. Loaded together, the join took
    141,293 of Wiener Linien's trips for the region's and left 6,819 pairs double (a tram that turns short in one
    file): so one of them goes, and it is the one without platforms.
- **Vorarlberg's buses are in the Swiss feed too** (30,287 pairs by time). The Swiss feed's trips are never
  touched, so 22,803 of the association's 23,673 trips are gone to them, and at those calls the Swiss feed's stop
  shows the bay Vorarlberg's names (section 3, "The loser's platform"). The stations are
  Austria's: 1,765 of the Swiss feed's stops there met them by name and place, 149 by calls.
- **The stop register** (`raw/at/registry/mvo-stops.csv.zip`, read by `registry::Zhv::parse_at`): 39,917 Austrian
  stations and their quays. The feeds' quays are the register's, at the register's places (of 68,052 boarding rows
  in the nine sets 65,448 are register quays, median distance 0 m, 85 further than 20 m), so it places nothing anew
  and a position stays marked as the feed's. It gives every station its locality (`hst_gem_name`: the place the
  name begins with, 8,525 of them, where Austria has some 2,100 municipalities), its own name of the station, and
  which stations
  have tracks. Its rows for stops abroad (27,000 Swiss, 26,000 German) are not read: those are their countries'.
  `extids_obb` holds the numbers ÖBB's systems know a stop by (8100085 Klagenfurt Hbf); see the report for what
  they cover.
- **Names.** The sets write the locality in front as the register does, so of 34,519 stations with a locality
  34,304 have a name that says it and stay as written. For the rest (215: "Altlenzing Starzing" in Alt-Lenzing, "Unterstiftung Bundesstraße" in
  Bad Leonfelden, eight Viennese stops without "Wien") the register's name of the station is shown where it says
  the town ("Alt-Lenzing Starzing"), and the feed's is kept as another name.
- **Transfers.** `mvo-rail` has 2,766 generic minimum times and 4,967 rows between two trips; rows of type 1 (a
  timed connection: 115,986 in `mvo-vor`, 157,292 in `mvo-stmk`) are counted, not read.

Plain GTFS is fetched, not the Flex sets (on-demand areas, which the importer does not read). The portal's file of
88 "transfer points" (`exchangepoints.csv`: stations where two journey planners hand over, with a waiting time) is
not a timetable input and is not read.
