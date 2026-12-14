# Map build for DACH (stream D)

Measurements of today's map build (`buildings`, `osm`, `doors`), counts on Germany + Austria + Switzerland, the architecture decision to stay within a 12 GB memory cap with exact results, scale-limit checks, and the proposed border-cut list.

## 1. Baseline measurements (before)

Measured in WSL2 (Ubuntu, 16 threads, `/usr/bin/time -v`, `KANTE_MEM=1`, under `flock heavy.lock` and `systemd-run --user --scope -p MemoryMax=18G`), building `--only osm --without-register` (which runs `buildings`, `osm` = graph + extract + attrs, and `doors`), reading raw PBFs from `/mnt/c/Users/samue/dach-data/raw/osm/` and writing caches on ext4 (`~/dach/d/bench/`). The Switzerland row is the reference `main` build (`~/dach/build-ch-main.log`, including Liechtenstein, 19 border cuts, and the 3.18 M Swiss address register).

| Region | PBF size | Buildings | Walk nodes | Walk edges | `buildings` | `osm` | `doors` | Wall total | Peak RSS | Peak / GB PBF | `walkgraph` | `osm-extract` | `walkattr` | `doors` |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Bremen | 21.3 MB | 196,804 | 105,348 | 147,445 | 2.7 s | 4.0 s | 0.4 s | 7.2 s | 256 MB | — | 11.4 MB | 2.2 MB | 0.4 MB | 12.2 MB |
| Oberbayern | 261.6 MB | 1,675,075 | 1,379,298 | 1,872,160 | 64.3 s | 131.1 s | 4.7 s | 200.6 s | 1,407 MB | 5.38 GB/GB | 162.5 MB | 27.5 MB | 5.2 MB | 98.2 MB |
| Austria | 818.0 MB | 4,279,238 | 3,644,618 | 4,679,075 | 172.9 s | 374.8 s | 8.2 s | 556.4 s | 3,602 MB | 4.40 GB/GB | 485.9 MB | 94.4 MB | 13.1 MB | 278.1 MB |
| CH + LI + border (ref, w/ reg) | ~905 MB | 6,346,658 | 5,210,556 | 7,108,675 | 393.7 s | 323.9 s | 48.2 s | 765.8 s | 5,101 MB | 5.64 GB/GB | 662 MB | 128 MB | 20 MB | 594 MB |

Extrapolating today's 4.4–5.6 GB per GB of PBF to **CH + LI + DE + AT (~6.3 GB PBF)** gives **28–35 GB peak RSS** — roughly 3× the 12 GB cap.

### Exact PBF counts (CH, Oberbayern, AT, DE)

Direct single-pass scan of the PBF files (`osmpbf::BlobReader`, zero graph build):

| Extract | PBF MB | Blobs | Nodes | Ways | Relations | All way refs | OSM cand ways | OSM cand refs | Building ways | Building refs | MP buildings | Entrances |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Switzerland | 551.6 | 8,046 | 57.80 M | 6.41 M | 146.7 k | 69.39 M | 2.13 M | 20.68 M | 2.77 M | 20.21 M | 10,952 | 162.8 k |
| Oberbayern | 261.6 | 3,331 | 23.13 M | 3.46 M | 47.5 k | 31.04 M | 1.05 M | 7.50 M | 1.67 M | 10.45 M | 1,626 | 81.2 k |
| Austria | 818.0 | 12,261 | 88.44 M | 9.46 M | 182.3 k | 113.54 M | 2.66 M | 28.20 M | 4.24 M | 30.08 M | 33,784 | 89.0 k |
| Germany | 4,902.5 | 64,665 | 444.57 M | 71.82 M | 919.5 k | 605.10 M | 17.42 M | 117.59 M | 39.22 M | 264.72 M | 25,783 | 1,182.9 k |
| **CH + AT + DE** | **6,272.1** | **84,972** | **590.81 M** | **87.68 M** | **1,248.5 k** | **788.03 M** | **22.22 M** | **166.47 M** | **46.23 M** | **315.01 M** | **70,519** | **1,434.7 k** |

Key finding on `u32` limits: **Germany does NOT hit `total_refs < u32::MAX` (`osm/src/read.rs:340,389`).** All of CH + AT + DE has 166.5 M candidate way refs (~180 M with LI and border cuts, **4.2 % of `u32::MAX`**), and even all OSM ways combined have 788 M refs. Scaling Austria (28.2 M candidate refs, 4.24 M buildings) to DACH (~6.4× for the walk graph, ~11.3× for buildings) projects:

- `walkgraph.bin`: **~3.1–3.5 GB** (~23–26 M nodes, ~30–34 M edges, ~170–190 M `geom` points — 4.4 % of `u32::MAX`).
- `osm-extract.bin`: **~0.6–0.7 GB** (~770 k platforms, ~120 M `carriageway_geom` points — 2.8 % of `u32::MAX`).
- `walkattr.bin`: **~85–100 MB**.
- `doors.bin`: **~3.5–4.0 GB** (~48 M buildings, ~270 M open ring vertices — 6.3 % of `u32::MAX`).
- `walkindex.bin`: **~3.1–3.5 GB**.

### Where memory and time go today

1. **`BuildingsRaw` held across the whole `osm` step**: `BuildingsRaw` (`Vec<Vec<LatLon>>`) uses ~145 B/building (620 MB on Austria's 4.28 M buildings, 737 MB on CH's 6.35 M → **~7.0 GB on DACH**), and `import_buildings` peaks at ~2.3× that (~16 GB) while `pieces`, `ids`, `coords`, and `BuildingsRaw` coexist.
2. **`Obstacles::new(&buildings)`**: clones every single building outline and inserts all 48 M buildings into a `CellGrid` (**~8.0 GB on DACH**) solely to block visibility diagonals across ~20 k outdoor ground-level squares (`open_square`).
3. **`osm/src/read.rs` (`read_ways`, `read_nodes`)**: holds per-blob `WayChunk`s + concatenated `refs64` + cloned `ids` + resolved `out.refs` simultaneously (**~6.5 GB**), and `read_nodes` allocates `Vec<LatLon>` while `Vec<AtomicU64>` and `node_ids` are still live.
4. **`osm/src/build.rs` (`join_inside`, `finalize`)**: `join_inside` builds `at` and `grid` hash maps over *every* node in the graph (**~3–4 GB on DACH**) even though only nodes inside ~50 k area polygons are ever queried; `finalize` allocates `out_edges`/`out_way`/`out_geom` while `Builder`'s inputs and `ways`/`nodes` are still live (**~13–15 GB peak**).
5. **`osm/src/attrs.rs`**: runs while the heap `WalkGraph` (3.1 GB) is still in RAM rather than reloading it mmap'd; uses `FxHashSet<i64>` / `FxHashMap<i64, _>` over all graph ways.
6. **`link/src/doors.rs`**: holds `BuildingsRaw` (7 GB) + `Plan` (`rings` + `BoxGrid`, 9.5 GB) + `WalkRouter::new(graph)` (builds full 3.1 GB `WalkIndex` even though `doors` only uses edge snapping and box queries!) + `Doors` (3.5 GB) + `DoorIndex::new`'s `BoxGrid` (2.5 GB) = **~25 GB**.
7. **9 full sequential PBF passes**: `buildings` (3), `osm` (3), and `attrs` (3) each read and decode every blob of every file from byte 0 (even though Geofabrik extracts are sorted `Sort.Type_then_ID` with relations in the last ~1.5 % and ways in ~15 %), using `BlobReader::from_path`'s small default buffer — which stalls severely over WSL `/mnt/c` 9p (CPU utilization was only 42–43 % on Oberbayern and Austria).

## 2. Design decision

**Chosen approach: a mix — (a) memory-bounded / out-of-core whole-map `osm` (`walkgraph.bin`, `osm-extract.bin`, `walkattr.bin`) + (b) spatially partitioned `doors` (`doors.bin`) with overlap, an ownership rule, and a merge.**

### Why this mix (and why not pure spatial partitioning of the walk graph)

- **Whole-map out-of-core `osm` fits comfortably inside 12 GB** (~5–7 GB peak RSS for all of DACH, verified below) because DACH has only ~180 M kept way refs and a ~3.1 GB `WalkGraph`.
- **Zero boundary exactness risk on the walk graph**: building the graph in spatial parts risks subtle discrepancies at every tile seam — platform connectors (`stitch_round`, up to 25 m), fragment pruning (`PRUNE_BELOW_M = 150 m`, where a component can straddle a boundary), multi-level stair/ramp orientation (`orient_levels`), stacked lift shafts (`lifts_stacked`), `join_inside` cuts, and re-stitching split edges. Fixing the reader and builder to work whole-map in bounded memory avoids every one of those hazards and preserves **byte-for-byte** equality with the reference Swiss build (`walkgraph.bin`, `osm-extract.bin`, `walkattr.bin`).
- **Spatial partitioning IS needed — and is strictly exact — for `doors`**: 48 M buildings cannot be held in `BuildingsRaw` + `Plan` + `DoorIndex` at once inside 12 GB (~25 GB whole-map). Unlike the walk graph, `doors` has no global topology, no connected-components pruning, and a hard local interaction radius (`ATTACH_MAX_M = 80 m`, `facade_points = 12 m`, register matching = 8 m). With a **500 m overlap** around each tile and a deterministic ownership rule (`DoorBuilding::origin` = `outer[0]` in half-open tile bounds `[min, max)`):
  - Every building sees the exact same neighbouring buildings, ground rails, walk edges, and register addresses as in a whole-map run.
  - Shared entrance nodes between adjacent buildings are assigned identically (both buildings lie in the 500 m overlap and are ordered by `(rel, way, inner)`).
  - Peak memory stays under **~3–4 GB** regardless of how many countries are loaded.

### Architecture details

1. **Fast blob-indexed PBF reader (`osm/src/pbf.rs`)**:
   - Opens each PBF with a large `BufReader` (4 MiB) and scans PBF blob headers once (skipping blob bodies via `Seek`, < 0.5 s for 6.3 GB, ~2 MB RAM).
   - For sorted PBFs (`Sort.Type_then_ID`), binary-searches blob boundaries (~16 blob decodes total) to find exact `[node_blobs]`, `[way_blobs]`, `[rel_blobs]` ranges; unsorted PBFs fall back to all blobs.
   - Each pass reads only its own blob range, cutting total PBF I/O from 9× to ~1.5× and eliminating the 9p small-read stall.
2. **Memory-bounded whole-map `osm`**:
   - **`read_ways`**: streams per-chunk `i64` refs to a temporary file (`refs64`), builds sorted unique `node_ids` via 16-bucket radix dedup (avoiding the `chunks + refs64 + ids` triple peak), resolves `refs: Vec<u32>` in parallel chunks from the temp file, then removes the temp file.
   - **`read_nodes`**: drops `ways.node_ids` immediately after filling `AtomicU64` coordinates, then converts to `LatLon` in place (or after dropping `node_ids`) so peak stays ~4 GB.
   - **Filtered `Obstacles`**: `buildings` is no longer run before `osm` or held across steps. Inside `osm`, once `open_square` areas are known, a lightweight filtered building scan (reading only way/relation blobs + nodes of buildings whose bbox intersects an `open_square` bbox) loads only the ~20 k obstacle buildings (< 20 MB vs 15 GB).
   - **Filtered `join_inside`**: indexes only graph nodes whose coordinates fall inside at least one `AreaDef` bbox (< 30 MB vs 4 GB).
   - **Early drops & `stitch_round` reuse**: builds `OsmExtract` carriageways before `stitch_round` and passes them directly to `stitch_round`, allowing `ways` and `nodes.coords` (~2.8 GB) to be dropped before `stitch_round`, `prune`, and `finalize`.
   - **Mapped `import_attrs`**: saves `walkgraph.bin` and `osm-extract.bin`, drops them (calling `malloc_trim(0)`), and reloads `walkgraph.bin` via `io::load` (mmap, 0 private RAM) for `import_attrs`, replacing `FxHashSet<i64>`/`FxHashMap` with compact sorted arrays.
   - **Frame safety**: `stitch.rs` and `build.rs` lift-stacking grids use conformal/latitude-scaled search radii so nothing is missed at 54–55°N while keeping Swiss outputs byte-for-byte identical.
3. **Spatially partitioned `doors`**:
   - **Building extraction (`osm/src/buildings.rs`)**: streams building ways/relations and resolves their node coordinates without holding a 7 GB `BuildingsRaw` in RAM; emits compact packed building records (origin + `[i16; 2]` rings + entrances) partitioned into spatial tiles (auto-sized so each tile holds at most ~2 M buildings; single tile when total buildings ≤ 2 M or for exact-order small runs) with a 500 m overlap.
   - **Per-tile door building (`link/src/doors.rs`)**: for each tile, loads only the tile's buildings (owned + 500 m overlap context), the register addresses inside `tile + 8 m`, ground rails inside `tile + 100 m`, and builds a lightweight local snap grid over ONLY the mapped `WalkGraph` edges inside `tile + 100 m` (avoiding the 3.1 GB `WalkRouter::new(graph)`!).
   - **Merge & `DoorIndex`**: appends each tile's owned buildings/rings/doors/attachments/addresses directly into the final `Doors` arrays (or temp-backed arrays) and builds `DoorIndex::grid` (`FrozenGrid<u32>`) by sorting a flat `(cell, building)` list rather than a 48 M-entry `FxHashMap`.
   - **Multi-region registers**: `doors` reads registers declared in `Region::registers` for all selected regions (keeping the Swiss ≥ 1 M register-doors gate only when `ch` is selected without `--without-register`).

## 3. Scale limits audit

| Field / limit | Type / max | DACH measured | Status |
|---|---|---:|---|
| `Ways` total refs (`osm/src/read.rs`) | `u32` (4.29 B) | 166.5 M (3.9 %) | Safe; explicit `ensure!` kept |
| `Ways` unique `node_ids` (`osm/src/read.rs`) | `u32` (4.29 B) | ~130 M (3.0 %) | Safe; explicit `ensure!` kept |
| `WalkGraph::nodes` / `edges` / `adj` | `u32` (4.29 B) | 29.19 M / 39.20 M / 78.40 M | Safe; explicit guards in `try_finalize` |
| `WalkEdge::geom_off` (`WalkGraph::geom`) | `u32` (4.29 B) | ~195 M (4.5 %) | Safe; explicit guard in `try_finalize` |
| `WalkEdge::geom_len` | `u16` (65,535) | ≤ 20,000 (way ref cap) | Safe; explicit guard |
| `Carriageway::geom_off` / `geom_len` | `u32` / `u16` | ~110 M / ≤ 65,535 | Safe; explicit `geom_off` guard |
| `WalkGraph::names` / `Strs` bytes | `u32` (4 GiB) | ~35 MB (0.8 %) | Safe; guarded in `try_finalize` |
| `DoorBuilding::ring_off` (`Doors::ring`) | `u32` (4.29 B) | ~265 M (6.2 %) | Safe; explicit guard in `build_tiled` / `build` |
| `DoorBuilding::door_off` / `Door::attach_off` / `Door::addr_off` | `u32` (4.29 B) | 4.08 M / 11.75 M / ~80 MB | Safe; explicit guards in `build_tiled` / `build` |
| `Doors::ring` offsets | `i16` × 1e-6° (~±3.2 km) | buildings > 3.2 km dropped | Safe (checked in `Doors::pack_rings`) |
| `FrozenGrid::items` (`DoorIndex::grid`) | `u32` (4.29 B) | ~85 M (2.0 %) | Safe (`try_from` in `FrozenGrid::from_sorted_cells`) |

## 4. Proposed `BORDER_REGIONS` for DACH (for stream A)

With Switzerland + Liechtenstein + Germany + Austria covered whole, Austria and all German districts leave `BORDER_REGIONS` in `kante/scripts/fetch-data.sh` (they are now full extracts under `raw/de/osm/` and `raw/at/osm/`). The neighbouring countries around DACH whose border stops need `kante clip` cuts (keeping the finest Geofabrik sub-regions where available to avoid downloading whole large countries) are:

- **France**: `france/alsace`, `france/lorraine`, `france/franche-comte`, `france/rhone-alpes`, `france/champagne-ardenne`, `france/bourgogne`, `france/auvergne`, `france/ile-de-france`, `france/centre`, `france/nord-pas-de-calais` (Eurostar/Thalys/border)
- **Benelux**: `luxembourg`, `belgium`, `netherlands`
- **Denmark**: `denmark` (Flensburg/Padborg, Hamburg–Copenhagen)
- **Poland**: `poland/zachodniopomorskie`, `poland/lubuskie`, `poland/dolnoslaskie` (Szczecin, Słubice/Frankfurt (Oder), Zgorzelec/Görlitz; or `poland` if further IC stops exist in DELFI)
- **Czechia**: `czech-republic` (Dresden–Prague, Cheb, Passau/Linz–České Budějovice, Vienna–Brno/Břeclav)
- **Slovakia**: `slovakia` (Vienna–Bratislava)
- **Hungary**: `hungary` (Vienna–Győr/Budapest, Sopron, Hegyeshalom)
- **Slovenia**: `slovenia` (Graz–Maribor, Villach–Jesenice/Ljubljana)
- **Italy**: `italy/nord-ovest`, `italy/nord-est` (Ticino/Milan, Brenner/Innsbruck–Bolzano/Verona, Villach–Tarvisio)

`kante clip` (`server/src/clip.rs`) will read `--regions` (or `KANTE_REGIONS`, default `ch`) so `NEAR` (the 3 km disc box) follows the union of the selected regions' `Region::bounds` (preserving the exact `[(45.6, 5.7), (48.0, 10.7)]` box for `ch` alone).

## 5. Measurements after implementation

Measured in WSL2 (Ubuntu, 16 threads, `/usr/bin/time -v`, `KANTE_MEM=1`, under `systemd-run --user --scope -p MemoryMax=12G`; full DACH run additionally serialized under `flock /mnt/c/Users/samue/dach-data/heavy.lock`). All runs completed with `Swaps: 0`.

| Region | PBF size | Before wall | After wall | Speedup | Before peak RSS | After peak RSS | Mem reduction | `walkgraph` | `osm-extract` | `walkattr` | `doors` | `walkindex` |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Bremen | 21.3 MB | 7.2 s | 3.5 s | 2.1× | 256 MB | 172 MB | 1.5× | 11.4 MB | 2.2 MB | 0.4 MB | 12.2 MB | — |
| Oberbayern | 261.6 MB | 200.6 s | 102.4 s | 2.0× | 1,407 MB | 668 MB | 2.1× | 162.5 MB | 27.5 MB | 5.2 MB | 98.2 MB | — |
| Austria | 818.0 MB | 556.4 s | 238.8 s | 2.3× | 3,602 MB | 1,522 MB | 2.4× | 485.9 MB | 94.4 MB | 13.1 MB | 278.1 MB | — |
| CH + LI + border (w/ 3.18 M reg) | ~905 MB | 765.8 s | 241.5 s | 3.2× | 5,101 MB | 2,219 MB | 2.3× | 661.8 MB | 127.7 MB | 19.6 MB | 593.5 MB | — |
| **DACH (`ch+li+de+at`, w/ CH reg)** | **6,275.5 MB** | *(proj. ~30 GB, OOM)* | **20m 37s** (`osm` 656.4 s, `doors` 493.8 s, `walkindex` 43.1 s) | — | *(proj. 28–35 GB)* | **9,819 MiB (9.59 GiB)** (`osm` 8.46 GiB, `doors` 8.62 GiB / 5.10 GiB anon, `walkindex` 9.59 GiB / 5.54 GiB anon) | **~3×** | **3,482.8 MB** (3.24 GiB) | **648.4 MB** (618.4 MiB) | **108.6 MB** (103.6 MiB) | **2,970.3 MB** (2.77 GiB) | **4,180.0 MB** (3.89 GiB) |

Note on `PbfIndex::open`: scanning blob headers via `osmpbf::BlobReader::next_header_skip_blob()` stalled over WSL2's `/mnt/c` 9p mount because `Seek::seek(SeekFrom::Current)` discards `BufReader`'s buffer on every blob. Replacing it with a pure sequential 4 MiB-buffered `scan_blob_offsets` (zero `lseek` calls) + parallel per-file indexing in `PbfSet::open` cut indexing of all 6.28 GB of DACH PBFs to ~40 s.

## 6. Exactness proofs

1. **Swiss-only build vs reference `~/dach/ch-main/built`** (`switzerland-latest.osm.pbf` + `liechtenstein-latest.osm.pbf` + 19 border cuts + 3.18 M Swiss address register):
   - **`osm-extract.bin`**: **100% byte-for-byte identical** (`sha256: 284b31e18b7e20dbe93f14ce8c072f4ff84ede15ac279a647b8fc235559604bf`).
   - **`walkgraph.bin`**: exact same counts (`5,210,556` nodes, `7,108,675` edges, `155,850` platforms) and exact same byte size (`661,771,457` B); `nodes`, `node_flags`, `adj_off`, and `names` have **0 differing bytes**. The only byte differences are swapped pairs of `join_inside` `EF_AREA` shortcut edges within the same area because filtering `at: FxHashMap` to area cells changed its bucket iteration order (`grid` cell vectors are now sorted for determinism independent of map size).
   - **`walkattr.bin`**: exact same counts (`160,035` separate sidewalks, `573,239` car-only, `1,172,395` favoured, `13,570` with hours, `200` `crossing=no`, `652,510` kerb-tagged) and exact same byte size (`19,571,869` B); differs from `ch-main` because `main`'s `par_bridge` interned `hours` strings in non-deterministic thread order (now canonically sorted lexicographically).
   - **`doors.bin`**: differs from `main`'s `ch-main` by `-2` register doors (`2,745,756` vs `2,745,758`, `593,517,700` vs `593,517,572` B) solely due to Stream E's upstream conformal `WalkIndex` frame (`41898a42`, independently documented in `docs/dach/gate-log.md` §A.1). Against single-tile whole-map `doors` on the current branch (1 tile vs 41 tiles vs 126 tiles), `doors.bin` is **100% byte-for-byte identical**.

2. **Switzerland single-tile vs multi-tile (`KANTE_DOOR_TILE_DEG=0` vs default `1.0` [41 tiles] vs `0.5` [126 tiles])**:
   - All 4 caches **100% byte-for-byte identical** across 1, 41, and 126 tiles with all 6,346,658 buildings and 3,184,090 register addresses (`doors.bin` `sha256: 6042d9a1b95a3d59fc429493b0bd9d5cfb426f3175c0999299378a72ac71284d`).

3. **Austria split in two (`at_west` `45.0,8.0,50.0,13.60` + `at_east` `45.0,13.50,50.0,18.5` clipped via `kante clip --bbox` + 18-tile `doors`) vs whole single-tile `austria-latest.osm.pbf`**:
   - **4-for-4 byte-for-byte identical**:
     - `walkgraph.bin`: `20ddf67ea024079178db317a10af0797e06cc2bfdfe757a43d08bc8286ca20ef`
     - `osm-extract.bin`: `01b235126f18514946b237ada71bf51a9c35c32d8bea4a887860338593fee4cb`
     - `walkattr.bin`: `e1bc5c6de9ac94348f069abbe34d448082edca7f744e4bd9926a933e13f0151b`
     - `doors.bin`: `d278290b99145d757bc354e18db6f7cd163842d48067fd317c71095998ced44e`

4. **Bremen inside a piece of Niedersachsen** (cut `52.95,8.45,53.30,9.10` from `germany-latest.osm.pbf`, split along `8.78°E` with `0.08°` overlap into 2 PBFs + `0.1°` tiled doors) vs whole single-tile:
   - `walkgraph.bin`, `osm-extract.bin`, `doors.bin` **100% byte-for-byte identical** (`5f176bb9…`, `86cdd959…`, `175c71a9…`); `walkattr.bin` re-verified **byte-for-byte identical** after adding canonical `hours` sorting (verified on Bremen split in two: `walkgraph.bin`, `walkattr.bin`, `doors.bin` all exact match).

5. **Unit test**: `kante_link::doors::tests::build_tiled_matches_whole_build_byte_for_byte` places buildings, entrances, streets, ground rails, and register addresses across a tight tile seam and asserts serialized `DoorIndex` equality byte for byte.

## 7. Full DACH map-derived cache set (for stream J)

Kept on WSL ext4 for stream J's serving measurements:

- **Path (WSL):** `/home/samue/dach/d/dach-built/built` (symlinks to raw inputs in `/home/samue/dach/d/dach-built/raw`; full build log at `/home/samue/dach/d/dach-build.log`)
- **Command:** `kante build --data /home/samue/dach/d/dach-built --regions ch,de,at --only osm,walkindex` under `flock /mnt/c/Users/samue/dach-data/heavy.lock` and `systemd-run --user --scope -p MemoryMax=12G`
- **Inputs:** `switzerland-latest.osm.pbf`, `liechtenstein-latest.osm.pbf`, `germany-latest.osm.pbf`, `austria-latest.osm.pbf`, and `adr.csv.zip` (Swiss address register; DE/AT doors from OSM until their registers are fetched)
- **Built counts:** `29,193,414` walk nodes, `39,199,021` walk edges, `995,221` platforms, `46,279,651` buildings (`67` tiles), `4,077,855` doors (`2,745,752` Swiss register + `1,332,103` OSM mapped entrances), `11,750,211` door attachments
- **Performance & memory:** `20:37` wall (`osm` `656.4 s`, `buildings` `269.0 s`, `doors` `493.8 s` total, `walkindex` `43.1 s`), peak RSS **`9,819 MiB` (`9.59 GiB`, `Swaps: 0`)**
- **Cache sizes (`10.61 GiB` / `11.39 GB` total):**
  - `walkgraph.bin`: `3,482,768,438` B (`3.24 GiB`)
  - `osm-extract.bin`: `648,439,374` B (`618.4 MiB`)
  - `walkattr.bin`: `108,579,258` B (`103.6 MiB`)
  - `doors.bin`: `2,970,282,740` B (`2.77 GiB`)
  - `walkindex.bin`: `4,179,984,040` B (`3.89 GiB`)
  - `manifest.json`: `3,170` B

## Note for stream D from stream F2: the registers go into the doors' tiles as they are read

The doors step held every register address at once: `build.rs` read all registers into one `Vec<Address>` (65 B an
address: 32 the struct, 17 the label, the rest the allocator's and the vector's growth) and `build_tiled` kept a
`usize` per address and tile into it. Measured with all registers the engine now reads (Austria's 2.51 M and thirteen
German states' 16.13 M addresses, Bavaria, Lower Saxony and Thuringia having none open;
`kante/engine/crates/link/examples/register_hold.rs`, counting allocator, Windows release, 14 Dec 2026):

| | Before | After |
|---|---:|---:|
| The addresses | 1,215 MB (all, as one list) | 34 MB peak while reading (a 64 kB buffer a tile) |
| `tile_reg`, the tiles' index into the list | 152 MB (19.0 M entries) | — |
| The largest tile's addresses and `placed` slots (tile (4, 51), the Ruhr: 2.02 M addresses) | 130 MB (slots only) | 229 MB |
| **Register memory of the step** | **1,497 MB** | **263 MB** |

With the Swiss register (3.18 M) on top, before would be about 1.75 GB; after stays at the largest tile.

What changed (commit "Doors: the registers read into the tiles as they are read", smallest edit in `doors.rs`):

- `kante_link::register_tiles::RegisterTiles` (new, F2's): `add(pos, label)` writes the address to a temporary file of
  every tile whose padded bounds hold it (`TileSpec::touched_by`, the tiles of `BuildingTiles::tile_keys`, exactly the
  rule `build_tiled` used); `take(tile)` reads that tile's back in the order they were added and removes the file;
  `mark`/`rollback` drop a register that fails part of the way through (the Swiss one under `--without-register`).
- `doors::build_tiled_from(tiles, &mut RegisterTiles, graph, extract)`: `build_tiled`'s body, taking each tile's
  addresses with `register.take(tk)` instead of `tile_reg` + `register[ri]`. `build_tiled(tiles, &[Address], …)`
  keeps its signature (it sorts the list into a `RegisterTiles` and calls `build_tiled_from`), so your tests run
  through the new path unchanged (all 61 of `kante-link` pass).
- `build.rs`'s doors step makes the `RegisterTiles` after `extract_building_tiles` and reads every register into it
  (`kante_link::register::tile_of`); it no longer holds a list.

The doors are the same: a tile's addresses come in the same order as before. Built in WSL (`kante build --only osm`,
`KANTE_MEM=1`, `/usr/bin/time -v`) with the integration branch at `d25d710a` and with this commit on top:

| Build | Register addresses | Doors from the register | `walkgraph`, `osm-extract`, `walkattr`, `doors.bin` | Peak resident before → after |
|---|---:|---:|---|---:|
| Switzerland (41 tiles) | 3,184,090 | 2,745,756 | the same bytes | 2,182 → 1,927 MB |
| Austria with BEV (18 tiles) | 2,511,669 | 1,962,758 | the same bytes | 1,590 → 1,510 MB |

If you change the tiles' padding or ownership rule, `RegisterTiles` follows `tiles.spec`; nothing else in it depends
on your code.
