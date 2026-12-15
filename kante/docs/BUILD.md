# Building more than Switzerland

Fetch and build Kante for Switzerland, Germany and Austria (or any subset). Sources: [docs/regions.md](../../docs/regions.md); feed join: [JOIN.md](JOIN.md).

## In one command

From `kante/`, after `cd engine && cargo build --release -p kante-server`:

```sh
KANTE_REGIONS=ch,de,at KANTE_REQUIRE_REGIONS=1 scripts/fetch-data.sh
scripts/fetch-data.sh --elevation        # optional: terrain URLs for selected regions
scripts/fetch-data.sh --border           # optional: clipped neighbour extracts
engine/target/release/kante build --data data --regions ch,de,at
engine/target/release/kante serve --data data --port 8080 --app none
```

`kante serve` auto-detects loaded regions from `timetable.bin` (`region::of_feed`).

## Selecting regions

`kante build --regions ch,de,at`, else `KANTE_REGIONS`, else `ch` (always ordered `ch, de, at`). Each build step reads, hashes and credits only selected regions' inputs; `kante regions --regions ch,de,at` lists every expected path.

## Regions and the raw layout

`kante_core::region` (`region/{ch,de,at}.rs`) declares each region's input lists (`manifest::region_inputs` maps lists to steps): `feeds` (`gtfs-sloid` / `gtfs-ifopt`) and `registries` -> `timetable`; `extracts` -> `osm`/`doors`/`shapes-net`/`search-places`/`holidays`; `registers` -> `doors`/`search-places` (`--without-register` skips required); `terrain` -> `elevation`; `search` -> `search-places`; `calendar` -> `holidays`; `fares` -> `fares`; `live` and `occupancy` -> runtime server only. Missing optional inputs warn and skip; at least one usable feed is required.

Switzerland keeps legacy `data/raw/{gtfs,atlas,osm,register,dem,localities,names,wikidata,calendar,colours}/…`; other regions use `data/raw/<region>/<kind>/…`:
- **de**: `gtfs/delfi.zip`, `registry/{zhv.zip,openstation.xml.gz,ibnr.tsv}`, `osm/germany-latest.osm.pbf`, `register/<state>.zip`, `dem/URL`, `search/pictures.tsv`, `calendar/openholidays`, `colours/line-colors.csv`, `fares/mvv`, `occupancy/mvv-regionalbus`.
- **at**: `gtfs/mvo-{rail,vor,stmk,sbg,ktn,ooe,tirol,vbg,linz}.zip`, `registry/{mvo-stops.csv.zip,ibnr.tsv}`, `osm/austria-latest.osm.pbf`, `register/Adresse_Relationale_Tabellen_Stichtagsdaten.zip`, `dem/URL`, `search/pictures.tsv`, `calendar/openholidays`, `colours/wienerlinien.zip`.

## Fetching

`KANTE_REGIONS=ch,de,at scripts/fetch-data.sh` fetches Switzerland then sources `scripts/fetch/<region>.sh` per further region (`scripts/fetch/README.md`). Existing files are kept unless `--refresh` or a feed expires within 14 days; region failures warn unless `KANTE_REQUIRE_REGIONS=1`. `--elevation` and `--wikidata` are opt-in.

**Austria's account**: MVO feeds require `KANTE_MVO_TOKEN`, `KANTE_MVO_USER`+`KANTE_MVO_PASSWORD`, or `data/secrets/mvo.json` (never committed), with the portal data licence accepted once (451 otherwise).

**Border maps**: with `de` or `at`, `--border` swaps out full-country extracts for surrounding countries (FR, Benelux, DK, PL, CZ, SK, HU, SI, IT) and clips them round stops ([CROSS-BORDER.md](CROSS-BORDER.md)).

## Building and checking the timetable

`kante build --only timetable` joins all selected feeds (~25 s, 3 GB RAM, 5.3M trips, ~612 MB `timetable.bin`), writes `built/join-report.txt`, and fails on expired feeds or limit breaches ([JOIN.md](JOIN.md)). `gtfs-import --data DIR --regions ch,de,at --out FILE` runs standalone (`--train N --date D`, `--check timetable.bin --inland OPERATOR|all`).

## The map in bounded memory

Three-country builds stay within 12 GB RAM with deterministic outputs:
- **`osm`** runs one whole-map out-of-core pass (indexed PBF blob reader, streamed way refs, mmap walkgraph before `walkattr`) so platform stitching and pruning never vary at tile seams.
- **`doors`** runs in spatial tiles (`link/src/doors.rs`, <=2M buildings/tile, 500 m overlap, byte-identical to whole-map build) with streaming `RegisterTiles`.

## Time, memory and disk

Cold `ch,de,at` build (16 threads, WSL, Dec 2026): ~74 min, 11.5 GB peak RSS, 18 GB served (`built/` 20.4 GB with build-only `shapes-net.bin` / `links-cache.bin`); timetable-only rebuild ~9 min; server startup <1 s (~50 MB private RSS, rest mmap'd). Remaining items: [known-bugs.md](../../docs/known-bugs.md).
