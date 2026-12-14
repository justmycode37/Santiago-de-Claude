# Search measurements

## Method

The Swiss comparison uses the Search and Reverse rows of `kante/tools/compare/same-requests.jsonl` with
`same.py`. Both release binaries use the same Swiss timetable, map, address and name files and picture
cache. Only the timetable and search steps are needed for these two calls. The four site suites use
`npm run search-eval -- --suite NAME --kante URL --fresh --check`. The checked-in kinds baseline predates
tag search, so compare that suite's recorded engine responses with the run against main as well.

For Germany and Austria the cases come from the source files before indexing. From the repository root,
using a separate empty output directory per country, run

```sh
uv run --no-project --python 3.12 --with osmium python -I tools/search-eval/dach.py de "$DE" \
  "$OSM/berlin-latest.osm.pbf" "$OSM/bremen-latest.osm.pbf" "$OSM/freiburg-regbez-latest.osm.pbf" \
  --gtfs "$GTFS_DE/delfi.zip" --swiss "$SWISS/gtfs/gtfs.zip"
uv run --no-project --python 3.12 --with osmium python -I tools/search-eval/dach.py at "$AT" "$OSM/austria-latest.osm.pbf" \
  --gtfs "$GTFS_AT/oebb-2026.zip" --gtfs "$GTFS_AT/wienerlinien.zip"
cd kante/engine
cargo run --locked --release -p kante-search --example dach-eval -- "$DE" \
  "$OSM/berlin-latest.osm.pbf" "$OSM/bremen-latest.osm.pbf" "$OSM/freiburg-regbez-latest.osm.pbf"
cargo run --locked --release -p kante-search --example dach-eval -- "$AT" "$OSM/austria-latest.osm.pbf"
```

Omit the map arguments on the Rust command to use the `search-places.bin` in the case directory, for
example one made by the server build with registers. The example writes only its own `eval-stations.bin`
in that mode. Keep the generated TSVs outside the repository.

- Reservoir samples of OpenStreetMap nodes, seed 20261214. Exact and rewritten street plus number and
  postcode, without a position hint. A hit needs the number and a point within 60 m. Reverse uses the same
  criterion 3 m north of a sampled house, so a nearer business can count as a miss.
- Kind queries ask for the node's amenity tag within 1.5 km from a point offset by 0.001° each way. Scored
  by OSM id, including unnamed, private and unindexed nodes in the denominator.
- Station names are grouped by the first three fields of DELFI and Austrian stop ids and four fields of Swiss SLOIDs. Without GTFS, OSM railway
  stations and halts stand in. The fixture treats all stations as rail with equal weight. Names and a
  transposition in a long word are queried with the same offset, scored by id. Ambiguous town stems are
  sampled from actual station names and count within 5 km.
- One warm-up, then three passes over the same cases. Times are in-process with the indexes mapped,
  excluding input parsing and scoring the answer. Size includes both files and counts stations, named
  places, streets and houses in the denominator. Tag-only points add bytes but do not count as entries.


## Measurements on Windows, 14 December 2026

Release profile, LTO off, eight codegen units, three Rayon threads. These are source-sampled checks of
search on the maps above. They do not measure timetable import, routing or real-world address coverage.
The 2026 ÖBB feed is used for names only. The German test includes Swiss stops, including a query for
Freiburg near Fribourg. The three German map extracts cover Berlin, Bremen and the Freiburg district.

| Top-three hits (reverse has one answer) | Germany, OSM | Austria, OSM |
|---|---:|---:|
| Address with postcode | 79/80 | 78/80 |
| Rewritten street | 79/80 | 79/80 |
| Kind nearby | 66/80 | 61/80 |
| Reverse | 69/80 | 58/80 |
| Station | 60/60 | 60/60 |
| Typo | 60/60 | 58/60 |
| Ambiguous town | 10/10 | — |

| Map-only build | Germany | Austria |
|---|---:|---:|
| Stations | 276,500 | 2,764 |
| Bytes on disk | 125,795,415 | 189,644,941 |
| MB per million entries | 75.9 | 64.8 |
| Search p50 / p95, µs | 64 / 342 | 137 / 728 |
| Kind p50 / p95, µs | 11 / 24 | 15 / 27 |
| Reverse p50 / p95, µs | 5 / 13 | 10 / 39 |

The map-only test builds one places index per country. The server additionally partitions Germany
by state. For a server build, copy the generated cases.tsv and stations.tsv into its built directory,
pass that directory to dach-eval without maps and keep the raw maps and registers in the layout of
[contracts.md](contracts.md). The station fixture counts every station as rail, so its absolute station
rankings can change when a timetable importer supplies weights and modes.
