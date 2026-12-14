# The app's map beyond Switzerland (stream G)

What the map does once the engine covers more than Switzerland, how it was measured, and what is left.
The choice of the second base map is argued in [basemap-check.md](basemap-check.md); the plan is [plan.md](plan.md).

Switzerland alone stays a configuration of its own: while the engine's meta lists no other region, the page builds
the style it always built (122 layers, swisstopo's tiles by their own addresses), contacts no new host, and draws
the same pixels (compared below). With more regions, a view inside Switzerland still has that very style: the map
beyond the border comes into it only when the view comes near the border (below), so that a user in Bern does not
pay for the map of Berlin.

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

### In the style only near the border

With more regions than Switzerland the map still starts with swisstopo's style as it came: 122 layers, the same
sources, their tiles fetched by MapLibre's worker from swisstopo's addresses. The outside source, its 47 layers and
the mask come into the style when the view, with half a view more on every side, touches a tile that is not whole
inside swisstopo's data (`nearBorder()` and `reach()` in `src/app/map-view.ts`, by the border table: `allInside()`
in `src/map-border.ts`). That is looked at for the first view, ten times a second while the map moves, at the end of
a move, and when the regions change. From then on the outside map stays in for the visit.

The credit line under the map names the sources of what the view shows, of those the style has (`credit()` and
`basesInView()` in `src/app/map-view.ts`, looked at with the same moves): swisstopo where the view has a tile of
its data (its base map, and its photos in the satellite view, which are shown in those same tiles), the outside
source's credit (OpenFreeMap, OpenMapTiles) where that source is in the style and the view has ground beyond
swisstopo's data, and OpenStreetMap with either (both base maps are made of its data). By the border table's own
tiles, whatever the zoom (`sidesIn()` in `src/map-border.ts`): a view of Bern, from near or far, reads
"© swisstopo · © OpenStreetMap" (the line `index.html` has, which is then left as it is), one of Konstanz or of the
whole country names all, one of Berlin "© OpenStreetMap · OpenFreeMap · © OpenMapTiles". Until stream H's change
after the run against the three-country engine, the line kept swisstopo everywhere and added the outside source
for the rest of the visit.

It joins in place: the source and the layers are added to the style that is shown, each layer where the whole
style has it (`join()`). swisstopo's sources are untouched, so none of their tiles is fetched or laid out again.
What that costs the move that brings it, and that the result is the style a view opened at the border gets, is
under Measurements.

Why not from the start: the 48 layers cost every first view in Switzerland time on the page's thread and in the
workers, and 1.8 MB of heap, for nothing (the profile under Measurements).

### Which tiles are fetched

A table of the border at zoom 14 (`src/map-border-data.ts`, 1.4 kB compressed, made from swisstopo's zoom 8 tiles
by `tools/build-map-border.mts`) says for every tile whether it is inside, outside or on the border.

swisstopo's sources keep swisstopo's addresses in the style. Once there are more regions, each request for one of
their tiles is looked at as it is made (`transformRequest`: `baseRequests()` in `src/map-tiles.ts`):

- a tile whole inside goes on untouched, fetched in MapLibre's worker as in an app for Switzerland alone;
- a tile on the border or outside is handed to the app (`swissbase://`): outside it is answered empty at once,
  without a request; on the border the page fetches it from its real address and reads Switzerland's polygons
  from it, for the outside tile of the same address;
- a photo outside, or below zoom 6, is answered see-through (`swissphoto://`).

The outside source is the app's own from the start (`outbase://`): a tile whole inside Switzerland is answered
empty at once, the others are fetched from OpenFreeMap. Every tile that is fetched is fetched from its real
address, so the browser's cache, the service worker and the first tiles the `<head>` fetches ahead are what they
were.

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

### The view selected, the view drawn, and the styles

`main` brought an optional bar at the bottom (Settings › "alternative settings", off by default) with previews of
the views under the finger, and a reveal of the satellite view: the map's colours stay, as a picture over the map,
while the photos load under it, then fade out (`src/app/map-bar.ts`, `src/app/satellite-reveal.ts`). For that it
tells the view selected (`mapView`: what the menu and the bar show and the device keeps) from the view drawn
(`displayView`: a preview, or a style still loading). This branch had made the styles functions of the theme, with
the outside map in once the view has come near the border. The two are one model in `src/app/map-view.ts`:

- `wanted()` is the only place that chooses a style: for the **view drawn**, the style **of the theme**, **with or
  without the outside map** (`plainStyle(theme)`, `satelliteStyle(theme)`). The theme, a change of the regions, a
  preview, the reveal and the join all set or add to the style through it. `main`'s one satellite style object is
  gone; "the map shows the satellite view" is `shown.photos`.
- The reveal loads swisstopo's satellite style as it came and waits for its photo source. The style drawn has that
  source untouched, so the wait holds with the outside map in; a photo tile beyond swisstopo's data is answered
  see-through on the device, so nothing there can fail or hold up the reveal.
- The outside map joins in place (`join()`) also while a preview or a reveal is up: the picture over the map is not
  part of the style, the reveal waits for the new source's tiles like for any other. The one thing the joined style
  changes in a layer the map already has is the satellite view's ground (the plain map's land beyond the photos, not
  the grey they lie on); `addMissing()` sets it. Before, a satellite view opened inside and moved to the border kept
  the grey ground beyond the photos.
- **Where there are no photos** (Berlin) the satellite view is the plain map of the theme, as it was on this branch
  before, and the view stays selected: it is a choice for the map, not for the place, and moving back to
  Switzerland shows the photos. The reveal there has nothing to wait for and ends with the map's next rest; no empty
  map, no spinner that stays. Nothing tells the user why the map looks the same (`later.md`).

Looked at once in the browser on the merged build (`npm run build`, desktop Chromium as a phone, touches on the bar,
regions `ch,de,at`; no timing, by the owner's decision): in Bern, Konstanz and Berlin, light and dark, a held
preview of the satellite view, back along the bar to the map, a tap for the reveal, a tap back. All as expected:
the preview asks for nothing in its first 1.5 s, shows the photos without changing the selection, the map comes
back; the reveal ends, the view is kept. Bern: 122 layers and no outside source before, during and after. Konstanz:
photos inside, the plain map beyond in the theme's colours. Opened inside (west of Kreuzlingen) and moved to Konstanz
while the picture was up: the outside source and its 47 layers came in place, no style set between the start of the
reveal and its end, the fade ran. With the setting off: no bar, the Views choice as before; 15 of 18 screenshots
are the same file as from the build before the merge, the other 3 differ by a toast of the test browser ("Location
is blocked") caught at another moment.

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

### Relief shading on the flat map: off, on both sides

An earlier version of these notes said the flat map lacks relief shading beyond the border. It lacks it on both
sides: since `3c712103` the style has neither of swisstopo's shading layers (`hillshade_grey`, `hillshade_yellow`
are taken out in `terrainStyle()`), and the terrain model's shading (`terrain-shade`) is at zero while the map is
flat. What the Swiss side has and the other has not is swisstopo's drawing of rock and scree, which reaches a
little beyond the border and for which the outside source has no data.

What shading from the terrain model would cost on the flat map was measured all the same (a script of this
stream's: the page flat at the place, then a 4 s pan, three times without and with the shading in turn, processor
four times slower, the machine at about 20 % load):

| place | terrain requests before the first rest | after it (as today, for a later tilt) | frame, without → with | MapLibre's time in a frame |
| --- | --- | --- | --- | --- |
| Berlin, zoom 14 | 0 | 20, 1119 kB | 5.9–6.0 → 5.8–6.0 ms | 5.2–5.7 → 5.3–5.6 ms |
| Munich, zoom 14 | 0 | 18, 1157 kB | 5.6 → 5.6–5.8 ms | 4.4–4.7 → 4.3–5.3 ms |
| Innsbruck, zoom 13 | 0 | 25, 3271 kB | 5.6 → 5.6 ms | 4.3–4.7 → 4.3–4.5 ms |
| Bern, zoom 14 | 0 | 18, 1609 kB | 5.6–5.8 → 5.6–5.7 ms | 4.3–5.0 → 4.3–4.9 ms |

So it would cost no request and no byte (the terrain's tiles are fetched 1.5 s after the first rest anyway, for
the tilt) and nothing that can be measured on this desktop's graphics card; what it costs a phone's is not
measured. It is left off because it is not a gap of the map beyond the border: switched on outside only, the two
sides would differ along the whole border; switched on everywhere it changes every view, the Swiss ones too
(63–90 % of the pixels at Berlin, Innsbruck, Interlaken and Feldkirch; pictures with and without in
`dach-data/shots/g/shade/`), which undoes a choice made for the Swiss map and is not this stream's to make. If it
is wanted, it is the value of `'hillshade-exaggeration'` while flat, set in `terrainStyle()` and `syncTerrain()`
(`src/app/terrain.ts`).

## The service worker and the hosts

`src/sw/sw.ts` keeps the outside tiles in a store of their own (250 tiles, 14 days) and the TileJSON with the
static files. `tools/test_hosts.mts` lists `tiles.openfreemap.org` as contacted, and `openfreemap.org` and
`www.openmaptiles.org` as named (the credit's links). `docs/external-services.md` has the row.

`tools/test_sw.mts` runs the worker against a cache and a network of the test's own and checks its rules for the
outside host:

- a tile is fetched once and then answered from the store without a request for 14 days; after that it is still
  answered at once and fetched again for the next time;
- without a connection, or with the host answering 503, 404 or 500, a kept tile is answered and stays (also one
  past its 14 days); a tile that is not kept fails as it would without the worker, and the map draws without it;
- a failed answer or one that cannot be read is never kept; the store is cut back to 250 tiles; swisstopo's store
  is not touched by any of it, and a new version of the worker keeps both;
- the TileJSON is answered from the static store at once and fetched again every time (the tiles' address in it
  changes weekly); offline or with the host failing the kept one is answered, so the kept tiles can be found;
  asked for anew after a tile was gone, it is left to the browser.

## When the outside host is down

The Swiss map must not notice. In Switzerland it cannot: the outside source is not in the style, and the host is
never asked. On the border (`src/map-tiles.ts`):

- a host that refuses or fails: the outside tiles fail and are drawn empty, swisstopo's side is whole, and the
  host is asked again at the earliest 15 s later, not once for every tile;
- a host that takes the request and never answers: the TileJSON is given 6 s and a tile 10 s to its first byte,
  and then fails as an error of its own. (MapLibre takes an `AbortError` for a request it gave up itself and leaves
  the tile waiting for ever: the map then never comes to rest, and the page does not start what waits for the
  first view, the platforms among it. That was the first version's fault, found by the check below.)
- the `<head>`'s early request for the TileJSON is waited for 3 s at most;
- the roads and rails of a border tile (`baseLines()`) are swisstopo's half alone when the outside half fails.

`tools/perf/outside-down.mjs <url>` checks it in the page, with the host refused, answering 503 and silent, in Bern
and in Konstanz (regions on; release build, headless Chromium):

| | Bern | Konstanz |
| --- | --- | --- |
| host refused | draws, rests, 0 requests to the host | swisstopo's side drawn (583 features), rests in 0.6–0.7 s, the host asked once |
| host answers 503 | the same | the same (0.4–0.8 s); the host back: the map beyond drawn (364 features, 5 requests) |
| host silent | the same | swisstopo's side drawn, rests after 6.3–6.7 s (the TileJSON's 6 s), the host asked once |

No script failed in any of them, and the platforms started in all. `tools/test_map_border.mts` has the same rules
without a browser (the back-off, the silent host with a clock of the test's own).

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

The style with the outside map in from the start (`7af21e68`) against the one it joins near the border, regions
on, light and dark: Bern zoom 14, Zürich HB zoom 16, Kreuzlingen zoom 14, Basel zoom 14, Konstanz zoom 15: 0
pixels differ in all ten. The tile requests are the same too (Bern 20 of swisstopo's and none of OpenFreeMap's,
Kreuzlingen 14 and 6, Basel 18 and 6, Konstanz at zoom 15 8 and 4). In Bern the style has 122 layers and no
outside source; moved to Konstanz it has 171, as when opened there.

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
- **With the regions on, Bern was 250–400 ms slower** (about a tenth) for the same bytes and requests in the build
  this table was measured on (`7af21e68`, the outside map in the style from the start). Found and removed: the
  next section.
- Berlin and Vienna are slower than Bern because the tiles are bigger (230–300 kB each at zoom 14 in Berlin's
  centre against 140–150 kB for swisstopo's). They were 460 and 700 ms slower still while the outside TileJSON
  was asked for only once MapLibre's code was in; it is now asked for with the style when the remembered view needs
  it (`src/inline/early.ts`).

Sizes of what every visit loads (bytes, gzip), before → now: the page 36 594 → 38 326, of which the `<head>`'s
script 2471 → 3999; the lines' worker 4596 → 8024; the service worker 3705 → 3904; all scripts together
523 kB → 547 kB (the other streams' work in it).

### Bern with the regions on: the cause, and after its removal

**The profile.** A CPU profile of the throttled first load in Bern (Chromium's tracing with V8's sampler, the
release build of `7af21e68`, five loads without the regions and five with, 9 Mbit/s, processor four times slower,
the machine at 90–100 % load from other work; a script of this stream's sums the samples per thread and function
through the source maps). The page's thread was busy 2863 ms without and 3100 ms with the regions (+236 ms), the
workers together 382 and 489 ms (+107 ms). Where the difference is:

| | without | with | |
| --- | --- | --- | --- |
| MapLibre making the style's layers on the page (`createStyleLayer`, under `Style._load`) | 148 ms | 232 ms | +84 |
| the frames until the map is drawn (painter +32, label placement +22, the tiles' bookkeeping +15) | 1423 ms | 1486 ms | +63 |
| the app building the style (`withOutside()` among it) | 23 ms | 46 ms | +23 |
| messages between the page and the workers (the longer style sent over, tiles relayed) | 80 ms | 102 ms | +22 |
| the workers: each tile laid out against more layers (+54), the layers made again there (+21) | 382 ms | 489 ms | +107 |

So the cause was the 48 layers being in the style at all: made on the page, made again in every worker, and gone
through for every tile and in every frame, though no tile in Bern has anything for them. It was not the icon
sheet (there is one, swisstopo's), not the outside TileJSON (not asked for in Bern) and not the tiles answered
empty (none is asked for in Bern); the tiles relayed through the page's thread were a small part (the messages'
+22 ms). An unminified build adds MapLibre's validation of the longer style (+70 ms), which a release does not
run.

**Removed** by keeping the outside map out of the style until the view is near the border (above), and by
leaving swisstopo's tiles to MapLibre's worker wherever the border is not in them.

**After.** Interleaved runs in Bern, one of each build in turn, the order moved on by one each round:
`tools/perf/map-load.mjs` (a first visit, 9 Mbit/s, 60 ms, processor four times slower, until all tiles are
drawn), then the settled tilted map turning 120° in 6 s at zoom 16.3, pitch 60, processor four times slower
(frames per second, the time MapLibre takes for a frame on the page's thread, and the JavaScript heap after a
collection). Release builds on 127.0.0.1. Medians, with the lowest and highest run.

Nine rounds, taken under the machine's heavy-work lock (`heavy.lock`); the processor's load at the start of each
round and at the end was 100, 97, 60, 77, 50, 76, 85, 53, 53, 100 % (other streams' work does not all take the
lock):

| Bern | first load, drawn | bytes | requests | tilted, frames a second | MapLibre's time in a frame | heap | layers |
| --- | --- | --- | --- | --- | --- | --- | --- |
| before the stream (`bb829218`) | 3117 ms (2872–3506) | 2048 kB | 45 | 38.7 (14.1–60.5) | 15.6 ms (12.5–40.1) | 31.5 MB (31.4–31.6) | 122 |
| now, Switzerland alone | 3246 ms (2966–3598) | 2070 kB | 46 | 26.7 (11.6–63.7) | 20.7 ms (10.6–37.3) | 31.6 MB (31.6–31.8) | 122 |
| **now, with Germany and Austria** | **3266 ms (2998–4451)** | 2026 kB | 45 | **49.9 (22.5–60.8)** | 14.1 ms (12.0–26.3) | **31.6 MB (31.6–31.8)** | 122 |
| `7af21e68`, with Germany and Austria (the outside map in the style from the start) | 3206 ms (2942–4764) | 2019 kB | 45 | 35.9 (8.7–60.0) | 18.7 ms (12.1–50.4) | 33.4 MB (33.3–33.6) | 171 |

(The bytes differ by a 44 kB request that is or is not counted before the map is drawn, in every build. "Now" in
this table is the build one step before the last: without the join in place, which a view in Bern never reaches,
and before the last rebase on the other streams' work.)

The build as it is (`738e728e`), the two settings alone, seven rounds under the lock on a calmer machine (load
54, 94, 76, 54, 58, 36, 12, 43 %):

| Bern | first load, drawn | bytes | requests | tilted, frames a second | MapLibre's time in a frame | heap | layers |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Switzerland alone | 2979 ms (2864–3107) | 2027 kB | 45 | 56.0 (42.6–61.6) | 12.4 ms (11.5–17.5) | 31.6 MB (31.5–31.7) | 122 |
| **with Germany and Austria** | **3078 ms (2814–3378)** | 2027 kB | 45 | **54.0 (36.3–61.5)** | 13.4 ms (12.3–21.2) | **31.6 MB (31.5–31.6)** | 122 |

- **The bar is met:** with the regions on, Bern is within the run-to-run spread of Bern without them in all three:
  the first load (medians 20 ms apart in the nine rounds and 99 ms in the seven, where one setting's runs span
  240–630 ms; round by round the regions were slower in 9 of the 16 and faster in 7, by +50 ms in the middle),
  the tilted frame rate (54 against 56 on the calmer machine; under load one build spans a factor of five) and
  the heap (the same to 0.1 MB). It is the same style and the same requests. What a view in Bern still does for
  the regions: it reads the border table once (0.7 ms unthrottled) and asks it for each tile request (0.04 µs) and
  ten times a second while the map moves (0.8 µs).
- **What the earlier build paid** shows in the heap (1.8 MB more, outside every other build's range) and in the
  profile, not in this table's first load: under this load nine runs do not resolve 200–300 ms. An earlier
  interleaved run of eight rounds (load 71–100 %; "now" was then the build before the last changes to the host's
  failures and the join) had the first load at 3391 ms (3137–4616) for Switzerland alone, 3271 ms (2998–3666)
  with the regions and 3569 ms (2943–4667) for `7af21e68` with the regions, with the same heaps.
- **The profile again, on the build as it is** (six interleaved traces of each, load 91–100 %): MapLibre making the
  style's layers on the page takes 132 ms for Switzerland alone, 124 ms with the regions, and 161 ms in `7af21e68`
  with the regions; in the workers 23, 21 and 40 ms; `withOutside()` 0, 0 and 22 ms. The page's thread was busy
  2620, 2550 and 2725 ms until the map was drawn.

### When the outside map joins

The price of keeping it out is paid once a visit, by the move that brings the border near: the source and the 48
layers are made then. Timed on a 4 s pan from Weinfelden (12 km inside) to Konstanz at zoom 13, processor four
times slower, machine load 87–97 % (a script of this stream's; four runs of each in turn):

| | the longest frame of the pan | long tasks in the pan, together |
| --- | --- | --- |
| the outside map in the style from the start (`7af21e68`) | 132–198 ms | 84–315 ms |
| joining by setting the whole style (the first version of this change) | 660–1040 ms | 870–1840 ms |
| joining in place (as it is) | 215–240 ms | 464–604 ms |

Setting the whole style was slow for two reasons: MapLibre writes out the style it has and compares the two, and
it checks every layer it then adds against the style's rules, also in a release that is told not to
(`map.addLayer()` and the diff's own `addLayer` do not pass `validateStyle` on): 5–7 ms a layer at this slowdown.
So the join adds the source and the layers to the style that is shown (`join()` and `addMissing()` in
`src/app/map-view.ts`, through the style's own `addLayer` with the map's setting), and checks afterwards that the
layers are in the style's order, setting the whole style if not. The add-ons' layers come into the style the same
way and gain the same.

Opened in Bern and moved to Konstanz against opened in Konstanz (zoom 15; light, dark and satellite, and tilted at
zoom 16): the same layers in the same order, and 0.006–0.014 % of the pixels differ (a few hundred of 2.6
million; which ones was not looked into). Tilted, the order differs only among the layers two add-ons (the ski
areas, the bike trails) put on the map themselves, by which of the two loaded first.

### Tilting and moving

These were measured on `7af21e68`, with the outside map in the style from the start; "with Germany and Austria"
in Bern is now the style of "Switzerland alone" (the section above has the tilted map of the build as it is).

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
and after, and 80–140 MB in Berlin and Vienna, as the page reports it at that moment, garbage included; after a
collection it is 32 MB in Bern (the section above).

**Not measured:** a real phone. The graphics card here is far from a phone's; the figures above compare builds,
they do not say what a phone reaches.

## A style that is not loaded yet

Once, a tilted view of Konstanz had "Style is not done loading" in the console. The call is `map.addSource` in
`addMissing()` (`src/app/map-view.ts`), which puts an add-on's sources and layers into the style in place when the
add-on registers what it draws on the map (`restyle(true)`). MapLibre loads a style that is set whole only in the
next frame (`Style.loadJSON` waits for one); an add-on that registers in between finds a style nothing can be
added to. The app then fell back to setting the whole style with `diff`, which MapLibre cannot compare with an
unloaded style either ("Unable to perform style diff … Rebuilding the style from scratch"). The map came out
right; the console had two messages. It needs the page to start as for a link (the add-ons load at once instead of
after the first view) and a long frame, which a tilted first view makes; two sources of different speed have no
part in it.

`tools/perf/style-race.mjs` finds it: the page opened tilted at Konstanz again and again with only the outside
host slowed (200 ms to 4 s a request), the tilt at a different moment each run, every call that finds the style
not loaded recorded with its stack (also those the app catches). 72 such runs recorded nothing (40 on
`7af21e68`, which watched the console only, 32 on the build after it; the processor four times slower and not,
started as a visit and as a link). With every frame 400 ms later (`--frame 400 --link`) 5 runs of 8 and then 2 of
4 recorded it, each with the stack above. Now `restyle()` and `applyMapTheme()` ask whether the style last set
has loaded (`styleLoading()`) and set the style whole when it has not: 0 calls and 0 messages in 20 runs with the
long frames.

## The tap on a stop beyond the border

Stream H opens a stop of the outside map by its name (`openOutsideStop()` in `src/app/platforms.ts`, over the
`out_` layers of the `poi` source layer: `outsideStopLayers()`, `OUTSIDE_PREFIX`). Checked on the map with the
outside map joining near the border: a tap on the station's square in Konstanz, on Alexanderplatz's in Berlin,
and in Konstanz after the page was opened in Bern and moved there (the layers come in place), each time with an
engine address that nobody answers at. All three sent the engine's `Search` with the stop's name and showed
"Departures unavailable right now."

Stream H's own session (`tools/dach/app-session.mjs run dist --session abroad --part taps`, docs/dach/
app-identity.md) against this build, with its mock engine's constructed stations and no engine behind it: Berlin
("Hauptbahnhof", a halt on `out_poi_rank2`: the board of S+U Berlin Hauptbahnhof, 6 rows), München ("München
Hauptbahnhof" on `out_poi_rank1`: München Hbf) and Wien ("Hauptbahnhof", a tram stop: Wien Hauptbahnhof) open, two
engine requests each. Its Konstanz step waits for the reference engine's Konstanz, which was not run here, and
timed out. Nothing was missing on the map's side. Not checked: a tap with an engine that has the real German and
Austrian timetable.

## Looked at in the browser

Screenshots are kept outside the repository (`dach-data/shots/g/` on the machine that made them): Basel/Lörrach
and Konstanz/Kreuzlingen at zooms 12–16, light and dark; Berlin, Munich, Hamburg, Vienna and Innsbruck at zoom 14;
the tilted map in each of them and in Bern, Basel and Konstanz; the satellite view at Konstanz, Friedrichshafen and
Berlin and of the whole area; zooms 5, 7 and 9.

## What is left

- A real phone: none of the timings above is from one.
- The first time a visit comes near the border, one frame of the move takes 215–240 ms where the longest ones
  take 130–200 ms anyway (above, at 4x slowdown). It could be put off to the end of the move when the border is near but
  not in view; not done, the map beyond would then show late on a quick move across.
- A tap on a stop beyond the border with an engine that has the real timetable there (above).
- Relief shading on the flat map is off on both sides (above); beyond the border the rock and scree drawing is
  missing, for want of data.
- Outside buildings are blocks: no roof shapes, and no station models.
- Low zooms outside are sparse (rivers, borders, the largest towns), as swisstopo's style is for Switzerland.
- swisstopo's relief tiles on the border still go through the page's thread, though only the base tiles there
  are read by it.
