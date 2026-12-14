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
