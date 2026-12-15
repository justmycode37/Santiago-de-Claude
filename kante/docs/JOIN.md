# The join: several feeds, one timetable

How `kante-gtfs` (`engine/crates/gtfs/`) merges selected regions' feeds into one `Timetable`. Timetable fields: [ARCHITECTURE.md](ARCHITECTURE.md); CLI: [BUILD.md](BUILD.md).

## Order

Feeds load in region-table order (Swiss feed 0 first), appending stops, stations, patterns and trips so Swiss-only builds are byte-identical and Swiss indices/ids never shift (`tests/join.rs`). Stop times stream trip-by-trip into compact runs (2^32 rows / 65,535 calls per trip guard).

## Stops and stations of a feed with registry ids

DE/AT feeds use DHID/IFOPT ids (`de:08335:6554:1:2`).
- **Stations**: grouped by first three colon fields (`station_key_of`), else parent or singleton (`<feed>:<id>`). `_G` twins within 250 m merge with the base stop; farther apart they stay distinct (same station within 2 km).
- **Quays**: 5-field ids, platform codes, or registry quays get `Precision::Quay`; label and position prefer registry (`ZhvQuay`, unless >2 km from feed), else feed. 3-field station stops keep `Precision::Station` and no invented platform.
- **Registries** (`registry::Registry`): ATLAS (CH), zHV (DE), MVO stop register (AT); mismatched area fields match by station + last field when unique within 120 m.
- **Invalid calls** (non-Swiss feeds only, counted in report): entrance/passage calls map to station; impossible hops (>20 km at >400 km/h) are pruned to the longest feasible run (`runs::possible_calls`). Route/trip-restricted `transfers.txt` rows are skipped; `pathways.txt` is ignored.
- **Lines** (`assemble::category_of`): inferred from short name prefix, else route type (101=ICE, 102=IC), else mode; Austrian rail routes split into lines by train kind.

## In-seat continuations

Built from `transfers.txt` type 4, blocks (same station <=15 min on a common day), and split trains with the same number (<=30 min, `Builder::chain_trains`) when `FeedSource::infer_continuations` is set.

## Guaranteed connections

`transfers.txt` type 1 rows (`Timetable::guarantees`, `kante-raptor/src/plan.rs`) hold across all feeds:
- **Trip-to-trip**: zero walk/margin/change time; holds iff second trip's live departure >= first's live arrival.
- **Stop-to-stop / line-to-line**: waives margin, change time and `stop_change_secs` while keeping inter-stop walk; live times always govern; most specific rule wins (trip > line > stop). Conflicting type 2/3 rows are reported and kept ([known-bugs.md](../../docs/known-bugs.md)).
- Exposed as `Walk.guaranteed` / `Leg::Transfer::guaranteed` without tight-change warnings.

## Which stations are the same

Joined (`join/stations.rs`, 1-to-1, up to 3 call rounds) by: **key** (shared registry key), **override** (`src/join/overrides.tsv` `same`/`differ`), **name** (word-normalised within 250 m, or 3 km rail-to-rail; rail never matches non-rail), **place** (rail within 200 m sharing a >=4-letter word, unique), or **calls** (same-journey trips calling at same minute: >=2 within 3 km rail / 400 m other, or 1 within 150 m). Joined stations keep their index and adopt the country-owning feed's record; old ids remain in `station_aliases` and UIC in `Station::didok`.

## Which trips are the same journey

`join/pairs.rs`: **trains by number** (digits <=5, >=2 shared stations within 10 min on common day, or 1 at terminal; same-feed DELFI duplicates drop overlapping days from the later trip); **other modes by time** (same mode, >=2 stations within 2 min in order, matching line name or >=4 shared calls covering most of shorter trip). Midnight-crossing trips check +/-1 day; unjoined stations <=300 m match within 45 s.

## Who carries what

`join/cut.rs`: per pair, stretch and day one feed wins (never mixing calls). **Swiss trips always win**; otherwise the country-owning feed wins each hop (departure country, else arrival, else earlier feed). Losers keep uncovered days and uncovered stretches as `TRIP_PIECE` (`<feed>:<id>#<from>-<to>`) linked by in-seat continuations, with losing ids kept in `trip_aliases`. Pairs split only where continuations tie them (or matching tails are trimmed); unsplit middle overlaps are kept and counted.

**The loser's platform**: when a winning foreign trip lacks a platform at a stop where the country-owning loser had one in the same station, `Timetable::call_stops` records it for display (`App::call_quay`; live overrides it).

## Changes at a station without platforms

Non-Swiss `Precision::Station` stops get `stop_change_secs`: feed's own transfer time, else max generic station transfer, else 300 s (rail) / 180 s (other), capped at 900 s.

## Names and towns

Municipality comes from the national registry (`Municipality` / `hst_gem_name`; none for CH). The shown name prepends the town unless `names::says_town` finds it already present (or a nearby town <=10/20 km). `station_names` indexes `NAME_OTHER_FEED` and `NAME_AS_WRITTEN` for search.

## Rides inside a region

Regions with `Region::inland` (Switzerland+Liechtenstein) disallow foreign-feed cabotage (`kante_core::inland_ride`): a seated ride (across continuations) boarding and alighting inside the region's `ch.territory` polygon (written by `kante/scripts/territory.py`; Büsingen/Campione excluded, Basel Bad Bf and LI included) is offered only if every trip ridden belongs to that region's feeds (on-board replans exempt). `assemble::mark_inland` sets the upper 4 bits of `pattern_flags` and `PATTERN_INLAND`; enforced in `raptor/src/plan.rs`, `server/src/alternatives.rs`, and `raptor-query continuations`.

## The report and its limits

`built/join-report.txt` logs per-feed dates (`EXPIRED`), counts, station/trip join rules, UIC coverage and unjoined busy stations (>=10 rail departures/day within 2 km). `JoinReport::check` fails the build if expired or over `LIMITS`; fix single stations in `overrides.tsv`.

## Austria's national feeds

MVO's 9 sets do not duplicate rail numbers (replacement buses join by time); Vorarlberg buses yield to CH trips while lending bay labels via `call_stops`. MVO's stop register supplies towns, names, tracks and `extids_obb` railway numbers (foreign rows ignored); Flex sets and transfer points are not fetched.
