# Building more than Switzerland

Fetch and build Kante for Switzerland, Germany, and Austria (or any subset). Sources:
[docs/regions.md](../../docs/regions.md). Feed joining: [JOIN.md](JOIN.md).

## Quick start

In `kante/`, with the binary built (`cd engine && cargo build --release -p kante-server`):

```sh
KANTE_REGIONS=ch,de,at KANTE_REQUIRE_REGIONS=1 scripts/fetch-data.sh
scripts/fetch-data.sh --elevation        # optional: DEM URLs for all KANTE_REGIONS
scripts/fetch-data.sh --border           # optional: clipped OSM maps of neighbouring countries
engine/target/release/kante build --data data --regions ch,de,at
engine/target/release/kante serve --data data --port 8080 --app none
```

`kante serve` auto-detects active regions from `timetable.bin` (`region::of_feed`). Region selection (`--regions`,
else `KANTE_REGIONS`, else `ch`) is always ordered as in `region.rs` (`ch, de, at`). `kante regions --regions ch,de,at`
prints every expected input path per step.

## Region table & raw layout

`kante_core::region` (`region.rs`) maps each region's input lists to build steps via `manifest::region_inputs`:
- `feeds` (`gtfs-sloid` / `gtfs-ifopt`) & `registries` -> `timetable`
- `extracts` (OSM) -> `osm`, `doors`, `shapes-net`, `search-places`, `holidays`
- `registers` -> `doors`, `search-places` (`--without-register` makes them optional)
- `terrain` -> `elevation`; `search` -> `search-places`; `calendar` -> `holidays`; `fares` -> `fares`
- `live` & `occupancy` -> read at runtime by `kante serve` (reloaded on file change)

Switzerland keeps its legacy paths under `data/raw/`; other regions use `data/raw/<region>/<kind>/…`:

| Under `data/raw/` | Contents |
|---|---|
| `de/gtfs/delfi.zip`, `de/registry/{zhv.zip,openstation.xml.gz,ibnr.tsv}` | Germany timetable, stop & station registries |
| `de/osm/germany-latest.osm.pbf`, `de/register/<state>.zip` | Germany OSM & 15 states' house coordinates |
| `de/fares/mvv`, `de/occupancy/mvv-regionalbus` | MVV fare zones & regional bus loads (+ `SOURCE`, optional) |
| `at/gtfs/mvo-*.zip`, `at/registry/{mvo-stops.csv.zip,oebb-infra.zip,ibnr.tsv}` | Austria 9 MVO sets, stop registry & ÖBB-Infra NeTEx |
| `at/osm/austria-latest.osm.pbf`, `at/register/Adresse_Relationale_Tabellen_Stichtagsdaten.zip` | Austria OSM & BEV address register |
| `{de,at}/dem/URL`, `{de,at}/search/pictures.tsv` | Mapterhorn PMTiles URL & Wikidata pictures (optional) |
| `[de/|at/]calendar/openholidays` | OpenHolidays country folders + `SOURCE` (optional) |

## Fetching & checking

- `scripts/fetch-data.sh` fetches CH then runs `scripts/fetch/<region>.sh` per extra region (`scripts/fetch/README.md`).
  Existing files are kept unless `--refresh` (or a feed expires within 14 days). `--elevation` and `--wikidata` run on
  demand. Austria MVO needs host credentials (`KANTE_MVO_TOKEN`, `KANTE_MVO_USER`+`KANTE_MVO_PASSWORD`, or
  `data/secrets/mvo.json`, git-ignored) with an accepted data licence (else HTTP 451). `--border` clips surrounding
  countries (FR, Benelux, DK, PL, CZ, SK, HU, SI, IT; [CROSS-BORDER.md](CROSS-BORDER.md)).
- `kante build --only timetable` builds `built/timetable.bin` + `built/join-report.txt` (fails on expired feeds or
  exceeded `JoinReport::check` limits). Standalone import:
  `gtfs-import --data DIR --regions ch,de,at --out FILE`.

## Bounded-memory invariants

Three-country whole-map builds run within 12 GB RAM without seam differences:
- **`osm`** runs one whole-map out-of-core pass (indexed `osm/src/pbf.rs`, streamed way refs, mmap graph before
  `walkattr`) so platform stitching, lifts, and level orientation have no spatial seams.
- **`doors`** (`link/src/doors.rs` `build_tiled_from`) tiles buildings (~2M/tile, 500 m overlap covering 80 m attach +
  8 m register match) and streams register addresses (`RegisterTiles`), matching whole-map builds byte-for-byte
  (`build_tiled_matches_whole_build_byte_for_byte`). All cache indices are guarded `u32` (< 7% used on DACH).

## Build footprint (16 threads, WSL, 14 Dec 2026)

Cold build ~74 min (peak 11.5 GB RSS under 12 GB cap); timetable-only rebuild ~9 min; served set 18 GB (20.4 GB with
build-only caches; ~50 MB private RSS at startup). Remaining work: [known-bugs.md](../../docs/known-bugs.md).

| Step | Time | Peak memory | Output |
|---|---:|---:|---|
| `timetable` | 23 s | 2.7 GB heap | `timetable.bin` 612 MB |
| `osm` | 6 min | 9.9 GB | `walkgraph.bin` 3.5 GB, `osm-extract.bin` 650 MB |
| `doors` | 7 min | 10.9 GB | `doors.bin` 4.0 GB |
| `walkindex` | 17 s | 11.8 GB | `walkindex.bin` 4.2 GB |
| `shapes-net` (build only) | 13 min | 7.2 GB heap | `shapes-net.bin` 2.4 GB |
| `shapes` | 40 min cold / 3.5 min warm | 6.5 GB heap | `shapes.bin` 353 MB |
| `search-places` | 4.5 min | 12.0 GB | `search-places.bin` 1.8 GB |
| `raptorindex` | 13 s | 4.3 GB heap | `raptorindex.bin` 2.1 GB |
| `tiles` | 10 s | 150 MB | `platforms.tiles` 92 MB (14,206 tiles) |
| `holidays` | 38 s (4 threads) | 140 MB | `holidays.bin` 2.1 MB (52 areas, 1150×950) |
| `fares` | < 0.1 s | 10 MB heap | `fares.bin` 340 kB (9,627 MVV stops) |
