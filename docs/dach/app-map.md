# The app's map beyond Switzerland (stream G)

What the map does once the engine covers more than Switzerland, how it was measured, and what is left.
The choice of the second base map is argued in [basemap-check.md](basemap-check.md); the plan is [plan.md](plan.md).

Switzerland alone stays a configuration of its own: while the engine's meta lists no other region, the page builds
the style it always built (122 layers, swisstopo's tiles by their own addresses), contacts no new host, and draws
the same pixels (compared below).

## Which regions

`src/regions.ts` (stream X) holds the regions the engine's meta names. `src/map-regions.ts` is what the map makes of
them: the bounds the map can be moved in, the first view, where a location or a pin counts, the wording
("outside Switzerland" becomes "outside the area covered"), and `swissOnly()`.

- The regions of the last visit are kept on the device (`mapRegions`), so the next visit starts with them before
  the meta answers. `src/app/map.ts` hands every meta in (`KANTE.onMeta(metaRegions)`).
- For a test: `?regions=ch,de,at` in the address, or the same list under `mapRegionsTrial` in localStorage. The
  second exists because any question in the address makes the page start as it does for a link (no first tiles
  fetched ahead, add-ons loaded at once), which is not what a visit is timed as. The tools in `tools/perf/` take
  `--regions ch,de,at` and set it.

## One base map from two tile sets

swisstopo's tiles end at the border of Switzerland and Liechtenstein at every zoom. Beyond, the map is drawn from
OpenFreeMap's tiles (OpenMapTiles' schema, which swisstopo's schema is derived from). The style is one style
(`src/map-outside.ts`, `withOutside()`); from the bottom:

1. the background;
2. the outside ground: swisstopo's own fill and line layers, copied onto the outside source (`out_…`);
3. `swiss_ground`: a fill in the shape of Switzerland and Liechtenstein in the background's colour, from the
   polygons swisstopo's own tiles carry (`administrative_unit`), so it ends exactly where swisstopo's data ends;
4. swisstopo's fills and lines, as they are;
5. the outside names and icons;
6. swisstopo's names and icons.

The outside layers are swisstopo's layers and not a second style, so both sides look alike, there is one icon sheet
and one glyph address (swisstopo's), and the dark map's rules (`src/map-style.ts`) apply to both by the layer's
name without its prefix. 48 layers are added, the mask among them (170 in all; 171 with the outside buildings of
the tilted map).

Where the two schemas differ, the copy is adapted (`outsideLayer()`):

| swisstopo has | outside |
| --- | --- |
| `is_route` on the main roads and tracks | stood in for by the road's class, and a track that is not a siding |
| a place's `population` | from OpenMapTiles' `rank` |
| stops as `railway_station`, `subway_stop` | `station`, `subway` (by `class` and `subclass`) |
| woods and green under its own names | OpenMapTiles' `wood`, `garden`, `village_green` added |
| roads being built as a state of a road | classes of their own outside: left out, or they would be drawn as roads |
| contour lines, spot heights, dams, hazard areas | left out: the outside source has none |
| `direction`, `ele` always set | read with a default |

Three things are deliberately not as swisstopo's style has them, outside only:

- **Stations before town names.** swisstopo's order lets a town's name win over its station's. In Konstanz that hid
  the station at zoom 14. The outside stop layer is moved above the other icons and sorts stops first.
- **No castles.** OpenStreetMap has 293 "castles" in Vienna (palaces); they crowded the stops out.
- **Buildings and names of a border tile inside Switzerland are taken out** (`src/vector-lines.ts`
  `withoutInside()`), by the same polygons: a fill cannot hide a name, and houses would be drawn twice.

### Which tiles are fetched

The style names both tile sets by schemes of the app's own (`swissbase://`, `outbase://`, and `swissphoto://` for
the satellite photos); `src/map-tiles.ts` answers them. A table of the border at zoom 14 (`src/map-border-data.ts`,
1.4 kB compressed, made from swisstopo's zoom 8 tiles by `tools/build-map-border.mts`) says for every tile whether
it is inside, outside or on the border. A tile the other base map covers whole is answered empty at once, without a
request; the others are fetched from their real addresses, so the browser's cache, the service worker and the
first tiles the `<head>` fetches ahead are what they were.

Tile requests of one page at 390 × 844, zoom 14 (counted in the browser, `?regions=ch,li,de,at`):

| place | swisstopo base tiles | OpenFreeMap tiles |
| --- | --- | --- |
| Bern | 20 | 0 |
| Berlin, Munich, Hamburg, Vienna, Innsbruck | 0 | 12 (and its TileJSON once) |
| Konstanz / Kreuzlingen | 14–18 | 6–8 |

Nothing is drawn twice: `queryRenderedFeatures` gives no `out_` feature south of the border at Konstanz and Basel
at zooms 12–15. (`querySourceFeatures` does list Swiss stations in an outside border tile: they are in the tile's
buffer, which is not drawn.)

### The source can be changed

`src/map-outside-source.ts` is the one place that names OpenFreeMap: its TileJSON, its highest zoom and its credit.
Another set of tiles in OpenMapTiles' schema (our own, later) is a change there, in `tools/test_hosts.mts` and in
`docs/external-services.md`. The TileJSON is read at run time because OpenFreeMap's tile address changes weekly; a
404 on a tile makes the page read it again once.

### Satellite

swisstopo's photos are of Switzerland and Liechtenstein. Measured on its WMTS: beyond the border a strip of
photos, then a coarse satellite picture to about zoom 12 between 4.22–11.6°E and 45.09–48.92°N, then white tiles
of 668 bytes, and HTTP 400 further out. So the satellite view shows the photos in the tiles swisstopo's data is
in and **the plain map of the current theme everywhere else**; a photo tile beyond is answered see-through without
a request (Berlin and Friedrichshafen at zoom 13: no request to `wmts.geo.admin.ch`). The seam follows the tiles,
not the border: on the border the photo's own strip beyond it shows up to the tile's edge. No second imagery
source was added.

## What reads the tiles

Everything that read swisstopo's tiles itself now reads both, by the place:

- `baseSources(kind)` in `src/app/map.ts`: the style's sources that carry a layer (`transportation`, `building`),
  swisstopo's first. The tunnels' look (`xray.ts`), the station ghosts, the journey's rails (`journey-map.ts`), the
  introduction's houses and the live vehicles use it.
- `baseLines()` in `src/map-tiles.ts`: the roads and rails of a zoom 14 tile from swisstopo, from the outside
  source, or from both on the border (the outside lines cut at Switzerland's polygons). The lines' worker and the
  page share it.
- `inSwissData(ll)`: whether a place is inside swisstopo's data, so that what the outside tile has there is not
  read either.

At zoom 16 with live vehicles on, the lines' worker laid 28 ways at Bern with the regions on (25 with Switzerland
alone: the same tiles, counted at another moment), 5 at Konstanz from one border tile, and answered 4 of 4 tiles
at Berlin with no failure.

## Tilted

- **Terrain** is Mapterhorn's everywhere already. Its credit outside Switzerland names Mapterhorn and the models
  it lists; Switzerland alone reads as before (`src/app/terrain.ts`).
- **Buildings** outside are OpenFreeMap's footprints raised by `render_height` (`src/app/buildings-outside.ts`):
  blocks with flat roofs, in the colours of the Swiss models, under the same setting. swisstopo's 3D buildings stay
  inside Switzerland; on the border each side draws its own.
- The hillshade lies over the outside roads and water as it does over swisstopo's.

## The service worker and the hosts

`src/sw/sw.ts` keeps the outside tiles in a store of their own (250 tiles, 14 days) and the TileJSON with the
static files. `tools/test_hosts.mts` lists `tiles.openfreemap.org` as contacted, and `openfreemap.org` and
`www.openmaptiles.org` as named (the credit's links). `docs/external-services.md` has the row.

## Measurements

All on one Windows desktop (RTX 5080) that other work kept at 100 % processor load throughout, in headless
Chromium 1248 at 390 × 844, pixel ratio 2. "Before" is the branch one commit before this stream's first
(`bb829218`); "after" is this stream's work with what streams I and X landed meanwhile. Both are release builds
served by a static server with gzip on 127.0.0.1. Numbers differ by 5–10 % between runs of the same build; read
small differences accordingly.

### The same pixels in Switzerland

The canvas alone, before against after, at the same view (`node shot.mjs --canvas`, compared pixel by pixel):

| view | pixels that differ |
| --- | --- |
| Bern, zoom 14, light and dark, regions on | 0 |
| Bern, zoom 14, Switzerland alone | 0 |
| Zürich HB, zoom 16, light / dark | 0.07 % / 0.11 %: one 43 × 43 px box, a tunnel portal's icon that came later |
| Kreuzlingen, zoom 14, light / dark | the Swiss side identical; Germany filled in (25.6 % / 30.5 % of the picture) |

### First load

`tools/perf/map-load.mjs <url> [runs] [--at …] [--regions ch,de,at]`: a first visit, 9 Mbit/s, 60 ms, processor
four times slower; until the style and all its tiles are drawn. Medians.

| | drawn | bytes | requests | runs |
| --- | --- | --- | --- | --- |
| Bern (no place remembered), before | 3440 ms | 2004 kB | 44 | 10 |
| Bern, after, Switzerland alone | 3406 ms | 2018 kB | 45 | 10 |
| Bern, after, with Germany and Austria | 3824 ms | 2018 kB | 45 | 6 |
| Bern remembered (zoom 15), before | 3808 ms | 2115 kB | 45 | 3 |
| Bern remembered, after, with Germany and Austria | 4061 ms | 2086 kB | 45 | 3 |
| Konstanz remembered | 4173 ms | 1928 kB | 45 | 3 |
| Berlin remembered | 4063 ms | 2323 kB | 44 | 3 |
| Vienna remembered | 4407 ms | 2876 kB | 45 | 3 |

- **Switzerland alone: no change** beyond 14 kB (the border table and the regions in the page's scripts).
- **With the regions on, Bern is 250–400 ms slower** (about a tenth) for the same bytes and requests: the style is
  half as long again, and MapLibre asks the page's thread for each tile instead of fetching it in its worker.
  Not fixed. What would be tried first: answering the schemes in MapLibre's workers (`importScriptInWorkers`).
- Berlin and Vienna are slower than Bern because the tiles are bigger (230–300 kB each at zoom 14 in Berlin's
  centre against 140–150 kB for swisstopo's). They were 460 and 700 ms slower still while the outside TileJSON
  was asked for only once MapLibre's code was in; it is now asked for with the style when the remembered view needs
  it (`src/inline/early.ts`).

Sizes of what every visit loads (bytes, gzip): the page 36 594 → 38 295, of which the `<head>`'s script
2471 → 3983; the lines' worker 4596 → 7700; the service worker 3705 → 3904; all scripts together
523 kB → 538 kB (streams I and X in it).

### Tilting and moving

`tools/perf/tilt-bench.mjs --throttle` at Bern station (first tilt, until the station's files are in; medians of
3, two rounds):

| | done | page thread busy | station files |
| --- | --- | --- | --- |
| before | 11.1 s / 10.2 s | 14.5 s / 13.9 s | 127 kB |
| after, Switzerland alone | 11.3 s / 11.7 s | 15.0 s / 9.8 s | 127 kB |
| after, with Germany and Austria | 11.3 s / 11.2 s | 14.7 s / 14.7 s | 127 kB |

`tools/perf/interaction.mjs --only map [--map-at lng,lat]` (pans, zooms, a first tilt; median frame time in ms,
3 runs, no throttling; the tilt is a first tilt and is mostly loading):

| | pan | zoom | tilt |
| --- | --- | --- | --- |
| Bern, before | 33.3 | 33.3 | 283 |
| Bern, after, Switzerland alone | 33.3 | 33.3 | 317 |
| Bern, after, with Germany and Austria | 33.3 | 33.4 | 450 |
| Berlin | 33.3 | 33.3 | 117 |
| Vienna | 33.3 | 33.3 | 183 |

With the processor four times slower the tilt's median was 567 ms before, 583 ms after and 567 ms with the
regions on, so the 450 ms above is taken for noise.

The settled tilted map turning 120° in 6 s at zoom 16.3, pitch 60 (a script of this stream's, outside the
repository; frames per second, two runs, processor four times slower):

| Bern before | Bern after | Bern with the regions | Berlin | Vienna |
| --- | --- | --- | --- | --- |
| 35.5 / 29.0 | 27.7 / 28.6 | 26.5 / 25.8 | 33.4 / 35.6 | 28.9 / 29.3 |

Unthrottled all five ran at the screen's limit (217–235). The JavaScript heap then was 129–161 MB in Bern before
and after, and 80–140 MB in Berlin and Vienna.

**Not measured:** a real phone. The graphics card here is far from a phone's; the figures above compare builds,
they do not say what a phone reaches.

## Looked at in the browser

Screenshots are kept outside the repository (`dach-data/shots/g/` on the machine that made them): Basel/Lörrach
and Konstanz/Kreuzlingen at zooms 12–16, light and dark; Berlin, Munich, Hamburg, Vienna and Innsbruck at zoom 14;
the tilted map in each of them and in Bern, Basel and Konstanz; the satellite view at Konstanz, Friedrichshafen and
Berlin and of the whole area; zooms 5, 7 and 9.

## What is left

- The slower first load in Switzerland once the regions are on (above).
- A tap on a stop outside Switzerland: the outside stops have a name and a kind but no station number.
  `outsideStopLayers(style)` in `src/map-outside.ts` names their layers for stream H; `src/app/platforms.ts`
  already takes every layer on the `poi` source layer.
- No relief shading beyond the border on the flat map (swisstopo's relief tiles end there too); the tilted map
  has Mapterhorn's.
- Outside buildings are blocks: no roof shapes, and no station models.
- The service worker's rules for the outside host have no test of their own.
- Once, in a tilted view of Konstanz, the console had "Style is not done loading" from `addSource`; it did not
  come again in either build.
- Low zooms outside are sparse (rivers, borders, the largest towns), as swisstopo's style is for Switzerland.
