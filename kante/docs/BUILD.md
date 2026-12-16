# Building more than Switzerland

Fetch and build Kante for CH, DE, AT (or any subset). Sources: [docs/regions.md](../../docs/regions.md). Joining: [JOIN.md](JOIN.md).

```sh
# in kante/, after: cd engine && cargo build --release -p kante-server
KANTE_REGIONS=ch,de,at KANTE_REQUIRE_REGIONS=1 scripts/fetch-data.sh   # add --elevation / --border optionally
engine/target/release/kante build --data data --regions ch,de,at
engine/target/release/kante serve --data data --port 8080 --app none
```

`kante serve` auto-detects regions from `timetable.bin` (`region::of_feed`). Selection (`--regions`, else `KANTE_REGIONS`, else `ch`) orders by `region.rs` (`ch, de, at`); `kante regions --regions ch,de,at` lists inputs; standalone import: `gtfs-import --data DIR --regions ch,de,at --out FILE`.

## Raw layout (`manifest::region_inputs`) & fetching

Step mapping: `feeds`/`registries` -> `timetable`; `extracts` -> `osm`/`doors`/`shapes-net`/`search-places`/`holidays`; `registers` -> `doors`/`search-places` (`--without-register` skips); `terrain` -> `elevation`; `search` -> `search-places`; `calendar` -> `holidays`; `fares` -> `fares`; `live`/`occupancy` -> live-reloaded by `serve`. CH keeps `data/raw/`; extra regions use `data/raw/<region>/`:

| Path under `data/raw/` | Contents |
|---|---|
| `de/gtfs/delfi.zip`, `de/registry/{zhv.zip,openstation.xml.gz,ibnr.tsv}`, `de/osm/germany-latest.osm.pbf`, `de/register/<state>.zip` | DE timetable, registries, OSM, 15 states' house coords |
| `de/fares/mvv`, `de/occupancy/mvv-regionalbus`, `{de,at}/dem/URL`, `{de,at}/search/pictures.tsv`, `[de\|at/]calendar/openholidays` | Optional MVV fares/loads (`+SOURCE`), Mapterhorn, Wikidata pics, OpenHolidays |
| `at/gtfs/mvo-*.zip`, `at/registry/{mvo-stops.csv.zip,oebb-infra.zip,ibnr.tsv}`, `at/osm/austria-latest.osm.pbf`, `at/register/Adresse_Relationale_Tabellen_Stichtagsdaten.zip` | AT 9 MVO sets, registries, ÖBB-Infra, OSM, BEV register |

- `fetch-data.sh` keeps existing files unless `--refresh` (or feed expires <= 14 d); `--elevation`/`--wikidata` run on demand; `--border` clips neighbours ([CROSS-BORDER.md](CROSS-BORDER.md)). AT MVO needs `KANTE_MVO_TOKEN`, `KANTE_MVO_USER`+`KANTE_MVO_PASSWORD`, or `data/secrets/mvo.json` (accepted licence required, else HTTP 451). `kante build --only timetable` writes `timetable.bin` + `join-report.txt` (fails on expired feeds / `JoinReport::check` limits).
- **Memory & footprint (16t WSL, Dec 2026)**: <= 12 GB RAM, zero seam diffs (`osm/src/pbf.rs` out-of-core + mmap before `walkattr`; `doors` `build_tiled_from` ~2M bldgs/tile, 500 m overlap, streamed `RegisterTiles`; guarded `u32` < 7%). Cold ~74 min (11.5 GB peak RSS), timetable-only ~9 min, served 18 GB (~50 MB RSS): `timetable` 23 s/612 MB · `osm` 6 m/3.5 GB · `doors` 7 m/4.0 GB · `walkindex` 17 s/4.2 GB · `shapes-net` 13 m/2.4 GB · `shapes` 40 m cold (3.5 m warm)/353 MB · `search-places` 4.5 m/1.8 GB · `raptorindex` 13 s/2.1 GB · `tiles` 10 s/92 MB · `holidays` 38 s/2.1 MB · `fares` < 0.1 s/340 kB. Gaps: [known-bugs.md](../../docs/known-bugs.md).
