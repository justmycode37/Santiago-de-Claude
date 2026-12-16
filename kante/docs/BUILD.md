# Building more than Switzerland

Fetch and build Kante for Switzerland, Germany, and Austria (or any subset). Sources: [docs/regions.md](../../docs/regions.md).
Joining: [JOIN.md](JOIN.md).

## Quick start

In `kante/`, after `cd engine && cargo build --release -p kante-server`:

```sh
KANTE_REGIONS=ch,de,at KANTE_REQUIRE_REGIONS=1 scripts/fetch-data.sh
scripts/fetch-data.sh --elevation        # optional: DEM URLs for all KANTE_REGIONS
scripts/fetch-data.sh --border           # optional: clipped OSM maps of neighbouring countries
engine/target/release/kante build --data data --regions ch,de,at
engine/target/release/kante serve --data data --port 8080 --app none
```

`kante serve` auto-detects active regions from `timetable.bin` (`region::of_feed`). Region selection (`--regions`, else
`KANTE_REGIONS`, else `ch`) orders by `region.rs` (`ch, de, at`); `kante regions --regions ch,de,at` lists expected inputs.

## Raw layout & fetching

`manifest::region_inputs` maps `region.rs` lists to steps (`feeds`/`registries` -> `timetable`; `extracts` -> `osm`,
`doors`, `shapes-net`, `search-places`, `holidays`; `registers` -> `doors`, `search-places`, optional with
`--without-register`; `terrain` -> `elevation`; `search` -> `search-places`; `calendar` -> `holidays`; `fares` -> `fares`;
`live`/`occupancy` -> live-reloaded by `serve`). CH keeps legacy `data/raw/` paths; extra regions use `data/raw/<region>/`:

| Under `data/raw/` | Contents |
|---|---|
| `de/gtfs/delfi.zip`, `de/registry/{zhv.zip,openstation.xml.gz,ibnr.tsv}` | DE timetable & stop/station registries |
| `de/osm/germany-latest.osm.pbf`, `de/register/<state>.zip` | DE OSM & 15 states' house coords |
| `de/fares/mvv`, `de/occupancy/mvv-regionalbus` | MVV fare zones & bus loads (+ `SOURCE`, optional) |
| `at/gtfs/mvo-*.zip`, `at/registry/{mvo-stops.csv.zip,oebb-infra.zip,ibnr.tsv}` | AT 9 MVO sets, stop registry & ÖBB-Infra |
| `at/osm/austria-latest.osm.pbf`, `at/register/Adresse_Relationale_Tabellen_Stichtagsdaten.zip` | AT OSM & BEV address register |
| `{de,at}/dem/URL`, `{de,at}/search/pictures.tsv`, `[de\|at/]calendar/openholidays` | Mapterhorn URL, Wikidata pics, OpenHolidays (optional) |

- `scripts/fetch-data.sh` keeps existing files unless `--refresh` (or feed expires <= 14 days); `--elevation`/`--wikidata`
  run on demand. Austria MVO needs `KANTE_MVO_TOKEN`, `KANTE_MVO_USER`+`KANTE_MVO_PASSWORD`, or `data/secrets/mvo.json`
  (accepted licence required, else HTTP 451). `--border` clips surrounding countries ([CROSS-BORDER.md](CROSS-BORDER.md)).
- `kante build --only timetable` writes `timetable.bin` + `join-report.txt` (fails on expired feeds or `JoinReport::check`
  limits). Standalone import: `gtfs-import --data DIR --regions ch,de,at --out FILE`.

## Bounded-memory invariants & build footprint (16 threads, WSL, Dec 2026)

Three-country builds stay within 12 GB RAM with zero seam differences: **`osm`** runs one whole-map out-of-core pass
(`osm/src/pbf.rs`, mmap graph before `walkattr`), **`doors`** (`build_tiled_from`) tiles ~2M buildings/tile (500 m
overlap, streamed `RegisterTiles`, byte-identical to whole-map), and all cache indices are guarded `u32` (< 7% used).
Cold build ~74 min (11.5 GB peak RSS); timetable-only ~9 min; served set 18 GB (~50 MB private RSS at startup):
`timetable` 23 s / 612 MB · `osm` 6 min / 3.5 GB `walkgraph.bin` · `doors` 7 min / 4.0 GB · `walkindex` 17 s / 4.2 GB ·
`shapes-net` 13 min / 2.4 GB (build only) · `shapes` 40 min cold (3.5 min warm) / 353 MB · `search-places` 4.5 min / 1.8 GB ·
`raptorindex` 13 s / 2.1 GB · `tiles` 10 s / 92 MB · `holidays` 38 s / 2.1 MB · `fares` < 0.1 s / 340 kB.
Remaining gaps: [known-bugs.md](../../docs/known-bugs.md).
