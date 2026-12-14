# Three-Country DACH Status (CH + DE + AT)

Snapshot of the integrated three-country engine built from `origin/t3/germany-austria-support` commit **`76b9821a`** (2026-12-14), serving on **`http://127.0.0.1:8201`** (WSL `~/dach/j/dach-full`; start script `/mnt/c/Users/samue/dach-data/scripts/start-dach.sh`; documented in `C:\Users\samue\dach-data\README.md`).

- **Reference `origin/main` parity:** `git diff 31b4cd9f origin/main -- kante` is empty (after merge `ad47ab93`); reference `main` at `127.0.0.1:8101` (`31b4cd9f`) remains exact.
- **Inputs (11 timetable feeds + 3 registries + 16 PBFs + 15 address registers):** Swiss 2027 GTFS (`raw/gtfs-ch/gtfs.zip`) + ATLAS + Swiss address register + `localities` + `names` + `wikidata` + Swiss `dem/terrain.bin` + CH/LI + 12 FR/IT/LU border PBF cuts; Germany DELFI + zHV + `germany-latest.osm.pbf` + 13 German state address registers (`f2/de/register`); Austria all 9 national MVÖ 2027 feeds (`mvo-*.zip`) + `mvo-stops.csv.zip` + `austria-latest.osm.pbf` + BEV register (`f/bev.zip`).
- **Built counts:** `320,553` stations, `597,252` boarding points, `5,282,194` trips (`11` feeds, `7,754` stations joined, `0` busy stations left unjoined), `7,176,150` footpaths, `30,482,153` walk nodes, `41,047,950` walk edges, `48,703,741` buildings, `21,109,387` doors (`19,756,694` from registers), `401,817 / 401,821` patterns shaped, `14,206` platform tiles (`/tiles/platforms/d59e0b40c41520b3`).

## 1. What Works

- **Startup & serving (`http://127.0.0.1:8201`):** Ready in **`0.07 s`** (`957 ms` to first `GetMeta` HTTP 200), **`48 MB` private RSS** (`69 MB` heap, of which `67.1 MB` is `doors.bin`; every other cache is `+0.0 MB` heap), `56 MB` file-backed, zero rebuilds at start. After the 72-request smoke suite + live `delfi-rt` poll (`123,250 / 124,805` German live trips matched in `3.52 s`), RSS is `601 MB` private / `2,503 MB` file-backed.
- **DACH 72-request smoke & sanity suite (`kante/tools/scale/dach_smoke.py` on `2027-01-20 08:00`):** **69 / 72 PASS**, `0` RPC errors:
  - **Journeys (`14 / 14` PASS):** Berlin–München (`245 min`, `184 ms`), Hamburg–Köln (`245 min`, `169 ms`), Hamburg–Erfurt via Hannover (`221 min`, `117 ms`, `stop_change_secs` working), Frankfurt–Stuttgart (`103 min`, `118 ms`), Wien–Salzburg (`150 min`, `139 ms`), Innsbruck–Graz (`365 min`, `116 ms`), Zürich–Wien (`479 min`, `472 ms`, continuous `EC → EC*` across `ch` → `mvo-rail`), Zürich–München (`298 min`, `135 ms`), Basel–Freiburg (`43 min`, `59 ms`, continuous `ICE → 12*` across `ch` → `delfi`), Konstanz–Zürich (`84 min`, `103 ms`), Bavaria villages Krün–Bayrischzell (`233 min`, `43 ms`), Tyrol villages Seefeld–Mayrhofen (`164 min`, `41 ms`, `mvo-rail` + `mvo-tirol`), Vienna Schottentor–Praterstern (`11 min`), Berlin Alexanderplatz–Nordbahnhof (`13 min`). Zero time-ordering errors, zero station-level 0 s transfers, zero `> 400 km/h` hops.
  - **Station search (`10 / 10` PASS, `0.4–1.7 ms`):** All 10 major CH/DE/AT stations including `Wien Hbf → Wien Hauptbahnhof`, `Berlin Hbf → S+U Berlin Hauptbahnhof`, `Frankfurt (Main) Hbf`, `Salzburg Hbf`, `Innsbruck Hbf`, `Graz Hbf`.
  - **Address search (`8 / 10` PASS, `0.4–3.8 ms`):** München, Hamburg, Frankfurt, Stuttgart, Wien, Innsbruck, Graz, Zürich exact top-1 (see 2 misses below).
  - **`Departures` (`10 / 10`) & `Due` (`10 / 10`):** All 10 stations return sorted departures (`0.5–5.6 ms`). Platforms populated at Berlin (`20/20`), München (`20/20`), Wien (`20/20`), Graz (`20/20`), Zürich (`20/20`), Innsbruck (`17/20`), Salzburg (`11/20`); `0/20` at Hamburg, Köln, Frankfurt (no static track labels in DELFI/zHV for those DB stations).
  - **`Reverse` (`5 / 5`), `PlanWalk` (`5 / 5`, `1.6–3.0 ms`, `approx=False`), `GetTrip` (`2 / 2` DE + AT with shapes), `Vehicles` (`2 / 2`: Berlin `191`, Wien `303`), Platform tiles (`3 / 3` `.pf1` HTTP 200: Berlin `82 kB`, München `68 kB`, Wien `76 kB`).**
- **Swiss parity on 3-country DACH (`same-requests.jsonl`, 2,170 requests, CH-2026+DE+AT vs `main` `8101`):**
  - `Identify` (`50/50`), `Match` (`50/50`), `PlanWalk` (`300/300` — 7 diffs are DE/AT border `"Pinned location"` → real name, 0 route diffs), `Reverse` (`300/300` — 11 diffs are DE/AT border points), `Departures` (`197/200` + 3 border stations), `Due` (`98/100` + 2 border stations), `Vehicles` (`50/50` Swiss `tripId`s present; 19 diffs are extra DE/AT trips or ordering).

## 2. What Fails (with Request & Owner Stream)

| Failure | Requests / Symptom | Owner |
|---|---|---|
| **`GetMeta.regions` missing `walk` & `platforms` for DE/AT** | `GetMeta`: `de` lists `["addresses","live","search"]`, `at` lists `["addresses","search"]` (`api.rs:126` gates `walk`/`platforms` on `first` = CH only). The app hides walking/platforms outside CH if it trusts this list. | **Stream C / X** (`server/src/api.rs`) |
| **German `delfi-rt` leaks into Swiss `realtime` flags** | `GetMeta` (`ch.feeds[0].realtime` shows `delfi-rt`'s `123,163` German live trips with no Swiss key) and **`352 / 396` domestic Swiss `Plan`s** flip `realtime: false → true` (`Plan/0005`, `0006`, `0007`, …). | **Stream C** (`server/src/api.rs`) |
| **2 of 10 DACH address searches miss target city** | `Search`: `"Unter den Linden 1, Berlin"` returns `"Unter Linden 1 [6442 Gersau]"` (CH; even with `near=Berlin` returns Frankfurt/Göttingen); `"Getreidegasse 9, Salzburg"` returns `"Getreidegasse 9 [83435 Bad Reichenhall]"` (DE; absent even with `near=Salzburg`). | **Stream F** (`kante-search`) |
| **5 purely Swiss `Plan` requests changed journeys on DACH** | `Plan/0078`, `Plan/0102`, `Plan/0124`, `Plan/0201`, `Plan/0338` changed `dep`/`arr`/journeys with no non-Swiss stop or trip (likely `stop_change_secs` on a Swiss station-level stop or `raptorindex-v10`). | **Stream A / B** |
| **Swiss `quay.side` flipped on 4 requests on DACH map** | `GetTrip/0091` (`Hornbachstrasse → Bellerivestrasse` in Zürich), `Plan/0025`, `Plan/0176`, `Plan/0311` (identical on Swiss-only `4b8abae0`, flipped when built on full DACH `walkgraph.bin`). | **Stream D / E** |
| **29 Swiss `Search` ranking diffs on DACH** | `Search/0046`, `0047`, `0049`, `0052`, `0062`, `0078`, … (category/POI and tie-order changes inside CH on the combined index). | **Stream F** |
| **Corrupt house number in BW register** | `Reverse/0233` (`47.96584, 7.981535`, Kirchzarten): `"Keltenring 39753003"` (79199 Kirchzarten). | **Stream F2** (`register_de`) |
| **`Vehicles` array order changed on DACH** | 19 of 50 Swiss `Vehicles` boxes (`Vehicles/0010`, `0011`, …): 0 missing Swiss trips, but order shifts when non-Swiss tiles/trips exist. | **Stream B** |

## 3. Build Time, Peak Memory & Disk (Measured, WSL2, 16 threads)

Full cold map build (`d1559772`) + full MVÖ Austria timetable/shapes/search/tiles (`76b9821a`), all completed under `MemoryMax=12G` (`Swaps: 0`, peak RSS **`11,758 MiB` / `11.48 GiB`**):

| Step | Wall time | Heap peak (MB) | Output file(s) | Disk (MiB) | Class |
|---|---:|---:|---|---:|---|
| `timetable` (11 feeds, MVÖ AT) | `23.2 s` | 2,725 | `timetable.bin` | 612 | serving |
| `ttindex` | `0.7 s` | 182 | `ttindex.bin` | 130 | serving |
| `osm` (16 PBFs, 30.5M nodes) | `377.1 s` | 11,488 *(9,866 RSS)* | `walkgraph.bin`, `osm-extract.bin`, `walkattr.bin` | 3,474 + 653 + 109 | serving |
| `doors` (`buildings` 154s + 21.8M reg) | `408.1 s` | 8,125 *(10,853 RSS)* | `doors.bin` | 4,018 | serving |
| `elevation` (CH `terrain.bin`; DE/AT flat) | `39.1 s` | 3,645 | `slopes.bin` | 627 | serving |
| `walkindex` | `17.0 s` | 6,006 *(11,761 RSS)* | `walkindex.bin` | 4,159 | serving |
| `links` (cold / reused cache) | `73.3 s` / `17.5 s` | 2,652 / 2,114 | `links.bin`, `walkislands.bin` (+ `links-cache.bin`) | 198 + 5 (+ 189) | serving (+ build-only) |
| `raptorindex` (`raptorindex-v10`) | `13.2 s` | 4,324 | `raptorindex.bin` | 2,091 | serving |
| `shapes-net` (16 PBFs) | `787.8 s` | 7,217 | `shapes-net.bin` | 2,360 | **build-only** |
| `shapes` (cold 348k / incr 369k) | `2,400.6 s` / `213.1 s` | 6,546 / 3,385 | `shapes.bin` | 353 | serving |
| `search-places` (`76b9821a` batched) | `270.4 s` | 8,346 *(12,040 RSS)* | `search-places.bin` | 1,787 | serving |
| `search` | `0.7 s` | 203 | `search.bin` | 56 | serving |
| `tiles` (14,206 z12 tiles) | `9.7 s` | 151 | `platforms.tiles` | 92 | serving |
| **Total cold build / incr MVÖ** | **`~73.7 min`** / **`9m 10s`** | **Peak RSS `11.48 GiB`** | **Serving deploy set / Total `built/`** | **`18,356` (`17.93 GiB`) / `20,905` (`20.42 GiB`)** | |
