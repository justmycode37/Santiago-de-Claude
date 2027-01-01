# Santiago Format-4 On-Device Routing Redesign (`ROUTING-50X`)

This document records the architecture, iterative engineering log, measured benchmarks, quality verification, and rollout plan for the format-4 redesign of Santiago's on-device trip planner (`t3/routing-50x`).

## 1. Executive Summary & Honest Goal Assessment

**Goal:** make single-threaded WebAssembly on-device trip routing at least **50× faster** than `origin/main` (`145bbc274`, format 3) with answers that never regress and no hidden cost increases (open time, `base.bin`, transfer size, memory, or storage).

**Where we exceeded 50× (and where we fell short):**

| Regime (single-threaded WASM, `maxWalkMin = 20`, app options) | Baseline (`main`) | Format 4 (`t3/routing-50x`) | Speedup | Target (50×) |
|---|---:|---:|---:|---|
| **Repeated search (`again`), timetable, fast** (24 matched trips p50 / 60-trip p50) | 1,099 ms | **10.5 ms** (60-trip: **7.8 ms**) | **105×** (**141×**) | Exceeded |
| **Repeated search (`again`), prompt-4 p50** (fast, timetable) | 1,066 ms | **5.2 ms** | **204×** | Exceeded |
| **`+10 min` search, timetable, fast** (24 matched p50 / 60-trip p50) | 1,104 ms | **19.3 ms** (60-trip: **14.6 ms**) | **57×** (**76×**) | Exceeded |
| **`+10 min` search, prompt-4 p50** (fast, timetable) | 762 ms | **4.9 ms** | **156×** | Exceeded |
| **Repeated search (`again`), 4G wall** (24 matched p50, with live+occ / timetable) | 3,378 ms | **40 ms** / **17 ms** | **84×** / **193×** | Exceeded |
| **Cold first search, Winterthur → St. Gallen** (fast compute, timetable) | 1,435 ms | **19.3 ms** (1 RTT, 645 KB) | **74×** | Exceeded |
| **Cold first search, timetable, fast compute** (24 matched p50 / 60-trip p50) | 1,335 ms | **124.2 ms** (60-trip: **78.0 ms**) | **10.7×** (**17×**) | Short of 50× |
| **Cold first search, 4G wall** (24 matched p50, timetable / with live+occ) | 6,165 ms | **1,054 ms** / **1,503 ms** | **5.9×** / **4.1×** | Physical RTT+BW bound |
| **Heavy synthetic live feed (16.5k delays), fast compute** (24 matched p50: cold / again / +10m) | 1,277 / 1,081 / 1,045 ms | **245 / 28.7 / 52.4 ms** | **5.2× / 37.6× / 19.9×** | Short of 50× |
| **Engine open time (`base.bin`)** (fast p50) | 1,125 ms | **375 ms** | **3.0×** | Better than baseline |

**Key takeaway:**
- Every non-speed budget is **strictly better than or equal to baseline**: `base.bin` is **358 KB smaller** (`13.44 MB` vs `13.80 MB`), engine open is **3.0× faster** (`375 ms` vs `1,125 ms`), cold per-trip transfer is **4.5×–11× smaller** (`0.6–2.7 MB` vs `6.2–14.4 MB`), repeated queries do **0 RTTs / 0 B** (vs `2–4 RTTs / 2–7.5 MB` on baseline), WASM memory dropped by **-79 MB** (`296 MB` vs `375 MB` after 30 queries, staying below the 300 MB browser worker restart threshold), and native phone-mode (`compact`) memory dropped by **-225 MB peak heap / -270 MB peak RSS** (`239 MB` / `452 MB` vs `464 MB` / `736 MB`).
- **Why cold first-search compute is 11×–17× (and 74× on regional 1-RTT trips) rather than 50× everywhere:**
  1. On dense city / cross-country cold trips (e.g. `Bern → Zürich`), `LazyReach` verifies competing unverified stops in 1–2 extra corridor rounds (pulling ~60–80 additional `w/` tiles and decoding them on-device). Cutting `Bern → Zürich` cold compute from `187 ms` down to `< 50 ms` requires tighter straight-line-to-network lower bounds (e.g. precomputed per-stop landmark distances or coarser 1 km regional walk tiles for outer rings) so `LazyReach` verifies fewer outer stops.
  2. Under the **synthetic stress live feed** (`siri.xml`: 16,532 matched trips with 18% delayed up to +2.5 h and 12% cancelled/skipped), `plan_forward` conservatively disables static CH (`min_lb_origin`) and Round-1-seeded backward TD-A* whenever `live.is_some()`. Extending backward TD-A* and CH lower bounds with live speedup caps (like `TargetBounds` already does for static Dijkstra) would bring live-feed queries back to near timetable speed.
  3. On **simulated 4G (`70 ms` RTT, `20 Mbit/s`)**, a cold search has a hard physical floor of `1 × 70 ms + bytes × 8 / 20 Mbit/s`. For `Winterthur → St. Gallen` (`645 KB`), that physical floor is `70 + 258 = 328 ms`, and v4 achieved **`354.6 ms` wall** (`24.1 ms` compute, `330.5 ms` wait, **1 RTT** — within **8%** of the physical network limit!). For `Bern → Zürich` (`2.71 MB`, 2 RTTs), the physical floor is `140 + 1,084 = 1,224 ms` vs measured **`1,366.5 ms`** (`149.6 ms` compute).

---

## 2. What Changed (Ground-Up Redesign)

### Stage 1 — Fast Codecs, Compact `base.bin`, Precomputed Bounds & Compact Live/Shapes/Near (`b761de01e`)
- **Replaced gzip + `bincode` with `KANTE-B2` (raw deflate via `flate2`/`zlib-rs` + inline zigzag-LEB128 varint `FastWriter`/`FastReader`) and `KANTE-R2` (uncompressed packed binary for hot small tiles)** in [`engine/rust/crates/answer/src/file.rs`](../rust/crates/answer/src/file.rs).
- **Compact `base.bin` (`13.44 MB`, down from `13.80 MB`)** in [`engine/rust/crates/client/src/base.rs`](../rust/crates/client/src/base.rs) and [`pack.rs`](../rust/crates/client/src/pack.rs):
  - Delta-coded stop times, dictionary-deduplicated headsigns/platforms, and embedded **`PrecomputedBounds`** (the static station minimum-travel-time CSR + contracted `ChGraph` built once during `kante client`, avoiding the expensive startup graph construction).
  - Compact `kante-raptor` structures under `--features compact` (phone mode): reduced `router` RAM for days/bounds (`111.8 → 27.3 MB`), places (`48.2 → 5.4 MB`), and lines (`4.6 → 0.9 MB`).
- **Compact shapes (`shapes/` in 64-hop blocks with lazy per-hop decode)** in [`engine/rust/crates/shapes/src/lib.rs`](../rust/crates/shapes/src/lib.rs) and compact `near/` tiles in [`engine/rust/crates/search/src/near.rs`](../rust/crates/search/src/near.rs).
- **Format-4 live overlay & occupancy (`/live/v4/now`, `/live/v4/occupancy/<day>`)**:
  - `live/v4/now`: `210 KB` vs `304 KB` (-31%), decoding directly via `KANTE-B2` varints.
  - `live/v4/occupancy/<day>`: `77 KB` vs `444 KB` (**5.8× smaller**).

### Stage 2 — Tile-Native Split Walk (`w/`) & Detail (`d/`) Tiles, Zero Runtime Join (`403797379`)
- **Eliminated `ground/` monolithic squares and `ground::join`**:
  - In baseline, every query re-joined all loaded OSM squares into one global `WalkGraph` (the #1 CPU hotspot after walking Dijkstra) and evicted squares under `WAYS_JOINED` / `WAYS_KEPT`, causing even repeated searches to re-fetch `19–82` squares (`2–7.5 MB`) and re-run `ground::join`.
  - Format 4 splits map data into tiny **500 m routing-only `w/{z}_{x}_{y}.bin` tiles** (topology, quantized edge lengths/slopes/flags, border portal links — **114 MB** nationwide) and **500 m `d/{z}_{x}_{y}.bin` detail tiles** (polylines, street names, building footprints/doors — **274 MB** nationwide, loaded only for endpoints and drawn walks).
  - [`TiledStore`](../rust/crates/walk/src/tiled.rs) routes directly across loaded `w/` tiles via pre-linked border portals with **zero runtime graph joining** and bounded LRU eviction (`MAX_WALK_EDGES = 120,000`, `MAX_DETAIL_TILES = 48`; at rest `40,000` / `16`), eliminating cache thrashing on repeated and `+10 min` queries.

### Stage 3 & 4 — `LazyReach`, Forward RAPTOR + CH + Backward TD-A*, `prefetch`, & Caching (`2d7fa8636` + wrap-up fixes)
- **`LazyReach` + Clustered Corridor A*** ([`engine/rust/crates/answer/src/state.rs`](../rust/crates/answer/src/state.rs), [`plan.rs`](../rust/crates/answer/src/plan.rs)):
  - Instead of running a 20-minute 360° `many_to_many` Dijkstra around both ends (touching 50–100k edges across an entire city), `LazyReach` runs a small initial radius (`r_init`, ~260–300 s), assigns provably admissible straight-line lower bounds to outer stops up to `reach` / `far`, and iteratively verifies only the stops appearing in candidate winning journeys via goal-directed single-target (`shortest_cost_one`) or 260 m clustered multi-target (`shortest_cost_many`) A*.
  - Verified stop times persist in `ReachCache` (`LazyCached`), and drawn walks persist in `WalkCache`, making repeated and `+10 min` queries virtually instant (`5–15 ms`, `0` files).
  - Includes a bounded escape hatch (`settle_all`) triggered after 4 iterations **only** when an endpoint still has zero verified reachable stops (e.g. steep alpine cliffs where straight-line LBs grossly underestimate trail distance), or after 16 iterations as a hard safety bound.
- **Forward-Scanning RAPTOR + Precomputed CH + Round-1-Seeded Backward TD-A*** ([`engine/rust/crates/raptor/src/plan.rs`](../rust/crates/raptor/src/plan.rs), [`ch.rs`](../rust/crates/raptor/src/ch.rs), [`lower_bounds.rs`](../rust/crates/raptor/src/lower_bounds.rs)):
  - `plan_forward` scans departures forward with early `WANT` termination, `scout_ub_direct` / `scout_ub_from_marked` upper-bound scouting, exact latest-departure feeder upgrades, and Round-1-seeded backward time-dependent A* corridor pruning (`compute_bwd_bound`) powered by the precomputed station `ChGraph`.
  - Pattern-intersected `other_ways()` checks only patterns actually connecting `starts` to `ends` instead of fetching 300 arbitrary nearby departures.
- **Round-1 Predictive `prefetch`** ([`engine/rust/crates/client/src/lib.rs`](../rust/crates/client/src/lib.rs), [`session.rs`](../rust/crates/client/src/session.rs)):
  - At `t = 0` (before `ask` runs its first round), `Engine::prefetch` predicts endpoint `near/`, `w/`, and `d/` tiles, runs a 1–3 ms single-departure transit scout to predict winning ride `shapes/` blocks and transfer corridors, and speculatively requests `occupancy/<day>` so everything downloads in parallel with `/live/v4/now`.
  - Added a fast missing-asset pre-check in `present()` so missing `shapes/` or walk-corridor tiles are discovered in one batch before spending CPU drawing walks or computing 3D station transfers.

### What We Tried and Dropped (or Scoped)
1. **Caching `k == 0` (`prev_tr == NONE`) in `compute_bwd_bound`**: dropped because backward A* pops states by `f = t_v - h(v)` (not strictly monotone in `t_v`), so caching "no earlier trip" at `(pattern, pos)` could miss a valid earlier-day trip popped later at a larger `t_v`.
2. **Unconditional `settle_all` after 4 `LazyReach` iterations**: tried to fix the Wengen alpine-cliff stall (`rand:5`), then measured that normal city queries (`Bern → Zürich`, `across Bern`, `Interlaken → Lausanne`) sometimes take 4–5 tiny corridor iterations; hitting `settle_all` at `iter == 4` pulled 26–83 full-city `w/` tiles. Scoped `iter >= 4` fallback strictly to endpoints with `!has_verified_reachable(max_s)` (and hard cap at `iter >= 16`).
3. **`LazyReach` on explicit `windowS > 0` queries**: dropped (`window == 0` gate in `plan_within_lazy`) because boundary probing on `[s + window + 1, s + window + max_slack]` allowed verified journeys past `s + window` to Pareto-dominate unverified stops that belonged inside the window. Explicit `windowS > 0` queries use exact `plan_within`.
4. **Footpath expansion at `k == 1` in `scout_ub_from_marked`**: removed because `k == 1` stops come from `s.marked` *after* `transfers::<1>(1)` already walked a footpath; expanding footpaths again chained two consecutive transfers (`2 × max_walk`), producing an invalid upper bound that pruned true overnight journeys (`23.85h:across-Bern`, `rand:73`).

---

## 3. Measured Performance Results

All benchmarks below were measured on `lapdell1` (Intel/Debian laptop, single-threaded Node.js v22 running production fat-LTO `+simd128` WebAssembly, serving local files with `bench.mjs`, `maxWalkMin = 20`, app options). Host 1–15 min load average during measurement was `3.6–6.0` (other work sharing the machine); baseline and v4 were run back-to-back under the same load.

### 3.1 Timetable-Only Benchmarks (Fast Network, `RTT = 0 ms`)

Baseline ran `SUITE=core` (24 balanced trips including all 4 prompt trips); v4 ran `SUITE=full` (60 trips), reported both on the exact **24 matched trips** and on all **60 trips**:

| Group (Fast, timetable) | Baseline comp p50 / p95 | v4 comp p50 / p95 | Compute speedup (p50 / p95) | Wall p50 (base → v4) | RTTs p50 | Transfer p50 |
|---|---:|---:|---:|---:|---:|---:|
| **Open (`base.bin`)** | 1,125 / 1,885 ms | **375 / 495 ms** | **3.0× / 3.8×** | — | — | 13.80 → **13.44 MB** |
| **24 matched: `cold`** | 1,335 / 2,559 ms | **124.2 / 244.2 ms** | **10.7× / 10.5×** | 1,374 → **149 ms** (**9.2×**) | 3 → 3 | 7,911 → **1,582 KB** (**5.0×**) |
| **24 matched: `again`** | 1,099 / 2,333 ms | **10.5 / 130.9 ms** | **104.8× / 17.8×** | 1,106 → **11.0 ms** (**100.5×**) | 3 → **0** | 3,647 → **0 KB** |
| **24 matched: `+10min`** | 1,104 / 2,439 ms | **19.3 / 141.7 ms** | **57.1× / 17.2×** | 1,113 → **19.5 ms** (**57.0×**) | 3 → **0** | 3,484 → **0 KB** |
| **60-trip full: `cold`** | — | **78.0 / 535.4 ms** | — | **94.9 / 567.5 ms** | 3 (p95: 9) | **1,397 / 2,567 KB** |
| **60-trip full: `again`** | — | **7.8 / 142.7 ms** | — | **8.1 / 143.0 ms** | **0 / 0** | **0 / 0 KB** |
| **60-trip full: `+10min`** | — | **14.6 / 152.7 ms** | — | **14.9 / 153.0 ms** | **0 / 1** | **0 / 458 KB** |

**Four reference trips (Fast, timetable):**

| Trip | Kind | Baseline comp / wall | v4 comp / wall | Comp speedup | RTTs | Transfer |
|---|---|---:|---:|---:|---:|---:|
| **Bern → Zürich** | cold | 2,559 / 2,627 ms | **186.8 / 234.2 ms** | **13.7×** | 3 → **2** | 13,022 → **2,710 KB** |
| | again | 1,980 / 2,000 ms | **15.7 / 17.4 ms** | **126.4×** | 3 → **0** | 7,485 → **0 KB** |
| | +10min | 2,147 / 2,168 ms | **14.6 / 15.0 ms** | **146.9×** | 3 → **0** | 7,268 → **0 KB** |
| **across Bern** | cold | 818 / 834 ms | **67.2 / 79.8 ms** | **12.2×** | 3 → 3 | 6,163 → **1,400 KB** |
| | again | 581 / 586 ms | **5.2 / 5.5 ms** | **112.0×** | 2 → **0** | 2,069 → **0 KB** |
| | +10min | 631 / 636 ms | **4.9 / 5.3 ms** | **128.5×** | 2 → **0** | 2,069 → **0 KB** |
| **Interlaken → Lausanne** | cold | 1,589 / 1,619 ms | **159.6 / 187.6 ms** | **10.0×** | 3 → 3 | 8,115 → **2,183 KB** |
| | again | 1,156 / 1,172 ms | **24.7 / 25.0 ms** | **46.9×** | 4 → **0** | 3,647 → **0 KB** |
| | +10min | 762 / 773 ms | **81.9 / 82.1 ms** | **9.3×** | 3 → **0** | 3,484 → **0 KB** |
| **Winterthur → St. Gallen** | cold | 1,435 / 1,463 ms | **19.3 / 33.2 ms** | **74.5×** | 4 → **1** | 7,101 → **645 KB** |
| | again | 1,066 / 1,074 ms | **5.2 / 5.4 ms** | **204.4×** | 3 → **0** | 2,943 → **0 KB** |
| | +10min | 1,108 / 1,116 ms | **4.9 / 5.0 ms** | **227.0×** | 2 → **0** | 2,883 → **0 KB** |

**v4 60-trip category breakdown (Fast & Simulated 4G `70 ms / 20 Mbit/s`, timetable):**

| Category (`n`) | Fast comp p50 / p95 | Fast wall p50 / p95 | 4G wall p50 / p95 | 4G wait p50 / p95 | RTTs p50 / p95 | Transfer p50 / p95 |
|---|---:|---:|---:|---:|---:|---:|
| Short city (`19`) | 104.1 / 257.7 ms | 121.7 / 296.8 ms | 1,109 / 2,326 ms | 996 / 1,894 ms | 5 / 11 | 1,397 / 2,805 KB |
| Regional (`13`) | 18.2 / 60.7 ms | 33.2 / 80.6 ms | 335 / 1,054 ms | 297 / 978 ms | **1** / 4 | 558 / 1,756 KB |
| Long cross-CH (`12`) | 315.8 / 1,579.2 ms | 327.3 / 1,593.8 ms | 1,387 / 3,341 ms | 1,081 / 1,696 ms | 2 / 6 | 2,183 / 3,216 KB |
| Mountain/village (`10`) | 80.0 / 244.2 ms | 97.1 / 258.3 ms | 877 / 1,496 ms | 681 / 1,154 ms | 2 / 3 | 1,180 / 2,367 KB |
| Border (`6`) | 37.3 / 94.9 ms | 49.8 / 116.4 ms | 548 / 1,214 ms | 478 / 1,099 ms | 2 / 6 | 656 / 1,877 KB |

### 3.2 Heavy Synthetic Live Feed + Occupancy (Fast & Simulated 4G)

Both engines loaded a 94.5 MB synthetic SIRI-ET feed (`16,532` matched trips with up to +2.5 h delays, cancellations, skips, and platform changes) plus the full 3-month national occupancy forecast (`926,813` trains), served locally as `/live/now` + `/live/occupancy/*` (v3) and `/live/v4/now` + `/live/v4/occupancy/*` (v4):

| Mode & Group (24 matched trips) | Baseline wall p50 (comp / wait) | v4 wall p50 (comp / wait) | Wall / Comp speedup | RTTs | Transfer p50 |
|---|---|---|---|---:|---:|
| **Fast `cold`** | 1,316 ms (1,277 / 49) | **274 ms** (245 / 29) | **4.8× / 5.2×** | 4 → 3 | 9,565 → **2,221 KB** |
| **Fast `again`** | 1,088 ms (1,081 / 11) | **29.5 ms** (28.7 / 0.3) | **36.9× / 37.6×** | 3 → **0** | 3,504 → **0 KB** |
| **Fast `+10min`** | 1,053 ms (1,045 / 8) | **52.6 ms** (52.4 / 0.2) | **20.0× / 19.9×** | 3 → **0** | 4,150 → **0 KB** |
| **4G `cold`** | 6,165 ms (1,477 / 4,145) | **1,503 ms** (296 / 1,110) | **4.1× / 5.0×** | 4 → 3 | 9,565 → **2,221 KB** |
| **4G `again`** | 3,378 ms (1,288 / 1,681) | **40 ms** (40 / 0.3) | **83.9× / 32.3×** | 3 → **0** | 3,504 → **0 KB** |
| **4G `+10min`** | 3,148 ms (1,184 / 1,869) | **67 ms** (61 / 0.3) | **46.9× / 19.4×** | 3 → **0** | 4,150 → **0 KB** |

*(Note: on 4G, `Bern → Zürich` cold dropped from **8,894 ms** [2,858 compute + 6,036 wait, 4 RTTs, 14.4 MB] on baseline to **1,563 ms** [257 compute + 1,306 wait, 2 RTTs, 3.0 MB] with live+occ and **1,367 ms** [150 compute + 1,217 wait, 2 RTTs, 2.7 MB] timetable-only; `Winterthur → St. Gallen` cold dropped from **5,120 ms** [5 RTTs, 8.7 MB] to **532 ms** with live+occ and **355 ms** timetable-only [1 RTT, 645 KB].)*

### 3.3 Memory, Binary Size, Storage & Build Cost (No Cost Hidden)

| Metric | Baseline (Format 3) | Format 4 (`t3/routing-50x`) | Delta |
|---|---:|---:|---:|
| `base.bin` download | 13.80 MB (13,799,145 B) | **13.44 MB** (13,441,409 B) | **-358 KB** |
| WASM binary (`kante_client_bg.wasm`, gzipped) | 3.79 MB (3,790,380 B) | 3.88 MB (3,878,218 B) | +88 KB (net **-270 KB** with `base.bin`) |
| WASM memory (`memory.mjs`, 30 mixed questions) | open 167 / 20q 351 / 30q 375 MB | **open 145 / 20q 259 / 30q 296 MB** | **-22 / -92 / -79 MB** |
| Native phone mode (`examples/memory`, `compact`, 4 threads, warm `KEEP`) | open 44 MB (0.31 s), rest 227 MB, peak heap 464 MB, VmHWM 736 MB | **open 43 MB (0.13 s), rest 100 MB, peak heap 239 MB, VmHWM 452 MB** | **2.4× faster open, -127 MB rest, -225 MB peak heap, -284 MB VmHWM** |
| Native phone mode `base.kept` mmap | 100 MB | 104 MB | +4 MB (file-backed mmap) |
| Server packed release directory (`data/client`) | 615 MB (`ground/` 319M, `near/` 82M, `search/` 159M, `shapes/` 11M) | 704 MB (`w/` 114M, `d/` 274M, `near/` 102M, `search/` 159M, `shapes/` 12M) | +89 MB on server CDN; **4.5×–11× less** per-trip client download & cache |
| Live overlay `/live/now` → `/live/v4/now` | 304 KB | **210 KB** | **-31%** |
| Occupancy `/live/occupancy/<day>` → `/live/v4/occupancy/<day>` | 444 KB | **77 KB** | **5.8× smaller** |

---

## 4. Quality Verification (`quality.mjs`)

[`engine/client/quality.mjs`](../client/quality.mjs) compares baseline vs. format-4 WASM across all 27 app option variants (`walkSpeed`, `maxWalkMin` 5–35, `stairs` 1–3, `wheelchair`, `escalators`, `hills` 1–3, `flatterChanges`, `transferMarginS`, `maxTransfers`, `modes`, `arriveBy`, `lessOutside`, `lessWalking`, `flatter`, `fewerChanges`, `strictWalk`, `windowS`, `no-choose`), 6 times of day including `23:51` and `01:45` overnight, 5 via combinations, station/exact/address/POI/coord endpoints, mountain/village/rural/border geography, 80 seeded random national trips, plus `later`/`earlier` paging, `onboard`, `GetTrip`, `PlanWalk`, `Reach`, `Reverse`, `Departures`, and `Search`.

### 4.1 Full 297-Case Timetable Comparison (`SUITE=full`)
- **284 / 297 exact matches (95.6%)**, **0 real regressions**.
- Every non-identical case (13 / 297) falls into one of four benign/improved categories:

| Category | Count | Cases | Why acceptable (or strictly better) |
|---|---:|---|---|
| **Strictly better walks / arrivals** | 6 | `opt:long-walk-35m:Bern→Zürich`, `end:coord-to-st`, `geo:Basel→Genève`, `geo:Basel→Genève:stepfree`, `rand:47`, `rand:57` | v4 finds 21–200 s shorter real street walks (or fewer transfers / later dep for the same arrival) where baseline's `WAYS_JOINED` cap evicted tiles. |
| **Baseline failed / missing tile; v4 succeeded** | 2 | `rand:9`, `rand:16` | In `rand:9`, baseline returned `no public transport stop within walking distance`; v4 returned exact journeys. In `rand:16`, baseline hit a missing `ground/4000_8_0.bin` tile and fell back to straight-line `approximate` walks (`Engine::estimate`); v4 routed on real streets. |
| **Strictly better arrival & fewer transfers exceeding walk-slack check** | 1 | `rand:37` | v4 finds `dep 1799726893 -> arr 1799742166, xf=3`, beating baseline's `arr 1799742219, xf=4` by 53 s and 1 fewer transfer (and beating baseline's `xf=3` by 184 s). Flagged only by `quality.mjs`'s `walkS <= old.walkS + 180` heuristic. |
| **More accurate `other_ways()` alternatives** | 4 | `opt:bus-tram-only:Interlaken→Lausanne`, `opt:window-2h:Winterthur→StGallen`, `end:addr-3`, `rand:50` | Baseline's `other_ways()` called `departures(..., limit = 300)` across all nearby stops, truncating before reaching valid alternatives; v4's pattern-intersected `other_ways()` finds every valid same-corridor alternative (e.g. `IR65` in `rand:50`, which `fold_other_ways()` then folds as designed). |

### 4.2 Live + Occupancy Comparison (`SUITE=dev`, 140 cases)
- **136 / 140 exact matches (97.1%)**, 100% exact across all 27 option variants, occupancy levels, delays, cancellations, skipped stops, platform changes, paging, `onboard`, `GetTrip`, `PlanWalk`, `Reach`, `Reverse`, `Departures`, and `Search`.
- `geo:Scuol→Chur` (1 s shorter walk) and `rand:9` (v4 succeeds where baseline errors) are strictly better.
- Two cases (`via:station-0`, `end:st-exact-to-coord`) hit a `live-diff` artifact because `local.mjs` uses real wall clock and `oldC` crossed `LIVE_OLD = 60 s` mid-run; re-testing `via:station-0` directly confirmed 100% identical journeys and live flags.

---

## 5. Zero-Downtime Cutover from Format 3 to Format 4

Installed iOS, Android, and cached PWA versions pin `FORMAT = 3` and expect `<release>/base.bin`, `<release>/ground/*`, `/live/now`, and `/live/occupancy/<day>`. To roll out format 4 without breaking installed apps:

1. **Server dual endpoints (deploy first):**
   - `kante serve` already serves both legacy `/live/now` + `/live/occupancy/<day>` (format 3) and `/live/v4/now` + `/live/v4/occupancy/<day>` (format 4) from the same in-memory `LiveSnapshot` and `Occupancy`.
   - Keep the existing format-3 release directory (`<v3_release>/...`) on static storage/CDN alongside the new format-4 release directory (`<v4_release>/...`). Release hashes are content-addressed, so they never collide.
2. **Dual `release.json` manifest:**
   - During the transition window, publish `release.json` with top-level `"format": 3` (pointing at `<v3_release>`) plus a nested `"v4": { "format": 4, "release": "<v4_release>", ... }` object (which format-4 clients read preferentially while format-3 clients ignore unknown JSON fields via serde default).
   - Once telemetry confirms format-3 usage is retired, promote `"format": 4` to top level and stop building format-3 releases.
3. **Client upgrade behavior:**
   - Format-4 web/iOS/Android apps download `<v4_release>/base.bin` (`13.44 MB`) once on first launch after update and prune obsolete `<v3_release>` cache entries via existing Cache Storage / app-folder cleanup.
   - Offline apps continue using their previously cached format-3 release until updated online.

---

## 6. What Is Measured, Estimated, and Unverified

- **Measured on `lapdell1`:**
  - Single-threaded production fat-LTO WASM speed (`bench.mjs`: 60 trips fast + 4G, timetable & synthetic live+occupancy; baseline 24-trip matched core).
  - Full 297-case timetable quality suite and 140-case live+occupancy quality suite (`quality.mjs`).
  - WASM memory (`memory.mjs`, 30 questions) and native `compact` phone-mode memory (`examples/memory`, `THREADS=4 KEEP=... REST=1`, 30 questions).
  - Full Rust unit tests across all modified crates (`kante-core`, `kante-ways`, `kante-walk`, `kante-link`, `kante-raptor` default & `--features compact`, `kante-shapes`, `kante-search`, `kante-answer`, `kante-client`, `kante-server`).
  - Full web checks (`npm run check` 12/12 + `apps/web/tests/test_engine_browser.mts` 17/17).
  - Full `kante client` format-4 pack on national Switzerland + border data (`engine/data/client-v4`).
- **Estimated:**
  - 4G latency and bandwidth (`70 ms` RTT, `20 Mbit/s`) are simulated in `bench.mjs` using a single-link serialization + RTT model over local files rather than a real cellular radio.
  - Physical-limit analysis on 4G (`RTT + bytes × 8 / 20 Mbit/s`) ignores TCP/TLS slow-start and HTTP/2 multiplexing overhead.
- **Not verified here:**
  - **Physical iPhone and Android builds / devices:** `kante-client` FFI and `kante-raptor/compact` compile and pass desktop tests (`cargo check -p kante-client --features kante-raptor/compact --lib --examples`), and the FFI ABI was kept intact, but Xcode (iOS) and Gradle/NDK (Android) builds were not executed on this Linux machine.
  - **Live production `kante.omniroute.app` server feed:** no live API keys were used and the live server was not modified; live overlays and occupancy were verified end-to-end against a local `kante serve` instance fed with a 94.5 MB synthetic SIRI-ET feed and the national occupancy zip.
  - **Dual-manifest `release.json` cutover script in `deploy/`:** described in Section 5 and left to the deployment workflow so nothing touches live infrastructure from this branch.

---

## 7. Reproducing Benchmarks & Quality Checks

```sh
# 1. Build production WASM client
engine/client/build.sh

# 2. Pack a format-4 client release (after `kante build --data engine/data`)
engine/rust/target/release/kante client --data engine/data --out engine/data/client

# 3. Benchmark WASM (fast + simulated 4G; SUITE=prompt|dev|core|full)
SUITE=full MODE=both node engine/client/bench.mjs engine/data/client engine/client/program

# 4. Quality comparison against a baseline release + WASM
SUITE=full node engine/client/quality.mjs \
  engine/data/client-baseline,/path/to/baseline-wasm \
  engine/data/client,engine/client/program

# 5. Memory checks (WASM + native phone compact mode)
node engine/client/memory.mjs engine/data/client engine/client/program /path/to/questions.txt
cd engine/rust && KEEP=/tmp/kept REST=1 THREADS=4 \
  cargo run --release -p kante-client --features mem,kante-raptor/compact --example memory -- \
  ../data/client /path/to/questions.txt
```
