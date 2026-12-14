# Contracts

The small shared interfaces the streams of [plan.md](plan.md) build on side by side. Binding: change one here first
(a small hand-in of its own, by its owner or with the owner's word), then the code. Everything is additive: an engine
built for Switzerland alone answers as before (only `GetMeta` says more), and the app does nothing new yet.

| # | Contract | Where | Owner | Built on by |
|---|---|---|---|---|
| 1 | Feed table, feed of a trip, stop and station | `K/core/src/timetable.rs` | X | A fills; B, C, T read |
| 2 | Ids across feeds; aliases | `K/core/src/timetable.rs` | X (rule), A (fills), C (resolves) | C, H |
| 3 | Station key and country; a boarding point's precision and provenance | `K/core/src/timetable.rs` | X | A fills; T, C read |
| 4 | Regions and the raw layout | `K/core/src/region.rs`, `region/{ch,de,at}.rs` | X (types), each stream its lists | A, C, D, F, J |
| 5 | Build steps' inputs, `--regions` | `K/server/src/{manifest,build}.rs` | D (X added the skeleton) | A, D, F |
| 6 | Fetching per region | `kante/scripts/fetch-data.sh`, `kante/scripts/fetch/` | A | A, D, F, J |
| 7 | API additions and field numbers | `kante/proto/kante/v1/engine.proto` | X | all |
| 8 | Regions in the app | `src/regions.ts` | X; G uses | G, H, I |
| 9 | Station identity in the app | `src/station-id.ts` | X; H uses | H, I, G |
| 10 | Platform source and tiles | `src/platform-source.ts`, this file | X (interface), T (engine), H (app) | T, H, G |
| 11 | Conformal frame, sparse `TiledGrid`, walk/shapes caches | `K/core/src/geo.rs`, `geo/grid.rs`, `K/walk/`, `K/shapes/`, `K/link/` | E | B, C, D, F |

`K/` is `kante/engine/crates/`.

## 1. The timetable of several feeds

`TIMETABLE_SCHEMA` is `timetable-v7` (v3: new fields in the header; v4: C's flat layout, read in place; v5: A's three
arrays at the end; v6: A's four more after them, "Names and towns" below; v7: A's marks for "Rides inside a region"
below, in bits that were zero. Each time `kante build` makes `timetable.bin` again, and with it the links, shapes
and search index, once). The arrays that were there have the layout they had.

| What | How | Swiss feed today |
|---|---|---|
| Feed table | new `Timetable::feeds: Vec<Feed>`: `id`, `name`, `version`, `countries`, `start_date`, `end_date`, `attribution`, `timezone` | one entry, `id` "ch", from `region::CH.feeds[0]` and the feed's own days |
| Feed of a trip | `Trip::feed: FeedIdx` (u8): the record's padding byte, always zero until now, renamed. Same bytes, no change to `Arr<Trip>` | 0 |
| Feed of a stop | new side array `stop_feed: Arr<u8>` | all 0 |
| Feed of a station | new side array `station_feed: Arr<u8>`: the feed whose station it is | all 0 |
| Station key | new side `station_keys: Strs`: the registry id as delivered (`ch:1:sloid:7000`; the first three fields of a DHID or IFOPT), "" where none. `Station::didok` stays beside it | the row's SLOID, else its id's, else the one its Swiss DiDok number is; "" for a station abroad known by number |
| Station country | new side array `station_country: Arr<[u8; 2]>`, lowercase ISO 3166-1 alpha-2, `[0, 0]` unknown | the key's prefix, else the UIC number's country code |
| Boarding point's registry id | existing `Stop::sloid` reused, not renamed: SLOID, quay DHID, IFOPT, "" | as before |
| Precision | existing `Stop::precision` (`Edge`, `EdgeAtStation`, `Station`), unchanged | as before |
| Provenance of the position | new side array `stop_source: Arr<PosSource>`: `Unknown`, `Feed`, `Atlas`, `ZhvQuay`, `Osm`, `Override` | `Atlas` (edge or sector centroid), else `Feed` |
| A losing duplicate's trip id | new `trip_aliases: Arr<TripAlias>` (`id` raw, `trip` kept, `service` days or `NONE`, `from`..`to` the stretch of the kept trip, `feed`, `days`: the losing trip's service date minus the kept trip's, added by A in stream A's live-data round), sorted by `(trip, feed, from)` | empty |
| A station's other ids | new `station_aliases: Arr<StationAlias>` (`id`, `station`, `feed`), sorted by `(station, feed)` | empty |

Rules:

- **Read through the methods** (`trip_feed`, `stop_feed`, `stop_source`, `station_feed`, `station_key`,
  `station_country`, `feed`, `aliases_of_trip`, `aliases_of_station`, `trip_raw_id`): a side array left empty (tests,
  hand-made timetables) answers as one feed does. Do not index the side arrays directly.
- **Feed 0 is the Swiss feed** wherever Switzerland is loaded; its stops, stations and trips come first and keep
  their indices and ids (plan, 1). `FeedIdx` is a u8: at most 255 feeds.
- **Ids** (`Timetable::feed_scoped_id`, `trip_raw_id`): feed 0's ids are as delivered. In every other feed, a trip,
  line, agency or stop id is `<feed id>:<id as delivered>`, except a stop or station id that is a registry id (starts
  with a country and a colon: `de:…`, `at:…`), which is kept as delivered so that the same quay in two feeds is one
  stop. A station's `gtfs_id` is its registry key where it has one (`de:11000:900003201`), so the API's id is
  `st:de:11000:900003201`. `Feed::id` is `[a-z0-9-]+`, never two letters followed by nothing else for a non-Swiss
  feed (so a feed prefix cannot be taken for a country: "delfi", "mvo-rail", "mvo-vor").
- **Aliases** hold ids *as the losing feed gives them* (no prefix), in `strings`. C's id maps index trips, trip aliases
  and station aliases together; a link or a saved journey that holds a losing station id keeps resolving.
- **A train cut differently by two feeds** ([feed-profile.md](feed-profile.md): the Swiss feed cuts at the border,
  DELFI where the operator changes) is stitched by stretches: a losing id has one alias for each kept trip that
  stands for a stretch of it (`from`..`to` in the kept trip's pattern), and what is left of the losing trip is a trip
  of its own. `Trip::gtfs_id` stays unique in the timetable: a piece left of a cut trip gets an id of A's making and
  an alias from the feed's id, and `trip_raw_id` is A's to extend for it.
- **Station keys** ([feed-profile.md](feed-profile.md)): German stops are grouped by the first three DHID fields with
  DELFI's `_G` suffix dropped, which `station_key_of` does (`de:06412:10_G` and `de:06412:10:20:1` are
  `de:06412:10`); ids that are no registry id (numbers, typos, capitals as `NL:`) have no key and get the feed's
  prefix. Ids barely overlap between feeds (170 SLOIDs in DELFI, ÖBB's `Pat:` parents): the stations the Swiss feed
  knows by UIC number (`Parent8001093`) meet DELFI's by place and name, and their Swiss-feed ids live on in
  `station_aliases`.
- `Timetable::start_date` / `n_days` span every feed; `Feed::start_date` / `end_date` are each feed's own.
  `feed_version` stays the first feed's.
- Not decided here, A's: where non-Swiss stops are laid out (the side arrays are per item, so any order works), the
  join's override file, the report.
- Later moves of `stations` / `stops` into mapped arrays (B, C: plan, 5) keep these fields' meaning; the side arrays
  are mapped already.

What A's importer fills in, and the two things it added to X's file ([join.md](join.md) says how):

- **A piece of a cut trip** has the flag `TRIP_PIECE` (8, new in `Trip::flags`, in `K/core/src/timetable.rs`) and the
  id `<feed id>:<trip id as delivered>#<from>-<to>`, `from` and `to` being the calls in the feed's trip.
  `trip_raw_id` takes prefix and suffix off (that is its only change). A trip that lost nothing, or runs whole on the
  days its twin does not, has the id it always had.
- **Aliases**: the losing id is on the kept trip for the stretch it stands for (`from`..`to` in the *kept* trip's
  calls, `TripAlias::WHOLE` to its end) and on every piece (`0..WHOLE`). `service` is the days it holds as the kept
  trip counts them (its service date), `NONE` for every day the kept trip runs; `days` is what a date of the losing
  feed is shifted by to be the kept trip's (a train one feed counts to the day before: −1). One losing id can have several
  aliases on a day (the Swiss trip to the border, the piece beyond): C picks by stretch.
- **Station records** follow the rule above: a joined station has the id, name, place and key of the feed that owns
  its country, and `Station::didok` of whichever feed gave one. Swiss-feed stations abroad therefore change name and
  `gtfs_id` when their country's feed is loaded ("Singen (Hohentwiel)", `de:08335:…` instead of `Parent8014281`),
  which stays an alias. Their index does not change.
- **Stops**: a registry id is the stop's `gtfs_id` and `sloid` as delivered; a stop both feeds name by the same
  registry id is one stop (the first feed's). A stop named at the level of the station is `Precision::Station` with
  an empty label. `stop_source` is `ZhvQuay` where zHV placed it.
- **Continuations** also tie a kept trip to the piece that carries on (and the other way), the trips of a `block_id`,
  and a train one feed gives in parts under one number. Their two stops are at one station but need not be one stop
  (and, for a bus that begins at the stop in front of a station in one feed and at the station in the other, are
  within 300 m of each other).
- **Line colours** (T's decision, [tiles.md](tiles.md)): new `Timetable::line_colors: Arr<[u8; 8]>`, per line
  `[1, r, g, b, 1, r, g, b]` (the line's colour, the colour of text on it; a 0 in front where there is none), read
  through `Timetable::line_color(l) -> (String, String)` (`RRGGBB` or empty). From the feed's `route_color` /
  `route_text_color`, without what GTFS takes for none (white with black text). **Empty for the Swiss feed's lines**
  and an empty array for Switzerland alone, so Swiss answers are as they were. In the answers: `Line.color` = 120,
  `Line.text_color` = 121 (`engine.proto`; `model::LineBadge`, `wire.rs`); an empty string is not written, so a
  Swiss answer has the bytes it had.
- **Sector signs** (T's decision): new `Timetable::sector_points: Arr<SectorPoint>` (`stop`, `pos`, `name` of up to
  four bytes), sorted by `(stop, name)`, read through `Timetable::sector_points_of(stop)` and `SectorPoint::name()`.
  ATLAS's sector points of the Swiss stations, on the first boarding point with the SLOID they belong to: 4 119
  signs in the 2026 data. No other source gives any, so the array only grows with ATLAS.
- **A boarding point's floor** (T's decision): new `Timetable::stop_levels: Arr<i8>`, per stop the floor its feed
  gives it (`stops.txt`'s `level_id` through `levels.txt`'s `level_index`) in half floors as `walk::Level2` counts
  them, `LEVEL_NONE` where the feed says nothing; read through `Timetable::stop_level(s) -> Option<f32>`. DELFI gives
  192 306 of its boarding points a level (of its 231 232 rows with one, 13 827 are not the street), ÖBB 3 636,
  Wiener Linien none. The
  Swiss feed's stops have none and the array is empty for Switzerland alone. The tiles step
  (`server/src/tiles.rs`) takes the map's floor first (the links, as before) and the feed's where the map has none.
- **A boarding point's place and bearing** (T asked): the place is the quay's own wherever a source has it (ATLAS;
  zHV per quay; the feed's `stops.txt` for ÖBB, Wiener Linien and what zHV lacks), `stop_source` says which. A
  German stop named at the level of the station stays `Precision::Station`. No source but ATLAS gives a bearing:
  `Stop::compass` is -1 for every stop that is not Swiss (tiles.md, 4, proposes the links' side of the street).
- **`TIMETABLE_SCHEMA` is `timetable-v5`** for these three arrays, the last three of the file. Every stream's
  `timetable.bin` and what is derived from it builds once more. The Swiss-only file is the v4 one-feed file byte for
  byte after the schema name up to the old file's description, plus 65 968 bytes (2026 data: the signs and the
  three descriptions, colours and floors being empty).
- **`Line::category`** of other feeds than the Swiss: [line-modes.md](line-modes.md)'s rule. `Line::name` of an ÖBB
  train is its kind ("RJX"), the feed's route name being an internal code.
- **Stops of a feed that are not what their id says** ([join.md](join.md), "Stop times that cannot be calls"):
  DELFI's `<id>_G` row is the stop `<id>` only within 250 m of it, else a stop of its own with the id as delivered
  and the feed's prefix (`delfi:000000111101_G`, `delfi:de:14730:13523_G`), no registry id. A stop time at an
  entrance is a call at its station; a call no vehicle can make (20 km off at over 400 km/h) is not in the trip, so
  a trip of DELFI's may have fewer calls than its feed gives it (855 calls of 128 million). C: a live message for
  such a call names a stop the trip does not have.

### Names and towns (`timetable-v6`)

Four arrays after v5's, each empty in the timetable of Switzerland alone (that file is the v5 file plus their four
descriptions, 144 bytes; Swiss stations' names, ids and bytes are what they were). Read through the methods.

| What | How | Filled |
|---|---|---|
| A station's town | `station_towns: Strs`, per station, "" where none; `Timetable::station_town(st) -> &str` | yes |
| A station's other names | `station_names: Arr<StationName>` (`name` in `strings`, `station`, `feed`, `kind`), sorted by `(station, kind, feed)`; `Timetable::station_alt_names(st) -> &[StationName]`, the text is `tt.str(n.name)` | yes |
| The other feed's platform at a call | `call_stops: Arr<CallStop>` (`trip`, `pos`, `stop`, `service` days or `NONE`, `feed`), sorted by `(trip, pos, service)`; `Timetable::call_stops_of(trip)`, `call_stop_on(trip, pos, date)` | filled (empty for Switzerland alone); `kante serve` shows it |
| The least time of a change at a stop that stands for a station | `stop_change_secs: Arr<u16>`, per stop, 0 for none; `Timetable::stop_change_secs(s) -> u16` | filled (empty for Switzerland alone); the router reads it |

- **The town** is the municipality of the station's row in its country's registry: zHV's `Municipality`, without
  what follows a comma ("Suhl, Stadt" is "Suhl"; "Frankfurt am Main", "Neumarkt i.d. OPf." stay as written). 239 425
  of DELFI's 242 620 stations have one. In Austria it is the locality of the national stop register
  (`hst_gem_name`: the place a stop's name begins with, "Schüttdorf" for a stop in Zell am See; all 39 917 Austrian
  stations of the register have one). Swiss stations have none (their names say the place: "Zürich, Paradeplatz"). A station two feeds have
  takes the town of the feed that owns it, else the other's.
- **The name shown** (`Station::name`, what `station_name` returns and every answer carries) is the owning feed's
  name, and for a station with a town **the town, a space and the name as written, unless the name says the town
  already**: "Stuttgart Hauptbahnhof" for DELFI's "Hauptbahnhof", "Wien Karlsplatz" for Wiener Linien's
  "Karlsplatz", "München Karlsplatz (Stachus)", "Emmerthal Kirchohsen, Hauptstraße"; "München Hbf", "Köln Hbf",
  "Stuttgart-Vaihingen", "S+U Berlin Hauptbahnhof" stay. 82 156 German names (34 %) and all 1 734 of Wiener Linien's
  own feed in Vienna get the town. Austria's national sets write the locality in front themselves ("Wien
  Karlsplatz", "Linz/Donau Hauptbahnhof"): there, for the 215 names that do not say it, the register's own name of
  the station is shown where that does ("Alt-Lenzing Starzing" for the feed's "Altlenzing Starzing"), and the
  feed's stays as a name as written. By region between none (Berlin, Frankfurt, Cologne: the names say the town) and nearly
  all (Stuttgart, Munich, Hamburg: names written for the town's own people).
  A name says its town when (`K/gtfs/src/names.rs`, `says_town`, with its tests):
  1. the town's name stands in it as whole words, the town's name being what comes before "am", "an der", "i.d.",
     a bracket or a slash ("Frankfurt (Main) Hbf" says Frankfurt am Main; "Stuttgarter Straße" does not say
     Stuttgart): 146 000 of the 157 269 names that say their town;
  2. or the last word of a town of several, or one half of a town of two names, of five letters or more ("Homburg
     Bahnhof" in Bad Homburg v. d. Höhe, "Schwenningen Bahnhof" in Villingen-Schwenningen);
  3. or an abbreviation of it with a full stop ("Sindelf. Mercedes-Benz", "Riedhof (b. Seubersd.)", "Lüd.,
     Brügge"), or its letters and a hyphen in front ("MA-Friedrichsfeld");
  4. or it begins with the name of another town whose stops lie within 10 km (their middle), or within 20 km for a
     town of 100 stops or more: it is named after the town next door ("Göttingen Siekanger" in Rosdorf, "Halle
     (Saale), Brachwitzer Str." in Petersberg, "Leipzig/Halle Flughafen" in Schkeuditz).
  What the rule cannot know: a stop in a village that is part of a municipality reads "Gauting Stockdorf",
  "Karlsruhe Grötzingen" (right, and how the national planners write it), and the station at Stuttgart's airport,
  which DELFI calls "Flughafen/Messe", reads "Leinfelden-Echterdingen Flughafen/Messe" (right, and not what people
  type: no feed here names Stuttgart in it).
- **Other names** are names to find the station by, each with the feed that writes it and a `kind`:
  - `NAME_OTHER_FEED` (0): what a feed that does not own the station calls it. "Wien Hbf" (DELFI) for ÖBB's "Wien
    Hauptbahnhof", "Freiburg(Breisgau) Hbf" (the Swiss feed) for DELFI's "Freiburg Hauptbahnhof", "Stuttgart Hbf"
    (the Swiss feed) for "Stuttgart Hauptbahnhof", "München Hauptbahnhof" (ÖBB) for DELFI's "München Hbf". A name
    of the whole station: as good to search by as the name shown. 3 919 names at 3 913 stations.
  - `NAME_AS_WRITTEN` (1): the owning feed's own name where the name shown has the town in front ("Hauptbahnhof"
    for "Stuttgart Hauptbahnhof"). 83 713. Hundreds of stations share such a name, so it is no name to rank a
    station by on its own; it is what matches together with the town ("hauptbahnhof stuttgart"), and what a label
    may read where the town is plain (a map of one town).
  A name equal to the name shown is not listed, nor a name twice. Only names of stations: the 705 German stations
  whose stops carry more than one name keep the station's.
- **F (search)**: index `station_alt_names` beside `station_name`, and `station_town` as words that may stand
  before or after the name. "Berlin Hbf" is no name any feed here writes (DELFI: "S+U Berlin Hauptbahnhof"; the
  2027 Swiss feed does not name Berlin): that "hbf" is "hauptbahnhof" and "bf" is "bahnhof" is the search's to know,
  as the join knows it (`K/gtfs/src/join/stations.rs`, `words`).
- **The join compares stations by both names**, shown and as written (the Swiss feed's "Stuttgart Hbf" is DELFI's
  "Hauptbahnhof" in Stuttgart now by name; a stop both feeds write alike is still one when its shown name got a
  town). By name 2 442 (before: 2 359), by calls 1 488 (1 569); two stations more are joined in all.
- **`call_stops`** (plan decision 3; 36 133 calls on the feeds of December 2026): the platform another feed's copy of the same
  train names at a call where the trip's own feed names none (a Swiss-feed train in Germany or Austria). `stop` is
  a boarding point of the same station as the trip's stop at `pos`; `feed` says whose word it is; `service` the
  days it holds, as days of the trip. The router does not read it: the trip's own stop stays where the walk begins
  and ends. `kante serve` shows that boarding point at the call (`App::call_quay`: a journey's rides, a trip's
  calls, the departures; a live change of platform comes first). Whose word it is stays in the timetable (`feed`):
  the API's quay has no field for it. Filled where the trip's own stop names no platform, the other feed owns the
  station's country and the trip's own feed does not ([join.md](join.md), "The loser's platform").
- **`stop_change_secs`**: for a stop that stands for a whole station whose platforms the feed does not name
  (`Precision::Station`, in a country a loaded feed other than the Swiss one owns), the least seconds between
  arriving there and leaving again, in place of the 0 m the map gives two trains at the same point; 0 for every
  other stop. It is the feed's own minimum time for that stop to itself where `transfers.txt` has one, else the
  longest generic one between stops of its station, else 300 s where trains call and 180 s elsewhere (the medians
  of DELFI's own values, which do not grow with the station's size: [join.md](join.md)); never more than 900 s.
  The walk and the margin count against it, they are not added. B's router reads it where it takes a change at one
  stop for no way at all (76b9821a).

### Rides inside a region (`timetable-v7`)

A region may keep the rides wholly inside it for the trips of its own feeds (`Region::inland`, section 2).
Switzerland with Liechtenstein does: a coach of DELFI's from Munich to Milan calls at Chur and at Lugano, and may
not carry a passenger between the two. [join.md](join.md), "Rides inside a region", has the rule and what "inside"
is. The timetable says it in bits that were zero, and no array is new:

| What | How | Timetable of one region |
|---|---|---|
| A call inside such a region, of a trip of another region's feed, or of a trip of the region's own feeds tied to such a trip by in-seat continuations (on any day) | the upper four bits of the call's byte in `pattern_flags` (`FLAG_INLAND_SHIFT`, read with `inland_of(flags)`): the region's number, `region::inland_code` (its place in the table, from 1: `ch` is 1) | 0 |
| A pattern with such a call | `Pattern::marks & PATTERN_INLAND`. `marks` is the record's `pad`, renamed: same bytes | 0 |

- **The rule** (additive, stream A; it replaces the per-trip rule of `timetable-v7` as first written): A seated
  ride is the stretch from boarding a vehicle to getting off it, across every trip the traveller stays seated
  through. Such a ride that boards and gets off inside a region is offered only if every trip it rides is of the
  region's own feeds.
  On the calls' flags (`kante_core::inland_ride(board, alight, foreign)`, the one place it is said): a seated ride
  that boards at a call with a number and gets off at a call with the same number is refused if a trip it rides is
  not of that region's own feeds (`Timetable::trip_foreign_to(trip, number)`: by the trip's feed, `Feed::id` and
  `region::of_feed`; nothing new in the file). Boarded at a call without a number, or off at one, it is offered.
  `Timetable::ride_offered(pattern, from, to)` answers it for a ride on one trip alone. So the numbers are on the
  region's own trips too where a traveller may stay seated from or into another feed's: on such a trip alone they
  refuse nothing.
- **The low four bits are what they were** (`FLAG_NO_PICKUP`, `FLAG_NO_DROPOFF`, the two on request): test them as
  bits. Nobody may compare a call's flags byte with a constant.
- **The router keeps the rule** in every search (`K/raptor/src/plan.rs`, "Rides inside a region"); so do the
  server's other ways and change stops (`K/server/src/alternatives.rs`, `SeatedRide`), and `raptor-query
  continuations`. Whoever picks the two calls of a ride without the router asks `inland_ride`. Departures,
  vehicles, trip views, live matching and ids do not change: one trip is one trip.
- **Switzerland alone**: no feed of another region, so no number and no mark: `timetable.bin` is the v6 file with
  one byte changed, the schema's digit. A pattern without the mark costs the router one test of a field it has
  read.
- On the feeds of 14 December 2026: 6,204 trips of 1,671 patterns call inside Switzerland or Liechtenstein, 3,875
  of them (875 patterns) twice or more. `built/join-report.txt` has them by feed and operator.

## 2. Regions and the raw layout

`kante_core::region`: a table in code, one file a region (`region/ch.rs`, `de.rs`, `at.rs`), no parsing dependency.
A `Region` has `id`, `name`, `countries`, `bounds` (west, south, east, north), and lists, each with its owner:

| List | Type | Owner | Read by the step |
|---|---|---|---|
| `feeds` | `FeedSource` (`id`, `name`, `path`, `format`, `required`, `countries`, `timezone`, `credit`, `infer_continuations`: whether the importer may infer continuations of its trips from blocks and train numbers; added by A) | A | timetable |
| `registries` | `Source` (`id`, `path`, `format`, `required`, `credit`) | A | timetable |
| `live` | `LiveSource` (`id`, `feed`, `format`, `url`, `credit`, and, added by A: `key` (variables holding the key, in order), `poll: PollLimits` (`interval_s`, `min_interval_s`, `per_day`), `check_version`, `replay_env`, `url_env`, `off_env`); `region::live_sources()` lists them all, `region::live_bit(id)` is the source's bit in `TripLive::sources` and `ExtraTrip::sources` | C | (the running engine) |
| `extracts` | `Source` | D | osm, doors, shapes-net, search-places |
| `registers` | `Source` | F | doors, search-places |
| `terrain` | `Source` | F | elevation |
| `search` | `Source` | F | search-places (`search` itself joins caches: plan, 8) |
| `features`, `credits` | names, lines | X; the stream that brings a feature adds it | `GetMeta` |
| `inland` | `Option<&'static Territory>`: set where rides wholly inside the region are its own feeds' alone, to the region's ground (`region/territory.rs`: the countries' outlines, `Territory::country(pos)`) | A | timetable (section 1, "Rides inside a region") |

- **To add an input: add a line to the region's list.** The manifest then counts it as an input of the steps that
  read that list (`manifest::region_inputs`, the one place that maps lists to steps; `manifest::step_for`), the step
  reads it by its `format`, and `kante regions` prints it. `required` says whether a build of that region stops
  without it (`--without-register` lifts that for registers); an optional one that is missing is said and skipped.
  A feed's `format` names its importer (`gtfs-sloid`: stops by SLOID with ATLAS; `gtfs-ifopt`: stops by IFOPT with
  the ZHV or MVO stop list), a registry's `format` which importer reads it. A build needs one usable feed at least.
- **Paths.** Switzerland: exactly where they are (`raw/gtfs/gtfs.zip`, `raw/atlas`, `raw/osm/…`, `raw/register/…`,
  `raw/dem/…`, `raw/localities/…`, `raw/names/…`, `raw/wikidata/…`); nothing moves. Every other region:
  `raw/<region>/<kind>/…` with the kinds `gtfs`, `registry`, `osm`, `register`, `dem`, `search`. A path may be a
  folder, read as its files (`raw/de/osm/`). A test holds the table to this.
- **Selecting.** `kante build --regions ch,de,at`, else `KANTE_REGIONS`, else `ch`. The order is the table's (ch, de,
  at) whatever is typed. A step reads, records and credits the selected regions' inputs and nothing else, Switzerland
  like any other: changing the regions changes those steps' recorded inputs, so they run again on the same data.
  Formats only one region has (ATLAS, LV95 terrain, occupancy forecast, formation) stay that region's lines.
- **The running engine does not read the option**: it covers the regions whose feeds its timetable holds
  (`region::of_feed`). The lines of `de` and `at` are where files are expected, from
  [data-sources.md](data-sources.md); their owners change them freely.
- **Fetching.** `KANTE_REGIONS=ch,de,at kante/scripts/fetch-data.sh` runs, after Switzerland's own fetch,
  `kante/scripts/fetch/<region>.sh` for each further region, in a shell of its own with `fetch`, `young`, `$RAW`,
  `$UA`, `$refresh`, `$REGION`, `$REGION_RAW`. Each part has a section a stream: add your download there and the line
  in the region table. A failing part is a warning (an error with `KANTE_REQUIRE_REGIONS=1`).
  `kante/scripts/fetch/README.md` has the rules.

### Search inputs (F and F2)

- The places step reads the selected regions' `pbf` extracts and registers. It skips Swiss border cuts.
  The Swiss directory and names stay in `ch.search`. Optional Wikidata pictures use the same TSV format
  everywhere, at `raw/de/search/pictures.tsv` and `raw/at/search/pictures.tsv` for the new regions.
- Walk ends and search share `kante_link::register::for_each_of` and the paths in `Region.registers`.
  F2 owns the readers, projections, paths and register fetches. Search takes WGS84 positions, street,
  number, postcode, locality, municipality and ISO state code from each Austrian or German row.
  Without a register, search uses the map's addresses.
- The timetable step feeds the station index through `timetable.bin`. The station build also maps
  `search-places.bin` for town names and duplicate cable stations. It opens no raw maps or registers.

### Registers and terrain (F2)

- **Registers**: one reader per register, for doors and search alike (`kante_link::register`):
  `Kind::of_format(source.format)` (`ch-register`, `at-bev`, `de-register`), `files(&data.join(source.path))` (a
  folder's zips sorted, or the file), then `for_each_of(kind, path, bbox, |row| …)` streaming, or `read_of`. A `Row`
  has street, number, postcode, locality, municipality, district, `state` (ISO 3166-2: `CH-BE`, `AT-9`, `DE-NW`),
  `country`, position; `canton` stays Swiss. Files: `raw/at/register/Adresse_Relationale_Tabellen_Stichtagsdaten.zip`
  (BEV, MGI Gauss–Krüger → WGS 84 in `kante_core::proj`), `raw/de/register/<state>.zip` (house coordinates, today
  `nw.zip`, `be.zip`). NRW gives no postcodes and abbreviates "Str."; city states name the state as municipality.
- **Terrain**: format `pmtiles-terrarium-url`, a file `raw/<region>/dem/URL` holding a PMTiles archive's URL
  (Mapterhorn's); the build reads in ranges the tiles the walks need, asked within the region's `bounds`, and keeps
  their heights beside it (`terrain.bin`, as Switzerland's `raw/dem/terrain.bin`). The models and the regions of the
  report are the selected regions' `terrain` lines (`cog-lv95` for Switzerland's), in the table's order.
- **Per region**: a region whose terrain is missing or failed is timed flat and never switches another off. Every
  build's elevation step writes `built/terrain.json` (`kante_elevation::step::Report`, schema `terrain-report-v1`,
  a cache of the step beside `slopes.bin`): per region whether it has heights, judged on every node its box holds
  (a node where boxes overlap counts in each). A node keeps its height unless every region whose box holds it is
  timed flat. The engine loads it with the slopes;
  `hills` is listed for a region with walks whose report is not flat. A region without a register, or whose register
  is optional and missing, has OpenStreetMap's doors.

## 3. The API

Additive; no field renamed or renumbered. "Swiss time" stays the word (Germany and Austria keep the same clock).

| Message | Added | Swiss engine today |
|---|---|---|
| `Meta` | `regions = 100` (`Region`: `id`, `name`, `countries`, `bounds`, `valid_from`, `valid_to`, `features`, `attribution`, `feeds`), `tiles = 101` (`TileSet`) | one region `ch` with the feed `ch`; the `platforms` set once its build has run the step `tiles` |
| `FeedInfo` (in `Region.feeds`) | `id`, `name`, `version`, `valid_from`, `valid_to`, `realtime` (absent: the feed has no live data) | the Swiss feed, `realtime` = `Meta.realtime` |
| `Trip`, `RideLeg`, `Departure` | `feed = 100`: the feed's id; **empty means the engine's first feed** | empty |
| `Place` | `country = 100`, `station_key = 101`: **set only where the id does not say them** | unset |
| `Quay` | nothing; `sloid` is the boarding point's registry id in any country (comment) | as before |

- **A Swiss answer is byte for byte what it was**, except `GetMeta`: that is why `feed` is empty for the first feed
  and a station's country and key are read from its id (below). `kante/tools/compare/same.py` leaves `GetMeta`'s
  `regions` and `tiles` out (`ADDED`); nothing else may need that. Keep to it: a new field is unset or empty for a
  Swiss-only engine, or it goes into `ADDED` with J's word.
- **Region features** (names, `kante_core::region::feature`, `src/regions.ts`): `live`, `platforms`, `formation`,
  `occupancy`, `fare`, `walk`, `addresses`, `hills`, `search`. Listed for a region when the region can have it (its
  table) *and* the engine has the data loaded. "This region has no live data / no coach order" is the name missing;
  per feed, `FeedInfo.realtime` absent. `Meta.features` stays the engine's parts, as before. Per region (`api.rs`,
  `regions_of`): `live` by its feeds; `formation`, `occupancy` where one of its feeds is eligible (no region is by
  default); `walk`, `addresses` by the regions the walk and door caches were built with; `hills` by `terrain.json`;
  `platforms` when the engine serves the platform tiles (they hold every station of the timetable they were built
  from, and the manifest ties them to it).
- **A region's days**: `Region.valid_from` to `valid_to` run from the earliest first day to the latest last day of its
  loaded feeds, so they never cross; a day between may be on some feeds only (`Region.feeds` has each one's).
- **Credits**: `Meta.attribution` is the included regions' attribution lines, each line once, in the table's order;
  `Region.attribution` the region's own.
- **A serving timetable has a feed table.** The engine refuses one without (`App::load`); live data, occupancy and
  formation are given by the feed table alone.
- **Station ids**: `st:` and the station's `gtfs_id`: `st:Parentch:1:sloid:7000`, `st:de:11000:900003201`,
  `st:at:49:1349`, `st:Parent8014584` (a station abroad in the Swiss feed, by UIC number). The engine also takes the
  ids in `station_aliases` (C).
- Open, C's: fill `feed` on `Trip`, `RideLeg`, `Departure` (`wire.rs` sets it empty; the models do not carry it yet).

### Field numbers

In an **existing** message, every field added for this work has a number from 100, in the adder's band. New messages
and enums number from 1 and belong to the stream that adds them; put them, and new calls, in a block of your own at
the end of the section they belong to, so that two streams do not edit the same lines. New values of an existing
enum take the band's numbers too.

| Stream | Band | Stream | Band | Stream | Band |
|---|---|---|---|---|---|
| X | 100–119 | D | 180–189 | H | 250–259 |
| A | 120–139 | E | 190–199 | I | 260–269 |
| B | 140–159 | F | 200–219 | J | 270–279 |
| C | 160–179 | T | 220–239 | L | 280–299 |
| | | G | 240–249 | | |

Used so far: `Meta` 100, 101; `Place` 100, 101; `Trip`, `RideLeg`, `Departure` 100; `Line` 120, 121 (A: colours). After a change run
`npm run proto` and commit `src/gen/` and `kante/tools/pb/` (on Windows `buf.gen.yaml`'s plugin path does not run
under cmd: run `buf generate` with the plugin as `["node", "../../node_modules/@bufbuild/protoc-gen-es/bin/protoc-gen-es"]`,
same options, then `node scripts/proto-enums.mts` and `npm run proto:py`).

## 4. The app

No use is replaced yet; each module has its tests (`tools/test_regions.mts`, `test_station_id.mts`,
`test_platform_source.mts`).

- **`src/regions.ts`** (G replaces `CH_BOUNDS` / `inSwitzerland` with it; H, I read features). The regions are the
  meta's (`setRegions(regionsOfMeta(meta))`), else the built-in Switzerland and Liechtenstein with the box of old and
  every feature. `inCoverage(ll)` for `inSwitzerland`, `coverageBounds()` for `CH_BOUNDS` (equal to it by default),
  `coveredLocation(v)` for `cleanLocation`, `regionAt` / `regionsAt` (boxes of neighbours overlap; the engine's order,
  Switzerland first), `regionOfFeed(feed)` (empty: the first region), `regionHas`, `feedHas(feed, 'formation')`,
  `hasAt(ll, 'live')`, `creditLines()`, `onRegions`. `toStored` / `fromStored` are the plain form to keep between
  visits (the early script needs the box before any meta; where it is kept is G's). No imports: usable from
  `src/inline/early.ts`.
- **`src/station-id.ts`** (H). `StationId` is the engine's id string. `stationId(x)` takes an engine id, a stored
  `st:8507000`, a UIC number, a registry key or a boarding point's (`de:11000:900003201:2:8`) to it; `sameStation`,
  `uicOf` (Swiss stations only, as `src/engine.ts`'s, which it will replace), `stationOfUic`, `registryKeyOf`,
  `countryOf`, `spellingsOf` (what an older build may hold). Stored links and journeys keep resolving because every
  old spelling maps to the id the engine takes. Added by H (additive): `engineIdOf(x)` is what is **sent** (an id the
  engine gave goes back untouched: a Swiss stop without a parent row is `st:ch:1:sloid:91187` there, which
  `stationId()` spells with `Parent` and the engine does not take; `stationId()` is for comparing and keying),
  `engineIdsOf(key)` (a Swiss number's two ids to ask by, else the one), `stopKeyOf(x)` (the key the app's Swiss
  data goes by: the UIC number, else the engine's id), `isStation(x)`, `isStationId(x)` (an engine's id of a station, as a kept `kanteId` is one). [app-identity.md](app-identity.md) has the
  table of what moved.
- **`src/platform-source.ts`** (H implements twice; G draws from it). `PlatformSource`: `covers(id, ll)`,
  `station(id, ll)`, `stationNow`, `area(box)`, `areaNow`, `onLoaded`; a station is always whole. `sourceFor` picks
  the first source that covers a station: the tiles where an engine lists them, the Swiss file (`platforms.bin`) for
  stations with a Swiss UIC number otherwise. Implemented by H: `src/platform-file.ts` (the file) and
  `src/platform-tiles.ts` (the tiles; `src/platform-tile.ts` reads one); `src/app/platforms.ts` has both
  (`platformSources()`, `platformsOf(id, ll)`, `platformsNow(id, ll)`). Added by H (additive): `SourceEdge.sectors`;
  a `SourceStation` may have **no edges** (the engine knows the station and no boarding point of it: it is drawn and
  opened at its own place, `ll`).
- **A tap on a stop of the base map** (G draws it, H opens it). Inside Switzerland the base map's stops carry the
  station's number (`station_id`), and nothing changes. Beyond the border the stops are the outside source's
  (`src/map-outside.ts`: layers whose id starts with `OUTSIDE_PREFIX`, source layer `poi`, class `railway` with
  subclass `station`, `halt`, `tram_stop` or `subway`, or class `bus` with `bus_stop`, and a `name`): no id the
  engine knows. H takes the name and the place and asks the engine's search for that name around that place, inside
  a box that reaches 400 m (`SearchRequest.q`, `near`, `within`), and opens the nearest **station of the stop's
  kind** whose name is the stop's (`src/stop-resolve.ts`: "Hbf" is "Hauptbahnhof", "Str." is "Straße", "(Tram)" and
  "S+U" are passed over; "Rathaus" is not "Rathausstraße"). The kind is the map's `class` and `subclass` against
  the answer's `Place.modes` (`stopModes()`: a railway station or halt is where trains, an underground or a
  funicular stop; a tram stop a tram or an underground; a bus stop a bus): the map's "Konstanz", a railway station,
  is the timetable's "Konstanz Bahnhof", not the pier "Konstanz Hafen" nor the bus stop "Konstanz, Bahnhof". With no
  such name, a station of the kind within 40 m, then one of another kind whose name ends with the stop's. One request,
  and none where the engine's regions (`inCoverage`) do not reach. What G must keep: those layers keep `name`,
  `class` and `subclass` on their features, and their ids keep the prefix. What the engine must keep: `modes` on
  the stations of a `Search` answer.
- **The word for a boarding point** (H: `src/platform-word.ts`): "Platform", "Bay" or "Pier" by `Quay.noun` (TRACK,
  BAY, PIER) of the call's or the departure's quay, in every country; by the line's kind of vehicle only where the
  noun is another (STOP, EDGE, unspecified). What the engine must keep: the noun on the quays of `Plan`, `GetTrip`
  and `Departures`. The tiles' `PlatformEdge` has no noun: a platform tapped on the map is named by its stop's kind
  until its departures have come.
- **A line's name on the page** (H: `src/shown-line.ts`, `lineParts()` and `lineLabel()`; the boards, the journeys
  and the live vehicles all go through it). The page writes a line as a category and a number ("IC 8", "S3", a bus's
  "31"), and takes the category's kind of vehicle from I's `categoryMode()`. The engine's `Line.category` of a
  German or Austrian feed is the leading letters of the line's name (tram "M5": "M", night bus "N60": "N", "FEX",
  "STB"), and an Austrian train's name is its category alone ("IC", with the number in the departure's `number`,
  "IC 747"). So: a category written at the start of the name or number is written once ("M5", not "M M5"; "IC 747",
  not "IC IC 747"), and where the category's kind is not the line's `mode` (a train "FEX", an underground "STB")
  the line is written by its name alone, with the plain category of its mode behind it for colour and symbol.

### Stand-ins already on the branch

G and I started before this landed and wrote stand-ins with the same intent; their owners swap them for the modules
above (X does not edit their files):

| Stand-in | Becomes |
|---|---|
| `src/map-regions.ts` (G): `coverage()`, `setCoverage()`, `cleanRegions()`, `REGIONS_KEY` | `regions()`, `setRegions(regionsOfMeta(meta))`, `fromStored()` / `toStored()` under the same key; its boxes are `[w, s, e, n]`, `Region.bounds` is `[[w, s], [e, n]]` as `CH_BOUNDS` |
| `src/region-standin.ts` (I): `countryOfId()` ("CH") | `countryOf()` of `src/station-id.ts` ("ch", lowercase as in ids and in `Region.countries`) |
| `capsOf(country).live` / `.formation` / `.occupancy` / `.farePerJourney` | `regionHas(regionOfCountry(c), 'live' / 'formation' / 'occupancy' / 'fare')`, or by the trip: `feedHas(ride.feed, …)` |
| `countryOfCall()` reading `quay.country` | the API has no `Quay.country`: the country is read from `quay.stationId` (`countryOf`), as the stand-in's fallback does |
| `coveredCountries()` | `regions().flatMap((r) => r.countries)` |
| `evaOf()` | stays where it is (ticket links) until A says where German and Austrian stations' numbers come from |
| `?regions=ch,de,at` in the address (development) | `setRegions()` with regions of the caller's making; `src/regions.ts` reads no address |

### Tiles (T writes and serves, H reads)

- **Listed** in `Meta.tiles` as `TileSet { kind, path, zoom, format, bounds }`. Kind `platforms` first; `places`,
  `lines` later (L, I). No set listed for a kind: the app keeps its own files (plan, 10).
- **Address**: `<engine><path>/<zoom>/<x>/<y>.<format>`, x and y of the web map's grid (Web Mercator, as the base
  map's tiles) at the set's **one** zoom: 12 for platforms (about 7 km across at 47° N). `path` is
  `/tiles/<kind>/<hash>`, the hash being the set's version tag: 16 hex digits of the engine's content hash
  (`kante_core::hash`) over the set's non-empty tiles in grid order (x, then y), each as `z`, `x`, `y`, its length and
  its bytes (the app takes it as a name and never recomputes it): a new build with the
  same stops gives the same path; anything under a path never changes (`Cache-Control: public, max-age=31536000,
  immutable`), and the service worker may keep it (G: `src/sw/sw.ts`).
- **Empty tile**: 204, no body (cached as long). No index file, nothing that lists a country. `Meta.tiles` lists a
  set only when it has a tile; `bounds` is the box of its non-empty tiles.
- **Other answers** (T): **404** with `Cache-Control: no-store` for a path the engine does not serve now (another
  hash: an app holding an older `GetMeta`'s path after a new build; another zoom, format or kind). The app then reads
  `GetMeta` again, takes the path it lists and drops what it had of the old set (never mixes two sets); with no set
  listed, the Swiss file. **400** for an x or y that is no tile of the grid. `HEAD` as `GET` without the body. The
  build compresses each tile once (brotli, gzip): `Content-Encoding` as the request accepts, `Vary: accept-encoding`.
- **What is in a tile**: every station whose own position (`Station::pos`) is in it, **whole**: all its boarding
  points that a trip calls at, wherever they lie. So a station is one request (`tileOfStation`), and an area is the
  tiles its box touches once widened by 1 km (`tilesOfBox`, `STATION_REACH_M`). Written by `kante build` from the
  timetable's own stops (the map shows what the planner uses), as a build step of T's (`tiles`) with
  `timetable.bin` as its input and `links.bin` for floors where it is there.
- **Format `pf1`**: `PlatformTile` in `engine.proto` (T's block after `Counts`), with the numbers and types H's
  reader was written to (`src/platform-tile.ts`, which also writes one, for tests and `tools/dach/platform-tiles.mts`);
  T added one field, `PlatformEdge.modes = 10`, which that reader reads (`TileEdge.modes`; the app draws nothing
  by it yet):

  ```proto
  message PlatformTile    { repeated PlatformStation stations = 1; }
  message PlatformStation { string id = 1; string name = 2; Coord pos = 3; repeated Mode modes = 4;
                            repeated PlatformEdge edges = 5; }
  message PlatformEdge    { string id = 1; string sloid = 2; string label = 3; string sectors = 4; Coord pos = 5;
                            optional float bearing = 6; optional float level = 7; QuayPrecision precision = 8;
                            string source = 9; repeated Mode modes = 10; }
  ```

  `Coord`, `Mode` and `QuayPrecision` are the API's. `modes` as `Place.modes` (packed or not); `sloid` is the
  registry id as `Quay.sloid` ("" none); `source` is a word ("feed", "atlas", "zhv", "osm", "override"; empty: not
  said), not an enum, so a new source needs no new app. A boarding point of precision `STATION` (the feed names
  none: the station stands for it) is **not an edge** to the app, and one of `EDGE_AT_STATION` (named, placed at the
  station) is listed and not drawn; a station of which every point is such is one unlabelled dot at `pos`. A station
  without an id that starts with `st:` is passed over, as is every field the reader does not know. A tile cut short
  is a failed tile. A field added keeps `pf1`; a field removed or changed in meaning is a new extension (`pf2`),
  which an older app passes over.
- **Which source for which station** (H, after T's comparison in [tiles.md](tiles.md)): **the Swiss file for the
  Swiss stops it has, the tiles for every other station** (`sourceFor([file, tiles], …)`: the file's `covers` is a
  Swiss number, and once the file has loaded, one it has). So a Swiss stop is drawn and opened exactly as without
  tiles (the file has the bearings guessed from the road, one point per track, the stops no trip calls at, and it is
  what the sector signs, tram marks and Swiss add-ons go by), and a tile gives the stations abroad and Swiss stops
  newer than the file. A view with a stop of the file on the screen asks for no tile (a Swiss first load is what it
  was without tiles: [app-identity.md](app-identity.md), 3); a station the file has not is asked for there by a tap
  or a board, and a view without a stop of the file asks for its tiles at once. Of a tile's station the app draws **one dot per track**: a track the timetable has in sector
  parts (the same `label` with `sectors`) is the part without sectors, else the first, and stands for all of them
  (`dotEdges()`); same-named edges that are no parts of each other stay a dot each. A departure's boarding point is
  matched to a tile's edge by its id, else by its **label as written** ("41/42" is not "41"; `platformKey` only
  after that), in `src/engine-departures.ts` and `edgeNamed()`. A journey takes its boarding point's place from the
  engine's answer (`Quay.pos`: the sector part's own), not from the tile.
- **What the app does with the set** (`src/platform-tiles.ts`): at most 16 tiles for one area (a view that needs
  more is zoomed out too far for platforms: nothing is asked), at most 48 kept, the least recently used dropped
  first and never those of the area on the map; a request for a tile the map has left is cancelled unless a station
  is waited for in it; 204 is an empty tile and is kept; **404 or 410 means the path is gone** (another build):
  `GetMeta` is asked once, the tile is asked again under the path it lists, and what was kept of the old path goes;
  the same path again, or a network failure, is a failed tile, not asked again for 15 s. So T may serve 404 for
  anything under a path that is not the current set's, and must serve 204 (not 404) inside it.
- **Measured on tiles made from the Swiss file** (`tools/dach/platform-tiles.mts`: the same 27 433 stops and 52 248
  edges): 908 tiles at zoom 12, 3.2 MB (1.34 MB zipped) for the country, the largest 43 kB (15.7 kB zipped), the
  median view one or two tiles. The comparison with the file is in [app-identity.md](app-identity.md), 3. The
  engine's own tiles of the Swiss timetable: [tiles.md](tiles.md).
- **Sector signs and tram marks** (settled by T, [tiles.md](tiles.md) has the evidence): not in `pf1`; both are
  Swiss-only sources outside the timetable (ATLAS's sector points, Basel-Stadt's stop bars), keyed by a boarding
  point's position, which the tiles give to the same 10⁻⁵°. Swiss stations keep them from the Swiss file (a fixed
  Swiss size: it does not grow with countries); H may split them out of `platforms.bin` so that the stations come
  from the tiles alone where an engine lists them (not done: the file stays the source of its stops, see "Which
  source" above, until the tiles have the bearings from the road). Sector signs move into the tiles (an added
  `PlatformEdge` field) now that the timetable keeps ATLAS's sector points (`Timetable::sector_points`, section 1).
- **A line's colours** (decided: on `Line` in the engine's answers, `color` and `text_color`, filled by A for German
  and Austrian lines and empty for Swiss ones: `Line` 120 and 121 in `engine.proto`, six hex digits without "#",
  section 1). The app's reading side is
  in (H): `engineLineColor()` in `src/kante-api.ts` takes `Line.color` / `Line.textColor` as six hex digits with or
  without "#", and `lineColor()` uses them when present; absent, empty or no colour changes nothing (the colour
  table and I's operator colours, [line-modes.md](line-modes.md)). A must leave the field empty where the feed
  gives no `route_color`, not write GTFS's default white.

## 5. Frame, sparse grids and precomputed caches (E)

- **Conformal grid frame (`kante_core::geo::conformal`)**: spherical Mercator scaled at `REF_LAT = 46.8°` so
  conformal units equal true metres at 46.8°N and stay locally isotropic (equal x/y scale) across 45°N–56°N.
  Use `conformal::xy(p)` for spatial grids spanning countries, and `conformal::radius_bound(p.lat_deg(), r_m)` /
  `conformal::scale_bound(lat_deg, r_m)` when converting metre search radii to conformal cell bounds.
- **Local metric frame (`kante_core::geo::LocalFrame`)**: use `LocalFrame::new(origin)` for local planar distances,
  projections, bearings, polygon rings, and metric tolerances (e.g. door distances).
  `LatLon::xy()` / `LatLon::from_xy()` stay compiling for now with `cos(46.8°)` east–west scaling, which distorts
  east–west distances by 17–19 % at 54–55°N; remaining callers to migrate off `LatLon::xy()`:
  - **D**: `link/src/doors.rs` (building/door rings and attachment tolerances), `osm/src/{build,stitch}.rs`
  - **B**: `raptor/src/footpaths.rs`
  - **C**: `server/src/state.rs` (`stop_grid`)
- **Sparse two-level grid (`kante_core::geo::grid::TiledGrid<T>`)**: fixed cell size grouped into populated 8×8
  tiles (u64 `tile_base`, mapped in place via `Arr`). Memory and lookup time depend only on local density, not the
  bounding box. Used by `walk::index::Grid` (64 m cells) and `shapes::net::Net` (100 m cells).
- **Precomputed start caches & lazy queries**:
  - `walkindex.bin` (`walkindex-v4`): stores flat `Net` (`remap`, `joins`, `hours_str` mapped in place), sparse
    `TiledGrid`, and default `islands`.
  - `walkislands.bin` (`walkislands-v1`, written by `links`): stop-anchored islands loaded in place via
    `WalkRouter::set_islands` (no whole-graph `islands()` pass at start).
  - `WalkRouter::closed_among(&ways, at)`: checks opening hours only for the ways touched by a search (replaces
    full-graph `closed_ways(at)` scan).
  - `shapes.bin` (`shapes-v3`): persists precomputed `hop_m`, `hop_bbox`, `pattern_bbox` (`hop_bboxes()` /
    `pattern_bboxes()` zero-copy; `measure()` is a no-op), plus `net_fp` and per-shape keys for incremental reuse.
  - `shapes-net.bin` (`shapes-net-v1`, manifest step `shapes-net`): caches the OSM rail/road network so timetable
    rebuilds (`shapes` step) never reopen PBFs. `links-cache.bin` (`links-cache-v1`, sidecar written by `links`):
    caches per-stop links and footpaths keyed by stop attributes, local 1 km walk-graph hashes, and neighbours.

## Left open, by stream

- **A**: Austria's national feeds (`mvo-*`, `region/at.rs`) are fetched with an account and imported
  ([join.md](join.md), "Austria's national feeds"), and they are Austria's one source: ÖBB's open file and Wiener
  Linien's own are not in the table and not fetched any more (`FeedSource::unless`, added for them on 14 December
  2026, is gone again). What is left is in [later.md](later.md), "Timetable and join".
- **C**: `feed` in the answers; live sources from `Region::live` (`kante-rt` still has its own constants); `realtime`
  per feed; ids and aliases in the id maps.
- **D**: whether the map's parts (plan, 7) are inputs of the table or derived.
- **F2**: more German states' registers (only NRW's and Berlin's are read and checked).
- **J**: `KANTE_REGIONS` in `deploy/`; `same.py`'s `ADDED` (touched by X: two `GetMeta` fields).
- **T / H**: H reads the tiles (`pf1` in `engine.proto` with H's numbers, `Meta.tiles` listed: T); the provenance
  of a boarding point's place in the API (`Quay` has none: the tiles carry `source`, a departure's quay does not);
  sector signs into the tiles (A keeps ATLAS's sector points in the timetable: `Timetable::sector_points`,
  section 1; an added `PlatformEdge` field is T's); line colours
  are in the timetable and the answers (`Line.color`, `Line.text_color`: section 1), the app's use of them is I's.
- **G**: an outline finer than a box, if the boxes prove too coarse (a field in `Region`, G's band).
