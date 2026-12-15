# Footprint: memory and disk

What the engine takes for Switzerland (with Liechtenstein and the parts of the countries around), how that was
measured, and what was changed to bring it down without changing any answer. Data of December 2026 (timetable,
map and building register of the same day for both engines), measured on Thursday 10 December 2026.

## How it is measured

- **Memory.** `KANTE_MEM=1 kante serve` (or `kante build`) loads the caches one after the other and logs, per
  step, what the heap grew by (`kante_core::mem::CountingAlloc` counts every allocation), and the operating system's
  numbers: *private* (Linux `RssAnon`: memory only this process has, which must stay in RAM or go to swap) and
  *file-backed* (Linux `RssFile`: pages of the caches mapped into memory, which the system can drop and read again).
  While serving it logs both every 20 s, with what the searches keep as working memory (`scratch:`).
- **What a cache holds.** `KANTE_ARRAYS=1 kante serve` prints a line per array read in place (`ARRAY`, the file's
  size, the array's offset, its bytes, its element type), in the order of the struct's fields.
- **Answers and speed.** `kante/tools/compare/same.py` asks two engines the fixed request set
  `same-requests.jsonl` (2,170 requests: Search, Reverse, Plan, PlanWalk, Reach, Departures, Due, GetTrip, Vehicles,
  Identify, Match, GetMeta) and lists every answer that differs, with latency per method.
- **Cold and warm.** On Linux (WSL2, Ubuntu, 16 cores, NVMe), both engines built as the host builds them
  (`-C target-cpu=native`): the OS file cache dropped (`echo 3 > /proc/sys/vm/drop_caches`), the engine started, the
  request set asked once (cold) and again (warm).
- **Disk.** File sizes of `data/built`, `data/raw` and what the host keeps (`deploy/deploy.sh`: two releases, each
  with its own `data/built`; `raw/` shared).

## Before and after

Main at 4499da87 against this branch, same data, same machine (Linux).

| | main | now | |
|---|---|---|---|
| Private memory, started | 3,944 MB | 466 MB | 12 % |
| Private memory, after the request set (twice) | 4,616 MB | 786 MB | 17 % |
| Private memory, idle (75 s after the last request) | 4,616 MB | 513 MB | 11 % |
| Pages of the caches mapped and resident, after the request set | 8 MB | 2,077 MB | (the system can drop them) |
| All resident memory, idle | 4,624 MB | 2,590 MB | 56 % |
| Smallest memory limit it runs under (systemd `MemoryMax`, no swap) | over 3 GB (killed at start at 3 GB) | 1 GB one request at a time, 1.5 GB eight at once; 1 GB eight at once with `KANTE_PLAN_SLOTS=2` (below) | |
| Start (to listening / to warmed up) | 6.8 s / 10.6 s | 2.7 s / 7.9 s | |
| Build: heap peak (doors step) | 5.3 GB | 4.2 GB | |
| `data/built` | 2.41 GB | 2.82 GB | 117 % |
| `data/built` of the release before (packed while it does not run) | 2.41 GB | 0.85 GB | 35 % |
| Terrain model on disk | 10.11 GB | 0.42 GB | 4 % |
| Host disk, steady (raw, terrain, two releases) | about 16.6 GB | about 5.5 GB | 33 % |

Answers: 0 of 2,170 differ from main (`same.py`, both engines with slopes); the search evaluations (`main`, `li`,
`kinds`, `reverse`) lose no case from the top 3; `cargo test --workspace --locked` (434 tests), `deploy/test_deploy.sh`
(clean Linux clone), `npm test` and `npm run check` pass.

Speed, median / 95th percentile in ms (Linux, both built with `target-cpu=native`):

| | main warm | now warm | now cold (first pass after a start with the file cache dropped) |
|---|---|---|---|
| Plan | 35.0 / 170.4 | 36.0 / 161.1 | 41.4 / 164.5 |
| PlanWalk | 0.7 / 2.0 | 0.7 / 2.1 | 1.7 / 4.3 |
| Search | 0.3 / 0.9 | 0.3 / 0.9 | 0.5 / 3.2 |
| Reach | 0.6 / 2.3 | 0.6 / 2.5 | 0.9 / 3.7 |
| GetMeta | 9.3 | 7.0 | 13.2 |
| Departures, Due, GetTrip, Vehicles, Identify, Match, Reverse | — | the same within 0.1 | the same within 0.1, Reverse 0.5 / 1.7 |

Warm, plans take about 1 ms (3 %) longer at the median and less at the 95th percentile; everything else is the
same. Cold, the first requests after a start read the parts of the caches they need from disk (main read all of them
before it listened, which is why it started slower); on an SSD that is a few milliseconds per request, for the first
few hundred requests.

## What was changed

1. **Caches read in place** (`kante_core::flat`, `kante_core::io`). A cache file is its arrays, each aligned to 64
   bytes, and a small header; loading maps the file and points the arrays at it instead of copying them onto the
   heap. The walk graph, timetable, search index, shapes, doors, slopes and links now take next to no private memory:
   their pages are file-backed, read when first used, and shared with the system's file cache.
2. **The walk router's index and the doors' index built once, by `kante build`** (`walkindex.bin`, and the door
   index inside `doors.bin`), instead of at every start (670 MB and 116 MB of heap before).
3. **Searches' working memory in pools that let go** (`kante_core::pool`). Walk searches, timetable searches and
   their distance bounds kept 20–60 MB each per thread for good, on every thread that ever searched. Pools hold as
   many as ran at once, and what nobody used for 60 s goes back to the system (with `malloc_trim` on Linux).
4. **A walk search slot keeps the pages of its last search** (`kante_walk::search::Pages`). Its labels are in 32 kB
   pages, written when first used; a slot kept every page any search before had written, up to 64 MB (38 MB on
   average). Past 8 MB, the pages the last search did not write go (a page let go reads as no label, as a stale one
   does): walk scratch after the request set 422 MB → 62 MB.
5. **Trips that run the same share their stop times** (`Timetable::trip_times`). 2.7 million trips have 114,000
   different running times: each is kept once, from the trip's start, and a trip is its start and where its running
   times are. `timetable.bin` 650 MB → 345 MB.
6. **The terrain model's heights the walks read, kept** (`kante_elevation::store`, `raw/dem/terrain.bin`). The slopes
   read 86 million of the model's 2.4 billion pixels (11,792 of its 36,120 tiles); those are kept exactly (420 MB),
   and the model is not downloaded (10 GB) but named by its URL (`raw/dem/URL`): a new map reads the tiles it needs
   beside them there, in range requests (a few, some 250 kB each). Slopes made from the store are byte for byte
   those made from the model.
7. **The release before, packed** (`deploy.sh`: `pack_release`, `unpack_release`). It is only kept to go back to:
   while no engine runs from it its caches are packed with xz (3.05 GB → 0.85 GB, 34 s on 16 cores) and unpacked
   (8 s) before a deploy goes back to it. Each file is written under a temporary name and renamed, so a run cut short
   leaves every file whole; the packed file keeps the original's time, which the manifest compares.
8. **GetMeta counts the sloped edges once** (at the start, beside it). It counted them on every request, reading all
   7.1 million edges' slopes: 150 ms with those pages not in memory, and all of `slopes.bin` pulled in by one request.

## What did not shrink, and why

- **Private memory while answering** is 0.8 GB at most in the request set: the routers' trips of the service days
  around the dates asked (165 MB for three days, more for other dates, at most ten days), the trip id maps (65 MB),
  footpath sets, id maps, and the working memory of the searches running at once (a plan splits its departures over
  the cores, each with a 22 MB timetable search; walk searches 8 MB or what their last search wrote). The day tables
  are what makes a plan fast (the next departure at a stop is in one or two cache lines); smaller would be slower.
- **Resident file pages** (2.1 GB after the request set): the parts of the caches the requests touched, of a request
  set spread over the whole country. The system drops them when it needs the room, at the price of reading them
  again (the cold numbers above, and "Under a memory limit" below).
- **`data/built` grew** (2.41 → 2.82 GB): the walk index (647 MB) and the door index (107 MB) are on disk instead
  of in RAM, a trade of disk for memory, less what the timetable lost. The largest arrays left are the routing
  network's arcs (455 MB, 32 bytes each, read in the walk searches' innermost loop), the walk graph's geometry
  (277 MB) and edges (199 MB), and the buildings' outlines (160 MB); their encodings are what the searches read
  directly, and compressing them would lose reading them in place.
- **Raw inputs** (1.39 GB: the map of Switzerland 552 MB and of the countries around 352 MB, the timetable 292 MB,
  the address register 143 MB) are compressed already and needed by every build (twice a week).
- **A third set of caches while a release is built** (2.8 GB more for the build's duration), and the build's own
  `target/` folder (about 1 GB), not counted above.

## Under a memory limit

The engine as a systemd service with `MemoryMax` (no swap), the request set asked twice; the warm pass (Linux,
before the GetMeta change):

| | main, no limit | no limit | 2 GB | 1.5 GB | 1.2 GB | 1 GB |
|---|---|---|---|---|---|---|
| Plan, median / 95th percentile | 41.8 / 194.3 | 35.6 / 157.7 | 62.7 / 281.6 | 59.2 / 201.1 | 88.5 / 266.7 | 110.4 / 275.9 |
| PlanWalk | 0.8 / 2.2 | 0.7 / 2.2 | 5.2 / 11.6 | 10.0 / 19.4 | 14.6 / 25.8 | 18.2 / 30.5 |
| Due | 0.6 / 1.5 | 0.6 / 1.4 | 1.5 / 17.9 | 1.9 / 18.4 | 1.8 / 17.8 | 1.7 / 17.5 |
| Search | 0.5 / 1.8 | 0.3 / 1.0 | 0.6 / 4.3 | 0.5 / 4.2 | 0.7 / 6.1 | 0.5 / 4.7 |
| Memory the service used | 7.0 GB | 3.1 GB | 2.1 GB | 1.6 GB | 1.3 GB | 1.0 GB |

Main is killed at start under 3 GB. (The same engine differs by a few ms from run to run: main warm took 35.0 ms in the table above.) This branch answers everything down to 1 GB (no process killed) when the
requests come one at a time, at the price of reading the pages of the caches it needs from disk again and again; at
full speed under this load it holds about 3 GB (0.8 GB private at most, 2.1 GB of cache pages), against main's 7 GB.

**Many requests at once need more.** Each plan computed holds the cache pages it reads, and the server computes one
plan per core at once. The request set's Plan and PlanWalk requests asked 8 at once (`same.py --threads 8`, 16 cores):
under `MemoryMax=1000M` the engine was killed (out of memory) a few seconds in; under 1.5 GB it answered both passes
with no differences. `KANTE_PLAN_SLOTS` sets how many plans, walks and reaches are computed at once (default: one per
core; the others wait their turn): with `KANTE_PLAN_SLOTS=2` under `MemoryMax=1000M`, the same 8 at once were all
answered (696 requests, no errors; Plan median 220 ms, 95th percentile 548 ms, as they queue). So: 1 GB for one
request at a time, or with `KANTE_PLAN_SLOTS=2`; about 1.5 GB for 8 at once on every core.

**Plans through vias.** A plan's search keeps labels of 313 bytes per stop (`plan.rs`, `Scratch::ensure`); through vias
it keeps a set per via and one more, so up to four times that. The server splits a plan's departures over 4–6 windows
searched at once, each with its own labels; through vias it splits them over as many times fewer (at least one), so a
plan through vias holds no more labels at once than one without.
A search through vias does not keep its labels for the next one (only searches without vias do; kept, they stacked
beside the plain sets and only grew, up to 528 MB more under `KANTE_PLAN_SLOTS=2`). It makes its own in the room of as
many sets the plain searches keep idle, dropping those first (`Pool::shed`), and asks the allocator to hand its memory
back to the system when it ends (`pool::released`, `malloc_trim`, which may release nothing; glibc would otherwise keep
blocks of up to 32 MB in its arenas). So the label sets in memory, kept and in use, are no more than plain searches make
as long as the plans' windows do not outnumber the cores, as with `KANTE_PLAN_SLOTS=2` (2 × 4–6 windows). With a slot
per core they can: plain windows queue for the cores (16 sets at most on 16), while eight 3-via plans run one window of
four sets each, 32 sets (about 700 MB on 70,000 stops against 350 MB); eight at once through three vias need about
0.35 GB more than the 1.5 GB above (estimated from the labels, not measured).

Measured on Linux (GitHub's ubuntu runner, 4 cores; the plan path alone in `raptor-query`, not the whole server: the
2027 timetable, 66,694 stops, crow-fly footpaths; requests split as the server's range does, two at once as with
`KANTE_PLAN_SLOTS=2`, the server's trim loop; "mixed" sends one in six through vias, a third of those through three):

| Process memory (VmRSS) | plain only, before / now | mixed, before / now |
|---|---|---|
| Peak (VmHWM) | 298 / 293 MB | 665 / 436 MB |
| When the requests stop | 298 / 293 MB | 644 / 203 MB |
| A minute later (trimmed) | 216 / 200 MB | 256 / 200 MB |

`malloc_trim` does hand the via labels back: the process is at its plain level as soon as the requests stop. That the
whole server stays under 1 GB with vias is so far an estimate from these figures (the labels add no more than without
vias), not measured with the server. The price, on the same timetable (Windows, 16 threads, 1,200 requests, three runs
each): plain searches among via ones take 19.4 ms median, 74.0 ms 95th percentile, 26.7 ms mean, against 18.2, 68.8
and 24.5 ms before (they make again the sets a via search dropped, about 9 % on the mean); plain searches alone are
unchanged (22.0 / 85.5 / 29.8 against 22.3 / 88.5 / 30.8 ms); via searches take 155 ms on the mean against 138 ms
(they clear their labels anew; a kept set clears only the entries its last search touched). The test
`crates/raptor/tests/scratch_kept.rs` counts the heap for 10,005 stops (timetable, router and one plain set of 3.1 MB):
7.5 MB after a plain search, and 7.5 MB again after a 3-via, a 1-via and a plain search more (20.1 MB when via searches
kept theirs); at most 16.9 MB during the 3-via search, its four sets in the plain set's room (20.1 MB without). With
four plain sets kept from searches at once (17.0 MB; they wait for each other holding their sets, also on one core), a
3-via search holds no more (26.4 MB when it dropped one).

## Against the 10 % target

- Memory at rest: 11 % of main's (private, idle); 12 % started.
- Memory under load: 17 % private; about 40 % counting the cache pages a fast engine keeps resident (3 GB of 7 GB in
  the service's own count). Still fast down to about 1.5–2 GB; 1 GB works at three times the plan time for one request at a time, and
  for many at once only with `KANTE_PLAN_SLOTS=2` (8 at once on every core need about 1.5 GB; through three vias, by
  the labels alone, about 1.9 GB, estimated).
- Disk: a third (about 5.5 GB of 16.6 GB, not counting the build's `target/`), and 2.8 GB more while a release is
  built. The raw inputs (1.4 GB), the terrain heights (0.4 GB) and one set of caches (2.8 GB) are the floor without
  giving up building on the host, reading the caches in place, or going back to the release before.
