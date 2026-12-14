# Follow-up work

## Search

- Reduce peak memory for the national places build. The 119 s run used 8.25 GB of heap and 11.59 GiB peak RSS. Places occupy 1.87 GB, stations 58 MB.
- Recheck warm Swiss latency on the combined index, especially the 63 queries without a position. The first paired run was about 8% slower at p50 and p95.
- Improve ordering for ambiguous station names and entrances. In station-only search 33 of 1,585 German queries ranked second or third. All 458 Austrian queries ranked first.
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
- More in [app-map.md](app-map.md), "What is left": the 215–240 ms frame when the outside map joins, a tap on a stop beyond the border against a real timetable, relief and rock drawing beyond the border, outside buildings as blocks, sparse low zooms.
