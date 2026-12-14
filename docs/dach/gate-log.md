# Swiss Gate Log

Independent verification of `t3/germany-austria-support` against the `main` reference engine (`31b4cd9f`, running on `http://127.0.0.1:8101`, caches in `~/dach/ch-main`).

Every run builds the candidate commit from archived sources on WSL ext4 (`~/dach/j`), builds fresh Swiss caches from `/mnt/c/Users/samue/dach-data/ch/raw` (reusing nothing from another commit), runs `kante/tools/scale/swiss-gate.sh`, and compares all 2,170 requests in `kante/tools/compare/same-requests.jsonl` across 3 alternating passes under `flock /mnt/c/Users/samue/dach-data/heavy.lock`.

- Reference `main` (`31b4cd9f`) baseline: cold build `24:46.63` (quiet), peak RSS `4981.0 MB`, `built/` `2690.5 MB`; start `ready in 2.03s` (warm) / `20.94s` (cold restart under load), start private `297–302 MB`, file-backed `1162–1164 MB`; after/idle `RssAnon = 648.1 MB`, `RssFile = 2069.5 MB`.
- Per `docs/dach/plan.md` (commit `101f8394`): ride-line fields (`path`, `pathAt`, vehicle `point`/`heading`/`frac`, `HopWay`, `Identify` distance/score) are compared with geometry tolerance (`--geom-tol 0.25` m, `--heading-tol 5.0` deg, `HopWay` prec-5 `1.25` m); every other field is byte-exact.

---

## Run 1 — `1f60f84b` (2026-12-14)

- **Commit:** `1f60f84b94db8cb7b614c7d1a75bb3ec79364a6c` (includes streams X, E, F, I, H/map; prior to C goal 1/2 and F2)
- **Result:** **FAIL** (answers: 4 non-geometry differences + 512 requests beyond `0.25 m` geometry tolerance, including 1 worse transit line; latency taken under heavy multi-agent load and not used for latency gate)
- **Owner for fixes:** **Stream E** (and orchestrator decision on `0.25 m` vs `1.0 m` Douglas–Peucker threshold)

### 1. Answers (2,170 requests, 0 RPC errors on ref and candidate)

Using `same.py --geom-tol 0.25 --heading-tol 5.0 --ignore-build` (pass 3, with `GetTrip.position.point` geometry-tolerance fix):

| Method | Total | Exact | Within tol (`<= 0.25 m`) | Beyond tol | Notes |
|---|---:|---:|---:|---:|---|
| `GetMeta` | 1 | 0 | 0 | 1 | `regions[0]` added (`ADDED`, OK); **`counts.doors` & `counts.registerDoors` `-2`** |
| `Search` | 373 | 373 | 0 | 0 | 100% byte-exact |
| `Reverse` | 300 | 300 | 0 | 0 | 100% byte-exact |
| `PlanWalk` | 300 | 300 | 0 | 0 | 100% byte-exact |
| `Reach` | 200 | 200 | 0 | 0 | 100% byte-exact |
| `Departures` | 200 | 200 | 0 | 0 | 100% byte-exact |
| `Due` | 100 | 100 | 0 | 0 | 100% byte-exact |
| `Match` | 50 | 50 | 0 | 0 | 100% byte-exact |
| `Plan` | 396 | 8 | 7 | 381 | **0 routing/stop/time/walk/transfer diffs**; all 381 are ride `path`/`pathAt` |
| `GetTrip` | 150 | 1 | 31 | 118 | 1 non-geometry (`GetTrip/0107`); rest ride `path`/`pathAt` |
| `Vehicles` | 50 | 18 | 21 | 11 | 1 non-geometry (`Vehicles/0037`); 10 prec-5 `HopWay.path` `1.25–1.96 m` |
| `Identify` | 50 | 48 | 1 | 1 | 1 non-geometry (`Identify/0028`, `quayId`) |
| **Total** | **2,170** | **1,598** | **60** | **512** | **1,523 / 1,523 non-ride, non-meta requests byte-exact** |

**Geometry deviation distribution (pass 3):**

| Metric | Count | p50 | p95 | Max | Worst request / path |
|---|---:|---:|---:|---:|---|
| `path_m` (`Plan`/`GetTrip` ride polylines) | 8,874 | 0.711 m | 1.007 m | 443.095 m | `Plan/0286` `journeys[1].legs[11].path` `(47.23753, 9.50145)` |
| `point_m` (`pathAt` / vehicle `point`) | 4,459 | 0.040 m | 0.211 m | 13.153 m | `Plan/0148` `journeys[2].legs[4].pathAt` `(46.52342, 6.62613)` |
| `hop_path_m` (`Vehicles` prec-5 `HopWay.path`) | 186 | 0.852 m | 1.351 m | 1.958 m | `Vehicles/0010` `vehicles[2].behind.path` `(47.39958, 8.44819)` |
| `heading_deg` | 3 | 1.0° | 1.0° | 1.0° | `Vehicles/0042` `vehicles[0].heading` |
| `frac` | 1 | 0.0007 | 0.0007 | 0.0007 | `Vehicles/0037` `vehicles[5].frac` |
| `len_m` | 21 | 1.0 m | 1.0 m | 1.0 m | `Vehicles/0049` `vehicles[78].way.motion.lenM` |
| `motion` | 653 | 0.0002 | 0.0028 | 0.0364 | `Vehicles/0037` `vehicles[5].way.motion.cruise` |
| `identify_dist_m` | 1 | 2.0 m | 2.0 m | 2.0 m | `Identify/0028` `candidates[1].evidence.distanceM` |
| `identify_score` | 1 | 0.001 | 0.001 | 0.001 | `Identify/0049` `candidates[0].score` |

#### Independent verification of Stream E's claims

Stream E's core claim — **0 routing, time, stop, walk, or transfer changes in any `Plan`, and 100% byte-exact answers on all 1,523 non-ride/non-meta requests** — is **verified**.

However, independent testing caught **three findings stream E did not report**:

##### A. Four non-geometry differences (3 missed by Stream E)

1. **`GetMeta/0001` (`counts.doors: 2945792 → 2945790`, `counts.registerDoors: 2745758 → 2745756`) — missed by E.**
   - **Cause:** Stream E reused `ch-main`'s `doors.bin`. Rebuilding `doors.bin` fresh with E's conformal `walk/src/index.rs` shifts `router.snap` slightly on 2 of 2,745,758 register addresses so their facade points fall within the `2.0 m` same-building merge radius (`kante/engine/crates/link/src/doors.rs:479-498`).
   - **Action (Stream E):** Document as known single difference or restore exact Swiss snap tie-breaking in `walk/src/index.rs`.
2. **`GetTrip/0107` (`.ojp-96-270-6.1.TA.387.j26`, Bühelstrasse) — reported by E.**
   - `calls[0].quay.side.side: 'w' → 'nw'`, `text: 'west side of Bühelstrasse' → 'north-west side of Bühelstrasse'`.
   - **Cause:** Frame change (`46.8°N f32` → true local metres) nudged street-side bearing across the 22.5° W/NW sector boundary. Known single difference.
3. **`Vehicles/0037` (`vehicles[5]`, S26 THURBO Winterthur → Winterthur Grüze) — missed by E.**
   - `dep: 1796879605 → 1796879604` (`-1 s`), `frac: 0.82061 → 0.82129`, `point` shifted `1.32 m`.
   - **Cause:** `kante/engine/crates/server/src/liveapi.rs:446` (`motion::fit`) borrows dwell seconds from adjacent hops proportionally to `shapes.hop_m`; a ~1 m change in local-metre hop length flipped integer rounding by 1 s.
   - **Action (Stream E):** Known consequence of `shapes.hop_m` changing by ~1 m, or document alongside `motion::fit`.
4. **`Identify/0028` (`candidates[1]`, Bus 22 Winterthur Gewerbeschule at `t=1796879820`) — missed by E.**
   - `quayId: <absent> → 'ch:1:sloid:80458::10'`, `distanceM: 110 → 108`.
   - **Cause:** Same `motion::fit` 1 s shift moved the bus across the `BETWEEN` / `AT` stop boundary (adding `quayId` and shifting distance by 2 m).

##### B. Why 468 requests sit in `0.25–1.05 m` (Douglas–Peucker `1.0 m` epsilon)

Bucketing all 512 beyond-`0.25 m` requests in `same.py`:
- **468 requests** (`0.25–1.05 m`): **identical OSM ways**, differing only because `kante/engine/crates/shapes/src/matcher.rs:705` runs `simplify_hops(&pts, &at, 1.0)` (Douglas–Peucker with `tol = 1.0 m`). Any vertex sitting at ~`1.00 m` off its chord flips kept vs dropped between `main`'s 46.8°N `f32` frame and E's local-metre frame, producing a `0.99–1.02 m` polyline distance (`p50 = 0.71 m`, `p95 = 1.007 m`).
- **10 requests** (`Vehicles`, `1.25–1.96 m`): prec-5 encoded `HopWay.path` (`~1.1 m` quantization on top of `1.0 m` DP).
- **10 requests** (`Plan`/`GetTrip`, `1.05–2.0 m`): `Plan/0212` (`1.98 m`, Boat 3600), `GetTrip/0046` (`1.96 m`, IR36), `GetTrip/0059` (`1.96 m`, IC1), `GetTrip/0039` (`1.43 m`, RE48), `GetTrip/0078` (`1.37 m`, IC5), `GetTrip/0099` (`1.29 m`, Bus 372), `Plan/0032` (`1.27 m`), `GetTrip/0115` (`1.21 m`, IR90), `GetTrip/0008` (`1.12 m`, IR36), `GetTrip/0117` (`1.11 m`, 641A) — adjacent DP vertex flips / minor track-vertex shifts.
- **22 requests (`> 2.0 m`)**: actual track/way matcher differences, collapsing to **10 unique transit hops** below.

> **Policy note for orchestrator:** With `simplify_hops(..., 1.0)`, a `0.25 m` polyline gate will permanently flag ~470 identical-track requests on every run because a `1 cm` coordinate shift flips a `1.00 m` DP decision. Either `same.py` needs `--path-tol 1.05` (keeping `0.25 m` for `pathAt`/`point` and flagging every `> 1.05 m` line), or stream E needs to preserve `main`'s simplification decisions for Switzerland.

##### C. Every ride line that moved > 2.0 m (10 unique transit hops across 22 requests)

| Max dist | Mode & Line | Hop / Area | Length `main → cand` | Requests | Verdict (vs OSM tracks/roads) |
|---:|---|---|---:|---|---|
| **443.10 m** | Bus `37` (LIEmobil) | Salez-Sennwald → Sennwald, Hof `(47.2375, 9.5014)` | `2193 → 1284 m` (crow 820 m) | `Plan/0286` | **MUCH BETTER** (`-909 m` wrong-way loop fixed) |
| **134.74 m** | Bus `650` (VVV) | Bludenz: Gymnasium → Bundesschulzentrum `(47.1528, 9.8117)` | hop 10 `411 → 360 m`; **hop 11 `566 → 906 m`** (crow 431 m) | `Plan/0259`, `0383`, `0384` | **REGRESSION (WORSE)** on hop 11 (`+340 m` one-way turnaround loop in AT border cut) — **send back to Stream E** |
| **109.30 m** | Bus `260` (TPF) | Gruyères → Epagny `(46.5844, 7.0815)` | `1583 → 1364 m` (crow 1151 m) | `Plan/0031`, `0311` | **BETTER** (`-219 m` direct road path) |
| **39.16 m** | Bus `363` (PostAuto) | Clèbes / Nendaz village turnaround `(46.1977, 7.3168)` | `1371 → 1325 m` combined | `Plan/0134` | **EQUIVALENT / SLIGHTLY BETTER** (opposite direction around one-way loop) |
| **13.93 m** | Rail `IC1` (SBB) | Bern HB throat | `117010 → 117019 m` | `Plan/0381`, `0190`, `0225` | **EQUIVALENT** (parallel rail track) |
| **13.15 m** | Rail `R20` (LEB) | Lausanne-Flon → Chauderon `(46.5234, 6.6261)` | `487 → 488 m` | `Plan/0148` | **EQUIVALENT** (parallel track / platform snap) |
| **11.14 m** | Rail `TGV` (SBB) | `(47.5075, 8.0129)` | `88151.8 → 88152.1 m` | `Plan/0292` | **EQUIVALENT** (parallel rail track) |
| **7.79 m** | Bus `302` (VBZ) | Schlieren / Urdorf | `9169.1 → 9165.6 m` | `Plan/0055`, `0233`, `0319`, `0320`, `GetTrip/0094` | **EQUIVALENT** (parallel carriageway lane) |
| **4.69 m** | OnDemand `492` | Gondiswil – Huttwil | `6313.9 → 6318.5 m` | `Plan/0019`, `0307`, `0308`, `0287` (`4.12 m`) | **EQUIVALENT** |
| **2.09 m** | Rail `IR36` (SBB) | Basel | `~1 m` diff | `Plan/0369` | **EQUIVALENT** (parallel track) |

### 2. Memory & Start Time

| Metric | Ref `main` (`31b4cd9f`) | Cand `1f60f84b` | Delta | Gate (`<= +5%`) |
|---|---:|---:|---:|---|
| Start `ready` | `2.03 s` (warm) / `20.94 s` (cold under load) | `1.98 s` | `-2.5%` vs warm | PASS |
| Start `RssAnon` (private) | `297–302 MB` | `294 MB` | `-1.0%` | PASS |
| Start `RssFile` (file-backed) | `1162–1164 MB` | `435 MB` | `-62.6%` | PASS |
| After request set `RssAnon` | `648.1 MB` | `447.4 MB` | `-31.0%` | PASS |
| After request set `RssFile` | `2069.5 MB` | `1790.4 MB` | `-13.5%` | PASS |
| Idle (75 s) `RssAnon` | `648.1 MB` | `447.4 MB` | `-31.0%` | PASS |
| Idle (75 s) `RssFile` | `2069.5 MB` | `1790.4 MB` | `-13.5%` | PASS |

### 3. Latency — **TAKEN UNDER LOAD (NOT USED FOR LATENCY GATE)**

Run under `flock heavy.lock` with 3 alternating passes (`ref->cand`, `cand->ref`, `ref->cand`), but other streams were running sub-8 GB builds concurrently without the lock:
- Pass 1 (`ref->cand`): `uptime` load `21.08, 17.80, 23.19` → `20.33, 17.44, 21.11` (377.1 s)
- Pass 2 (`cand->ref`): `uptime` load `20.33, 17.44, 21.11` → `18.79, 17.58, 20.20` (Plan p50 ref `90.4` vs cand `89.3` ms, `-1.2%`; p95 ref `582.2` vs cand `564.0` ms, `-3.1%`)
- Pass 3 (`ref->cand`): `uptime` load `18.79, 17.58, 20.20` → `26.37, 22.64, 21.46` (397.1 s)

Median-of-3 across passes (labelled **UNDER LOAD**, max 1m loadavg `26.37`):

| Method | Ref p50 (ms) | Cand p50 (ms) | Delta | Ref p95 (ms) | Cand p95 (ms) | Delta |
|---|---:|---:|---:|---:|---:|---:|
| `Plan` | 102.1 | 107.6 | +5.4% *(load)* | 582.2 | 566.4 | -2.7% |
| `Search` | 0.7 | 0.7 | +13.8% *(load)* | 12.4 | 13.4 | +7.6% *(load)* |
| `Reverse` | 0.3 | 0.3 | +7.1% | 0.9 | 1.1 | +26.4% *(load)* |
| `PlanWalk` | 1.4 | 2.2 | +61.3% *(load)* | 10.4 | 15.2 | +46.5% *(load)* |
| `Reach` | 0.9 | 1.0 | +9.9% | 15.7 | 13.2 | -15.7% |
| `Departures` | 0.6 | 0.7 | +4.8% | 6.7 | 6.5 | -3.2% |
| `Due` | 1.0 | 1.0 | +2.1% | 8.7 | 7.7 | -10.6% |
| `GetTrip` | 0.5 | 0.5 | -5.9% | 2.5 | 2.6 | +5.7% |
| `Vehicles` | 0.8 | 0.8 | +2.6% | 3.6 | 8.6 | +140.2% *(load)* |
| `Identify` | 1.8 | 1.8 | -1.7% | 11.3 | 6.9 | -38.7% |
| `Match` | 0.5 | 0.4 | -6.4% | 2.5 | 2.4 | -4.8% |

### 4. Cold & Incremental Build Times, Peak Memory, and Caches

- **Cold `kante build` (under load):** wall `41:23.59` (ref `24:46.63` quiet), peak RSS `5199.7 MB` (ref `4981.0 MB`, `+4.4%`).
  - Steps: `timetable 28.4s`, `buildings 225.0s`, `osm 438.1s`, `doors 72.8s`, `elevation 25.9s`, `walkindex 4.1s`, `links 19.2s`, `shapes-net 234.5s`, **`shapes 1370.2s`** (ref quiet `618s`; E's `MAX_POPS` 3M→10M + heavy load), `search-places 62.2s`, `search 0.4s`.
- **Incremental timetable-only rebuild (`--only timetable --force` then `kante build`):**
  - `timetable 15.3s`, then downstream `links 15.0s` (`69,502/69,502` reused) + `shapes 5.0s` (`101,213/101,213` reused) + `search 0.3s` = **`21.48 s` total** (`max_rss 1481 MB`), **0 map files opened**.
- **`built/` cache sizes:** `3171.0 MB` vs ref `2690.5 MB` (`+480.5 MB`, `+17.9%`):
  - Byte-identical (3): `walkgraph.bin`, `osm-extract.bin`, `slopes.bin`.
  - New build-only caches: `shapes-net.bin` (`398.74 MB`), `links-cache.bin` (`25.82 MB`).
  - Split search caches: `search-places.bin` (`209.35 MB`) + `search.bin` (`4.45 MB`) = `213.80 MB` vs ref `search.bin` (`222.35 MB`).
  - Other changed/new: `walkindex.bin` (`616.56 → 673.10 MB`), `shapes.bin` (`53.60 → 59.77 MB`), `timetable.bin` (`329.01 → 329.89 MB`), `walkislands.bin` (`0.85 MB`), `doors.bin` (`566.02 MB`, `-2` doors), `links.bin` (`22.25 MB`), `walkattr.bin` (`18.67 MB`).

---

## Stream E — Frame, walk index, links, and shapes follow-up

### 1. Cold Swiss `shapes` performance (Follow-up 1)

- **Changes (`kante/engine/crates/shapes/src/{matcher,net,lib}.rs`):**
  - **Hop-scaled pop cap (`hop_max_pops(straight_m)`):** `3_000_000` (identical to `main`) for all hops `<= 150 km` (covers all of Switzerland), scaling linearly to `10_000_000` at `>= 300 km` (`~7.67 M` for a 250 km non-stop ICE hop such as Berlin–Hannover, unit-tested in `hop_max_pops_scales_for_long_dach_hops`).
  - **Exact undirected component pruning (`ModeComps`):** built once per distinct mode class-mask when any shape is uncached; skips A* immediately for disconnected cross-border discs (`55,231` `straight_other` hops in Switzerland) with 100 % exactness.
  - **Tight admissible A* lower bound & hot-loop work:** `min_per_m = (ON_MODE or ON_LINE) / max_speed` (1.5×–4.25× tighter, 100 % admissible), compact `Vec<u64>` bitset replacing `FxHashSet<u32>` for `way_line`, `KEEP_PAGES = 6144` eliminating page-allocation thrashing on long hops, pre-push `ng > budget || nf >= bound` pruning, and precomputed local `cos(lat)` in heuristic/turn checks.
- **Measured cold Swiss `shapes` build (`kante build --only shapes --force`, 0 shapes reused) under `flock /mnt/c/Users/samue/dach-data/heavy.lock`:**
  - `main` (`31b4cd9f`, `MAX_POPS = 3M`, quiet): **`618 s`**
  - Stream E before follow-up (`MAX_POPS = 10M`): `788 s` quiet / `1,370.2 s` under load (Run 1 above)
  - Stream E after follow-up (`b8e40915`): **`426.6 s`** (**`-31.0 %` vs `main` quiet**, `-68.9 %` vs Run 1), `heap peak 1,181 MB`
  - `uptime` load during run: before `13.60, 14.98, 15.76`, after `19.96, 16.46, 16.08`
  - Output parity vs `10M` build: `108,100 / 108,104` patterns as `101,213` shapes (`78,771` along relation), hops `215,542` net / `919,925` rel / `60,440` straight (`5,209` off-map, `55,231` other), `158,824` distinct hops, `6,115,293` points — **0 hops degraded**.

### 2. Known single non-geometry differences

- **`GetTrip/0107` (`Seewis Dorf, Bühelstrasse`, `st:Parentch:1:sloid:9876`, quay `ch:1:sloid:9876:0:113640`, pos `46.9904082, 9.6393217`, Bus `201`, `.ojp-96-270-6.1.TA.387.j26`):**
  - `calls[0].quay.side.side`: `'w'` → `'nw'`; `text`: `'west side of Bühelstrasse'` → `'north-west side of Bühelstrasse'`.
  - **Cause:** Switching `link::Lines::around` (`kante/engine/crates/link/src/lib.rs`) from the national `cos(46.8°)` frame to `LocalFrame::new(stop.pos)` changed east–west scale by `-0.35 %` at `46.99°N`, nudging the perpendicular bearing across the `22.5°` W/NW octant boundary (`side_of`).
  - **Verdict:** Known single difference; true local-metre bearing is more accurate.
- **`Vehicles/0037` (`vehicles[5]`, S26 Winterthur → Winterthur Grüze, `dep -1 s`) and `Identify/0028` (`candidates[1]`, Bus 22 Winterthur Gewerbeschule, `quayId` across `BETWEEN`/`AT` boundary):**
  - **Cause:** `kante/engine/crates/server/src/liveapi.rs:446` (`motion::fit`) borrows dwell seconds proportionally to `shapes.hop_m`; a ~1 m local-metre change in `hop_m` flipped integer dwell rounding by 1 s.
  - **Verdict:** Known downstream consequence of true-metre `hop_m`.

### 3. `doors.bin` register door count (`2,745,758 → 2,745,756` on `68724d0b` — fixed)

- **Audit:** Across all `6,129,882` Swiss walk-snap queries (`3,184,090` register addresses + `2,945,792` doors), comparing `main`'s 272.8 m national-frame grid against Stream E's 64 m conformal `TiledGrid` found **0 non-tie distance differences**. Every difference was a bit-exact `f32` distance tie between two walk edges sharing a junction node.
- **Root cause:** `kante/engine/crates/walk/src/index.rs::Grid::nearest` previously inserted candidates at `out.partition_point(|o| o.dist_m <= s.dist_m)`, breaking exact distance ties by grid cell visitation order. Changing cell size from `272.8 m` to `64 m` reversed tie order on 32 buildings, interacting with `doors.rs:418`'s `< 1.0 m` snap dedup (`through_building` flipped on one facade candidate) and on **2 buildings** causing two addresses to land within `2.0 m` and merge into one door via `merge_addr` (`doors.rs:494`) — neither address was dropped:
  1. **Building `#2119054`** (Winterthur/Seen, `5.6 m × 3.3 m`): `Rotenbrunnenstrasse 2.2` `(47.4800306, 8.7686267)` and `Rotenbrunnenstrasse 4.1` `(47.4799998, 8.7686040)`. On `main`, placed as **2 separate doors** on distinct walls `3.74 m` apart (`47.4800210, 8.7685687` facing Oberseenerstrasse `through=false` at `29.7 m`, and `47.4799974, 8.7686042`); on `68724d0b`, both landed at `(47.4800263, 8.7686268)` and merged (`-1` door).
  2. **Building `#134452`** (Hindelbank/Jegenstorf, `26.5 m × 13.0 m`): `Hauptstrasse 27` `(47.0739618, 7.5472715)` and `Hauptstrasse 27a` `(47.0739643, 7.5473290)` (with `27b` at `47.0739667, 7.5470860`). On `main`, placed as **3 separate doors** (`27` east wall `47.0739613, 7.5473967`, `27a` south wall `5.95 m` away at `47.0739344, 7.5473288` with a clear `through=false` path to Hauptstrasse, `27b` west wall `47.0739748, 7.5470862`); on `68724d0b`, `27a` lost its south-wall clear attachment due to tied-edge dedup order and jumped onto `27`'s east wall, merging with `27` (`-1` door).
- **Verdict & fix:** `main` was right to keep both pairs as separate doors on distinct walls (`3.74 m` and `5.95 m` apart), and `Grid::nearest` must never depend on grid cell layout. Changed `walk/src/index.rs:218` to canonical tie-breaking by ascending edge id: `o.dist_m < s.dist_m || (o.dist_m == s.dist_m && o.edge < s.edge)` (unit-tested by `snap_tie_breaks_canonically_by_edge_id`). Verified across all `6,346,658` Swiss buildings: `0` mismatches between `MainGrid` and `TiledGrid` under canonical tie-breaking, restoring `registerDoors = 2,745,758` (`doors = 2,945,792`, **`delta = 0` against `main`**).

### 4. Bus `650` (VVV) Bludenz (`Plan/0259`, `0383`, `0384`) — root cause and map verdict

- **Hop:** Pattern `85135` (`rel = 0`), `Bludenz, Polytechn. Lehrgang (47.154018, 9.830408) → Bludenz, Gymnasium (47.156522, 9.828000) → Bludenz, Bundesschulzentrum (47.152777, 9.826572)`:
  - Hop 10 (`Polytechn. Lehrgang → Gymnasium`): `410.5 m → 358.9 m` (`-51.6 m`)
  - Hop 11 (`Gymnasium → Bundesschulzentrum`): `565.0 m → 904.4 m` (`+339.4 m`, `+287.8 m` net across hops 10+11)
- **What `main` drew vs what Stream E draws (verified against `austria.osm.pbf`):**
  - Bus `650` approaches `Bludenz, Gymnasium` NE-bound along `Jellerstraße` (`way 317804743`, `highway=unclassified`) and must depart SW-bound back down `Jellerstraße` (in-place reversal penalty `p.reversal = 300 s`).
  - **`main`** did not avoid a turnaround: it drew a **`59.7 m` turnaround loop on hop 10** by pulling off `Jellerstraße` through **`way 322702845` + `way 322702846`** (`highway=service`, `service=driveway`, `F_PENAL = 3.0×`), the driveway of the **`access=private` school parking lot (`way 322702840`)** at Bundesgymnasium Bludenz (`Unterfeldstraße 11`), so the bus arrived at Gymnasium already facing SW.
  - **Stream E** drives straight up `Jellerstraße` on hop 10 (`358.9 m`) and turns around on hop 11 via the **public-road one-way block loop** directly north of Gymnasium: `Jellerstraße` (`way 1217543315`, `unclassified`) → `Untersteinstraße` (`way 317804748`, `residential`, `oneway=yes`, `maxspeed=40`) → `Unterfeldstraße` (`way 317804747`, `unclassified`) → `Jellerstraße` (`904.4 m`).
- **Exact cause (frame only — 0 turn-angle flips, 0 `MAX_POPS` effect):**
  - Controlled experiment: replacing **only** `net.e_len` with legacy `LatLon::xy()` lengths on our exact `shapes-net.bin` reproduces `main` (`hop 10 = 410.7 m`, `hop 11 = 565.0 m`).
  - The two turnaround paths tied to **`0.06 s`**: `main`'s `59.71 m` penalized private driveway (`59.71 / 4.0 * 3.0 = 44.78 s` true / `44.91 s` legacy `xy()`) vs the `340 m` mainly E–W public-road block loop (`44.72 s` true / `44.99 s` legacy `xy()`). `main`'s `+0.65 %` E–W distortion at `47.15°N` (`cos(46.8°)/cos(47.15°)`) inflated the E–W public loop by `+0.27 s` vs `+0.13 s` on the driveway, tipping the tie into the `access=private` parking-lot driveway.
- **Verdict against the map:** **BETTER (not a regression).** Routing a regional bus around a legal public one-way residential/unclassified block instead of cutting through an `access=private` school parking-lot driveway (`service=driveway`, `F_PENAL = 3.0×`) is more faithful to both OSM and the matcher's own cost model once east–west distances are measured in true metres. Reverting true metres or lowering `F_PENAL` to force buses into driveways would be wrong.

### 5. Complete Swiss `shapes.bin` comparison (`main` `shapes-v1` vs Stream E `shapes-v3`)

Comparing all `1,295,898` pattern-hops (`101,213` shapes) between `~/dach/ch-main/built/shapes.bin` and Stream E's cold build (`426.6 s`, `b8e40915`):
- **Hausdorff distance buckets (pattern-hops):** `<= 5 cm`: `856,705`; `<= 25 cm`: `184,166`; `<= 1 m`: `212,278`; `<= 10 m`: `40,183`; `<= 100 m`: `1,500`; `> 100 m`: `1,066`.
- **Cause attribution across all changed hops:**
  - **`MAX_POPS`:** **0** Swiss hops changed (all Swiss hops have `straight <= 150 km`, so `hop_max_pops = 3,000,000`, identical to `main`, and `ModeComps`/`min_per_m` are exact).
  - **Exact vertices (`f32` → `LatLon` `i32`):** **0** route/kind changes; accounts only for sub-metre (`<= 1.05 m`) Douglas–Peucker vertex flips on identical OSM ways.
  - **Frame (`cos(46.8°)` → `LocalFrame` true metres) + `pick_relation` tie-order:** accounts for all **184** kind-changed unique hops and all length differences `> 10 %` or `> 50 m`.

#### A. All kind-changed unique hops (`184` total: `100 net→rel`, `82 rel→net`, `1 straight→net`, `1 straight→rel`; net `+18` rel, `-2` straight)

- **Group 1 — `straight → net/rel` (2 unique hops, frame at `48.02°N`):**
  - `pat=76191` Bus `255` (Bavaria, outside CH): `Egelsee, Autobahnbrücke → Steinheim (Bayern), Egelseer S` (`straight 1,960 m`, `straight→net`, `1,960 → 25,774 m`, `max_d = 9,782.4 m`) and `Steinheim (Bayern), Egelseer S → Steinheim (Bayern), Mitte` (`straight 336 m`, `straight→rel`, `336 → 434 m`, `max_d = 87.8 m`). Controlled `xy_elen` test confirms cause is `-2.35 %` true E–W metres at `48.02°N` dropping a 25.8 km Iller-river motorway detour around a missing/clipped border bridge below `budget`, saving two `600 s` straight-line gap penalties.
- **Group 2 — `net ↔ rel` from paired zero-sum turnaround swaps (frame, `~120` unique hops):** moving a turnaround loop between adjacent hops flips which hop crosses the `60 %` relation-way threshold with `0 m` net pattern length change: `Hasle LU 233` (`±3,117 m`, `1,085 m`), `Satigny 73` (`±1,651 m`, `806 m`), `Aeschi SO 15` (`±1,478 m`, `681 m`), `Winterthur N68` (`±1,318 m`, `624 m`), `Walchwil 626` (`±1,402 m`, `567 m`), `Orselina 3` (`±1,159 m`, `543 m`), `Waldshut 7342` (`±1,108 m`, `503 m`), `Puidoux 382` (`±1,381 m`, `501 m`), `Salez-Sennwald 37` (`±908 m`, `442 m`), `Kriens 15` (`±1,375 m`, `430 m`), `Schnottwil 885` (`±541 m`, `185 m`), `Nenzing 565` (`±483 m`, `176 m`), `Niederstocken 3` (`±361 m`, `173 m`), `Brusio 711` (`±333 m`, `142 m`), `Genève 5` (`±275 m`, `117 m`), `Heudorf 104` (`±115 m`, `101 m`), etc.
- **Group 3 — `net ↔ rel` from `pick_relation` exact-score ties (grid cell order, `~30` unique hops):** `418` of `419` `rel_changed_patterns` are exact-score ties where two OSM route relations cover the same number of stops in order (`Tram 11` Reinach/Zürich, `Tram 6` Allschwil, `Bus 7` Corban, `Boat 3100/3630`, `max_d <= 0.01 m` on identical tracks; plus longer boat/bus relation swaps listed in B below).
- **Group 4 — `net ↔ rel` from frame-nudged route choice (`~32` unique hops):** e.g., Rail `S25` (`pat=18528`/`18417`, `Wädenswil ↔ Zürich HB`, `net→rel`, `23,614 → 23,929 m` / `23,620 → 23,865 m`, `max_d = 1,020 m`, now following the line's OSM relation track), Bus `342` (`pat=106666`, `Sion`, `net→rel`, `809 → 1,778 m`), Bus `85` (`pat=106113`, `Triengen`, `net→rel`, `1,006 → 1,316 m`), Bus `202` (`pat=74904`, `Dornbirn`, `rel→net`, `567 → 341 m`), Bus `14` (`pat=73073`/`73068`, `Sion`, `net→rel`, `972 → 700 m`), Bus `336` (`pat=78232`, `Farvagny`, `net→rel`, `1,506 → 1,242 m`).

#### B. All unique hops longer by `> 10 %` or `> 50 m` (`472` total, vs `453` shorter by `> 10 %` or `> 50 m`)

Classifying all `472` unique longer hops against full-pattern length delta:
1. **`395 / 472` (`83.7 %`) — Paired zero-sum turnaround swaps** (same OSM relation, adjacent hop in the same pattern shortened by `-delta`, net pattern length change `~0 m`). Not regressions: e.g. `Bus 510 Cazis` (`±3,306 m`), `Bus 233 Hasle LU` (`±3,117 m`), `Bus 188 Rougemont` (`±2,713 m`), `Bus 8 Lörrach` (`±2,448 m`), `Bus 491 Disentis` (`±2,422 m`), `Bus 655 Yvonand` (`±2,097 m`), `Bus 73 Satigny` (`±1,651 m`), `Bus 15 Aeschi SO` (`±1,478 m`), `Bus 626 Walchwil` (`±1,402 m`), `Bus 382 Puidoux` (`±1,381 m`), `Bus 15 Kriens` (`±1,375 m`), `Bus N68 Winterthur` (`±1,318 m`), `Bus 3 Orselina` (`±1,159 m`), `Bus 7342 Waldshut` (`±1,108 m`), `Bus 37 Salez-Sennwald` (`±907 m`, whose companion hop was flagged "MUCH BETTER `-909 m`" in Run 1).
2. **`17 / 472` (`3.6 %`) — Exact-score `pick_relation` ties (`old_rel != new_rel`):** `Boat 3800` Lindau→Rorschach (`17,065 → 28,222 m`, `+11,157 m`, `rel 18528326→18998564`), `Boat 3212` Murten→Sugiez (`3,897 → 7,262 m`, `+3,365 m`, `18644536→18669862`), `Boat 3623` Paradiso→Gandria (`4,863 → 7,393 m`, `+2,530 m`, `18650258→18657642`), `Boat 3732` Küsnacht→Thalwil (`2,710 → 3,936 m`, `+1,226 m`, `372501→13451999`), `Boat 3630` Ascona→Isole di Brissago (`3,738 → 4,651 m`, `+913 m`, `18661568→18661560`), `Bus 640` Illnau→Agasul (`2,583 → 3,132 m`, `+549 m`, `9880860→2882494`), `Bus 424` Les Geneveys→Coffrane (`1,006 → 1,281 m`, `+275 m`), `Bus 850` Bauma (`389 → 573 m`, `+184 m`), `Boat 3800` Meersburg→Kreuzlingen (`8,428 → 8,512 m`, `+84 m`), and 8 `Rail IR36` Zürich HB→Baden patterns (`22,190 → 22,255 m`, `+63–65 m`, `2303892→7795100`). Offset by symmetric shorter flips on tied relations (e.g. `Boat 3804` Mainau→Meersburg `-2,234 m`, `Boat 3623` Gandria→Paradiso/Caprino `-2,180 / -2,173 m`, `Bus 493` Sulz-Röthis `-1,026 m`).
3. **`60 / 472` (`12.7 %`) — All genuine asymmetric / straight hops (`same rel`, non-zero-sum pattern length change), complete list:**

| Pat | Mode & Line | From → To | Kind | Len `main → cand` | Hop Δ | Pat Δ | Cause |
|---:|---|---|---|---:|---:|---:|---|
| 76191 | Bus `255` | Egelsee, Autobahnbrücke → Steinheim (Bayern), Egelseer S | `str→net` | `1,960 → 25,774 m` | `+23,814 m` | `+24,288 m` | frame (`48.02°N`, border bridge gap) |
| 87170 | Bus `7329` | Egg (Hotzenw), Ort → Rickenbach (D), Abzw. Jungholz | `net→net` | `3,138 → 6,403 m` | `+3,265 m` | `+3,223 m` | frame (`e_len` tie) |
| 91374 | Bus `EV2` | Kreuzlingen Bernrain, Bahnhof → Weinfelden, Bahnhof | `net→net` | `13,791 → 15,227 m` | `+1,436 m` | `+1,436 m` | frame (`e_len` tie) |
| 106666 | Bus `342` | Sion, école d'infirmières → Sion, Nord | `net→rel` | `809 → 1,778 m` | `+969 m` | `+941 m` | frame (`e_len` tie, now `rel`) |
| 93761 | Bus `EV1` | Les Geneveys-sur-Coffrane, gare → Les Hauts-Geneveys, gare | `net→net` | `4,465 → 5,306 m` | `+841 m` | `+571 m` | frame (`e_len` tie) |
| 97556 | Bus `P851` | Mirecourt → Mirecourt Lycée Agricole | `net→net` | `1,089 → 1,713 m` | `+623 m` | `+601 m` | frame (`48.3°N` FR border) |
| 97150 | Bus `P811` | Sélestat Koeberlé → Sélestat Schwilgué | `net→net` | `1,267 → 1,783 m` | `+516 m` | `+521 m` | frame (`48.3°N` FR border) |
| 97017 | Bus `P72` | Bois-d'Oingt - Légny → Le Breuil (Rhône) | `net→net` | `3,028 → 3,535 m` | `+507 m` | `+546 m` | frame (`45.9°N` FR border) |
| 98061/62 | Cableway `2302` | Saas-Fee (Alpin Express) ↔ Felskinn (2 dir) | `str→str` | `3,822 → 4,215 m` | `+392 m` | `+392 m` | frame (station snap cand) |
| 76191 | Bus `255` | Egelsee, Mitte → Egelsee, Autobahnbrücke | `rel→rel` | `702 → 1,079 m` | `+377 m` | `+24,288 m` | frame (coupled to hop 19) |
| 97659 | Bus `P942` | Troyes Théâtre de Champagne → Troyes | `net→net` | `899 → 1,269 m` | `+369 m` | `+369 m` | frame (`48.3°N` FR border) |
| 85135 | Bus `650` | **Bludenz, Gymnasium → Bundesschulzentrum** | `net→net` | `565 → 904 m` | `+339 m` | `+288 m` | **frame (avoids private driveway, §4)** |
| 94153/91177/94030 | Bus `EV1/4/5` | Neuhausen / Schloss Laufen / Dachsen → Schaffhausen, Bhf Nord (3 hops) | `net→net` | `2,923–5,684 → +327 m` | `+327 m` | `+381 m` | frame (`47.7°N` turnaround) |
| 18528/51759 | Rail `S25`/`IR70` | Wädenswil / Zug → Zürich HB (2 hops) | `net/rel→rel` | `23,614/28,878 → +315 m` | `+315 m` | `+315 m` | frame (follows relation track) |
| 106761 | Bus `363` | Clèbes (Nendaz), village → Le Fio | `net→net` | `505 → 810 m` | `+305 m` | `-45 m` | frame (net `-45 m` shorter, Run 1 OK) |
| 70900/29/47/42/14/40/25/11/06 | Bus `102` | Messkirch, Gymnasium ↔ surrounding stops (13 hops) | `net→net` | `+101–268 m` | `+101–268 m` | `+368 m` | frame (`48.0°N` DE turnaround) |
| 72393/90/92 | Bus `126` | Au ZH, Naglikonerweg → Alte Landstrasse → Seeguet (3 hops) | `net→net` | `+139–255 m` | `+139–255 m` | `+140–144 m` | frame (`e_len` tie) |
| 18417 | Rail `S25` | Zürich HB → Wädenswil | `net→rel` | `23,620 → 23,865 m` | `+245 m` | `+245 m` | frame (follows relation track) |
| 97520/404/405 | Bus `P836`/`P833` | Sarrebourg → LP Messmer / Phalsbourg / Pl. Mathey (3 hops) | `net→net` | `+235–237 m` | `+235–237 m` | `+235–236 m` | frame (`48.7°N` FR border) |
| 89153 | Bus `821` | Scheidegg, Grundschule → Zentrum | `net→net` | `333 → 555 m` | `+222 m` | `+258 m` | frame (`47.6°N` DE border) |
| 87816 | Bus `7347` | Weisweil, Dorf → Griessen (Baden), Bahnhof | `net→net` | `5,890 → 6,108 m` | `+219 m` | `-36 m` | frame (net `-36 m` shorter) |
| 97358/62 | Bus `P817` | Reichshoffen ↔ Reichshoffen Usines (2 dir) | `str→str` | `1,098 → 1,293 m` | `+195 m` | `-457/-426 m` | frame (net shorter, `48.9°N` FR) |
| 97761 | Bus `SK` | Hörbranz, Gemeindeamt → Am Giggelstein | `net→net` | `1,524 → 1,714 m` | `+189 m` | `+189 m` | frame (`47.55°N` AT border) |
| 91459 | Bus `EV3` | Interlaken, Rugenparkstrasse → Wilderswil, Bahnhof | `net→net` | `2,942 → 3,125 m` | `+183 m` | `+183 m` | frame (`e_len` tie) |
| 89055 | Bus `815` | Frauenfeld, Grosse Allmend → Bahnhof | `net→net` | `2,517 → 2,650 m` | `+133 m` | `+133 m` | frame (`e_len` tie) |
| 91423 | Bus `EV2` | Netstal → Glarus → Ennenda, Bahnhof (2 hops) | `net→net` | `+68 / +115 m` | `+68/+115 m` | `+183 m` | frame (`e_len` tie) |
| 105341 | Bus `322` | Tenero, Centro Commerciale → Brere | `rel→rel` | `431 → 532 m` | `+101 m` | `+101 m` | frame (`e_len` tie) |
| 76191 | Bus `255` | Steinheim (Bayern), Egelseer S → Mitte | `str→rel` | `336 → 434 m` | `+98 m` | `+24,288 m` | frame (coupled to hop 19) |
| 76636 | Bus `284` | Trubschachen, Bahnhof → Hasenlee | `rel→rel` | `661 → 740 m` | `+79 m` | `+79 m` | frame (`e_len` tie) |
| 36671/19353 | Rail `IR`/`RE26` | Liestal ↔ Basel SBB (2 hops) | `net→net` | `12,987 → 13,057 m` | `+70 m` | `+70 m` | frame (parallel track) |
| 76980 | Bus `2` | Aarau Rohr, Friedhof → Sportanlagen Schachen | `net→net` | `4,664 → 4,724 m` | `+60 m` | `+60 m` | frame (`e_len` tie) |
| 91177/94153 | Bus `EV1`/`EV5` | Schaffhausen, Bhf Nord → Neuhausen / Schloss Laufen (2 hops) | `net→net` | `+54 m` | `+54 m` | `+381 m` | frame (`47.7°N` turnaround) |
| 77104 | Bus `2` | Gerlafingen, Fluryhof → Dorfzentrum | `rel→rel` | `558 → 609 m` | `+52 m` | `+61 m` | frame (`e_len` tie) |
| 95386 | Bus `N10` | Zürich, Seebacherplatz → Seebach | `rel→rel` | `268 → 311 m` | `+43 m` | `+43 m` | frame (`e_len` tie) |
| 80641 | Bus `439` | Bissone, Arco di Campione → Campione, Via Tagliaferri | `rel→rel` | `342 → 382 m` | `+40 m` | `+80 m` | frame (`e_len` tie) |
| 86669 | Bus `7319` | St. Blasien, Rathaus → Busbahnhof | `rel→rel` | `82 → 116 m` | `+35 m` | `+35 m` | frame (`47.76°N` DE border) |
| 75862 | Bus `238` | Meckenbeuren, Buch B30 → Buch Schule | `net→net` | `206 → 231 m` | `+25 m` | `+25 m` | frame (`47.70°N` DE border) |

*(Balanced on the shorter side by comparable true-metre improvements including `Bus EV5` St-Maurice→Aigle `-3,311 m`, `Bus 613` Samedan→St. Moritz `-699 m`, `Bus EV2` Aesch→Basel `-607 m`, `Rail EC`/`IC` Zürich `-514/-515 m`, and `Bus 260` Gruyères→Epagny `-219 m`.)*


---

## Run 2 — `c4f6fd3e` (2026-12-14, Streams A + C goals 1–6 + D + E follow-up + F/F2 + H; pre-Stream B `raptorindex`)

- **Commit:** `c4f6fd3e36f544835df14648686d9ebf6e53f5c6`
- **Result:** **FAIL** on 2 issues:
  1. **Answers (`GetMeta/0001` `-2` doors — Stream D):** `counts.doors: 2945792 → 2945790`, `counts.registerDoors: 2745758 → 2745756`. Stream E's `b8e40915` restored the `(dist_m, edge)` snap tie-break in `kante/engine/crates/walk/src/index.rs`, **but Stream D (`7bba4e47`) copied `Grid` into `TileSnap::snap_candidates` inside `kante/engine/crates/link/src/doors.rs` (`out.partition_point(|o| o.dist_m <= s.dist_m)`) without the `edge` tie-break**. **Action: Stream D** (apply the same `(dist_m, edge)` tie-break in `TileSnap::snap_candidates`).
  2. **Latency (`Plan` +8.0% & cold-start first-`Plan` +126.6% — Streams B / C):** Paired interleaved `taskset` `Plan` latency is `+3.82 ms` (`95% CI [+3.09, +4.48] ms`, `+8.0%`) on `c4f6fd3e` (before Stream B's `affbbd0f` `raptorindex.bin`), and cold-start `first Plan` regressed from `60.0 → 135.9 ms` (`+126.6%`) / `first Vehicles` `0.3 → 28.9 ms` due to Stream C's deferred `OnceLock` initialization. **Next run (`017a7996`, includes Stream B `affbbd0f`)** tests whether `raptorindex.bin` eliminates both.

### 1. Independent verification of Stream E's follow-up

- **Bus 650 Bludenz (`Bludenz, Gymnasium → Bludenz, Bundesschulzentrum`):** Independently checked OSM ways `322702845` and `322702846` in both `/mnt/c/Users/samue/dach-data/ch/raw/osm/border/austria.osm.pbf` and `/mnt/c/Users/samue/dach-data/raw/osm/austria-latest.osm.pbf`: both carry `{'highway': 'service', 'service': 'driveway'}`. Stream E's finding is **verified** — `main` cut through the school car-park driveway; the new line stays on public one-way roads. Listed as `"verdict": "better"` in `kante/tools/compare/same-accepted.json`.
- **Cold Swiss `shapes` (`b8e40915`):** `493.5 s` (vs `main` `618 s` quiet, `-20.1%`; vs Run 1 `1,370.2 s`).
- **Answers (`same.py --path-tol 2.0 --geom-tol 0.25 --accepted same-accepted.json --ignore-build`):**
  - **2,169 / 2,170 PASS**, **0 RPC errors**: `exact=1,598`, `within_geom_tol=546`, `accepted_known=25` (14 accepted equal/better hops + `GetTrip/0107` Bühelstrasse + `Vehicles/0037` + `Identify/0028` + `Plan/0287` Carimate/Seregno `45.6°N` stop-snap), `unaccepted=1` (`GetMeta/0001` `-2` doors).
  - Stream A (`c4f6fd3e` Swiss-only): **0 answer differences**.
  - Stream C goal 5 (`e6ebe792` `Due`): **100/100 byte-exact** and **`-41.6%` faster**.
  - Stream D (`7bba4e47` Swiss map): **300/300 `PlanWalk`, 300/300 `Reverse`, 200/200 `Reach` byte-exact**.

### 2. Whole-network `shapes.bin` detour-ratio audit (`shapes_detour_audit.py`)

Audited all `1,295,898` pattern hops (`~159k` distinct hops; non-straight with `straight_m >= 50 m`) directly from `shapes.bin` without depending on the request set:

| Engine | Distinct hops (`>= 50 m`) | `> 3×` | `> 5×` | `> 10×` | Pattern hops `> 3× / > 5× / > 10×` | Worst hop |
|---|---:|---:|---:|---:|---|---|
| Ref `main` (`31b4cd9f`, `shapes-v1`) | 151,777 | 1,640 | 283 | 25 | 4,787 / 804 / 98 | `21.87×` (`7308.9 / 334.2 m`, `pat=2940#4`, Geneva) |
| Cand `c4f6fd3e` (`shapes-v3`) | 151,627 | 1,627 | 283 | 23 | 4,753 / 805 / 94 | `21.81×` (`7296.9 / 334.6 m`, `pat=2940#4`, Geneva) |

- **Finding:** `main` **already had** 25 distinct hops (`98` pattern hops) above `10×` and 283 above `5×` (up to `21.87×`), confirming an existing weakness in the matcher's detour budget. Candidate `c4f6fd3e` has **fewer** `> 3×` (`-13`) and `> 10×` (`-2`) hops overall.
- **Hops whose ratio rose above `5×` vs `main` (19 distinct hops):**
  - `pat=76191#19` (`1.00× straight → 13.10×`, `1,963 → 25,773.9 m`, `[48.02197, 10.13360] → [48.01510, 10.15795]`, Bus `255` Egelsee → Steinheim, Bavaria): motorway detour on clipped border extract (re-verify on unclipped 3-country DACH build; if it persists there, send back to Stream E).
  - Remaining 18 distinct hops (`5.20×–16.87×`, `pat=104455#3`, `73389#5`, `73397#6`, `80990#16`, `73373#0`, `73377#3`, `106076#6`, `73999#4`, `84840#10`, `74001#0`, `102391#11`, `92548#5`, `102398#12`, `75543#3`, `102397#12`, `72390#24`, `72392#24`, `79482#7`): turnaround-loop direction swaps between adjacent hops (e.g. `pat=104455#3` `1.01× → 16.87×` swapped with `104455#4` which was `16.04×` in `main`).

### 3. Memory, Start Time & Cold-Start First-Request Probe (loadavg `0.82`)

| Metric | Ref `main` (`31b4cd9f`) | Cand `c4f6fd3e` | Delta |
|---|---:|---:|---:|
| Cold start `ready` | `1.27 s` (warm) | `0.01 s` | `-99.2%` |
| Start `RssAnon` / `RssFile` | `273.9–297 MB` / `1,162 MB` | `13–24.9 MB` / `20 MB` | **`-95.6%`** / `-98.3%` |
| After first `Plan` `RssAnon` | `490.8 MB` | `279.9 MB` | **`-43.0%`** |
| After new-day `Plan` `RssAnon` | `603.6 MB` | `421.1 MB` | **`-30.2%`** |
| After 2,170-req set & 75 s idle `RssAnon` | `489.4 MB` | `253.0 MB` | **`-48.3%`** |
| After 2,170-req set & 75 s idle `RssFile` | `1,841.0 MB` | `1,732.0 MB` | **`-5.9%`** |
| Cold first `Plan` / second `Plan` / new-day `Plan` | `60.0` / `31.5` / `100.5 ms` | **`135.9`** / `82.0` / `100.7 ms` | **`+126.6%`** *(OnceLock)* / `+160.1%` / `+0.2%` |
| Cold first `Vehicles` / `Due` / `Departures` | `0.3` / `22.2` / `58.2 ms` | **`28.9`** / `0.5` / `73.9 ms` | **`+28.6 ms`** *(pat_span)* / **`-97.7%`** / `+26.9%` |

### 4. Paired Interleaved `taskset` Latency (3 occasions, disjoint cores `0-7`/`8-15`, load `10.40 → 1.95`)

| Method | Ref p50 (ms) | Cand p50 (ms) | Paired median (ms) | Paired 95% CI (ms) | Paired % | Ref p95 / Cand p95 (ms) | Verdict |
|---|---:|---:|---:|---:|---:|---:|---|
| `Plan` | 47.9 | 53.2 | **`+3.82`** | **`[+3.09, +4.48]`** | **`+8.0%`** | `238.2 / 280.6` | **REGRESSION** (pre-Stream B; check `017a7996`) |
| `PlanWalk` | 0.8 | 0.7 | `-0.01` | `[-0.02, -0.00]` | `-1.5%` | `2.4 / 2.4` | **PASS** (Run 1 `+61%` was cold-cache/load) |
| `Vehicles` | 0.4 | 0.4 | `+0.02` | `[+0.01, +0.02]` | `+3.8%` | `0.9 / 0.9` | **PASS** (Run 1 `+140%` was cold-cache/load) |
| `Due` | 0.6 | 0.3 | `-0.25` | `[-0.27, -0.20]` | **`-41.6%`** | `1.5 / 0.5` | **PASS** (faster) |
| `Identify` | 0.8 | 0.6 | `-0.20` | `[-0.27, -0.10]` | **`-24.3%`** | `1.4 / 1.1` | **PASS** (faster) |
| `Search` | 0.5 | 0.5 | `+0.03` | `[+0.02, +0.04]` | `+5.4%` | `1.8 / 2.4` | PASS (`+0.03 ms`) |
| `Reverse` | 0.2 | 0.2 | `+0.01` | `[+0.00, +0.01]` | `+2.6%` | `0.4 / 0.3` | PASS |
| `Reach` | 0.7 | 0.7 | `+0.00` | `[-0.00, +0.01]` | `+0.2%` | `2.6 / 2.5` | PASS |
| `Departures` | 0.4 | 0.4 | `+0.01` | `[+0.00, +0.01]` | `+1.6%` | `0.5 / 0.5` | PASS |
| `GetTrip` | 0.3 | 0.3 | `+0.01` | `[-0.00, +0.01]` | `+2.3%` | `0.4 / 0.4` | PASS |
| `Match` | 0.3 | 0.3 | `+0.01` | `[+0.00, +0.02]` | `+2.6%` | `0.4 / 0.4` | PASS |

### 5. Build Times, Peak Memory & Serving Deploy Set

- **Cold `kante build`:** wall **`13:11.28`** (vs `main` `24:46.63`, `-46.8%`), peak RSS **`3,207.7 MB`** (vs `main` `4,981.0 MB`, `-35.6%`).
  - Steps: `timetable 4.2s`, `ttindex 0.5s`, `osm 41.0s`, `buildings 14.5s`, `doors 41.1s`, `elevation 11.0s`, `walkindex 1.8s`, `links 8.2s`, `shapes-net 138.1s`, `shapes 493.5s`, `search-places 48.2s`, `search 0.0s`.
- **Incremental timetable-only rebuild:** `timetable 5.4s`, then downstream `ttindex 0.6s`, `links 1.0s`, `shapes 0.9s`, `search 0.1s` = **`2.73 s` wall**, **0 map files opened**.
- **Serving deploy set on disk:** **`2,821.0 MB`** vs `main` `2,690.5 MB` (`+4.9%`, `+130.5 MB`; build-only caches `shapes-net.bin 398.74 MB` + `links-cache.bin 25.82 MB` = `424.56 MB` do not ship to serving hosts). Post-request `RssFile` is **`1,732.0 MB` vs `main` `1,841.0 MB` (`-5.9%`)**.
- **Stream D Swiss byte-equality:** `osm-extract.bin` byte-identical to `main`; `walkgraph.bin` (`631.11 MB`), `walkattr.bin` (`18.67 MB`), `slopes.bin` (`108.47 MB`) have identical sizes with differing bytes (0 answer differences across all 800 `PlanWalk`/`Reverse`/`Reach` requests).


---

## Run 3 — `89fde70e` (2026-12-14, Complete Integrated Engine: Streams A + B `raptorindex` + C goals 1–6 + D + E + F/F2 + H + T)

- **Commit:** `89fde70eb14223f0c32cedf43ac8be0860f0d1b7` (includes Stream B `affbbd0f` + `405106fe`, Stream T `401e68b7` + `84b357c9`, Stream A `017a7996`)
- **Result:** **FAIL** on 3 issues:
  1. **Answers (`GetMeta/0001` `-2` doors — Stream D):** `counts.doors: 2945792 → 2945790`, `counts.registerDoors: 2745758 → 2745756`. Same root cause as Run 2 (`TileSnap::snap_candidates` in `kante/engine/crates/link/src/doors.rs` missing `(dist_m, edge)` tie-break). **Action: Stream D.**
  2. **Paired `Plan` latency regression (`+17.5%` — Streams B & C):** Paired interleaved `taskset` `Plan` latency regressed to **`+9.39 ms` (`95% CI [+8.03, +11.17] ms`, `+17.5%`, `CI low +15.1% > +5%`)**; `p50 48.7 → 59.8 ms`, `p95 272.3 → 318.4 ms`. Progression across runs: `1f60f84b` (pre-C/B) `~-1%` → `c4f6fd3e` (post-C, pre-B) `+8.0%` → `89fde70e` (post-B `affbbd0f`+`405106fe`) `+17.5%` (`+9.5%` added by Stream B on top of Stream C's `+8.0%`). **Action: Streams B and C.**
  3. **Cold-start first-`Plan` regression (`113.0 → 455.3 ms`, `+302.8%` — Streams B & C):** `Plan_first` jumped to `455.3 ms` and `Plan_second` to `207.0 ms` (`+208.5%`) from lazy `lb_graph` `OnceLock` + cold `raptorindex.bin` (`618.2 MB`) faulting. (Meanwhile `first Plan_new_day` dropped `327.1 → 92.2 ms` (`-71.8%`), `first Departures` `131.0 → 0.6 ms`, `first Due` `72.8 → 0.7 ms`, `first Match` `90.9 → 1.4 ms`, `first Vehicles` `0.5 → 0.8 ms`!) **Action: Streams B / C** (pre-build `lb_graph` or warm in background right after listening).

### 1. Answers (2,170 requests, 0 RPC errors)

- **2,169 / 2,170 PASS**: `exact=1,598`, `within_geom_tol=546`, `accepted_known=25`, `unaccepted=1` (`GetMeta/0001` `-2` doors).
- `GetMeta` added fields (`ADDED`): `['regions[0]', 'tiles[0]']` (Stream T platform tiles live and wired).
- Stream B (`affbbd0f` `raptorindex.bin` + `405106fe` tiled vehicles) and Stream A (`017a7996`): **0 new answer differences across all 2,170 requests**.

### 2. Memory, Start Time & Cold-Start First-Request Probe (loadavg `9.04`)

| Metric | Ref `main` (`31b4cd9f`) | Cand `89fde70e` | Delta |
|---|---:|---:|---:|
| Cold start `ready` | `2.17 s` (warm) | `0.01–0.03 s` | **`-99%`** |
| Start `RssAnon` / `RssFile` | `282–297 MB` / `1,162 MB` | `13–32.5 MB` / `20 MB` | **`-95.6%`** / `-98.3%` |
| After first `Plan` `RssAnon` | `479.0 MB` | **`113.3 MB`** | **`-76.3%`** |
| After new-day `Plan` `RssAnon` | `621.3 MB` | **`175.7 MB`** | **`-71.7%`** |
| After 2,170-req set & 75 s idle `RssAnon` | `620.9 MB` | **`103.9 MB`** | **`-83.3%`** (heap `27 MB`) |
| After 2,170-req set & 75 s idle `RssFile` | `1,841.1 MB` | `1,984.1 MB` | `+7.8%` |
| Cold first `Plan` / `Plan_second` / `Plan_new_day` | `113.0` / `67.1` / `327.1 ms` | **`455.3`** / **`207.0`** / **`92.2 ms`** | **`+302.8%`** / **`+208.5%`** / **`-71.8%`** |
| Cold first `Departures` / `Due` / `Match` / `Vehicles` | `131.0` / `72.8` / `90.9` / `0.5 ms` | **`0.6`** / **`0.7`** / **`1.4`** / `0.8 ms` | **`-99.5%`** / **`-99.0%`** / **`-98.5%`** / `+0.3 ms` |

### 3. Paired Interleaved `taskset` Latency (3 occasions, disjoint cores `0-7`/`8-15`, load `3.51–9.74`)

| Method | Ref p50 (ms) | Cand p50 (ms) | Paired median (ms) | Paired 95% CI (ms) | Paired % | Ref p95 / Cand p95 (ms) | Verdict |
|---|---:|---:|---:|---:|---:|---:|---|
| `Plan` | 48.7 | 59.8 | **`+9.39`** | **`[+8.03, +11.17]`** | **`+17.5%`** | `272.3 / 318.4` | **FAIL** (`CI low +15.1% > +5%`) |
| `PlanWalk` | 0.8 | 0.7 | `-0.03` | `[-0.04, -0.02]` | `-3.6%` | `2.4 / 2.4` | **PASS** (faster) |
| `Due` | 0.7 | 0.4 | `-0.30` | `[-0.33, -0.27]` | **`-43.8%`** | `1.7 / 0.5` | **PASS** (faster) |
| `Identify` | 0.9 | 0.7 | `-0.13` | `[-0.21, -0.03]` | **`-15.9%`** | `1.4 / 1.4` | **PASS** (faster) |
| `Vehicles` | 0.5 | 0.5 | `+0.04` | `[+0.03, +0.06]` | `+9.7%` | `1.3 / 1.4` | PASS (`+0.04 ms`, sub-ms) |
| `Search` | 0.5 | 0.5 | `+0.02` | `[+0.01, +0.03]` | `+4.5%` | `1.5 / 1.4` | PASS (`+0.02 ms`) |
| `Reverse` | 0.2 | 0.2 | `+0.00` | `[-0.00, +0.01]` | `+1.7%` | `0.3 / 0.3` | PASS |
| `Reach` | 0.6 | 0.6 | `+0.00` | `[-0.01, +0.01]` | `+0.4%` | `2.5 / 2.7` | PASS |
| `Departures` | 0.4 | 0.4 | `+0.01` | `[+0.01, +0.02]` | `+3.4%` | `0.5 / 0.5` | PASS |
| `GetTrip` | 0.3 | 0.3 | `+0.00` | `[-0.01, +0.01]` | `+1.1%` | `0.4 / 0.4` | PASS |
| `Match` | 0.3 | 0.3 | `+0.02` | `[+0.00, +0.03]` | `+5.0%` | `0.4 / 0.5` | PASS (`+0.02 ms`) |

### 4. Build Times, Peak Memory & Serving Deploy Set

- **Cold `kante build`:** wall **`10:50.75`** (vs `main` `24:46.63`, **`-56.2%`**), peak RSS **`3,336.2 MB`** (vs `main` `4,981.0 MB`, **`-33.0%`**).
  - Steps: `timetable 3.3s`, `ttindex 0.5s`, `raptorindex 1.0s`, `osm 38.7s`, `buildings 16.1s`, `doors 45.1s`, `elevation 7.6s`, `walkindex 1.9s`, `links 9.3s`, `shapes-net 74.6s`, `shapes 423.2s`, `search-places 39.7s`, `search 0.0s`, `tiles 1.3s`.
- **Incremental timetable-only rebuild:** `timetable 4.4s`, then downstream `ttindex 1.1s`, `raptorindex 1.4s`, `links 0.7s`, `shapes 0.7s`, `search 0.0s`, `tiles 1.0s` = **`5.27 s` wall**, **0 map files opened**.
- **Serving deploy set on disk:** **`3,450.2 MB`** vs `main` `2,690.5 MB` (`+28.2%`, adding `raptorindex.bin 618.19 MB`, `ttindex.bin 67.38 MB`, `platforms.tiles 11.07 MB`; build-only `shapes-net.bin 398.74 MB` + `links-cache.bin 25.82 MB` = `424.56 MB` do not ship to serving hosts). Post-request `RssFile`: `1,984.1 MB` vs `main` `1,841.1 MB` (`+7.8%`).


---

## Run 4 — `4b8abae0` (2026-12-14, 2-door fix + Stream B `raptorindex-v6` + Stream H goals 4–5)

- **Commit:** `4b8abae07ff47241fd3021f4986162fe34fc7d0e` (adds `f9bac951` `raptorindex-v6` mapped lower-bound/footpath/ALT graphs, `f5132ff9` + `364b9c4c` Stream H, and `4b8abae0` `TileSnap` edge-id tie-break fix)
- **Reference `origin/main` parity:** `git diff 31b4cd9f origin/main -- kante` is **empty** (after merge commit `ad47ab93`, which brought 47 app-only commits from `main`). Reference engine at `127.0.0.1:8101` (`31b4cd9f`) remains exact.
- **Result:** **FAIL** on **1 remaining issue** (answers and cold-start first-`Plan` both **PASS**!):
  1. **Paired `Plan` latency (`+19.2%` — Stream B & C):** Paired interleaved `taskset` `Plan` latency is **`+12.81 ms` (`95% CI [+9.86, +15.49] ms`, `+19.2%`, `CI low +15.9% > +5%`)** (`Ref p50/p95 63.4/391.7 ms`, `Cand p50/p95 81.7/492.1 ms`; max 1m loadavg `8.66`). Current baseline for Stream B's profile-first fix.
- **Closed from Run 3:**
  - **`GetMeta/0001` `-2` doors — FIXED & VERIFIED:** `registerDoors = 2,745,758` (`total doors = 2,945,792`, exact match with `main`). Stream D's **1-tile vs many-tiles byte-equality proof still holds**: rebuilding `doors.bin` with `KANTE_DOOR_TILE_DEG=0` (1 tile) vs default 41 tiles gives the exact same SHA-256 (`58d0d979a53fc5e96742cdb9402c2abe77ee72b1cc264e139f03a2f1573089f4`).
  - **Cold-start first `Plan` (`455.3 ms` in Run 3) — FIXED & VERIFIED (`f9bac951`):** `Plan_first` dropped to **`76.9 ms`** (vs ref `62.4 ms`, `+14.5 ms`), `Plan_new_day` dropped to **`108.8 ms`** (vs ref `142.9 ms`, **`-23.8%`** faster than `main`), and post-`Plan_first` `RssAnon` dropped from `113.3 MB` to **`70.3 MB`** (ref `488.6 MB`, `-85.6%`).

### 1. Answers (2,170 requests, 0 RPC errors)

- **2,170 / 2,170 PASS**: `exact=1,599` (including `GetMeta` exact), `within_geom_tol=546`, `accepted_known=25`, **`unaccepted=0`**, `unexpected_added_only=0`.
- `GetMeta` known added fields (`ADDED`): `['regions[0]', 'tiles[0]']`.
- Geometry deviation distribution (lines `<= 2.0 m`, unchanged-line positions `<= 0.25 m`, headings `<= 5.0°`): `path_m` p50 `0.711 m` / p95 `1.007 m`, `point_m` p50 `0.040 m` / p95 `0.211 m`, `hop_path_m` p50 `0.852 m` / p95 `1.351 m` / max `1.958 m`.

### 2. Memory, Start Time & Cold-Start First-Request Probe (`f9bac951` `raptorindex-v6`, loadavg `8.61 → 9.36`)

| Metric | Ref `main` (`31b4cd9f`) | Cand `4b8abae0` | Delta |
|---|---:|---:|---:|
| Cold start `ready` | `1.54 s` (warm) | **`0.01–0.02 s`** | **`-99.4%`** |
| Start `RssAnon` / `RssFile` | `280.0–296 MB` / `1,162 MB` | **`13–19.6 MB`** / `22 MB` | **`-95.6%`** / `-98.1%` |
| After first `Plan` `RssAnon` | `488.6 MB` | **`70.3 MB`** | **`-85.6%`** |
| After new-day `Plan` `RssAnon` | `618.3 MB` | **`100.1 MB`** | **`-83.8%`** |
| After 2,170-req set & 75 s idle `RssAnon` | `570.5 MB` | **`54.8 MB`** *(heap `22 MB`, private `57 MB`)* | **`-90.4%`** |
| After 2,170-req set & 75 s idle `RssFile` | `1,755.0 MB` *(fresh ref)* | **`1,983.1 MB`** | **`+13.0%`** *(note below)* |
| Cold first `Plan` / `Plan_second` / `Plan_new_day` | `62.4` / `31.6` / `142.9 ms` | **`76.9`** / `51.9` / **`108.8 ms`** | `+23.3%` / `+63.9%` / **`-23.8%`** |
| Cold first `Departures` / `Due` / `Match` / `Vehicles` | `66.5` / `37.3` / `86.9` / `0.4 ms` | **`0.7`** / **`0.5`** / **`0.5`** / `0.4 ms` | **`-98.9%`** / **`-98.8%`** / **`-99.4%`** / `+7.5%` |

> **Watch item — `RssFile` (`+13.0%` vs freshly-started ref `1,755 MB`, `+7.8%` vs Run 3 ref `1,841 MB`):** Candidate `RssFile` after the Swiss request set is `1,983.1 MB` (`raptorindex.bin` alone is `625.07 MB` on disk, `walkindex.bin` `+56.5 MB`, `ttindex.bin` `67.4 MB`). That leaves narrow headroom under the three-country scale gate's `1.15×` Swiss `RssFile` budget; we will measure the three-country `RssFile` directly in `docs/dach/scale-results.md`.

### 3. Paired Interleaved `taskset` Latency (3 occasions, disjoint cores `0-7`/`8-15`, load `4.78–8.66`)

| Method | Ref p50 (ms) | Cand p50 (ms) | Paired median (ms) | Paired 95% CI (ms) | Paired % | Ref p95 / Cand p95 (ms) | Verdict |
|---|---:|---:|---:|---:|---:|---:|---|
| `GetMeta` | 16.3 | 0.7 | `-15.60` | `[-15.60, -15.60]` | **`-95.5%`** | `16.3 / 0.7` | **PASS** (faster) |
| `Plan` | 63.4 | 81.7 | **`+12.81`** | **`[+9.86, +15.49]`** | **`+19.2%`** | `391.7 / 492.1` | **FAIL** (`CI low +15.9% > +5%`, **Stream B**) |
| `PlanWalk` | 0.9 | 0.9 | `+0.00` | `[-0.04, +0.02]` | `+0.3%` | `3.2 / 3.0` | **PASS** |
| `Due` | 0.7 | 0.4 | `-0.32` | `[-0.40, -0.27]` | **`-43.3%`** | `2.2 / 0.7` | **PASS** (faster) |
| `Identify` | 1.3 | 0.9 | `-0.13` | `[-0.34, -0.04]` | **`-14.6%`** | `2.9 / 3.9` | **PASS** (faster) |
| `Search` | 0.6 | 0.6 | `-0.00` | `[-0.01, +0.01]` | `-0.1%` | `4.4 / 3.4` | **PASS** |
| `Reverse` | 0.3 | 0.3 | `-0.00` | `[-0.01, +0.01]` | `-1.0%` | `0.6 / 0.6` | **PASS** |
| `Reach` | 0.7 | 0.7 | `+0.01` | `[-0.02, +0.02]` | `+1.1%` | `3.0 / 3.4` | **PASS** |
| `Departures` | 0.4 | 0.4 | `+0.00` | `[-0.00, +0.01]` | `+0.3%` | `0.5 / 0.6` | **PASS** |
| `GetTrip` | 0.4 | 0.4 | `+0.01` | `[-0.01, +0.02]` | `+2.5%` | `0.5 / 0.5` | **PASS** |
| `Vehicles` | 0.5 | 0.7 | `+0.04` | `[+0.02, +0.18]` | `+7.3%` | `1.8 / 2.6` | PASS (`+0.04 ms`, sub-ms) |
| `Match` | 0.4 | 0.4 | `+0.04` | `[+0.02, +0.06]` | `+12.2%` | `0.6 / 0.8` | PASS (`+0.04 ms`, sub-ms) |

### 4. Build Times, Peak Memory & Per-File Serving Deploy Set

- **Cold `kante build`:** wall **`8:55.12`** (vs `main` `24:46.63`, **`-64.0%`**), peak RSS **`3,384.6 MB`** (vs `main` `4,981.0 MB`, **`-32.1%`**), `Swaps: 0`.
  - Steps: `timetable 4.7s`, `ttindex 0.6s`, `osm 43.7s`, `buildings 17.7s`, `doors 48.1s`, `elevation 8.0s`, `walkindex 1.7s`, `links 8.1s`, `raptorindex 1.2s`, `shapes-net 56.5s`, `shapes 325.0s`, `search-places 32.1s`, `search 0.1s`, `tiles 1.0s`.
- **Incremental timetable-only rebuild:** `timetable 5.1s`, then downstream `ttindex 0.5s`, `links 0.9s`, `raptorindex 3.2s`, `shapes 1.4s`, `search 0.1s`, `tiles 2.4s` = **`8.74 s` wall**, peak RSS `1,527.3 MB`, **0 map files opened**.
- **Serving deploy set on disk:** **`3,457.1 MB`** vs `main` `2,690.5 MB` (**`+28.5%`**, `+766.6 MB`); build-only caches (`shapes-net.bin 398.74 MB` + `links-cache.bin 25.82 MB` = `424.56 MB`) do not ship to serving hosts (`total built/`: `3,881.7 MB`).

| File | Class | Ref `main` (MB) | Cand `4b8abae0` (MB) | Delta (MB) | Status |
|---|---|---:|---:|---:|---|
| `walkindex.bin` | serving | 616.56 | 673.10 | +56.54 | changed |
| `walkgraph.bin` | serving | 631.11 | 631.11 | 0.00 | same-size-diff |
| `raptorindex.bin` | serving | — | 625.07 | +625.07 | new (`raptorindex-v6`) |
| `doors.bin` | serving | 566.02 | 566.02 | 0.00 | 1-tile = 41-tile byte-exact |
| `timetable.bin` | serving | 329.01 | 330.50 | +1.49 | changed (`timetable-v4`) |
| `search-places.bin` | serving | — | 209.35 | +209.35 | new (split from `search.bin`) |
| `osm-extract.bin` | serving | 121.81 | 121.81 | 0.00 | **byte-identical** |
| `slopes.bin` | serving | 108.47 | 108.47 | 0.00 | same-size-diff |
| `ttindex.bin` | serving | — | 67.38 | +67.38 | new |
| `shapes.bin` | serving | 53.60 | 59.77 | +6.17 | changed |
| `links.bin` | serving | 22.25 | 28.81 | +6.56 | changed |
| `walkattr.bin` | serving | 18.67 | 18.67 | 0.00 | same-size-diff |
| `platforms.tiles` | serving | — | 11.07 | +11.07 | new |
| `search.bin` | serving | 222.35 | 4.45 | -217.90 | changed (stations only) |
| `walkislands.bin` | serving | — | 0.85 | +0.85 | new |
| `manifest.json` | serving | 0.01 | 0.01 | 0.00 | changed |
| **Serving deploy set total** | **serving** | **2,690.5** | **3,457.1** | **+766.6 (+28.5%)** | |
| `shapes-net.bin` | build-only | — | 398.74 | +398.74 | new (not deployed) |
| `links-cache.bin` | build-only | — | 25.82 | +25.82 | new (not deployed) |

### 5. Synthetic `k×` Switzerland Curve on `4b8abae0` (`k = 1, 4, 8, 16`)

Measured with `kante/tools/scale/synthetic-curve.sh` (`raptor-query scale`, 100 Swiss pairs per `k`, load `7.05–9.19`):
- `Router::with_index` (`raptorindex-v6`): **`+0.0 MB` heap** (`59 → 387 µs`), **`lb_graph` heap: `0.0 MB`** across all `k = 1..16` (down from `1.1 → 17.9 MB` on `89fde70e`).
- Per-query working memory (`scratch:`): **dead flat `58+3 = 61 MB`** from `k = 1` (2.7M trips) to `k = 16` (43.4M trips).
- Swiss query latency across `k = 1 → 4 → 8 → 16`: `Plan EA p50` `29.63 → 30.40 → 29.48 → 34.24 ms`; `Plan 4h4c p50` `35.15 → 34.75 → 36.99 → 37.39 ms`; `Depart p50` `0.00 ms` at all `k`; `Vehicles p50` `0.12 → 0.12 → 0.12 → 0.13 ms`.
- Note on `raptor-query scale`'s `warm_up+fp` (`+72.8 → +1,161.1 MB` heap): `raptor-query` does not attach a mapped `ttindex.bin`, so `Router::warm_up` falls back to `TimetableIndex::build(&tt)` on heap (`~72.6 MB × k`). In `kante serve`, `ttindex.bin` is mmap'd (`0 MB` heap), verified above (`RssAnon = 54.8 MB` idle / `70.3 MB` after first `Plan`). Full curve and memory-limit tables are in `docs/dach/scale-results.md`.
