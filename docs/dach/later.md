# Follow-up work

## Search

- Reduce peak memory for the national places build. The 119 s run used 8.25 GB of heap and 11.59 GiB peak RSS. Places occupy 1.87 GB, stations 58 MB.
- Recheck warm Swiss latency on the combined index, especially the 63 queries without a position. The first paired run was about 8% slower at p50 and p95.
- Improve ordering for ambiguous station names and entrances. In station-only search 33 of 1,585 German queries ranked second or third. All 458 Austrian queries ranked first.
- Replace the fixed `Country` enum and `STATION_CODES` in `search/src/country.rs` (and the `Country` → region id match in `search/src/lib.rs` `region_indexes`) with country codes read from the region table, so a fourth region needs no change in the search crate. Changes the index format.
- Review the 53,681 German address points still missing a town or postcode after map matching, and the remaining reverse and category misses in [search.md](search.md).

## Terrain and registers

- Kept heights for DE+AT are 2.41 GB as f32 (`raw/de/dem/terrain.bin` 2.17 GB, `raw/at/dem/terrain.bin` 0.24 GB). Accepted for now. All 476 M of them are multiples of 0.5 m (Mapterhorn z12). Options measured with `elevation/examples/kept_size.rs`:
  - i16 half-metres: lossless, 1.46 GB on DACH, slopes byte-identical. Tried in a branch and not handed in: it needs a format switch.
  - 0.5 m deltas per tile: 28–30 % of the size; with deflate, 11–18 %. Both lossless, but they cannot be read in place.
  - A plane per flat block: about the same size as the deltas, but 2–6 % of edges change slope. Not worth it.
  - Slopes only, keeping no heights: 0 B on disk, but every build fetches 894 MB of tiles again (7 min against 2 min).
- Elevation step: 13.9 GB → 3.8 GB peak on DACH with the banded step. A final measure with the f32 store under the 12 GB cap is still to do.
- A DACH build without the Swiss model's URL misses 64.6 M of 135.9 M Swiss-grid pixels, just under the "half missing → model skipped" rule. Name the Swiss URL in three-country builds.
- Swiss-map slopes made from the wider Swiss store written on DACH differ from those made from Switzerland's own store (same size, different bytes). The binary before the bands does the same; not yet explained.
- Thuringia's address register is not read: its portal is behind a bot challenge. The 13 states' files fetched are in `dach-data\f2\de\register`.
- Hills per region in meta: done (69738530). Nothing missing.

## Routing

- **A pattern's earliest vehicle stands for later ones with other continuations:** the scan boards the earliest vehicle of a pattern and drops later ones, though a later one may go on seated as another trip where the earlier does not, so seated journeys on the later one are lost. `main` has it (149cee70); test `a_later_vehicle_goes_on_where_the_earlier_does_not` (`raptor/src/tests.rs`, ignored), to be fixed on `main`.
- **Stream `raptorindex.bin` build:** Current in-memory `RaptorIndex::build_with_footpaths` peaks at ~1.49 GB heap on CH and ~5.2 GB heap on 3-country DACH; streaming pattern/stop chunks into temporal/regime bucket files and transposing day matrices in stripes cuts peak heap to ~226 MB (CH) / ~558 MB (DACH, 18.4 s wall, 2.19 GB file).
- **Scale ALT landmarks (`LmRow`) beyond 18.2 h:** `LmRow` stores 1-second `u16` distances (`u16::MAX = 65,535 s`); on CH `LM[0]` already reaches `65,280 s` and 3 of 8 landmarks are one-way terminal stops (`from = u16::MAX`). Storing 4-second units (`LM_SHIFT = 2`, 72.8 h range, still 32 B/station) and picking landmarks from the main strongly-connected component avoids saturating `walk_alt_max_speeds` across full DACH.
- **Long cross-network journeys (e.g. Zürich HB → Wien Hauptbahnhof):** Single-threaded 4 h range on full DACH (with Austria's feeds) takes 530–685 ms (8 journeys via Arlberg RJX / München); check ALT admissibility on DACH and pre-first-journey pruning, and benchmark `de-requests.jsonl` / `at-requests.jsonl` by distance class against Swiss queries of the same class.
- **3-country Swiss `RssFile` and `k = 8` synthetic curve:** Measure file-backed pages touched by Swiss queries on full DACH vs Swiss-only (synthetic `k = 1 → 4` is `327 → 356 MB`, `1.09×`; target `<= 1.15×`) and re-run `k = 8` on the 16 GB Linux box.

## Walking, links, shapes

- **Remaining `LatLon::xy()` callers (left to avoid shifting Swiss caches):** `crates/link/src/doors.rs` (22 sites: `Plan` grid, `through_building`, `2.0 m` merge / `15 m` distance in `doors.bin`), `crates/osm/src/build.rs:1297` (`LiftDef` `0.5 m` overlap in `walkgraph.bin`), plus offline QA bins `crates/link/src/bin/compare.rs` and `crates/osm/src/bin/walk-quality.rs`.
- **`shapes` detour-length cap on DACH:** unclipped DACH (`1,228,266` distinct hops; `70,055` straight = `1.30%`; `>5×: 2,148`, `>10×: 284`) fixes `Egelsee → Steinheim` (`2,400.7 m`, `1.22×`), but `41` hops still exceed `5 * straight + 6 km` (up to `56 km` loops in Cologne, Düsseldorf, Munich, Göttingen, Halle) because `matcher.rs` caps cost seconds rather than metres; `0` Swiss `ch-main` hops exceed `5 * straight + 6 km`, so adding that physical length cap in `matcher.rs::hop()` is ready once Swiss-gate-verified.
- **`shapes-net` build speed and heap (`787.8 s`, `7,217 MB` heap on 16 DACH+border PBFs):** `net.rs::for_each_block` decompresses all PBF blocks 3 times (including `DenseNodes` in relation/way passes) and `Grid::build` holds `chunks` + `entries` together; skipping node blocks in passes 1–2 and streaming grid entries would cut wall time and peak heap roughly in half.
- **`shapes` build memory (`2,400.6 s`, `6,546 MB` heap / `6.93 GB` `RssAnon`, `2.34 GB` `RssFile` on `348,303` shapes):** per-thread `Scratch` (`KEEP_PAGES = 6144`, ~120 MB/thread) plus accumulated pattern results can be streamed/trimmed if a tighter build cap is needed.
- **`links` remaining private peak (`1,268 MB` `RssAnon` / `1,075 MB` heap, `37.4 s` on `539,409` DACH stops; down from `2,907 MB` / `47.0 s`):** `~880 MB` is heap-deserialized `OsmExtract` (`653 MB` on disk); flattening `OsmExtract` to `Arr` would bring `links` private memory under `400 MB`.
- **Target Linux host re-measurement:** re-check `links` (with expanded Austrian feeds), `shapes-net`, and `shapes` build/start private memory on the 16 GB Linux measurement host.

## App map

- The satellite view beyond the border lacks a few icons: its outside layers are the plain map's, and `circle_dark_grey_12`, `dot_dark_grey_6` (place dots) and `vinyard_green` are in the plain style's icon sheet, not in the satellite style's (41 images against 71, 25 only in the satellite one, 4 of another size). MapLibre says so in the console. So before the merge of the map bar too. A second icon sheet in that style, with the borrowed layers naming it, would fix it.
- The satellite view where swisstopo has no photos (Berlin) is the plain map, with nothing telling the user why. A line once per visit ("photos only in Switzerland and Liechtenstein", three languages) was left out: it would also show without the map bar.
- `GL_INVALID_VALUE: glTexSubImage2D… Offset overflows texture dimensions` in the console when the view changes between map and satellite in one visit: seen in Bern with Switzerland alone, with and without the bar, and on the build before the merge. Cause not looked for.
- Not timed after the merge of the map bar (owner's decision, performance later): first load and the reveal in Bern against `main`, and the seven-round Bern table with regions on and off on the merged build.
- The bar and the reveal were looked at in desktop Chromium with touch events, not on a phone; Basel and an outside host that is down during a reveal were not looked at (the reveal gives up after 20 s, the outside source after 16 s at most).
- Metro is one kind of vehicle with tram (`kindOfMode` in `src/vehicle-kind.ts`, as the Swiss file has it), so a station only metro lines call at (Vienna's U-Bahn) is headed "Stop" with a tram icon. A metro kind of its own needs an icon and a word in the three languages.
- More in [app-map.md](app-map.md), "What is left": the 215–240 ms frame when the outside map joins, a tap on a stop beyond the border against a real timetable, relief and rock drawing beyond the border, outside buildings as blocks, sparse low zooms.

## Measured, to optimize

Numbers from Swiss gate runs (`docs/dach/gate-log.md`), synthetic/memory-limit benchmarks, and the full 3-country DACH build (`76b9821a`, `docs/dach/status.md`):

- **Swiss `Plan` latency (`+19.2%` in Run 4 — Streams B & C):** Paired interleaved `taskset` `Plan` on `4b8abae0` regressed `+12.81 ms` (`95% CI [+9.86, +15.49] ms`, `p50 63.4 → 81.7 ms`, `p95 391.7 → 492.1 ms`; Run 2 post-C `+8.0%`, Run 3 post-B `+17.5%`). Commit `8deaaedd` (`raptorindex-v10`) targets `+1–4%` and should be re-verified on the Swiss gate once optimization resumes.
- **`doors.bin` startup heap (`+67.1 MB` on DACH — Stream D):** Full 3-country `kante serve` starts in `0.07 s` with `48 MB` private RSS (`69 MB` heap), of which `67.1 MB` comes solely from loading `doors.bin` (every other cache is `+0.0 MB` heap).
- **Serving disk (`+28.5%` on CH; `17.93 GiB` on DACH) & `RssFile` (`+7.8–13.0%` on CH — Streams B, D, F):** Swiss serving deploy set grew `2,690.5 → 3,457.1 MB` (`raptorindex.bin 625 MB`, `ttindex.bin 67 MB`, `walkindex.bin +57 MB`), pushing post-request `RssFile` to `1,983 MB` (`+13.0%` vs fresh ref `1,755 MB`, `+7.8%` vs Run 3 ref `1,841 MB`). Full DACH serving set is `17.93 GiB` (`walkindex 4.16`, `doors 4.02`, `walkgraph 3.47`, `raptorindex 2.09`, `search-places 1.79 GiB`; build-only `shapes-net 2.36 GiB` + `links-cache 189 MiB` excluded).
- **Low-RAM concurrent `Plan` thrashing (`MemoryMax=1000M` — Stream B / server pool):** On Swiss `89fde70e`, `MemoryMax=1500M` (`MemorySwapMax=0`) runs all workloads cleanly (`0` errors/OOMs, 8-thread `Plan p50/p95 = 331/1,316 ms`, `peak_anon 984 MB`), whereas `MemoryMax=1000M` has `0` OOMs but 8 concurrent scratches (`~62 MB/slot`, `peak_anon 812 MB`) leave `< 200 MB` for page cache (`3.9–4.5M` major faults, `Plan p95 = 16.1–17.6 s`). Limiting concurrent `Plan` slots or shrinking scratch avoids thrashing on 1–1.5 GB hosts.
- **Cold DACH build time (`~72 min`) & 12 GB peak proximity (Streams D, E, F):** Cold `shapes` (`40.0 min`, `6,546 MB` heap) and `shapes-net` (`13.1 min`, `7,217 MB` heap) are ~74% of cold DACH build time; `osm` (`9,866 MB` RSS), `doors` (`10,853 MB` RSS), `walkindex` (`11,761 MB` RSS), and `search-places` (`12,040 MB` peak RSS) sit right at the 12 GB ceiling.
- **Multi-region `deploy/` host updates (Stream J):** Hardlink unchanged map caches across releases (avoiding `18 GiB × 3` disk), set `MemoryMax` on `kante-engine.service` / `kante-deploy.service`, raise cold first-build `TimeoutStartSec`, wire `KANTE_REGIONS` fetching, and extend `kante probe` / `features_kept` for per-region features.

## Timetable and join

- **Buses still shown twice:** 1,072 pairs Swiss feed / DELFI, 820 Swiss feed / Vorarlberg, 76 on-demand (Krauchenwies). About half are two real buses (calls of their own more than 1 km apart); 795 lie 300 m to 1 km apart and need a rule finer than distance; 110 need a cut at a call the two do not share ([join.md](join.md), 3).
- **Platforms Austria's railways' set does not name:** a track sign at 36 % of its calls (716 of 3,990 boarding rows). None at Salzburg Hbf, Innsbruck Hbf, Wels, Wörgl, Kufstein, Villach, Klagenfurt, Bregenz; no other set of the portal has them.
- **Station numbers (UIC/EVA) for tickets:** only where a station met the Swiss feed's: 263 of 7,483 German stations with trains, 15 of 1,806 Austrian. Sources not yet read: the register's `extids_obb`, OpenStreetMap's `uic_ref`, DB's station data.
- **Dropped calls for live data (stream C):** 855 DELFI calls in 811 trips are left out as impossible; a table of them would let live positions be matched by call number.
- **The carried platform says nothing of its source in the API:** `call_stops.feed` is in the timetable, `model::Quay` has no field. The live board (`liveapi.rs`, `Due`) still shows the trip's own stop.
- **Trains left as they are:** 212 pairs DELFI / Austria's railways (night trains cut outside the three countries, Břeclav to Bohumín), 31 Swiss / DELFI, 3 Swiss / Austria.
- **Wiener Linien's line colours and line 49B:** the Eastern Region's set has 5 coloured routes where Wiener Linien's own file had 276, and 1,742 of its trips are missing.
- **[join-report.md](join-report.md) still shows the run of round 1** (ÖBB's 2026 file, Wiener Linien's own); the numbers of 14 December 2026 are in join.md and in `built/join-report.txt`.
- **Other streams' files that still name the old Austrian files:** `tools/build_holiday_grid.py`, `kante/tools/scale/dach_*requests.py`, the proto comment on `Trip.feed`, and [data-sources.md](data-sources.md) (says the national feeds are untested).
- **The search's own outline of Liechtenstein** (`search/src/country.rs`, a hand polygon to 100 m) could be the region's ground (`kante_core::region::Territory`, swisstopo's outline to a metre), which the timetable step now has for the rides inside a region.
- **Rides inside a region, left open:** the 54 trips that are pieces with two calls inside Switzerland ([join.md](join.md), "Rides inside a region") are stretches of Swiss trains and buses the Swiss feed does not have itself; and a vehicle that goes out of the region and in again (438 trips, none a coach) can be left abroad and caught again there, as two rides. The router could refuse to board the vehicle a traveller has just left.
- **Timed connections in Austria's sets** (`transfers.txt` type 1: 115,986 in the Eastern Region's, 157,292 in Styria's) are counted, not read.

## Live data

- **A cancelled stretch of an alias does not end the ride** (stream A's live-data round, finding 4). A losing feed's
  trip that is an alias of a stretch of a kept trip can be cancelled alone: DELFI cancels its B-C train while the
  Swiss feed's A-B-C-D train, which stands for it from B to C, is kept. The matcher turns that into skipped calls B
  and C on the kept trip, and the router rides past a skipped call: A-D stays on offer though the vehicle does not
  run from B to C. What it needs: a hop that does not run, as live data, read by every scan that rides a trip
  (`ride`, `ride_inland`, `scan_pattern`, `scan_inland`, alternatives, the lower bounds), so that a ride ends at the
  first hop that does not run; skipped calls stay what they are (the vehicle passes without stopping).
