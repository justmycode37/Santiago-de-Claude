# Building more than Switzerland

How to fetch and build an engine for Switzerland, Germany and Austria together, or any selection of them. What the
regions are and where their data comes from: [docs/regions.md](../../docs/regions.md). How the feeds become one
timetable: [JOIN.md](JOIN.md).

## In one command

In `kante/`, with the engine built (`cd engine && cargo build --release -p kante-server`):

```sh
KANTE_REGIONS=ch,de,at KANTE_REQUIRE_REGIONS=1 scripts/fetch-data.sh
scripts/fetch-data.sh --elevation        # optional: hills; with KANTE_REGIONS set, every region's terrain URL
scripts/fetch-data.sh --border           # optional: the cut maps of the countries around
engine/target/release/kante build --data data --regions ch,de,at
engine/target/release/kante serve --data data --port 8080 --app none
```

`kante serve` needs no option: it covers the regions whose feeds its timetable holds (`region::of_feed`).

## Selecting regions

`kante build --regions ch,de,at`, else the variable `KANTE_REGIONS`, else `ch`. The order is always the table's
(ch, de, at), whatever is typed. A step reads, records and credits the selected regions' inputs and nothing else,
Switzerland like any other: changing the selection changes those steps' recorded inputs, so they run again on the
same data. `kante regions --regions ch,de,at` prints every input of every step and where it is expected.

## Regions and the raw layout

The region table (`kante_core::region`: `region.rs`, one file a region in `region/`) holds, per region, lists of
inputs. Each list is read by certain build steps:

| List | Read by the step |
|---|---|
| `feeds` (a feed's `format` names its importer: `gtfs-sloid` stops by SLOID with ATLAS, `gtfs-ifopt` stops by DHID/IFOPT with a stop register) | `timetable` |
| `registries` (zHV, the Austrian stop register, ATLAS) | `timetable` |
| `live` | the running engine |
| `extracts` (OpenStreetMap) | `osm`, `doors`, `shapes-net`, `search-places`, `holidays` (the region's own, not the border cuts) |
| `registers` (address registers) | `doors`, `search-places` |
| `terrain` | `elevation` |
| `search` (Wikidata pictures and the like) | `search-places` |
| `calendar` (OpenHolidays: public and school holidays) | `holidays` |
| `fares` (a network's stops with their fare zones; read by the zone tariff of the region's `fare_networks` that names it) | `fares` |
| `occupancy` (how full trips are: Switzerland's forecast, MVV's bus loads) | none: the running engine (`occupancy.rs`), again when a file changes |

**To add an input, add a line to the region's list.** `manifest::region_inputs` (the one place that maps lists to
steps) then counts it as an input of those steps, the step reads it by its `format`, and `kante regions` prints it.
`required` says whether a build of that region stops without it (`--without-register` lifts that for registers);
an optional input that is missing is said and skipped. A build needs one usable feed at least.

Paths: Switzerland's stay where they always were (`raw/gtfs/gtfs.zip`, `raw/atlas`, `raw/osm/…`, `raw/register/…`,
`raw/dem/…`, `raw/localities/…`, `raw/names/…`, `raw/wikidata/…`). Every other region's are
`raw/<region>/<kind>/…`, the kinds being `gtfs`, `registry`, `osm`, `register`, `dem`, `search`, `calendar` and `fares`; a path may be a
folder, read as its files. A test holds the table to this.

| Under `data/raw/` | What |
|---|---|
| `de/gtfs/delfi.zip`, `de/registry/zhv.zip` | Germany's timetable and stop register |
| `de/osm/germany-latest.osm.pbf` | Germany's map |
| `de/register/<state>.zip` | the states' house coordinates (`bb`, `be`, `bw`, `hb`, `he`, `hh`, `mv`, `nw`, `rp`, `sh`, `sl`, `sn`, `st`) |
| `at/gtfs/mvo-rail.zip`, `mvo-vor.zip`, … `mvo-linz.zip` | Austria's nine timetable sets |
| `at/registry/mvo-stops.csv.zip` | Austria's stop register |
| `at/registry/oebb-infra.zip` | ÖBB-Infrastruktur's tracks and change times, a file a timetable year (optional) |
| `at/osm/austria-latest.osm.pbf` | Austria's map |
| `at/register/Adresse_Relationale_Tabellen_Stichtagsdaten.zip` | BEV's address register |
| `de/dem/URL`, `at/dem/URL` | the terrain tiles' URL; the build keeps the heights it read in `terrain.bin` beside it |
| `de/search/pictures.tsv`, `at/search/pictures.tsv` | Wikidata pictures (optional) |
| `calendar/openholidays`, `de/calendar/openholidays`, `at/calendar/openholidays` | OpenHolidays' folders of the regions' countries and `SOURCE` (optional) |
| `de/fares/mvv` | MVV's stops with their fare zones (one CSV) and `SOURCE` (optional) |
| `de/occupancy/mvv-regionalbus` | MVV's regional buses' loads (one CSV) and `SOURCE`, read by the running engine (optional) |

## Fetching

`KANTE_REGIONS=ch,de,at scripts/fetch-data.sh` fetches Switzerland's inputs, then runs `scripts/fetch/<region>.sh`
for each further region in a shell of its own. A file that is there is kept (`--refresh` asks its source again); a
feed that runs out within two weeks is fetched again by itself. A failing region is a warning, or an error with
`KANTE_REQUIRE_REGIONS=1`. `scripts/fetch/README.md` has the rules for a region's part. Asked for by name only:
the terrain (`--elevation`) and Wikidata's pictures (`--wikidata`, needs the engine built).

**Austria's account.** The national timetable needs an account on data.mobilitaetsverbuende.at that has accepted
the portal's data licence once (until then the portal answers 451). The host gives it as `KANTE_MVO_TOKEN`, or
`KANTE_MVO_USER` and `KANTE_MVO_PASSWORD`, or `data/secrets/mvo.json` (`data/` is git-ignored). It never goes into
the repository. Without it the fetch says so and leaves Austria's timetable out.

**Border maps.** With Germany or Austria selected, `--border` fetches the countries around those (France, Benelux,
Denmark, Poland, Czechia, Slovakia, Hungary, Slovenia, Italy; Geofabrik's finest parts where there are) instead of
the German and Austrian parts Switzerland alone needs, and cuts them to the stops' surroundings
([CROSS-BORDER.md](CROSS-BORDER.md)).

## Building and checking the timetable

`kante build --only timetable` runs the join alone: on the files of 14 December 2026, 11 feeds in about 25 s and
3 GB of memory, 5.3 million trips, `built/timetable.bin` of about 640 MB. It writes `built/join-report.txt` and
fails when the report is past its limits or a feed's last day has passed ([JOIN.md](JOIN.md), "The report and its
limits"). `gtfs-import --data DIR --regions ch,de,at --out FILE` does the same by hand; `--train N --date D` prints
every train with that number on that day, call by call; `--check timetable.bin --inland OPERATOR|all` prints the
patterns with calls inside a region that keeps its rides ([JOIN.md](JOIN.md), "Rides inside a region").

## The map in bounded memory

The map steps run whole-map for all three countries within a 12 GB cap, with results that do not depend on how the
map is cut. Two choices hold that, and a change must keep them:

- **`osm` is one whole-map pass, out of core**: an indexed PBF reader (`osm/src/pbf.rs`: each pass reads only its
  own blob range), way references streamed through a temporary file, the obstacle buildings and `join_inside`
  limited to the areas that need them, and the graph saved and mapped again before `walkattr`. Building the walk
  graph in spatial parts was rejected: platform stitching, fragment pruning, stacked lifts and level orientation
  would all differ at the seams.
- **`doors` runs in spatial tiles** (`link/src/doors.rs`, `build_tiled_from`): buildings are written into tiles of
  at most about 2 million with a 500 m overlap, and each building belongs to the tile that holds the first point of
  its outer ring. Every door's inputs (80 m attach radius, register addresses within 8 m) lie inside that overlap,
  so the tiles give byte for byte what one whole run gives (`build_tiled_matches_whole_build_byte_for_byte`;
  checked on Switzerland with 1, 41 and 126 tiles). Register addresses go into the tiles as they are read
  (`register_tiles::RegisterTiles`), never as one list.

Every index into these caches is a `u32` with an explicit guard; all of Germany, Austria and Switzerland use
under 7 % of any of them.

## Time, memory and disk

A cold three-country build (16 threads, WSL, 14 December 2026): about 74 minutes, peak resident memory 11.5 GB
under a 12 GB cap. A timetable change alone (timetable, ttindex, links with its cache, raptorindex, shapes,
search, tiles) takes about 9 minutes.

| Step | Time | Peak memory | Output |
|---|---:|---:|---|
| `timetable` | 23 s | 2.7 GB heap | `timetable.bin` 612 MB |
| `osm` | 6 min | 9.9 GB | `walkgraph.bin` 3.5 GB, `osm-extract.bin` 650 MB |
| `doors` | 7 min | 10.9 GB | `doors.bin` 4.0 GB |
| `walkindex` | 17 s | 11.8 GB | `walkindex.bin` 4.2 GB |
| `shapes-net` (build only) | 13 min | 7.2 GB heap | `shapes-net.bin` 2.4 GB |
| `shapes` | 40 min cold, 3.5 min after a timetable change | 6.5 GB heap | `shapes.bin` 353 MB |
| `search-places` | 4.5 min | 12.0 GB | `search-places.bin` 1.8 GB |
| `raptorindex` | 13 s | 4.3 GB heap | `raptorindex.bin` 2.1 GB |
| `tiles` | 10 s | 150 MB | `platforms.tiles` 92 MB, 14,206 tiles |
| `holidays` | 38 s (Windows, 4 threads) | 140 MB | `holidays.bin` 2.1 MB: 52 areas, 1150 × 950 cells |
| `fares` | under 0.1 s | 10 MB heap | `fares.bin` 340 kB: MVV's 9,627 stops (only with a zone file) |

What is served is 18 GB (`built/` 20.4 GB with the build-only caches). The served engine starts in under a second
with about 50 MB of private memory; the rest is mapped from the files. What is left to cut is in
[known-bugs.md](../../docs/known-bugs.md), "Germany and Austria".
