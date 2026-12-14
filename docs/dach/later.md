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
