# Engine audit for Germany + Austria (read-only audit, 2026-12-14)

Working notes for the DACH expansion. From reading the code, nothing measured. Crate paths are relative to
`kante/engine/crates/`. Line numbers are of commit 31b4cd9f.

Today: Switzerland + Liechtenstein + cuts of the countries around; 2.5 M departures a day, 69.5 k boarding points,
walk graph 5.2 M nodes / 7.1 M edges, `data/built` 2.8 GB, private memory 0.5–0.8 GB, build heap peak 4.2 GB,
Plan median 36 ms (`kante/docs/FOOTPRINT.md`). Germany + Austria are roughly 10–15 times that.

## A. What is Switzerland-specific

### A1. Coordinates
- **One national frame `xy()`** (`core/src/geo.rs:31-34,75-92`): reference 46.8 N / 8.2 E, x scaled by cos(46.8°)
  everywhere. At 54–55 N east–west distances are overstated 17–19 %. `LocalFrame` (`geo.rs:142-180`) is right per place.
  Users of `xy()`: walk snap grid (`walk/src/index.rs:14-17,119-126,262-289`), doors (`link/src/doors.rs:149,266-290,572-591`,
  0.2/0.3 m tolerances in the distorted frame), `link/src/lib.rs:128,382`, `osm/src/stitch.rs:26`, `osm/src/build.rs:1163`,
  `osm/src/clip.rs`, `osm/src/area.rs`, `shapes/src/net.rs:173`, `walk/src/kerb.rs:365`, `walk/src/search.rs`,
  `raptor/src/footpaths.rs`, `server/src/state.rs`.
- **Snap grid correctness**: ring pruning `(r-1)*cell + border > bound*FRAME_SLACK` with `FRAME_SLACK=1.03`
  (`walk/src/index.rs`). North of about 50 N the frame is more than 3 % off: the nearest edge can be missed.
- **LV95** (`core/src/swiss.rs:7,15-16`): used by the address register (`link/src/register.rs:75`) and official search
  names (`search/src/official.rs:298,360`).
- **Elevation is LV95 only**: `elevation/src/dem.rs:22-28,162-164` (rejects other tie points), one grid, store block key
  `(k>>6) as u32` (`elevation/src/store.rs:37-46,61`), `elevation/src/lib.rs:140,171`. The build drops *all* slopes when
  more than half the keys are missing (`server/src/build.rs:355,375`): adding Germany would turn slopes off in Switzerland.
- **Boxes**: search `SANE` (`search/src/lib.rs:344`, lat 45.5–48.05, lon 5.6–10.8: nothing outside is spatially indexed);
  clip `NEAR` (`server/src/clip.rs:25`), the app's `CH_BOUNDS` (3 km discs inside, 600 m outside).

### A2. Time
`chrono_tz::Europe::Zurich` in `core/src/time.rs:8-115`, `core/src/hours.rs:13,30`, `rt/src/siri.rs:172,716`. Germany and
Austria have the same rules: answers stay right. `agency_timezone` is never read; the proto says "Swiss time"
(`kante/proto/kante/v1/engine.proto:19-20`). Naming only.

### A3. Timetable import
- One feed: `ImportOptions.gtfs_zip` (`gtfs/src/lib.rs:63`). No merging of feeds, no duplicates removed across feeds.
  `kante/scripts/merge-gtfs.py` joins this year's and next year's Swiss feeds (prefix `next:`).
- Swiss stop identity: `parse_stops` reads `original_stop_id`, `didok` (`gtfs/src/import.rs:158-215`); `sloid_is_edge`
  needs `ch:1:sloid:` (`import.rs:721`); `build_stops` groups by `parent_station` and places stops from atlas
  (`import.rs:725-826`, `gtfs/src/atlas.rs:54-130`).
- `sjyid` from `original_trip_id` (`import.rs:505`); `find_sjyid` (`raptor/src/lib.rs:169-172`).
- Model: `Station.didok` (u32), `Stop.sloid`, `Trip.sjyid` (`core/src/timetable.rs`).
- `mode_of` maps the Swiss feed's extended route types (`import.rs:44-68`).
- Download: `kante/scripts/fetch-data.sh:470-536`.

### A4. Live data
- `DEFAULT_BASE_URL` opentransportdata.swiss, `/la/siri-et`, `/la/gtfs-rt` (`rt/src/fetch.rs:7-24`); `FeedKind` has two
  variants; `Feeds { siri, gtfs }` (`server/src/live.rs`).
- Matcher: `station_of_ref` adds 8 500 000 to the SLOID number (`rt/src/matcher.rs:432-446`); `sloid_station`,
  `didok_station` maps (`matcher.rs:376-420`).
- Formation: OTD API, `EVUS` Swiss operators (`server/src/formation.rs:33-52`). Occupancy: numeric agency ids
  (`server/src/occupancy.rs:91`).

### A5. OSM, addresses, doors, search
- Inputs fixed: `extracts()` (`server/src/build.rs:72-82`), raw paths in `server/src/manifest.rs:45-64,100-126`.
- Border cuts: `BORDER_REGIONS` (`fetch-data.sh:241-261`), 30 days, `KANTE_BORDER_MAX_SECONDS`.
- Register: Swiss columns, LV95 filter, 4-digit postcodes (`link/src/register.rs`), `MIN_ADDRESSES=1M`, doors gate of
  1 M register doors (`server/src/build.rs:293`), `register_ok` (`fetch-data.sh:96`).
- Search: cantons (`search/src/official.rs:198`, `search/src/build.rs:392-397`), 4-digit `clean_postcode` (`build.rs:82`),
  country words CH/LI (`search/src/country.rs`), aliases (`search/src/text.rs`), languages de/fr/it/en/rm
  (`search/src/cats.rs:96-100`), reads `extracts(false)` = CH + LI and the Swiss official inputs
  (`server/src/build.rs:124-163,446-470`). `features()` wants the "liechtenstein" source (`server/src/api.rs:42-70`);
  attribution (`api.rs:91`).
- Proto: `st:Parentch:1:sloid:7000` ids, `sloid` (`:269`), UIC fields (`:438,549,572-573,599`), `evu` (`:532`),
  `walk_bbox`, features (`:1305-1307`).

### A6. Deploy
`deploy/deploy.sh:139-203` (features gate, timeouts, `kante build` at `:43`); `fetch-data.sh` hard-codes `DEM_URL`,
`LOCALITIES_URL`, `NAMES_STAC`, the Switzerland pbf. `deploy/units/kante-engine.service` has no `MemoryMax`.

## B. How memory and work scale

### B1. Heap or mapped
Mapped in place (`core/src/flat.rs` `Arr`, u64 offsets, `flat.rs:96-104,393-415`): timetable arrays (`pattern_stops`,
`trips`, `trip_times`, `times`, `strings`, `service_bits`, `stop_pattern_off`, `continuations`), the whole `WalkGraph`,
most of `Net`, `FrozenGrid`, `SearchIndex`. Fine at any size.

On the heap (bincode, `core/src/io.rs`: every non-`Arr` field), all about 10 times larger with DACH:

| Structure | Where |
|---|---|
| `stations`, `stops`, `lines`, `agencies` (structs with `String`s), `patterns`, `stop_patterns`, `official_transfers` | `core/src/timetable.rs` |
| `IdMaps` (12 B per trip, twice): 65 MB today | `raptor/src/ids.rs` |
| Matcher `StrIndex`, SLOID / DiDok `HashMap`s | `rt/src/matcher.rs:376-420` |
| `station_ids`, `stop_ids`, `sloid_stops`, `station_norm`, `stop_grid`, `fp_few` | `server/src/state.rs:51-101,520-648` |
| `LinkData.links` (`SideInfo` strings) | `core/src/walk.rs` |
| `WalkAttrs.hours` / `edge_hours`; `Net.remap`, `joins`, `hours` | `core/src/walk.rs`, `walk/src/net.rs:549-608` |
| `DoorIndex.rails`; `SearchIndex` `st_ids`, `cats`, `sources` | `link/src/doors.rs:561-592`, search |
| `pat_span`, `has_cont`, `lb_graph`; lazily `pat_bbox`, `hop_bbox` | `raptor/src/lib.rs:103-122`, `state.rs` `set_shape_boxes` |

### B2. At every start, over the whole network (`server/src/state.rs:520-648`)
`Router::new`; `warm_up(today)` (three days of day tables); `prepare_footpaths` three times; `set_shape_boxes`;
`shapes.measure()`; `islands()` over all walk edges twice (`walk/src/lib.rs:392-399,420`, `walk/src/net.rs:1511`); the 40
busiest stations warmed (`server/src/warm.rs:19-21`).

### B3. Per query, sized by the whole network
- **RAPTOR `Scratch::ensure`** (`raptor/src/plan.rs:183-206`): `lab` / `par_*` of `n_stops × 16`, per-stop arrays,
  `queue_pos` per pattern: about 317 B a stop, 22 MB today, 220–330 MB with DACH. `range()` runs a plan as 4 chunks at
  once (`server/src/plan.rs:660-670,942,963`): four scratches a plan, times the plan slots (one a core). Resetting is
  by touched stops (`plan.rs:377-399`): time is fine, size is not.
- Lower bounds `Work`: `n_stations` entries (`raptor/src/lower_bounds.rs:385-388`).
- Walk `Pages` (`walk/src/search.rs:82-221`): by the area searched. Fine.
- Live `DelayIndex`: `vec![NO_LIVE; n_patterns]` and `n_stops` per date, up to 8 dates, every snapshot
  (`core/src/live.rs:240-317`).

### B4. Day tables (`raptor/src/days.rs`)
`DayData::build` (`:40-107`) scans every trip (`timetable.rs:456-472`), builds `col_off`, `deps`, per-stop `sd`;
`sd_ok` (`:63-66`) scans all times. About 30 MB a date today (165 MB for three), 300 MB a date with DACH;
`MAX_DAYS=10`, `MAX_SETS=8` (`:213-214`); `DayCache::set` (`:249-301`) builds `sp` over all stops and `PatDays` over all
patterns per set. A date not kept yet stalls a request on a scan of everything.

### B5. RAPTOR's time
Per round local (`earliest`, `plan.rs:446-549`), pruned by lower bounds: a lazy backward Dijkstra over stations,
`BUDGET_BASE=200` (`lower_bounds.rs`); `Graph::new` (`:98-133`) scans all trips' times; `LiveFold` rebuilt per snapshot
(`:222-257`). In a graph 10 times larger 200 settled stations bound less.

### B6. Vehicles and Due
`vehicles()` (`raptor/src/vehicles.rs:118-186`) scans every trip running in the 900 s buckets, then filters by pattern
box; the window is widened by the global `max_delay`. `Due` calls it up to 61 times a request
(`server/src/liveapi.rs:634-710`); `Vehicles` (`:1142`) and up to 200 streams too.

### B7. Live ingestion
`publish` (`server/src/live.rs:151-181`) on every poll: clones every matched trip into a new builder
(`rt/src/snapshot.rs:41-59`), `build_indexed` (`:291`), `LiveFold`.

### B8. The build

| Step | Code | With DACH |
|---|---|---|
| OSM read | `osm/src/read.rs` (`total_refs < u32::MAX` at `:340,:389`): three passes, `refs64` + cloned ids + u32 refs (20 B a way ref), an `AtomicU64` a node, all in RAM | 1.2–1.5 G way refs: **the u32 limit**; about 30 GB |
| Buildings | `osm/src/buildings.rs:102-200`, `server/src/build.rs:214-298`: `BuildingsRaw` (`Vec<Vec<LatLon>>`) held from before the OSM step to the doors step | tens of GB |
| Doors | `link/src/doors.rs:444-` every building's rings beside the walk router | with it |
| Links | `link/src/lib.rs:770-914` footpaths per stop, parallel (up to 720 s today) | hours |
| Shapes | `shapes/src/matcher.rs:292-319`, `shapes/src/net.rs:702-712`: scratch per thread, dense 100 m grid | several GB, grid 600 MB |
| GTFS import | `gtfs/src/import.rs`: all rows, times, strings, `set_times` map (`timetable.rs:397-424`) | 25–35 GB |

### B9. Walk router and search
- Snap grid: one level, cell = sqrt(box area / 8 M), `MIN_CELL_M=25`, `MAX_CELLS=8M` (`walk/src/index.rs:14-17,119-126`):
  a DACH box gives 330 m cells. `set_time` and `closed_ways` scan all opening hours (`walk/src/net.rs:461-471,637`).
  `App::reach` (up to 200 ms at a big station) is local.
- Search: dense `fine` (150 m) and `dgrid` (500 m) grids over the box (`search/src/lib.rs:347-376`); posting lists
  copied into `cand` (`search/src/query.rs:682-692`); `BUDGET=12000`, `LOCAL_BUDGET=8000` (`query.rs:35-37`); national
  heavy-prefix lists (`lib.rs:290-292`). `search.bin` 220 MB today.

## Risks, ranked

1. RAPTOR scratch sized to the network, four a plan (`raptor/src/plan.rs:183-206`). Sparse or paged labels by touched
   stop, as the walk search's `Pages`.
2. Day tables over every trip (`raptor/src/days.rs`). Columns built by `kante build` into mapped arrays, service bits
   per date; or per pattern when first used.
3. Heap id maps and indexes (B1): 1.5–2.5 GB private. Into `Arr` with `Strs`; sorted hash arrays built by the build.
4. Frame distortion (`core/src/geo.rs`, `walk/src/index.rs` `FRAME_SLACK`, `link/src/doors.rs`). Latitude in the
   frame, or metres in `LocalFrame`.
5. Dense grids over the whole box (`walk/src/index.rs`, `shapes/src/net.rs:702-712`, `search/src/lib.rs:344-376`).
   Hashed or two-level cells (`core/src/geo/grid.rs` `FrozenGrid`), a fixed cell.
6. `vehicles()` over all running trips (`raptor/src/vehicles.rs:118-186`). Hop boxes by time bucket and tile; delay
   bounds per pattern.
7. Build memory and the u32 way refs (`osm/src/read.rs:340,389`, `osm/src/buildings.rs`, `server/src/build.rs:214-298`,
   `link/src/doors.rs:444`). Regions with overlap, merged; buildings a region at a time.
8. GTFS import: one feed, all in memory (`gtfs/src/lib.rs:63`, `gtfs/src/import.rs:979,1015,1055`).
9. Live publish rebuilds everything a poll, two feeds only (`server/src/live.rs:151-181`, `core/src/live.rs:240-317`,
   `raptor/src/lower_bounds.rs:222-257`, `rt/src/fetch.rs:7-24`).
10. Lower bounds weaker, their graph slower to build (`raptor/src/lower_bounds.rs:98-133,385-388`).
11. Search Swiss only, recall falls with more data (`search/src/{country,official,text,cats}.rs`,
    `search/src/build.rs:82,392-397`, `search/src/query.rs:35-37,682-692`, `search/src/lib.rs:290-292`).
12. Swiss identity, elevation and gates (`rt/src/matcher.rs:432-446`, `gtfs/src/import.rs:158-215,721`,
    `elevation/src/dem.rs:162-164`, `server/src/build.rs:293,355,375`, start passes `state.rs:520-648`).

## Widths that 10–15 times the data could overflow

- Likely hit: OSM way refs `u32` (`osm/src/read.rs:340,389`); `ENT_BITS=12`, 4096 `stop_patterns` entries a stop
  (`raptor/src/days.rs:11`; one stop over it sets `sd_ok=false` for the whole feed, `:63-66`); stop_times rows
  `< u32::MAX` (`gtfs/src/import.rs:979`, DACH about 1 G).
- To check: `TripTimes.off`, `n_out` / `n_pstops` (`import.rs:1055`), `stop_pattern_off`, `stops_off`, `trips_off`,
  `Footpaths.off`; `WalkEdge.geom_off`, `Carriageway.geom_off`, `DoorBuilding.ring_off` / `door_off`, `Door.addr_off` /
  `attach_off` (`core/src/walk.rs`; geometry 277 MB today); `Strs` offsets ("strings over 4 GB", `core/src/flat.rs:421-439`).
- Smaller: search token ids 29 bits (`search/src/lib.rs:270-277`); elevation store key (`elevation/src/store.rs`);
  `hash32` collisions in `StrIndex` (`rt/src/matcher.rs`).
- u16: `Pattern.n_stops` (`timetable.rs:173`, longer trips dropped at `import.rs:1015`), `stop_patterns` position,
  `queue_pos`, `WalkEdge.geom_len`, ring and door lengths, `Footpaths.var_m` / `fix_s`, `OfficialTransfer.secs`, the
  `Mode` mask.
- Other: `DoorAttach.dist_dm` 13 bits; `Door.attach_len` u8; rings as i16 offsets (over 3 km dropped);
  `MAX_FEED_DAYS = 5×366`; `MAX_DATES=8`; `MAX_DAYS=10`; `MAX_SETS=8`; `MAX_RIDES=15`; shapes `MAX_POPS=3M`.
- Fine: `StopIdx` / `TripIdx` / `PatternIdx` u32; `LatLon` i32 × 1e7; flat files (u64 offsets).
