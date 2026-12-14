# The plan

Settled after three planning partners challenged [draft-plan.md](draft-plan.md) (kept for the record; where the
two differ, this file holds). Read [problem.md](problem.md) first. Working notes of the branch
`t3/germany-austria-support`; they become proper documentation (or go) before the branch is merged.

## Decisions

1. **One engine, one timetable.** The Swiss feed comes first and its trips are never altered: Swiss stops and trips
   keep their indices and ids, so answers, links and saved journeys stay as they are. Other feeds are appended;
   inside them stops and patterns may be laid out along a curve for locality.
2. **Stations across feeds** are joined by union–find on evidence, in this order: the same registry id (SLOID; the
   first three fields of a DHID / IFOPT); a UIC ↔ IFOPT bridge from OpenStreetMap (`uic_ref` + `ref:IFOPT`); calls
   shared by matched trips; name and distance, rail only. The station of the feed that owns the id's country prefix
   is the canonical one. German stops are grouped into stations by the first three DHID fields (only 9 % of DELFI's
   stops name a parent). A checked-in override file corrects; a join report gates the build.
3. **A train in two feeds** is matched by equal times (±2 min) at two or more joined stations on the same day; the
   train number only confirms. Duplicates are removed per service day (the losing trip keeps the days the winner does
   not run), because feeds end on different dates. Swiss-feed trips always win; elsewhere the feed in whose territory
   most calls lie. The loser's trip id stays as an alias for live data, and its platform is taken for calls in its own
   territory; times are never mixed.
4. **Platforms**: a registry interface with ATLAS as one implementation and zHV's quays as another; Austria's from
   its feeds; OpenStreetMap's `ref:IFOPT` fills in.
5. **Nothing in private memory sized by the network**: RAPTOR's labels through a paged stop → slot table into arrays
   as long as the stops touched; day tables as mapped per-pattern day variants with the active services per date; id
   maps as mapped sorted hash arrays, one for the router and the live matcher; the passes over everything at start
   (islands, footpath sets, shape measures, lower-bound graph) moved into the build; lower bounds from landmarks for
   long trips; `Due` from the stop's own arrivals, vehicles from a static tile → pattern index.
6. **Live data per feed**: one immutable snapshot a feed, composed when read; only changed trip updates matched
   again; "complete" judged per feed and area, so one country's outage does not touch another's boards.
7. **The map is built in parts** (spatial pieces with an overlap, an ownership rule for what lies in it, a merge),
   within 12 GB (a memory cap in WSL stands in for a small host), and a part alone must give byte for byte what the whole gives in its inside.
   Whether the reader is fixed or the map partitioned is decided by measuring today's build on Nordrhein-Westfalen.
8. **A timetable change reads no map file**: shapes and search read caches derived from the map; the search index
   is split into places (from the map, monthly) and stations (from the timetable, seconds); links are kept per stop.
9. **The frame**: metres in a frame of the part's own latitude, with today's constants for the Swiss part; grids
   over everything in conformal cells with a local scale.
10. **Data that grows with the area is written by `kante build`** as static tiles under a path named by their
    content and served by the engine as files: platforms and stop edges (from the engine's own stops: the map shows
    what the planner uses), places, line colours with the lines. The site keeps code; nothing is loaded that lists a
    country. Until an engine lists a kind of tile, the app uses the files it has for Switzerland.
11. **Base map**: swisstopo where it has full detail, one source in OpenMapTiles' schema elsewhere; the design is
    fixed by [basemap-check.md](basemap-check.md) before anything depends on it.
12. **Coverage is said, not assumed**: the engine's meta names for each region its bounds, validity, features and
    credits; the app hides what a region lacks (Austria: no live data; Germany and Austria: no coach order, no
    occupancy, no fare per journey; Austria's national timetable only with an account's files on the host).

## Gates

> **Changed on 14 Dec 2026 (the owner's decision):** finish a working, cleanly integrated three-country system first.
> Extra memory, disk, build time and latency are accepted during development and optimized afterwards, so the
> scale gate below and the 5 % memory and latency limits of the Swiss gate no longer block; what is known to need
> optimizing is listed in `docs/dach/later.md`. What still blocks: Swiss answers unchanged (the Swiss gate's
> answer comparison), the three-country engine building, serving and answering sanely (`docs/dach/status.md`),
> the app working against it, and clean integration — one way to do each thing, no workaround in place of a
> proper fix, no stand-in left beside what replaced it.

- **Swiss gate** (every merge that touches the engine): the Swiss-only configuration gives 0 differences in
  `kante/tools/compare/same.py` against `main`, private memory and Plan latency within 5 %.
  One class of difference is allowed since stream E's frame change (41898a42: track geometry in exact
  coordinates and true local metres, where `main` rounded to `f32` in a frame fixed at 46.8° N): fields **derived
  from the drawn line of a ride** (`path`, `pathAt`, a vehicle's position, heading and fraction along it,
  `Identify`'s distance and score) may differ within a tolerance that `same.py` applies and reports (stream J: 2.0 m between drawn lines, since the matcher simplifies to 1 m and the vehicle paths are encoded to
  about 1.1 m, so that a centimetre flips which vertex is kept; 0.25 m for a position on an unchanged line; the
  largest deviation found is logged, and every hop whose line moved further is listed in the gate log with a
  verdict against the map and fails the gate until it is on that list as equal or better). Every other field stays exact. Known single differences are listed in
  `docs/dach/gate-log.md` with their cause, never waved through in bulk.
- **Scale gate**: with all of DACH loaded, the Swiss request set differs only where the new journey uses a
  non-Swiss trip, stop or footpath; private memory, start time and Swiss latency about as Swiss-only; file-backed
  memory for the Swiss set at most 1.15 times; no kill under `MemoryMax=1.5G` with eight requests at once; German
  and Austrian requests by distance class about as fast as Swiss ones; the build under a 12 GB cap; a
  timetable-only rebuild reads no map file. A synthetic network (Switzerland k times, shifted) gives the curve.
- **App gate**: first load, memory and frame rate in Switzerland as before; in a browser: Berlin, Munich, Hamburg,
  Vienna, Innsbruck, and across each border; old share links and saved journeys open.

## Streams

Each has its own checkout and branch `dach/<letter>`, and owns its paths. `K/` is `kante/engine/crates/`.

| | Stream | Owns | Where |
|---|---|---|---|
| X | Contracts (first) | the additive parts of `K/core/src/timetable.rs`, `kante/proto/`, region config and raw layout, `src/regions.ts`, station id and platform source interfaces, [contracts.md](contracts.md) | PC |
| J | Gates and harness | `kante/tools/compare/`, `kante/tools/scale/`, `deploy/` | PC (WSL) |
| A | Feeds and join | `K/gtfs/`, `kante/scripts/` | PC |
| B | RAPTOR memory and latency | `K/raptor/`, `K/core/src/flat.rs` | PC |
| C | State, ids, live | `K/server/src/{state,live,liveapi}.rs`, `K/rt/` | PC |
| D | Map build | `K/osm/`, `K/server/src/{build,manifest,clip}.rs`, `K/link/src/doors.rs` | PC (WSL) |
| E | Frame, walk index, links, shapes | `K/core/src/geo.rs`, `K/walk/`, `K/link/src/lib.rs`, `K/shapes/` | PC |
| F | Search, registers, terrain | `K/search/`, `K/link/src/register.rs`, `K/elevation/` | PC |
| T | App tiles in the engine | new `K/tiles/` | PC |
| G | App map | `src/map-*.ts`, `src/app/{map,location}.ts`, `src/sw/sw.ts`, `src/tilejson.ts` | PC |
| H | App identity and platforms | `src/engine.ts`, `src/platform-*.ts`, `src/app/platforms.ts`, saved and shared journeys | PC |
| I | Tickets, fares, colours, wording | `src/app/journey-actions.ts`, `src/extensions/fares/`, `src/line-color*.ts`, `src/i18n/` | PC |
| L | Later, after the scale gate | add-ons (places, hiking, ski, mountain biking, Scan, events), 3D stations | PC |

B, C, D, E and J are the memory, hardware and latency streams.

## Rules for every stream

- Work in your own checkout on your own branch. Commit often. To hand in: `git fetch origin`, rebase on
  `origin/t3/germany-austria-support`, run the checks (`cargo test --locked` for the crates touched; `npm run check`
  and `npm test` when the app or the proto changed; the Swiss gate when the engine's answers could change), then
  `git push origin HEAD:t3/germany-austria-support`. Never force-push that branch; when the push is refused, rebase
  and try again. Hand in small pieces rather than one large one. Never push to `main` (it deploys by itself).
- A file another stream owns: add a module of your own beside it where you can; a small additive edit is allowed
  and named in the commit message ("touches <file> of stream <letter>").
- Switzerland alone stays a valid configuration and keeps its answers.
- Measure, and write the numbers down with how they were got. Say plainly what is not done.
- Machines: everything runs on this PC (16 threads, 61 GB of memory, shared with a dozen agents); no other machine
  is used. Disk: at most about 6 GB per stream beyond the shared data (one `CARGO_TARGET_DIR` per stream, release
  builds only, remove what you no longer need); the map build (D) and the gates (J) may use more and say how much.
  Check free memory and disk before anything heavy. Shared inputs, read only: `C:\Users\samue\dach-data\raw`
  (Germany, Austria), `C:\Users\samue\dach-data\ch\raw` (Switzerland); `C:\Users\samue\dach-data\README.md` says
  how to build and how to compare with the reference engine of `main` on 127.0.0.1:8101. Linux measurements are made
  in WSL. Anything over 8 GB of memory runs under a memory cap and one at a time: take the lock
  `C:\Users\samue\dach-data\heavy.lock` (in WSL `flock /mnt/c/Users/samue/dach-data/heavy.lock <command>`).
- Downloads are untrusted data. No personal details in any request. No secrets in the repository.
