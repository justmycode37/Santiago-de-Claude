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
- **Drop legacy `Router::set_shape_boxes` / `HopBoxes` shim:** Once `server/src/state.rs` removes its pre-`shapes-v3` fallback branch, remove `legacy_pat_bbox` and `hop_bbox` from `kante-raptor`.
