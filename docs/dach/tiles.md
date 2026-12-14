# App tiles in the engine (stream T)

Plan, decision 10: data that grows with the covered area is written by `kante build` as small static tiles under a
path named by their content and served by the engine, so the app fetches what its screen shows and its first load
and memory do not grow with the number of countries. The binding parts are in [contracts.md](contracts.md), "Tiles";
this file is how it is done, what a tile holds and the measurements. Code: `kante/engine/crates/tiles/` (grid, store,
platform tiles), `kante/engine/crates/server/src/tiles.rs` (build step, serving, `Meta.tiles`), the messages in
`kante/proto/kante/v1/engine.proto` (the block after `Counts`), generated once for the engine in
`kante/engine/crates/api/` (`kante_api`, which both the tiles and the server write).

## The `platforms` set

| | |
|---|---|
| Kind, format | `platforms`, `pf1` |
| Zoom | 12 (a tile is about 7 km across at 47° N, 5 km at 54° N) |
| Path | `/tiles/platforms/<hash>`; a tile is `<engine>/tiles/platforms/<hash>/12/<x>/<y>.pf1` |
| Built by | `kante build`, step `tiles` (last), into `built/platforms.tiles`; inputs `timetable.bin` and, for floors only, `links.bin` (a soft input: without it the tiles have no floors) |
| Listed | `Meta.tiles` (`TileSet { kind, path, zoom, format, bounds }`), when the store belongs to the caches the engine loaded (the build's manifest) and has a tile |

### What a tile holds

One protobuf message `PlatformTile` (engine.proto, T's block), with the field numbers and types stream H's reader
was written to (`src/platform-tile.ts`; contracts.md, "Tiles"): every station whose own position (`Station::pos`,
the position `Place` gives for `st:…`) is in the tile, **whole**: all of its boarding points that a trip calls at,
wherever they lie. Stations in the order of their ids, boarding points in the order of theirs.

| `PlatformStation` | | `PlatformEdge` | |
|---|---|---|---|
| 1 `id` | `st:…`, as `Place.id` | 1 `id` | `Quay.id` |
| 2 `name` | | 2 `sloid` | `Quay.sloid`: the registry id (ATLAS SLOID, DHID, IFOPT), written even where it is the id; "" none |
| 3 `pos` | `Coord` (degrees × 10⁷) | 3 `label` | "7", "H"; "" none |
| 4 `modes` | every `Mode` calling there (packed) | 4 `sectors` | "A-C"; "" none |
| 5 `edges` | | 5 `pos` | `Coord` |
| | | 6 `bearing` | float, whole degrees 0–359, the way the vehicles that stop there travel; absent when unknown |
| | | 7 `level` | float, the floor, 0 street level; absent when unknown |
| | | 8 `precision` | `QuayPrecision`: `EDGE` its own place, `EDGE_AT_STATION` named but placed at the station, `STATION` only the stop is known (a call on a station-level id: no platform is made up) |
| | | 9 `source` | who placed it: `atlas`, `zhv`, `feed`, `osm`, `override`; "" not recorded |
| | | 10 `modes` | the modes calling there (added by T; H's reader passes over it) |

Rules the build applies: a boarding point no trip calls at is left out (and a station with none); a station whose
boarding points all say 0° has no bearings (0° there is the registry's placeholder, as `tools/build_platforms.py`
treats it). Adding a field keeps `pf1` (a reader passes over fields it does not know); a field removed or changed in
meaning is a new format, `pf2`, which an older app passes over.

**Reading it:** H's reader (`readPlatformTile`, `platformTileStations` in `src/platform-tile.ts`) and the generated
code (`fromBinary(PlatformTileSchema, …)` of `src/gen/kante/v1/engine_pb.js`) both read the engine's tiles; the
fixture below is checked with both. How H turns a station into a `SourceStation` (mode from `modes`, `STATION`
points not an edge, `EDGE_AT_STATION` not placed) is in contracts.md and `src/platform-tile.ts`.

**The format before H's numbers.** T's first `pf1` (never served) had a station `mode` of its own, `bearing` as a
whole number and `sloid` left out where it equals the id. H's reader came first, so the engine writes H's layout;
what that costs: `sloid` written out for the 66,390 boarding points whose registry id is their id, +1.45 MB as they
are and +160 kB brotli'd for the country (+9 %); a float bearing is 5 bytes where the number was 3.

### Addresses, hash, answers

- x, y: the web map's grid at zoom 12, as `src/platform-source.ts` `tileOf` computes it. The engine computes the
  tile of a station from the same numbers (degrees × 10⁷ divided by 10⁷) with the same operations in the same order
  (`kante_tiles::tile_of`; a test holds a meridian that is a tile edge), so the tile the app asks for a station by
  its `Place` position is the tile it is in. (Latitude goes through `tan`, `cos` and `log`, which V8 and the C
  library may round differently in the last bit: a station within about 10⁻¹² of a tile row's edge could land in the
  other row. No Swiss station is that close; `tilesOfBox` covers it for areas.)
- **Hash**: the set's version tag, 16 hex digits of the engine's content hash (`kante_core::hash::Hasher128`,
  as the other caches' fingerprints) over the non-empty tiles in grid order (x, then y), each as `z`, `x`, `y`, its
  length and its bytes as they are. No one recomputes it: it only names the path. No time, no hash-map order: the same stops give the same bytes and path on every build and machine (tests:
  `two_builds_give_the_same_bytes_and_path`, also with the stations and boarding points in another order).
- **200**: the tile, `Content-Type: application/x-protobuf`, `Cache-Control: public, max-age=31536000, immutable`,
  `Vary: accept-encoding`; `Content-Encoding: br` when the request accepts it, else `gzip`, else none. The build
  compresses each tile once (brotli 11, gzip 9); nothing is compressed per request.
- **204**: an empty tile of the set (no body; cached as long: it stays empty under that path). There is no index
  file and nothing that lists a country.
- **404** with `Cache-Control: no-store`: a path the engine does not serve now — another hash (an app that read an
  older `GetMeta` asks for a set a newer build replaced), another zoom or format, an unknown kind, a malformed path.
  **What H should do**: on a 404 under a listed path, read `GetMeta` again and use the path it lists now (drop what
  was loaded of the old set: it was right for its set, but the stations of two sets must not be mixed); if the
  meta lists no set, fall back to the Swiss file.
- **400**: x or y not a number, or not a tile of the grid at zoom 12 (0–4095).
- `HEAD` answers as `GET` without the body (same `Content-Length`). CORS and `server-timing` are the API's
  (any origin; the layers round the whole router).

### The store: one file, read in place

`built/platforms.tiles` (`kante_tiles::store`): a magic, the tiles back to back (each as it is, gzipped and
brotli-compressed), an index of 32 bytes a non-empty tile (x, y, offset, three lengths), a small JSON head (kind,
format, zoom, hash, bounds, counts) and a trailer. The build writes the tiles in grid order as it makes them (it
holds one tile and a sort key per station besides the timetable) to a new file and renames it into place; the
server maps it (never copies it to the heap) and finds a tile by a binary search in the mapped index.

Layout (all little-endian): the magic `KTILES` 0x00 0x01; the tiles' bytes; zero padding to 8; the index (`x` u32, `y` u32, `offset`
u64, raw, gzip and brotli lengths u32 each, 4 zero bytes), sorted by x then y; the JSON head; the trailer (index
offset u64, tile count u64, head offset u64, head length u64, `KTILEEND`). A tile's gzip bytes follow its raw bytes,
its brotli bytes follow those. `Store::open` refuses a file whose magic, trailer or index does not add up.

### Fixture

`tools/fixtures/platforms-12-2156-1443.pf1`: tile 12/2156/1443 (Chur and around) of the Swiss build of 14 December
2026, as it is (not compressed): 23,515 bytes (5,277 brotli), 97 stations, 233 boarding points. It has every field:
Chur's tracks with floors (29 boarding points with a floor, 0 included), 96 bearings, 7 sector parts, station-level
points (`STATION`), bus, rail and cable modes, a registry id on every boarding point. H's reader gives 97 stations
and 233 edges, of which 182 become `SourceEdge`s (the `STATION` points are not edges); `Chur` is
`st:Parentch:1:sloid:9000`, mode `train`, its first edge `ch:1:sloid:9000:1:1`, ref "1", registry the same,
source `atlas`. The generated code reads the same stations. The case "no registry id" (`sloid` "") is not in it;
the engine's test `ids_that_are_not_swiss` writes one.

## Against `platforms.bin`: what the app draws today and what the tiles give

`platforms.js` of the repository (the data `platforms.bin` is packed from: 27,433 Swiss stops, ATLAS of the day it
was built) against the tiles of a Swiss timetable built on 14 December 2026 (`timetable-v3`, the shared Swiss raw
data). Tools: a one-off dump of the store's tiles (not kept), and a script that matches each file edge
to the tile quay of the same `platformKey` nearest to it (else the nearest).

**All Swiss stops of the file:**

| | |
|---|---|
| Stops in both | 26,016 (same drawn mode for 25,935) |
| Only in the file | 1,417: 749 bus, 570 cable (chairlifts, ski lifts), 53 boat, 43 rail, 2 tram: stops in ATLAS that no trip of the timetable calls at. By design: the map shows what the planner uses |
| Only in the tiles | 9,531: 9,468 abroad (the Swiss feed's stations in France, Germany, Italy, … with their buses), 63 Swiss stops newer than the file |
| Edges of the stops in both | file 50,507, tiles 58,190 |
| File edge to its tile quay | 48,395 matched by name, 2,112 by place only; median 0.4 m, p90 10.7 m, p95 31.6 m; 1,654 over 50 m |
| Bearings | file 36,216, of which 16,850 guessed from the road beside the stop (OSM, `tools/build_platforms.py`); tiles 17,607 (ATLAS's own only); where both have one, 16,279 of 17,550 within 10° |
| Floors | file 273 edges (OSM `level`, written only when not 0); tiles 1,225 boarding points with a floor, 338 of them not 0. Of the file's 273: 178 have a floor in the tiles too, 174 the same; 95 the tiles lack; 33 matched tile quays have a floor the file lacks |
| Station-level points | tiles: 21,333 boarding points of precision `STATION` (11,383 stations have nothing else, mostly abroad and small Swiss bus stops; 9,950 have one beside their platforms); file: 191 edges "stop position only" |

**The differences, and what to do with each:**

1. **Sector parts of one track.** The timetable splits a track into the parts trains stop at (`…_pf:5A-C`,
   `…_pf:5D-F`), each at the centroid of its sectors; the file has one point per ATLAS boarding point. Luzern: file
   14, tiles 41; Basel SBB 21/35; Bern 23/32. This is most of the 12,158 tile quays no file edge took and of the
   larger distances (Bern 3: 139 m, Genève 5: 173 m: the sector part's centroid against the platform's middle).
   **H:** draw one dot per `label` of a station (the quay with no `sectors`, else the first), and use a part's own
   position when a journey names that quay (it is where that train stops).
2. **Station-level points.** Nearly every station has a quay of precision `STATION` at its own point (trips that
   call at the station's id, without a platform). **H:** draw it only when the station has no other quay (as the
   file's "stop position only"), never as a platform; `placed` false.
3. **Names.** The timetable's platform names win where ATLAS differs: Zürich HB "41/42" and "43/44" (file 42, 44),
   Kleine Scheidegg 3, 21, 11 (file 2, 22, 4), Zürich Flughafen bus bays. `platformKey("41/42")` is "41": **H**
   should match a journey's label against the tile's label as it is before the key.
4. **Bearings from the road** (16,850 file edges, half of the file's bearings) are not in the tiles: the engine
   keeps ATLAS's compass only. The engine has what they were guessed from: the links' side of the street
   (`StopLink.side`: road or track, compass side) and the walk graph's ways. **Proposal:** a later field or the same
   `bearing` filled from the links (keep right: the vehicle travels with the stop on its right) with `source` of the
   bearing said; not done here (the rule needs checking against ATLAS's own, as the Swiss script does).
5. **Floors** come from the links (`links.bin`, OSM `level` of the platform the link step matched to the quay;
   `state::level_f`), the same source as the file's, so where both have one they agree (174 of 178). The four that
   differ are bus and tram stops whose OSM platform and stop position disagree (Zürich Hardbrücke Bahnhof 1 / 2,
   Lausanne Flon −1 / −2). The 95 the tiles lack are mostly unnamed bus and tram edges that the file took from an
   OSM platform the links did not match to a quay the timetable calls at (Zürich Flughafen bus bays −2, Zürich
   Bahnhofplatz/HB −4, Bahnhofquai/HB −3, Lausanne Chauderon −4, Zürich Wiedikon Bahnhof −1, Locarno 3 −2, Zürich Hardbrücke 1
   and 4: 2); the 33 the file lacks are platforms OSM tags but the Swiss script did not reach (Genève 3, 5, 7, 10:
   2, as 1, 2, 4, 6 in both). Floor 0 is written (the file leaves it out): H reads absent as unknown, not as 0.
   A build without `links.bin` (the step's soft input) gives tiles without floors and another hash.
6. **Stops nobody serves** (1,417) are not drawn from the tiles. Ski lifts and chairlifts were drawn from the file;
   they are not in the timetable. If the map should keep them, they are a Swiss add-on's data, not the planner's.
7. **Sector signs and tram marks** (the file's head: 1,052 boarding points with ATLAS sector signs, 245 Basel tram
   stop bars) are not in the tiles. Both are Swiss sources outside the timetable and are keyed by a boarding point's
   position, which the tiles give to the same 10⁻⁵° for ATLAS points. Settled: Swiss stations keep them from the
   Swiss file (fixed size; it does not grow with countries). H may split the two tables out of `platforms.bin` into
   a small file of their own, so that where tiles are listed the 470 kB file is not needed for stations at all.
   Sector signs can move into the tiles (an added `PlatformEdge` field, still `pf1`) once the timetable keeps ATLAS's
   sector points (A: `kante_gtfs::atlas` reads them for the centroids and drops them).
8. **Geometry.** Neither the file nor the tiles have platform outlines: the file's edges are points. The outlines
   the app draws (tram platforms, sector spans) come from the 3D station models (`stations3d`), Swiss only. For
   Germany and Austria the source is OpenStreetMap (`railway=platform`, `public_transport=platform`) through D's
   map caches; `osm-extract.bin` keeps platforms as a centroid with `level`, `refs`, `name`, `ref:sloid`, `uic_ref`.
   **D must keep** for T: `ref:IFOPT` (matches a German or Austrian quay's DHID/IFOPT, as `ref:sloid` does in
   Switzerland), `level`, and, if outlines are wanted, the outline itself (a ring of the way or multipolygon).
   Positions of German quays the feed calls at station level come from zHV (A) or these OSM platforms.

### The 20 stations

File edges / tile quays; distance of each file edge to its tile quay (median, largest); every difference.

| Station (UIC) | Kind | Edges / quays | Distance | Differences |
|---|---|---|---|---|
| Zürich HB (8503000) | rail, underground floors | 24 / 26 | 0.5 m, 10.5 m | 41/42 and 43/44 named so in the timetable (file 42, 44); floors of 31–34 (−4) and 41–44 (−3) the same, 3–18 at 0 (the file leaves 0 out); tiles add the station-level point, 33AB's part and the SZU's 21, 22 (the timetable puts Zürich HB SZU's tracks in this station) |
| Bern (8507000) | rail, sector parts | 23 / 32 | 0.4 m, 139 m | 9 sector parts (5A-C, 5E-H, 1E-H, …) at their sectors' centroids: tracks 1, 2, 3, 13 lie 11–139 m from the file's single point; floors 21–24 (−2) the same in both |
| Basel SBB (8500010) | rail | 21 / 35 | 0.4 m, 0.6 m | 13 sector parts; track 18 named but placed at the station (`EDGE_AT_STATION`) |
| Genève (8501008) | rail, raised | 9 / 10 | 0.3 m, 173 m | track 5 at its sector part (173 m); floor 2 of tracks 1, 2, 4, 6 the same in both, and of 3, 5, 7, 10 in the tiles only |
| Luzern (8505000) | rail, terminus | 14 / 41 | 0.3 m, 0.6 m | 27 sector parts (3B, 3B-D, 3CD, …) |
| Zürich Flughafen (8503016) | rail, underground | 4 / 6 | 0.3 m, 0.5 m | floor −2 of 1–4 the same in both; part 3AB |
| Zürich Flughafen, Bahnhof (8573205) | bus and tram bays | 25 / 17 | 0.5 m, 210 m | the timetable calls at fewer bays and names them differently (A–D in the file are one "E" in the timetable, R is "Q"); the file's unnamed edges have floor −2 and bearings the timetable's quays do not |
| Zürich, Paradeplatz (8591299) | tram | 8 / 8 | 0.5 m, 127 m | one unnamed edge: the tiles' nearest is the station-level point 127 m off |
| Basel, Barfüsserplatz (8500897) | tram (Basel stop bars) | 4 / 4 | 0.4 m, 0.4 m | none in the edges; its tram marks are in the file's head only |
| Bern, Zytglogge (8507110) | tram and bus | 14 / 13 | 0.4 m, 26 m | two bearings guessed from the road (file only); edge K 26 m apart |
| Bern, Huberstrasse (8502905) | bus stop, two kerbs | 2 / 2 | 0.4 m, 0.4 m | none: both kerbs with their opposite bearings |
| Luzern Bahnhofquai (8508492) | boat piers | 4 / 5 | 0.4 m, 0.6 m | pier 7 in the timetable only (`…_gen:missingSLOID_pf:7`, no SLOID) |
| Lugano Centrale (lago) (8505550) | boat | 1 / 1 | 1.0 m | none |
| Zürich Central (Polybahn) (8503499) | funicular | 1 / 1 | 0.5 m | none |
| Kriens (Pilatusbahn) (8508453) | gondola | 1 / 1 | 0.3 m | none |
| Kleine Scheidegg (8507374) | rack railway | 6 / 4 | 4.6 m, 45 m | the timetable's platform names (3, 21, 11) differ from ATLAS's (2, 22, 4); two ATLAS edges no trip uses |
| Lausanne-Flon (8501181) | LEB underground | 2 / 2 | 0.5 m | floor −1 the same in both |
| Basel Bad Bf (8500090) | German station in Switzerland | 10 / 11 | 0.5 m, 0.7 m | floor 1 of 2–11 the same in both |
| Lugano (8505300) | rail | 4 / 7 | 0.4 m, 0.5 m | parts 4A-C, 4DE |
| Luzern, Pilatusplatz (8573022) | bus, nine edges | 9 / 5 | 39 m, 70 m | the timetable calls at fewer points: four unnamed file edges (with ATLAS bearings) are 39–70 m from the nearest tile quay, which has no bearing; the file's E is 55 m from the timetable's D |

## Measurements (Switzerland, 14 December 2026)

WSL on the shared Windows PC (16 cores, load 15–20 from other agents throughout: times are upper bounds). Swiss
timetable of the shared raw data, links from the same build. Tools: the build's own `KANTE_MEM=1` lines,
`/usr/bin/time`, a one-off reader of the store (not kept), and a client that asks the engine for every non-empty tile
over one kept-alive connection.

**The build step** (`kante build --only tiles` on a full Swiss build):

| | |
|---|---|
| Set | 35,547 stations, 69,502 boarding points (none left out: every stop of a Swiss station has a call), 2,415 non-empty tiles, path `/tiles/platforms/c5cd0b05adfb55d2` |
| Time | 1.3 s wall, 11.8 s CPU (brotli 11 on all cores, 256 tiles a batch); 1.3–3.3 s over the runs of the day, 2.6 s as the last step of a full build; 17–26 s when compressed on one core |
| Memory | heap peak 53 MB in the step alone (the timetable and links mapped, a sort key per station, one batch of tiles and their compressed forms), maximum resident 99 MB; 132 MB heap peak as the last step of a full build, with what earlier steps left on the heap. Grows with the timetable's stations only (12 bytes each), not with the tiles written: a batch is written and dropped before the next |
| Same bytes twice | two independent Swiss timetable builds (stream X's and T's, same raw data) gave the same hash; a test checks it with stations and boarding points in reverse order |
| Brotli window | sized to the tile (2¹⁶–2²⁴): with the default 4 MB window the parallel step's heap peak was 613 MB |

**Size** (bytes):

| | as it is | gzip 9 | brotli 11 |
|---|---:|---:|---:|
| All tiles | 7,372 k | 2,264 k | 1,897 k |
| Median tile | 412 | 227 | 224 |
| p95 tile | 13,439 | 3,728 | 3,012 |
| Largest: Genève 12/2117/1453 (248 stations, 851 boarding points) | 84,877 | 22,961 | 18,330 |
| Zürich HB 12/2145/1434 (223 stations, 799 boarding points) | 72,794 | 18,761 | 14,349 |
| Basel SBB 12/2134/1431 | 76,640 | 20,484 | 16,066 |
| Lausanne 12/2123/1448 | 72,700 | 19,859 | 15,586 |
| Bern 12/2132/1441 | 67,308 | 18,297 | 14,662 |
| Luzern 12/2142/1439 | 52,213 | 13,562 | 10,592 |
| Store file `platforms.tiles` (all three forms, index, head) | 11,612,309 | | |
| For comparison: `platforms.bin` (the whole country, what the app loads today) | 470 k | | |
| `platforms.js` (its source) | 2,580 k | 860 k | |

All of Switzerland in tiles is 4.0 times `platforms.bin` (brotli). The tiles hold more (abroad stations of the Swiss
feed, sector parts, station-level points, sources, modes, ids) and the app loads only the tiles of its screen:
Zürich HB's screen at zoom 14 or more touches 1 to 4 tiles, 14–45 kB.

Berlin Hbf and München Hbf are not measured: no German timetable is built yet (A). The Swiss numbers say what to
expect: a tile's size follows the boarding points whose station is in it (Zürich HB's tile: 91 bytes each as it
is, 18 brotli'd, the stations' share included); a city-centre tile of Berlin or München with 1,000–2,000 boarding
points would be 18–36 kB brotli. If that is too much for the first screen, zoom 13 halves it (a later set, `pf1`
at another zoom is another path).

**Compress per request or before?** Per tile on average, on this machine: brotli 1 36 µs (all tiles 2,318 kB),
brotli 4 104 µs (2,102 kB), brotli 5 146 µs, brotli 9 1.9 ms, brotli 11 7.7 ms (1,734 kB); gzip 1 22 µs
(2,249 kB), gzip 6 45 µs (2,068 kB), gzip 9 50 µs. Brotli 11 once at build time is 25 % smaller than what a
server could afford per request (brotli 4) and costs nothing when serving: precompressed it is. The server's
compression layer leaves answers that already have a `Content-Encoding` alone.

**One file or a file per tile?** The 2,415 tiles in three forms as files: 7,245 files written in 0.25 s, 33.9 MB on
disk (9.5 MB of content: a 4 kB block each), `cp -r` 0.24 s; the store: one file of 9.8 MB, copied in 0.02 s (measured on the first layout; the files and the store grow alike). The
store also has one entry in the build's manifest, is replaced by one rename (no reader sees half a set) and is
mapped by the server. One file it is.

**Serving** (engine on the full Swiss build, `--app none`; every non-empty tile asked for, brotli three times,
gzip and identity once; 500 empty neighbours per round):

| | p50 | p95 | max |
|---|---:|---:|---:|
| Tile, brotli (7,245 requests) | 0.21 ms | 0.40 ms | 26 ms |
| Tile, gzip (2,415) | 0.19 ms | 0.40 ms | 2.4 ms |
| Tile, as it is (2,415) | 0.21 ms | 0.36 ms | 17 ms |
| Empty tile, 204 (1,500) | 0.20 ms | 0.36 ms | 4.3 ms |

Client side over loopback; the engine's own `server-timing` rounds to 0.00 ms. The maxima are the busy machine. On
the branch before C's goals 4–6 (first layout): p50 0.11–0.12 ms, p95 0.29–0.59 ms.

**Memory of the engine** (`/proc/<pid>/smaps_rollup`, private dirty = the heap and other private pages; loaded 10 s
after `GetMeta` answers, then after every tile asked for):

| Run | with the store | without it |
|---|---:|---:|
| 1 (all tiles five times) | 99.9 → 100.2 MB | 117.3 → 117.5 MB |
| 2 (all tiles once) | 105.5 → 105.7 MB | 114.3 → 114.4 MB |
| 3 (all tiles once) | 105.9 → 106.1 MB | 115.9 → 116.1 MB |
| On the branch before C's goals 4–6 (first layout) | 357.9 → 364.0 MB | 359.6 → 369.4 MB |

The store adds nothing to the heap: asking for all 2,415 tiles moves private memory by 0.2–0.3 MB, `Meta.tiles`
is a few hundred bytes, and the engine is never larger with the store than without it. (Without it, it was 9–17 MB
larger in three pairs on this base: start-up work that varies, such as the warm-up searches, not the tiles; the
store can only add.) The store's pages count as file-backed memory as tiles are read, at most its 11.6 MB, which the
kernel may drop.

**Swiss gate** (`same.py` against the reference of `main` on 127.0.0.1:8101, 2,170 requests, default geometry
tolerance; this branch rebased on `7bba4e47`, fresh Swiss caches built in WSL on ext4, 19 min, peak 3.3 GB):
1,598 identical, 60 within tolerance, 512 beyond, 0 errors. These are exactly the counts and deviation figures of
J's run 1 of the branch without the tiles (`docs/dach/gate-log.md`, `1f60f84b`: path p50 0.711 m, worst 443.095 m
at `Plan/0286`; `counts.doors` −2; `GetTrip/0107` side "w" → "nw"; `Identify/0028`; `Vehicles/0037`), stream E's
known differences. Nothing more: `GetMeta.tiles` is the only new field (in `same.py`'s `ADDED`), every other
answer is what the branch gave before. Plan latency p50 / p95: reference 119.0 / 653.8 ms, this engine 115.1 /
658.9 ms (busy machine). The tiles build after the rebase (timetable flattened by C) gave the same path as before
it, `8f23c8f420d78fc9` (the first layout). The gate ran with that layout; the move to H's layout afterwards changes
the tiles' bytes only, which `same.py` does not ask for (`GetMeta.tiles` is in `ADDED`).

## `lines` (goal 4): a proposal, not built

`docs/dach/line-modes.md` and `src/line-colors.ts`: the app colours a line from a table generated into the app
(`src/line-color-data.ts`, 39 kB, operator and line number → colour, Swiss operators' own lists and OSM), with an
operator fallback for DB, ÖBB, WESTbahn and FlixTrain. The engine knows no colours: it reads no `route_color` and
`Line` (engine.proto) has none.

A geographic tile set does not fit colours well: a line is not at a place but along many, and the app needs a
line's colour where an answer names it (a journey, a departure board, a vehicle), not where the map is. Proposal:

1. **The colour travels with the line**: `Line` gets `color` and `text_color` (`RRGGBB`, empty when unknown), set
   by the engine from, in order, the colour table (moved from the app into a build input of the engine), the feed's
   `route_color`/`route_text_color` (DELFI has them for some operators, FlixTrain's #73D700 for one) and nothing.
   Answers that carry a `Line` then carry its colour; the app's table and fallback stay as they are for older
   engines. The table's size then grows in the engine's caches, not in the app's first load.
2. A `lines` tile set is only needed if the map draws lines without an answer (a network map of a region): then
   kind `lines` at zoom 12, per tile the lines calling at its stations (operator, name, category, colours), path and
   hash as `platforms`.

Who: A reads `route_color`; I owns the table and the rule; T adds the field or the set once they agree.

## Germany and Austria: what is ready and what is not

- The step and the format take any feed's stations: ids as `Place.id` (`st:de:11000:900003201`), the registry id
  of a quay (DHID, IFOPT) in `sloid`, empty when the feed has none, `source` `zhv`, `feed`, `osm`. A test builds
  German ids. Nothing in the tiles is Swiss but the data.
- Floors come from the links (OSM `level`), so German and Austrian stations get floors once D's map caches and the
  links step cover them. DELFI's `levels.txt`/`pathways.txt` (3,994 stations) are a second source, through A.
- Bearings are ATLAS's only: German and Austrian quays have none until a rule fills them from the links' side of
  the street (difference 4 above).
- Memory and size: the step holds a sort key per station and one batch; the store is read in place. With Germany
  and Austria the store grows with their stops (about 170 bytes per boarding point in three forms), the engine's
  heap not at all.

## What other streams need to know

- **H**: the engine writes `pf1` with your reader's numbers and types (`PlatformEdge.modes = 10` added, passed over);
  your reader decodes the engine's tiles whole (fixture `tools/fixtures/platforms-12-2156-1443.pf1`, a test against
  it is yours to add). `sloid` is written even where it equals the id. The 404/204/immutable answers are as your
  `src/platform-tiles.ts` expects. Still for you: one dot per label (sector parts, difference 1), the timetable's
  platform names against a journey's label (difference 3); floor absent means unknown, 0 is street level. Sector
  signs and tram marks stay in the Swiss file.
- **D**: the step `tiles` is in `manifest.rs` and `build.rs` (last, inputs timetable and, soft, links). For German
  and Austrian floors and outlines keep OSM platforms' `level`, `ref:IFOPT` and, if wanted, the outline.
- **A**: keep ATLAS's sector points in the timetable if sector signs should move into the tiles; German quays
  without a position of their own come out as `STATION` points at the station.
- **G**: everything under `/tiles/<kind>/<hash>/` is immutable for a year (204 included) and may be cached forever;
  404s say `no-store` and must not be cached; a new build has a new hash, so nothing needs evicting by rule.
