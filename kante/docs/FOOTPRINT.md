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
- **Cold and warm.** On Linux (WSL2, Ubuntu, 16 cores, NVMe): the OS file cache dropped
  (`echo 3 > /proc/sys/vm/drop_caches`), the engine started, the request set asked once (cold) and again (warm).
- **Disk.** File sizes of `data/built`, `data/raw` and what the host keeps (`deploy/deploy.sh`: two releases, each
  with its own `data/built`; `raw/` shared).

## Before and after

Main at 4499da87 against this branch, same data, same machine (Linux numbers unless said).

| | main | now | |
|---|---|---|---|
| Private memory, started and warmed up | 3,961 MB | 748 MB | 19 % |
| Private memory, after the request set | 4,661 MB | 1,393 MB | 30 % |
| Private memory, idle (75 s after the last request) | 4,661 MB | 489 MB | 10.5 % |
| Pages of the caches mapped and resident, after the request set | 9 MB | 2,374 MB | (the system can drop them) |
| All resident memory, idle | 4,670 MB | 2,863 MB | 61 % |
| Start (to listening / to warmed up) | 6.3 s / 10.7 s | 3.4 s / 8.9 s | |
| Build: heap peak (doors step) | 5.3 GB | 4.2 GB | |
| `data/built` | 2.41 GB | 3.13 GB | 130 % |
| Terrain model on disk | 10.11 GB | 0.42 GB | 4 % |
| Host disk, steady (raw, terrain, two releases, occupancy) | about 16.6 GB | about 8.4 GB | 51 % |

Answers: 0 of 2,170 differ from main (`same.py`, both engines with slopes); the search evaluations (`main`, `li`,
`kinds`, `reverse`) lose no case from the top 3; `cargo test --workspace`, `deploy/test_deploy.sh` (clean Linux
clone), `npm test` and `npm run check` pass.

Speed, median / 95th percentile in ms (Linux):

| | main warm | now warm | now cold (first pass after a start with the file cache dropped) |
|---|---|---|---|
| Plan | 35.4 / 163.1 | 37.5 / 167.7 | 41.6 / 172.9 |
| PlanWalk | 0.7 / 2.2 | 0.7 / 2.2 | 1.9 / 4.8 |
| Search | 0.3 / 0.9 | 0.3 / 0.9 | 0.5 / 3.2 |
| Reach | 0.6 / 2.3 | 0.6 / 2.5 | 0.9 / 3.6 |
| Departures, Due, GetTrip, Vehicles, Identify, Match, Reverse | — | the same within 0.1 | the same within 0.1, Reverse 0.5 / 1.8 |

Warm, plans take some 2 ms (6 %) longer; everything else is the same. Cold, the first requests after a start read
the parts of the caches they need from disk (main read all of them before it listened, which is why it started
slower); on an SSD that is a few milliseconds per request, for the first few hundred requests.

## What was changed

1. **Caches read in place** (`kante_core::flat`, `kante_core::io`). A cache file is its arrays, each aligned to 64
   bytes, and a small header; loading maps the file and points the arrays at it instead of copying them onto the
   heap. The walk graph, timetable, search index, shapes, doors, slopes and links now take next to no private memory:
   their pages are file-backed, read when first used, and shared with the system's file cache.
2. **The walk router's index and the doors' index built once, by `kante build`** (`walkindex.bin`, and the door
   index inside `doors.bin`), instead of at every start (670 MB and 116 MB of heap before).
3. **Searches' working memory in pools that let go** (`kante_core::pool`). Walk searches, timetable searches and
   their distance bounds kept 20–60 MB each per thread for good, on every thread that ever searched (after the
   warm-up 15 threads held 510 MB, after plans 16 more held 356 MB). Pools hold as many as ran at once, and what
   nobody used for 60 s goes back to the system (with `malloc_trim` on Linux).
4. **The terrain model's heights the walks read, kept** (`kante_elevation::store`, `raw/dem/terrain.bin`). The slopes
   read 86 million of the model's 2.4 billion pixels (11,792 of its 36,120 tiles); those are kept exactly (420 MB),
   and the model is not downloaded (10 GB) but named by its URL (`raw/dem/URL`): a new map reads the tiles it needs
   beside them there, in range requests (a few, some 250 kB each). Slopes made from the store are byte for byte
   those made from the model.

## What did not shrink, and why

- **Private memory while answering** is 1.4 GB at most in the request set: the working memory of the searches
  running at once (a plan splits its departures over 16 threads, each with a 22 MB timetable search; walk searches
  up to 64 MB each). It goes when idle. Smaller would mean fewer searches at once (slower plans) or a different
  label layout in the timetable search.
- **Private memory at rest** (489 MB): what the router computes per service day (the day's departures by pattern
  and stop for the three days around a query: some 100 MB, more for other dates, at most ten days), the trip id
  maps (65 MB), footpath sets, id maps and live data.
- **Resident file pages** (2.4 GB after the request set): the parts of the caches the requests touched. The system
  drops them when it needs the room, at the price of reading them again (the cold numbers above). How much of them a
  host needs to stay fast is in "Under a memory limit" below.
- **`data/built` grew** (2.41 → 3.13 GB): the walk index (647 MB) and the door index (107 MB) are now on disk instead
  of in RAM, a trade of disk for memory. The rest is the data itself, in the same encodings as before; compressing
  it would lose reading it in place.
- **Raw inputs** (1.39 GB: the map of Switzerland 552 MB and of the countries around 352 MB, the timetable 292 MB,
  the address register 143 MB) are compressed already and needed by every build (twice a week).
- **Two releases** each have their own `data/built` (the one before is kept for going back), and a third while one
  is built; the map changes with every timetable release, so the files differ between releases.

## Under a memory limit

The engine as a systemd service with `MemoryMax` (no swap), the request set asked twice (Linux):

| | no limit | 2.0 GB |
|---|---|---|
| Plan, median / 95th percentile (warm pass) | 37.5 / 167.7 ms | 67.1 / 193.2 ms |
| PlanWalk | 0.7 / 2.2 ms | 9.7 / 18.3 ms |
| Due | 0.5 / 1.5 ms | 3.8 / 33.8 ms |
| Search | 0.3 / 0.9 ms | 0.5 / 4.7 ms |

At 2 GB it answers everything (no process killed), but the pages of the caches it needs are read from disk again and
again: the working memory of the plans (up to 1.4 GB) leaves too little room for them. At full speed under this load
it holds about 3.8 GB (1.4 GB private at most, 2.4 GB of cache pages), against main's 4.7 GB private; at rest it
needs 0.5 GB private, and the cache pages only as far as requests come.

## Against the 10 % target

- Memory at rest: 10.5 % of main's (private, idle).
- Memory under load: 30 % private; about 80 % counting the cache pages a fast engine keeps resident. Lower would
  need less working memory per plan (fewer threads per plan, or a smaller label layout) and smaller caches (below).
- Disk: about half (8.4 GB of 16.6 GB, not counting the build's `target/`), and 3.1 GB more while a release is
  built. The raw inputs (1.4 GB) and one set of caches (3.1 GB) are the floor without giving up building on the
  host or going back to the release before; the second set could be compressed while it is not running.
