# The join: several feeds, one timetable

How `kante-gtfs` (`engine/crates/gtfs/`) merges selected regions' feeds into one `Timetable` (`src/join/`, `ifopt.rs`,
`registry.rs`, `import.rs`). Data model: [ARCHITECTURE.md](ARCHITECTURE.md). Running: [BUILD.md](BUILD.md).

## Order, streaming & registry-id feeds (`ifopt.rs`, `registry.rs`)

Feeds import in region-table order (**CH first**): CH-only is byte-identical to single-feed import; multi-region
preserves Swiss indices/ids (`tests/join.rs`). Stop times stream trip-by-trip (> 2³² rows or > 65,535 calls/trip fails).

- **DHID/IFOPT stops (`de:08335:6554:1:2`)**: grouped by first 3 fields (`station_key_of`); non-registry stops use
  `parent_station` or `<feed>:<id>`. Registry ids stay unprefixed. DELFI `<id>_G` twins merge within 250 m (else
  distinct `<feed>:<id>`, sharing station only <= 2 km).
- **Boarding points & registry (`Registry`)**: 5-field ids, platform codes, or registry quays become edges (label
  prefers registry track `"Gleis 2"` -> `"2"`, else platform code; position prefers `PosSource::ZhvQuay` unless > 2 km;
  3-field stops without platform get `Precision::Station`; mismatched area fields match by station + last field when
  unique <= 120 m).
- **Cleaning & metadata**: `runs::possible_calls` maps entrances to station and prunes impossible jumps (> 20 km at
  > 400 km/h, never on CH); extended route types map via `mode_of`; frequencies keep 300 s min headway; route/trip-scoped
  `transfers.txt` rows skipped & counted; `pathways.txt` unused; missing line categories derive from leading letters
  (`category_of`), route type (101 ICE / 102 IC), or mode; AT train routes split by kind (`RJX`, etc.).

## Continuations, guarantees & station joining (`join/stations.rs`)

- **Continuations**: `transfers.txt` type 4, `block_id` (same station <= 15 min on common day), and split train parts
  under one number <= 30 min (`chain_trains`, gated by `infer_continuations`).
- **Guaranteed connections (`Timetable::guarantees`, `raptor/src/plan.rs`)**: `transfers.txt` type 1 across all feeds.
  Trip-to-trip waives walk/margin/change time (`dep >= arr`); stop/line-to-stop/line waives margin/change/`stop_change_secs`
  but keeps walk between distinct stops. Live times govern; precedence trip > line > stop (type-1 rows contradicted by
  type-2/3 stay counted/kept, `docs/known-bugs.md`). Exposed as `Walk.guaranteed` / `Leg::Transfer::guaranteed`.
- **Station merge** (at most 1-to-1; `calls` iterates up to 3 rounds; keeps index, adopts owning-country feed metadata,
  retains losing ids in `station_aliases` and Swiss `didok`):
  `key` (same registry key) | `override` (`src/join/overrides.tsv` `same`/`differ`) | `name` (normalised words <= 250 m,
  3 km rail-rail, never rail+non-rail) | `place` (two rail stations <= 200 m sharing unique >= 4-letter word) | `calls`
  (paired trips at same minute/order: >= 2x <= 3 km rail / 400 m, or 1x <= 150 m).

## Trip pairing, cutting & post-join overlays (`join/{pairs,cut,report}.rs`)

- **Pairing**: rail trips with equal normalised train number (<= 5 digits) sharing >= 2 stations within 10 min on a
  common day (1 call if start/end); same-feed duplicates lose overlapping days; non-rail pairs by mode + >= 2 stations
  <= 2 min in order + same line (or >= 4 calls covering most of shorter trip); handles post-midnight shifts and unmerged
  stops <= 300 m / 45 s.
- **Cutting**: per pair/stretch/day one feed wins (times never mixed): **CH always wins untouched**, else feed owning
  hop departure country (else arrival, else earlier feed). Loser keeps uncovered days/stretches as `TRIP_PIECE`
  (`<feed>:<id>#<from>-<to>`) chained by continuations; losing id stays an RT alias. Uncuttable middle-only overlaps
  stay counted. Out-of-country winners lacking a platform carry the country-owning loser's via `Timetable::call_stops`
  (`App::call_quay`, live overrides).
- **Change times, infra & names**: non-CH `Precision::Station` `stop_change_secs` = feed min transfer, else station max
  generic transfer, else 300 s rail / 180 s other (cap 900 s). `Builder::add_infra` (e.g. ÖBB-Infra) applies post-join to
  rail-served stops (track labels + longest official pair min change). `registry::says_town` prepends registry town
  unless already present (alternates in `station_names`: `NAME_OTHER_FEED`/`NAME_AS_WRITTEN`).
- **Inland cabotage (`Region::inland`, CH+LI)**: a seated ride (across continuations) boarding & alighting inside exact
  `ch.territory` polygons (swissBOUNDARIES3D; Büsingen/Campione out, Basel Bad Bf/LI in) is offered only if every ridden
  trip belongs to that region's feeds (on-board start excluded). Marked by `mark_inland` in upper 4 bits of
  `pattern_flags` (`FLAG_INLAND_SHIFT`, `PATTERN_INLAND`); enforced in `raptor/src/plan.rs`, `server/src/alternatives.rs`,
  and `raptor-query continuations` (off on CH-only).
- **Join report & Austria MVO**: `built/join-report.txt` logs feed expiry (`EXPIRED`), join counts, and unjoined busy
  stations (>= 10 train dep/day <= 2 km); `JoinReport::check` enforces `LIMITS` (fix via `overrides.tsv`). Austria MVO
  rail/regional sets do not duplicate trains (CH wins Vorarlberg buses carrying bay labels; Flex/transfer points unused).
