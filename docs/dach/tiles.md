# App tiles in the engine (stream T)

Plan, decision 10: data that grows with the covered area is written by `kante build` as small static tiles under a
path named by their content and served by the engine, so the app fetches what its screen shows and its first load
and memory do not grow with the number of countries. The binding parts are in [contracts.md](contracts.md), "Tiles";
this file is how it is done, what a tile holds and the measurements. Code: `kante/engine/crates/tiles/` (grid, store,
platform tiles), `kante/engine/crates/server/src/tiles.rs` (build step, serving, `Meta.tiles`), the messages in
`kante/proto/kante/v1/engine.proto` (stream T's block after `Counts`).

## The `platforms` set

| | |
|---|---|
| Kind, format | `platforms`, `pf1` |
| Zoom | 12 (a tile is about 7 km across at 47° N, 5 km at 54° N) |
| Path | `/tiles/platforms/<hash>`; a tile is `<engine>/tiles/platforms/<hash>/12/<x>/<y>.pf1` |
| Built by | `kante build`, step `tiles` (last), into `built/platforms.tiles`; inputs `timetable.bin` and, for floors only, `links.bin` (a soft input: without it the tiles have no floors) |
| Listed | `Meta.tiles` (`TileSet { kind, path, zoom, format, bounds }`), when the store belongs to the caches the engine loaded (the build's manifest) and has a tile |

### What a tile holds

One protobuf message `PlatformTile` (engine.proto): every station whose own position (`Station::pos`, the position
`Place` gives for `st:…`) is in the tile, **whole**: all of its boarding points that a trip calls at, wherever they
lie. Stations in the order of their ids, boarding points in the order of theirs.

| `TileStation` | | `TileQuay` | |
|---|---|---|---|
| `id` | `st:…`, as `Place.id` | `id` | `Quay.id` |
| `name` | | `sloid` | `Quay.sloid` (registry id; empty where none) |
| `pos` | `Coord` (degrees × 10⁷) | `label` | "7", "H", "" |
| `mode` | one `Mode`: the first of rail (else rack), tram (else metro), boat, funicular, cableway, lift, bus, on demand of the lines calling there; `OTHER` when none | `sectors` | "A-C"; absent when none |
| `modes` | every `Mode` calling there | `pos` | `Coord` |
| `quays` | | `bearing` | 0–359, the way the vehicles that stop there travel; absent when unknown |
| | | `level` | floor, 0 street level; absent when unknown |
| | | `precision` | `QuayPrecision`: `EDGE` its own place, `EDGE_AT_STATION` named but placed at the station, `STATION` only the stop is known (a call on a station-level id: no platform is made up) |
| | | `source` | who placed it: `atlas`, `zhv`, `feed`, `osm`, `override`; "" not recorded |
| | | `modes` | the modes calling there |

Rules the build applies: a boarding point no trip calls at is left out (and a station with none); a station whose
boarding points all say 0° has no bearings (0° there is the registry's placeholder, as `tools/build_platforms.py`
treats it). Adding a field keeps `pf1` (a reader passes over fields it does not know); a field removed or changed in
meaning is a new format, `pf2`, which an older app passes over.

**For H (decoding):** the app's generated code reads it: `fromBinary(PlatformTileSchema, bytes)` from
`src/gen/kante/v1/engine_pb.js`. To a `SourceStation`: `mode` RAIL/RACK → `train`, TRAM/METRO → `tram`, BOAT → `boat`,
FUNICULAR/CABLEWAY/LIFT → `cable`, anything else → `bus`; `ll` = `[pos.lonE7, pos.latE7] / 1e7`. Each quay is a
`SourceEdge`: `ref` = `label`, `key` = `platformKey(label)`, `bearing` (absent → null), `level` (absent → null),
`ll`, `id`, `registry` = `sloid` (empty → absent), `source` (empty → absent), `placed` = `precision === EDGE`
(both `EDGE_AT_STATION` and `STATION` sit at the station's own point). A real tile to test against:
`tools/fixtures/platforms-12-TILE.pf1` (see "Fixture" below).

### Addresses, hash, answers

- x, y: the web map's grid at zoom 12, as `src/platform-source.ts` `tileOf` computes it. The engine computes the
  tile of a station from the same numbers (degrees × 10⁷ divided by 10⁷) with the same operations in the same order
  (`kante_tiles::tile_of`; a test holds a meridian that is a tile edge), so the tile the app asks for a station by
  its `Place` position is the tile it is in. (Latitude goes through `tan`, `cos` and `log`, which V8 and the C
  library may round differently in the last bit: a station within about 10⁻¹² of a tile row's edge could land in the
  other row. No Swiss station is that close; `tilesOfBox` covers it for areas.)
- **Hash**: the first 16 hex digits of the SHA-256 over the non-empty tiles in grid order (x, then y), each as
  `z`, `x`, `y` (u32, little-endian), its length (u64, little-endian) and its bytes as they are. No time, no
  hash-map order: the same stops give the same bytes and path on every build and machine (tests:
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

## Against `platforms.bin`: what the app draws today and what the tiles give

`platforms.js` of the repository (the data `platforms.bin` is packed from: 27,433 Swiss stops, ATLAS of the day it
was built) against the tiles of a Swiss timetable built on 14 December 2026 (`timetable-v3`, the shared Swiss raw
data). Tools: `kante/engine/crates/tiles/examples/tile-stats.rs --dump`, and a script that matches each file edge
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
   Bahnhofplatz/HB −4 and −3, Lausanne Chauderon −4, Zürich Wiedikon Bahnhof −1, Locarno 3 −2, Zürich Hardbrücke 1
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
   Sector signs can move into the tiles (an added `TileQuay` field, still `pf1`) once the timetable keeps ATLAS's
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
