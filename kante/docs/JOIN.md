# The join: several feeds, one timetable

How `kante-gtfs` (`engine/crates/gtfs/`) merges selected regions' feeds into one `Timetable` (`src/join/`, `ifopt.rs`,
`registry.rs`, `import.rs`). Data model: [ARCHITECTURE.md](ARCHITECTURE.md). Running: [BUILD.md](BUILD.md).

## Order and streaming

Feeds import in region-table order (**CH first**), appending stops, lines, patterns, and trips. A CH-only build is
byte-for-byte identical to the single-feed importer; multi-region builds preserve Swiss indices and ids (`tests/join.rs`).
Stop times stream trip-by-trip into compact runs (> 2³² rows or > 65,535 calls/trip fails naming the feed).

## Registry-id feeds (`ifopt.rs`, `registry.rs`)

DE/AT stops use DHID/IFOPT (`de:08335:6554:1:2`):
- **Stations**: grouped by first 3 fields (`station_key_of`); non-registry stops use `parent_station` or standalone
  `<feed>:<id>`. Registry ids stay unprefixed so shared quays unify across feeds.
- **`_G` twins (`ifopt::twin_of`)**: DELFI's `<id>_G` merges with `<id>` within 250 m; beyond 250 m it stays a
  distinct `<feed>:<id>` stop without registry id (sharing station only within 2 km).
- **Boarding points & registry (`Registry`)**: 5-field ids, platform codes, or registry quays become edges. Label
  prefers registry track (`"Gleis 2"` -> `"2"`), else platform code (`"Bstg. 3"` -> `"3"`). Position prefers registry
  (`PosSource::ZhvQuay`) unless > 2 km from feed. 3-field stops with no platform get `Precision::Station`. Quays with
  mismatched area fields match by station + last field when unique within 120 m.
- **Invalid calls (`runs::possible_calls`)**: entrance/passage calls map to station; impossible jumps (> 20 km at
  > 400 km/h) are pruned to the longest valid run (never applied to the Swiss feed).
- **Misc**: extended route types map via `mode_of`; frequencies keep 300 s min headway; route/trip-restricted
  `transfers.txt` rows are skipped & counted; `pathways.txt` is unused. Missing line categories derive from leading
  letters (`assemble::category_of`), else route type (101 ICE / 102 IC) or mode; Austrian train routes split by train
  kind (`RJX`, etc.).

## Continuations and guaranteed connections

- **In-seat continuations**: `transfers.txt` type 4, GTFS `block_id` (same station within 15 min on a common day),
  and split train parts under one number within 30 min (`Builder::chain_trains`, gated by
  `FeedSource::infer_continuations`).
- **Guaranteed connections (`Timetable::guarantees`, `raptor/src/plan.rs`)**: `transfers.txt` type 1 across all feeds.
  - **Trip-to-trip**: waives walk, margin, and change time; valid when `dep >= arr`.
  - **Stop-to-stop / line-to-line**: waives margin, change time, and `stop_change_secs`; keeps walk between distinct stops.
  - Live times govern when present. Precedence: trip > line > stop (type 1 rows contradicted by more specific type 2/3
    rows are counted and kept; see `docs/known-bugs.md`). Exposed as `Walk.guaranteed` / `Leg::Transfer::guaranteed`,
    suppressing tight-change warnings.

## Station joining (`join/stations.rs`)

A new feed's station merges into an existing one (at most 1-to-1; `calls` iterates up to 3 rounds):

| Rule | Match condition |
|---|---|
| `key` | identical registry key (`ch:1:sloid:10`) |
| `override` | `src/join/overrides.tsv` (`same` forces merge, `differ` forbids) |
| `name` | matching normalised words within 250 m (3 km for two train stations; rail never merges with non-rail by name) |
| `place` | two train stations within 200 m sharing a >= 4-letter word, when unique |
| `calls` | paired trips call at same minute & order: >= 2x within 3 km (rail) / 400 m, or 1x within 150 m |

The station keeps its index and adopts the owning country feed's metadata (id, name, pos, key); losing ids remain in
`station_aliases`, and Swiss `Station::didok` is preserved.

## Trip pairing and cutting (`join/pairs.rs`, `join/cut.rs`)

- **Pairing**: rail trips with equal normalised train number (<= 5 digits) sharing >= 2 stations within 10 min on a
  common day (1 call if start/end); duplicate same-feed operator runs lose overlapping days; non-rail pairs by mode +
  >= 2 stations within 2 min in order + same line name (or >= 4 calls covering most of shorter trip). Handles
  post-midnight day shifts and unmerged cross-feed stops within 300 m / 45 s.
- **Cutting**: per pair, stretch, and day one feed wins (times are never mixed). **Swiss trips always win untouched**;
  otherwise the feed owning the hop's departure country (else arrival, else earlier feed) wins. Loser keeps uncovered
  days and uncovered stretches as `TRIP_PIECE` (`<feed>:<id>#<from>-<to>`) linked by in-seat continuations; losing trip
  id is kept as an alias for RT matching. Uncuttable middle-only overlaps stay intact and are counted.
- **Carried platform (`Timetable::call_stops`)**: when an out-of-country winner lacks a platform that the country-owning
  loser named on the same station, `kante serve` (`App::call_quay`) displays it (live updates take precedence).

## Station change times, infra, names and towns

- **`stop_change_secs`**: non-CH `Precision::Station` stops get their feed min transfer time, else station max generic
  transfer time, else 300 s (rail) / 180 s (other), capped at 900 s.
- **Infrastructure overlay (`Builder::add_infra`, e.g. ÖBB-Infrastruktur)**: applied post-join to rail-served stops
  only; overrides track labels (with sectors) and official pair min change times (longest wins on conflict).
- **Names & towns (`registry.rs` `says_town`)**: owning feed's name gets registry municipality prepended unless already
  present (whole words, last word of multi-word town, dot abbreviation, or neighbouring town within 10/20 km). Alternate
  names stored in `station_names` (`NAME_OTHER_FEED`, `NAME_AS_WRITTEN`).

## Rides inside a region (`Region::inland`)

Prevents foreign-feed cabotage inside regions that set `Region::inland` (CH+LI; not DE/AT). **Rule
(`kante_core::inland_ride`)**: a seated ride (across all in-seat continuations) boarding and alighting inside the
region is offered only if every ridden trip belongs to that region's feeds (on-board start excluded).
- **Boundary**: exact `ch.territory` polygons (swissBOUNDARIES3D via `kante/scripts/territory.py`; Büsingen & Campione
  excluded, Basel Bad Bf & LI included), evaluated per station.
- **Encoding & enforcement**: `import.rs` (`mark_inland`) sets region index in upper 4 bits of call `pattern_flags`
  (`FLAG_INLAND_SHIFT`) + `PATTERN_INLAND` (including CH trips chained to foreign trips). Enforced by `raptor/src/plan.rs`,
  `server/src/alternatives.rs`, and `raptor-query continuations`. Disabled on CH-only builds.

## Join report & Austria feeds

- **`built/join-report.txt` (`join/report.rs`)**: logs per-feed validity (`EXPIRED`), station/trip join counts, and
  unjoined busy stations (>= 10 train dep/day within 2 km). `JoinReport::check` fails builds exceeding `LIMITS` (fix
  individual stations in `overrides.tsv`).
- **Austria MVO sets**: rail and regional sets do not duplicate trains (replacement buses join by time); CH trips win
  over Vorarlberg buses while carrying Vorarlberg bay labels; `mvo-stops` supplies localities & `extids_obb`; Flex sets
  and transfer points are not fetched.
