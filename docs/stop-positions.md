# Stop positions and directions (`platforms.js`)

Built by `tools/build_platforms.py` from the ATLAS export plus the OpenStreetMap Switzerland extract (Geofabrik),
via `tools/extract_osm_stops.py`. The figures below are of the 1 Dec 2026 build.

```sh
pip install osmium shapely
curl -LO https://download.geofabrik.de/europe/switzerland-latest.osm.pbf
python3 tools/extract_osm_stops.py switzerland-latest.osm.pbf data/raw/traffic-point.csv data/raw/osm-stops.json
python3 tools/build_platforms.py   # with no arguments it downloads ATLAS and uses data/raw/osm-stops.json when it is there;
                                   # without that file the floor levels are read from the extract (OSM_PBF=FILE or data/raw/osm/)
```

`data/raw/traffic-point.csv` is ATLAS's traffic-point export, "actual date" (opentransportdata.swiss, dataset
`traffic-point-v2`); the extract only needs it to know which stops to keep roads for.

## What the page loads (`platforms.bin`)

`platforms.js` stays the build's output and what the tools read. The page loads the same data packed:
`scripts/build.mts` turns it into `dist/platforms-<hash>.bin` on every build, named by its content so a page only
ever reads its own build's (`src/platform-pack.ts` has the format), and
`src/app/platforms.ts` reads that. The stops are in columns: names as text, numbers as small variable-length integers,
positions as the step from the point before; the whole is zipped by the build (gzip, unzipped with
`DecompressionStream`, or `src/inflate.ts` on a browser without it). 472 kB instead of 842 kB over the wire, and no
2.5 MB script for the browser to parse. Left out: `src` (where a point is not ATLAS's own), which the page does not use.
`tools/test_platform_pack.mts` checks that every stop and edge comes back as it is in `platforms.js`.

The file is unzipped and read in a worker (`src/app/platforms-worker.ts`, built as `dist/platforms-worker-<hash>.js`),
which starts while the file downloads. What comes back to the page is cheap to take in: the columns move without being
copied, the names come as one text with where each starts, the modes as one byte per stop, and the sectors and tram
marks as their JSON, which the page reads when it first needs them or once it is idle. Without a worker (or when it
cannot load) the page reads the file itself, as before.

Its download starts from the `<head>` (`src/inline/early.ts`, `EARLY_PLATFORMS`), with the worker's script, once the
first map view's own files are in, while the page's script and the map start; `src/app/platforms.ts` takes that
answer (and hands it to the worker) when it reads the data (after the first map view has drawn), so the dots are there
about as soon as the map is, not a download later. Only when the first view's tiles were fetched ahead: on an iPhone or
in Safari, in the satellite view, from a link or the introduction, and on a later visit with the service worker, the
data is fetched after the first view as before. A visit that ends before the first view has drawn now downloads it too.
On a later visit whose service worker has the file on the device (`startPlatformsIfKept()`), the data is read (in its
worker) as soon as the map has its style, while the first view draws: nothing has to be downloaded for it, so nothing
competes with the map's files, and the dots are there before the map has finished (measured: ready at 0.68 s instead of
1.36 s, the map as before). After a deploy that changed the file, it waits for the first view as on a first visit.

`PLATFORMS` (`src/platform-index.ts`) reads like a Map of the stops by UIC number, but straight from the file's
columns: a stop is found by a binary search of the numbers and made, with its edges, the first time it is asked for, so
the page does not build 27,000 stops and 52,000 edges the moment the data arrives.

The map gets the dots of the area around the view only (the view and twice its size on each side), not all 52,000,
and a new area when the view leaves it.

## What changed against the previous `platforms.js`

Official ATLAS positions and directions are kept as they are. The build only adds data where ATLAS has none,
and marks every point that is not fully official with a 6th field `src`:

| `src` | Meaning | Points |
|---|---|---|
| (none) | position and direction from ATLAS | |
| `o` | position from an OSM stop pole (the stop has no ATLAS boarding point) | 116 poles at 113 stops |
| `b` | direction estimated from the road beside the point, not official | 17,178 |
| `s` | no boarding data anywhere: only the stop's own position, **not a place to stand** | 392 stops |

- Stops whose points all say 0° (290 stops): 0° is a placeholder, now treated as no direction.
- Bus stops with two or more points but a missing direction: **10,331 → 5,567**.
- Floor levels (275 platforms) and all official positions are unchanged. Exceptions: one level that OSM changed since
  the last build, and a few stops that differ because today's ATLAS export is newer.

### How a direction is estimated
Nearest road (bus) or road / tram track (tram stop) within 25 m of the point. On a one-way road it is the
one-way direction; otherwise it is the direction that has the point on its right (traffic keeps right). No answer when
the point lies within 1.5 m of the road's centre line or two roads that run different ways are equally close (a
junction). The estimate is also dropped when a two-point stop would then have both points facing the same way.

## Checks

**Against official directions** (printed by every build): of 19,297 points with an official direction, 13,321 get an
estimate and 90.8 % of those are within 60°. On a sample of the misses, many of the "errors" were official directions
pointing across the road into a field or building, so this understates the rule.

**Pair test** (the 5,154 two-point bus stops with opposite official directions, 10,308 trips): the estimate picks
the right point for **96.1 %** of the trips it decides (279 wrong). The app's keep-right fallback is wrong for
13.5 %. It stays silent for 30.7 % of trips, where the app falls back as before.

**OSM pole positions** against official points, at stops that have both: median 5.8 m apart, 88 % within 15 m.
At the 113 filled stops the poles sit a median of 12 m from the old stop position (up to 233 m).

**Blind check on aerial photos** (swisstopo SWISSIMAGE, 65 random points, 4 reviewers who did not know a point's
source; "decided" leaves out "unclear"):

| Group | n | Position at a stop or kerb | Direction correct (of decided) |
|---|---|---|---|
| A: new OSM poles | 12 | 12 (1 with visible stop marking) | 3 of 3 |
| E: the old stop-only points those replace | 12 | 11, 1 on a roof 20 m from the bus bay | – |
| B: official point, estimated direction | 26 | 25 (1 in a car park, an ATLAS position) | 22 of 25 (1 reversed, 2 across) |
| C: official point, official direction (control) | 15 | 15 | 11 of 13 (1 reversed, 1 across) |

Estimated directions do about as well as official ones (88 % vs 85 % on this small sample). Bern, Mittelstrasse
(8571358) now has estimated directions 314° and 137°; both match the kerb side on the photo.

## Not done
- Stops where ATLAS has one point but OSM shows poles on both sides: the missing side is not added.
- ATLAS positions are not corrected (one sample point sits in a car park).
- The page does not show `src` yet (task A of the handoff: label `estimated` / `unknown`); `platforms.bin` would need
  it added first.

## Platforms from the engine's tiles

For non-Swiss regions (and Swiss stops missing from `platforms.bin`, or if the file fails to load), the app reads
static `pf1` tiles ([engine-contract.md](engine-contract.md)) via `PlatformSource` in `src/platform-tiles.ts`
(`filePlatformSource` + `tilePlatformSource`, coordinated by `src/app/platforms.ts` via `sourceFor`).

- **File-first precedence**: `platforms.bin` comes first for Swiss UICs (it still supplies inferred road bearings,
  sector signs, tram marks, Scan/AR/3D stops). Views covered by the file request no tiles automatically so Swiss first
  load is unchanged; tiles load on demand (tap, board by key, or views without file stops, clamped to 4 km + 50% margin).
- **Dots & matching**: `dotEdges()` collapses sector parts of one track into one dot carrying all boarding-point `ids`;
  non-sector duplicates stay separate. Departures match tile edges by `id`, then exact `label` (`"41/42"` != `"41"`),
  then `platformKey` (`edgeNamed()`). Journeys use `Quay.pos` directly. `openBoardById()` falls back to
  `KANTE_BOARD.station()` when no tile/file has the station. Tested by `tools/test_platforms.mts` (incl. Chur `pf1` fixture).
- **Precision outside Switzerland**: `EDGE` -> labelled platform dot & platform walk; `EDGE_AT_STATION` -> station dot
  with platform on each departure; `STATION` -> unlabelled station dot ("Platform or bay unknown"). Swiss-only services
  (formation/occupancy) gate on `feedHas(ride.feed, …)`.
- **Boarding-point word (`src/platform-word.ts`)**: `platformWordOf()` uses `Quay.noun` (`TRACK` -> Platform, `BAY` ->
  Bay, `PIER` -> Pier), falling back to vehicle kind only when unspecified.
