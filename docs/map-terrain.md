# The tilted map: terrain, buildings, vehicles and bridges in 3D, the journey at its real heights and road tunnel icons

Flat, the map is the plain swisstopo base map. Tilted (a double tap, two fingers under way, the follow camera), it
shows the land's real shape and every building with its real roof, train stations among them. The live
vehicles stand on the land as bodies, go under it in tunnels, as a journey's rides do, and cross bridges that stand
in 3D. Road tunnels have an icon at
each end, flat or tilted.

## Native Android viewer

Tilt the main Android map to see nearby swissBUILDINGS3D roofs and translucent stations.
The [MapLibre Android renderer](https://maplibre.org/maplibre-style-spec/terrain/) uses
flat ground. The app falls back to vector extrusions where detailed geometry is
unavailable. Measured station footprints clear overlapping roofs so platforms
remain visible through the glass.

The roofs, the stations and the indoor walk are drawn inside MapLibre's own frame by a
custom layer (`map/CityLayer.kt` on `rendering/MapLayerBridge.kt`), with that frame's
camera, so they cannot lag behind the map. The layer sits over the route's lines and
under the names. Extrusions give way only where surveyed cells stand on every side, and
only after those cells are drawn. Flat, the layer draws nothing. Without OpenGL ES 3 the
map keeps the extrusions.

The live vehicles and the position marker are drawn in that frame too (`map/MarkerLayer.kt`,
`rendering/MarkerRenderer.kt`), flat and tilted. They are laid out anew for every frame with
its camera, so no map source changes while they move, and the map is redrawn only when one
of them moved by a step. A vehicle's destination is drawn once into a picture in the system's
font, not with the map's letters. Where the layer host is missing, a view over the map draws
the same markers.

For elevation and bridges, open **More → Views → 3D terrain**, or choose **3D terrain**
under **Maps** on the optional bar. The viewer starts at the current map camera, journey
or outdoor trail. Back carries the centre, zoom and bearing back to the map. Tap a station
label to open its departure board.

The viewer drapes swisstopo tiles over Mapterhorn heights at real scale. At zoom 13 and
closer with buildings enabled, the swissTLM3D base leaves roofs to the meshes. The National
Map preserves footpaths and place names on trails, at wider scales and with buildings off.
It is also available from **More**. Satellite uses SWISSIMAGE. Tile services receive the
viewed tile indices. Routes and the position marker stay on the device.

At a close zoom, the viewer reads the same swissBUILDINGS3D cells as the web renderer
when **Buildings in 3D** is enabled. On the default relief map the buildings stay standing
at any tilt, because that map draws none itself. On Map and Satellite they fade out below
a tilt of 16° and are gone at 3°, where the base map shows them. It decodes the positions and
triangles locally, groups connected pieces and sets them on the downloaded terrain.
The viewer prioritizes cells that cover the visible ground and keeps buildings on screen
while replacements load during a pan. It skips unsupported cells and limits how much it
uploads each frame. Up to 64 cells can be active at once, subject to memory and triangle
limits. Slow connections, Android Data Saver and a followed ride reduce the radius and
cap the selection at 12 cells. Low-memory devices use smaller tile and geometry budgets.

Bridges use the shared `public/bridges` tiles included in the APK. Decks keep the source
heights where they clear the ground. Ends within 3 m of the ground are treated as landings.
Piers, arches, trusses and cables are schematic. The viewer keeps parallel decks separate.
At close zoom it animates live vehicles using the same motion data as the main map.
Road and rail vehicles use a matching deck within 8 m and 45° of their heading. Ambiguous
crossings and partially loaded decks fall back to terrain height. The indoor station
viewer is a separate screen. [Android parity](android-parity.md#differences-between-apps) lists
the differences between the native map and the web renderer.

The following sections describe the web renderer.

## Terrain and a fast tilt (`apps/web/src/app/terrain.ts`)

- **Elevation:** [Mapterhorn](https://mapterhorn.com/attribution)'s open terrain tiles (Terrarium, WebP, 512 px). In
  Switzerland these are swisstopo's swissALTI3D. They are fetched up to zoom 13 (about 6 m a pixel), and heights are
  exaggerated ×1.3.
- **Flat and tilted views:** At zero pitch MapLibre renders the vector map directly. Positive pitch switches on the
  terrain mesh. Directional hillshading reveals slopes on the tilted vector map. Satellite imagery carries its own
  shadows. At zero pitch, hillshading switches off while the elevation source stays loaded for the next tilt: from
  1.5 s after the map first settles (`warmDem()`), not before, so its tiles (some 200 kB for a phone's screen) do not
  hold up the first map. A tilt before that loads them at once. While the flat map zooms the source is held (`holdDem()`)
  and asks for nothing: a flight across the country fetched megabytes of terrain at every zoom it passed. 1.5 s after the
  map comes to rest, from zoom 12, it goes on.
- **A coarser terrain grid.** MapLibre draws each terrain tile as a 128 × 128 grid (33,000 triangles). The terrain
  model is coarser than that at street level, so the grid is 16 from zoom 15 and 32 further out, on the 512 px drape
  tiles below: about 50 m a square at zoom 15 (its `Terrain.meshSize`; MapLibre has no option for it, and the app pins
  its version).
- **A lean drape.** Tilted, MapLibre draws the flat map (every area and line layer) into a texture for each terrain
  tile and lays those over the land. On a phone that is most of a tilted frame's cost, so (`drapeLean()`,
  `leanPainter()`, `oneDrapeRun()`):
  - **One run of draped layers.** MapLibre drapes each run of area and line layers on its own: a layer of names or
    icons between two of them starts a new run, with a texture of its own for every tile and its own pass over the
    terrain every frame. There were three (the 3D layers and the tunnel icons under the route's lines, and the
    base map's hazard areas over its names). The area and line layers over a label are put under the first label
    (`terrainStyle`), and the 3D layers and tunnel icons go just over the last area or line layer
    (`overDraped()`), so over the route's lines.
  - **Drapes of 512 px**, not MapLibre's 1024 (as 1024 × 1024 textures, not 2048 × 2048): as sharp, a quarter of the
    pixels each time a drape is drawn again (whenever a tile under it changes), and less drawn beyond the screen's
    edges. The terrain model's tiles stay a zoom level coarser.
  - **Textures kept for the next gesture:** MapLibre frees every unused drape texture whenever the map comes to rest;
    6 are kept.
  - **No drapes of a lost WebGL context.** When the context comes back, MapLibre's `setTerrain()` ends the old terrain,
    whose tiles hand their drapes back to the map's painter, by then the new one. They went into its pool and were
    drawn into again: textures of a context that no longer is (a white square with a name's letters over the land, a
    tile's route and areas missing, a WebGL error every frame; the 6 kept never let them go). Each painter now takes
    back only its own, and is made lean as the context comes back, before the style. Tested on the emulator with
    `WEBGL_lose_context` while following a ride over Bern: no stale texture is bound after.
  - **Anisotropic filtering at 4**, not the phone's up to 16 samples a pixel.
  - **Where each tile lies in each drape** (a matrix for every pair, worked out every frame by MapLibre) is kept until
    the drapes' tiles change.

  Measured in headless Chromium with a software GPU and the CPU slowed down 4× (a stand-in for a phone), the pixels
  drawn into drapes fell 6 to 12 times for a tilt, a pan, a turn and a zoom; a tilted pan, turn or zoom out settled
  2 to 3 times sooner, a tilt 1.4 times.
- **Reusing elevation tiles.** When the elevation source already holds tiles, `syncTerrain` skips MapLibre's reload
  on tilt and draws from those tiles immediately.
- **Shaders compiled ahead** (`apps/web/src/app/terrain.ts`). MapLibre compiles a shader the first time a frame needs
  it, and with the terrain on every layer needs its own (the same shader with the terrain's code), as does the
  terrain itself. The first tilt compiled some 30 at once: one frame of 100–170 ms as the tilt began (headless
  Chromium on a laptop's GPU, `tools/perf/interaction.mjs`, the map phase's tilt; a double tap's tilt the same). Once
  the map has warmed up (`warmDem()`), the terrain's twin of each shader the flat map has drawn with, and the
  terrain's own, are compiled one at a time in quiet moments, only while the map is at rest (compiling waits for the
  GPU's work before it, so during a move it could hold a frame up). The tilt's first frame is then an ordinary one
  (longest frame 17 ms). It costs some 70 more compiles a visit (a few ms each there), whether the map is tilted
  or not; a tilt before they are done compiles the rest itself, as before.
- **Fewer tiles when tilted:** at most 1.6 times as many as flat (MapLibre's own limit is 3;
  `setSourceTileLodParams`, for every source of a new style and for a source an add-on's overlay adds in place);
  the far ones come a zoom level coarser.
- **No source reloads at the tilt.** The route's flat drawing of the stretches under ground (dashed line, depth
  shading, casing, arrows) is put away while tilted. That is done by layers with fixed filters whose width (or, for
  the arrows, a screen shift) is set to nothing: a change of a layer's filter, visibility or of a paint value read
  from the features would make MapLibre lay the whole route out again in its worker (`journey-map.ts tiltRoute`).
- **The local terrain, fetched ahead:** 1.5 s after the map settles somewhere new (from zoom 12; what is still waiting is dropped when it moves on), `terrain.ts`
  (`areaTiles()`) quietly fetches the terrain tiles the first tilted view of that place draws, two at a time:
  MapLibre's coarse tile (zoom 5, which it asks for at every first tilt), the 3 × 3 round the middle at the zoom it
  draws the terrain at near (one coarser than the map), and one zoom lower the tiles under those and two tiles
  further the way the map faces. The service worker keeps them (`apps/web/src/sw/sw.ts`, for 30 days), so a tilt draws its
  land from the device. The base map's tiles are left to the tilt (mostly those the flat view has); so, unlike
  before, its tiles one and two zooms below a place where the map settled are not kept by the service worker, and
  zooming out there without a connection shows only what the flat map had loaded. Measured
  (`tools/perf/benches.mjs tilt`, 9 Mbit/s, CPU 4× slower, four places): 0.9–1.9 MB fetched ahead instead of
  2.3–4.1 MB when the base map's tiles of three zoom levels were fetched too, a tilt as fast (0.5–0.7 s either way,
  and about as fast with nothing fetched ahead), and it then fetches at most some 0.45 MB. Nothing is fetched ahead
  with the data saver on or on a slow connection (`navigator.connection`: 3g or slower), where a tilt fetches what
  it needs itself. (MapLibre says the map is idle after every frame drawn at rest; the area is listed only when the
  map's middle is in a new tile.)

## Buildings in 3D (`apps/web/src/app/buildings.ts`, `apps/web/src/building-tiles.ts`)

From zoom 15, tilted, every building stands up with its real walls and roof: swisstopo's swissBUILDINGS3D 3.0 (LoD2),
streamed at runtime from swisstopo's 3D Tiles. Nothing of them is shipped with the app but which are the stations'
(below).

- **Source:** `3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/tileset.json` names two datasets, `sb3_0` (most of
  Switzerland, newer) and `sb2_0` (the rest, older: Lausanne, Zermatt). Their regions overlap (Lausanne and Bern lie in
  both), but each place has its buildings in one of them only; the other's cells there answer 403. Each dataset's own
  tileset.json (about 1 KB) gives its region. Their nested tilesets are 5–11 MB of JSON, so they are never read: the
  leaves lie on a regular quadtree (`sb3_0` at level 11, cells of about 120 × 110 m; `sb2_0` at level 9, about
  685 × 290 m and 200–370 KB each in Lausanne), so a cell's address `<dataset>/<level>/<x>/<y>.b3dm` is computed from
  where it lies.
- **Empty cells:** a cell with no buildings answers 403. It is remembered on the device (IndexedDB
  `santiago-buildings`, at most 10,000, for the release its address names; the service worker does not keep a 403) and
  never counted towards a view's cells, so empty cells do not crowd out those with buildings. The coarser dataset's
  cells are fetched first; once one answers with buildings, the finer dataset's cells under them are known to be empty
  and not asked for (this visit only: a coarse cell may reach over where the datasets meet). Lausanne's Cité at zoom
  16.5 used to pick 45 empty `sb3_0` cells and 6 `sb2_0` cells; now it draws 14 `sb2_0` cells (119,000 triangles,
  3.0 MB) after 6 empty answers, and with the data saver 5 instead of 2. In Bern (`sb3_0`), the empty `sb2_0` cells
  cost 15 answers of 403 on the first visit and none after.
- **Which cells (`pick()`, `pickCells()`):** those whose box comes within a radius of the middle of the map (1,100 m
  at zoom 16, halved per zoom level, 420–1,500 m; while the map moves, only those within 55% of it are fetched, so no
  cells are fetched for the views passed through, but those further out that are here already stay drawn: during a
  40° turn Zürich HB kept a median of 261,000 of its 285,000 triangles, where it used to keep 141,000), on the
  screen, and at least 36 px wide there (the screen error a cell may have to be left out), the nearest to the camera
  first (by the nearest point of their box), at most 64. By the box, not the middle: the corner of a 685 m `sb2_0`
  cell is 372 m from its middle, and the one under the middle of the map would be left out. A cell all behind the
  camera (`behindEye()`) is left out: `map.project()` put it on the screen mirrored, and at zoom 18.5 over Zürich HB 5
  of 30 cells were behind it (now 25 cells, 0.8 MB instead of 1.2 MB, 69,000 triangles sent to the GPU instead of
  112,000). The cell under the middle of the map is always on the screen: its middle may be behind the camera (an
  `sb2_0` cell at zoom 18, tilted 60°, looking out from near its edge), and in Lausanne it was left out (3 cells,
  22,000 triangles; now 4, 42,000). A cell sinks into the ground by how far its box is from the middle, too. At most 320,000 triangles are
  drawn, counted over the cells on the screen only (one off it used to take another's place); ready cells beyond that
  wait. Up to 140 cells (28 MB) stay on the GPU for coming back.
- **Fetching and decoding:** a worker of its own (`buildings-worker.ts`) fetches a cell, 4 at
  a time, decodes its glTF's Draco meshes with Google's decoder (`draco3d`, its JS and 286 KB of WebAssembly, loaded
  by the worker the first time only), and builds the mesh in `tileMesh()`: the data has each face twice (both sides)
  and its own corners per face, so corners are welded and repeated faces dropped (about half the triangles go).
  Positions are 16-bit, in decimetres round the cell's centre, with each corner's building in the fourth value. Uploads
  to the GPU are spread over frames, at most 400 KB per frame.
- **On the ground:** each building's foot is put on the land as the map draws it where that is lowest under its lowest
  corners, and the feet of its walls go 15 m further down, so none floats on a slope; its other corners stand as much
  higher as the data has them. Its lowest corners are those within 0.3 m of its lowest; of them, the 8 furthest out east, north-east,
  north and so on are kept (`BuildingPart.lowest`, `footGround()`). Where the walls follow the slope, they all lie on
  its downhill side. Where the floor is flat (most of `sb2_0`, and many houses of `sb3_0`), they lie all round it, and
  the downhill one is among them. It used to be one corner: the lowest, which on a flat floor was the one furthest
  from the cell's middle (the plane at the middle falls away from the Earth's curve by under a millimetre there; the
  heights are now taken from the curve), uphill as often as downhill. Both houses of the test's cell in Höngg have
  flat floors (42 and 85 m across); on land falling 20%, that one corner was up to 8 and 17 m above the lowest ground
  under them. The land is the terrain's mesh as MapLibre draws it (`drawnLand()` in `terrain.ts`): each drawn tile is a
  grid of 16 or 32 squares a side, its corners sampled from the elevation model, flat triangles between. When other tiles
  are drawn or the grid changes (`drawnLandVersion()`), the feet are worked out again: at once for cells new or
  `partial`, the others when the map is idle. The model itself, which
  `queryTerrainElevation()` samples, lies metres off that mesh between its corners: sampled 40 m apart over each cell
  and taken as plane between, as before, it put feet 3 m under or 6 m over the drawn ground by the ETH (1 building in
  12 more than 2 m off; now the median and 95th percentile are 0, the 5th −0.9 m). Off the drawn tiles (off the
  screen) the model is still sampled 40 m apart, each sample only when needed. A big cell is worked out over several
  frames (at most 2 ms a call), going on where it stopped. It used to be the land under each building's middle, from
  a 3 × 3 grid (339 m apart in an `sb2_0` cell). Against the map's land at each lowest corner
  (measured in the page with `buildings3d.feet()`, 9 Dec 2026): Lausanne's Cité, 2,743 buildings, median 3.7 m off
  before, 0.6 m after, 90th percentile 20.7 m → 2.4 m, worst +121/−68 m → +11.8/−9.6 m, more than the 6 m sunk
  979 → 28; by Lausanne's station 3.0 → 0.5 m (worst +39/−33 → +9.9/−7.1 m); on the Zürichberg 0.9 → 0.4 m (worst
  +8.7/−5.2 → +6.7/−3.9 m). A building whose lowest point stands clear of its ground (`DACH_MAX` minus its height
  above `GELAENDEPUNKT`: an open roof, a canopy on pillars) keeps that clearance (`feet()`).
- **Walls on a terrace:** the elevation model is the bare ground, without the terraces, podiums and ramps built on it.
  The ETH's west wings stand on the Polyterrasse, 12–19 m over the street: their walls' feet stood that high over the
  drawn land, which showed under them. So the foot of any wall, not only the building's lowest, goes down with the
  building's foot (`wallFeet()` in `building-tiles.ts`, flagged `FOOT` like the lowest corners): a corner lowest
  where it stands, with at least 2.5 m of wall over it, met by no face but walls and floors. The data has no floors on
  the ground, only under such raised parts (a face whose corners are all such feet); a step of the roofs is not one
  (walls stand under its outer corners), nor are eaves (no wall over them). Open buildings, canopies and bridges
  (`OBJEKTART` `Offenes Gebaeude`, `Flugdach`, `Verbindungsbrücke`, `Bruecke gedeckt`) keep their walls where they
  are. By the ETH 415 corners went down; checked against the drawn land with the walls' feet 15 m deep, 0 of 8,000
  feet float there and by Zürich HB, and 5 of 8,600 in Lausanne's Cité (up to 6.5 m: one building by the Pont
  Bessières reaching down into the Flon, where the data and the model disagree by tens of metres); 6 m left 26 there,
  up to 12.7 m. It costs the worker 20–40% more time per cell (10.3 → 12.5 ms to 48 → 56 ms on a desktop).
  The exaggeration (1.3) still parts neighbours: buildings are drawn to scale on a land 1.3 times as steep, so two
  standing 10 m apart in height drift 3 m apart (the Polyterrasse's block sits some 4–5 m under the ETH's entrance).
- **Look:** matte and quiet, in the map's own tones for light and dark; each pixel is lit by the way its face looks
  (the normal from screen-space derivatives, straight up for a face seen edge-on, which has none; the data's normals
  are not loaded), roofs a little darker than walls, darker towards the foot. Buildings rise in with the tilt, the
  zoom and as each cell arrives (450 ms), and sink and fade into the map's colour towards the edge of the radius. The
  journey's x-ray (its walk and tunnels), the vehicles and the names stay on top.
- **The route through them:** the journey's route (rides not underground, walks) is drawn into a half-resolution mask
  before the frame; a building's pixels over it are left out in a 4 × 4 pattern (up to 70%), so the route shows as
  through frosted glass. Only the route within 1.43 loading radii of the middle of the map goes in (as far as buildings
  stand, and the third of a radius the middle may move before it is worked out again), worked out off the frame (in
  `pick()`) when the route or the land changes, the middle moves a third of the radius or the radius grows. A route drawn
  again only because you are further along it keeps the mask: the lines are compared whole (`uncut`), not cut where you are. Its
  heights are put in the scale of its origin's latitude. With Zürich–Lausanne (224 km) shown, tilted over Bern at
  4× CPU slowdown, the mask's worst frame took 134–229 ms (the whole journey, again for every tile of the land); now
  1–5 ms, 0.1–0.2 ms a frame on average, and a rebuild 3–5 ms off the frame. The mask is one byte a pixel (R8), and is
  drawn only when the route's band crosses the box on the screen of a cell drawn in that frame (worked out before the
  frame, in `prepare()`); only those cells are drawn with the program that may leave a pixel out (`SEE_THROUGH`:
  `discard`, which keeps a phone's GPU from testing depth before it shades), all the others with one without it.
  Over Bern on Zürich–Lausanne, 26 of 47 cells (median, during a turn) take the see-through program, where all of
  them used to; over Stadelhofen, off the route, none, and the mask was drawn in none of 665 frames, where it used to
  be every frame. The picture is the same (Prime Tower over the route at Hardbrücke: the same pixels).
- **Feet off the frame:** the buildings' feet are worked out in the map's `render` handler for new cells only, and for
  the others once the map is idle, at most 2 ms of work a call (the rest in the next frame, or a moment later). The
  whole view used to be done in one call (9–13 ms in the run above; 21.7 ms seen in a review). Now the longest call
  during a turn is 0.4–1.8 ms at 4× CPU slowdown; on the first tilt, the code still cold, 2–13 ms (a call did at
  least one cell; now a big cell is done over several calls, the time looked at every 16 buildings: 2.4–3.3 ms in
  Lausanne and by Zürich HB, 1.9–3.9 ms before the drawn land was used). Where the land's tiles have not come, the map gives 0 m: a cell worked out then is worked out again
  in the next frame after more of them come. On a ride the follow camera glides all the time and the map is never
  idle, so such a cell used to stand at 0 m, under the land, until the ride stopped.
- **Stations:** a train station is drawn as these buildings too, like any other: its halls, platform roofs and
  station building as swisstopo surveyed them. There is no other drawing of stations on the tilted map; until
  December 2026 they were glass volumes and outlines of their own, with the buildings in 3D left out under them (their
  outsides were a copy of the same swisstopo buildings). A station's buildings are a shade apart: darker grey on the
  light map (0.84 of the others' colour), lighter on the dark map (1.5 times; `LOOKS`).
  - Which buildings are a station's: `data/map/station-buildings.json`, the swisstopo ids (`gml:id`) of each station's
    buildings, made by `tools/build_station_buildings.py` with the rules the glass outsides were chosen by. The
    station's footprint is its layout's or model's platforms, floors and mapped buildings above ground. A building of
    40 m² or more is the station's when 40% of its ground lies on that footprint (25% for an open building or a
    canopy), or when one of the station's doors is in it; or when it is surveyed as one object with a mapped station
    building; or when it is a canopy within 8 m of the tracks, over the platforms. Roofs under 12 m² are left out. In
    December 2026: 2,570 buildings of 1,207 stations (of 1,795; the others are small stops with no roof surveyed). The
    build packs their keys (the first 48 bits of each id: `buildingKey()`) sorted into
    `station-buildings-<hash>.bin` (20 kB), which the layer loads once and looks each building up in.
  - The layer's uniforms are full (`u_base` takes 240 of the 256 vectors WebGL2 promises a vertex shader), so a station's
    building is marked by its foot's height raised by 100 km (`STATION_MARK`), which the vertex shader takes off again.
  - Run `python3 tools/build_station_buildings.py` again when the station layouts or swisstopo's buildings change (about an
    hour for all ~1,800 stations; the 500 MB of tiles are kept in `.cache/swissbuildings3d/`, so a second run takes minutes;
    `--keys zurich,rail-8503016` redoes those alone).
- **Offline:** the service worker keeps up to 1,200 cells for 30 days (`santiago-map-buildings-v1`, `apps/web/src/sw/sw.ts`).
- **When something fails:** the worker loads Draco's decoder before any cell is fetched (`buildings-decoder`); if it
  does not load, it is tried again after 20 s and 40 s, and the third time the buildings stop until the phone is back online
  or the setting is switched on again, which starts the three tries afresh. When the layer's shaders do not build, they
  stop for the visit. With the decoder's file failing, a minute used to ask for it 39 times and
  download 153 cells that could not be decoded; now twice, and none. A cell that has not come after 20 s is given up
  (and tried again 20 s later), and one no longer wanted is given up at once (`buildings-abort`): with the first 4
  requests stalled (a train in a tunnel), no cell stood after 45 s; now the view's 48 do. The tilesets are given up
  after 20 s and Draco's WebAssembly after 30 s (one stalled held everything back for the visit). Each failed cell is
  tried again 20 s after it failed, even with the map still (one timer for the earliest: those that failed while it
  waited used to wait for the map to move). Switching the setting off stops the worker, and Draco's 16 MB heap with
  it, and clears the timers that would fetch again (one firing later started a new worker).
- **In the background:** while the page is hidden nothing is picked or fetched; it starts again when the page shows
  (a phone in a pocket, offline, used up the decoder's three tries). When the WebGL context is lost (Android takes it
  from a page in the background), the layer lets go of all its GL objects, not only the cells: the route's mask and
  its buffers used to stay, dead, and every frame with the route through the buildings failed after the context came
  back. The programs are built in the first frame the context is there again; built while it was lost, they used to
  fail and stop the buildings for the visit.
- **Data saver, and rides:** with Save-Data or a 2G/3G connection, and while the follow camera follows a ride (whatever
  the connection: a phone on a hotspot says Wi-Fi), only the 12 cells round the middle of the map (within 300 m; 55%
  of that while the map moves, which on a ride it does all the time). On a ride through central Zürich at 100 km/h
  (`benches.mjs buildings --ride`: the follow camera's zoom 15.6, tilt 45 and glides) that is 1.6 MB a km (158 MB an hour);
  with the whole view it was 3.1 MB a km. The setting's description says so.
- **Switching it off:** Settings › Map and display › **Buildings in 3D** (`buildings3d`, on by default).

Measured with `node tools/perf/benches.mjs buildings --theme light` (headless Chromium, 390 × 844 at DPR 2, CPU slowed 4×,
9 Mbit/s; zoom 16.5, pitch 60, then a 40° turn over 3 s), 9 Dec 2026, after the changes above:

| View | Cells drawn | Triangles | Cells over the network | More while turning | Frame median (p90) |
|---|---|---|---|---|---|
| Zürich HB | 48 (+3 empty) | 285,000 | 2.9 MB | 1.6 MB | 28 ms (50) |
| Stadelhofen | 50 | 308,000 | 3.4 MB | 1.2 MB | 39 ms (50) |
| Oerlikon | 52 (+1 empty) | 114,000 | 1.3 MB | 0.5 MB | 11 ms (39) |
| Bellevue | 33 (+18 empty, lake) | 160,000 | 1.7 MB | 0.3 MB | 17 ms (39) |
| Lausanne, Cité (`sb2_0`) | 14 | 119,000 | 2.9 MB | 0.1 MB | 6 ms (33) |

Plus 337 KB for the decoder, once. From the tilt to all cells standing: 2.1–3.5 s. The buildings' own main-thread
work is 0.9–3.0 ms a frame (drawing 0.7–1.5 ms, the frame's cells and the route's mask before it 0.1–0.6 ms, picking
the cells 0.1–0.9 ms). Frame times are only a rough guide: the same view's median varied from 22 to 72 ms between
runs of the day, and with the buildings off they were 28–50 ms in an earlier run, so the buildings' share is within
the noise of the slowed CPU (the GPU was a desktop one: a phone's GPU cost is not measured). A second visit fetched
0–7 KB. With the data saver: 12 cells round the middle of the map, 0.4–0.6 MB, 36,000–56,000 triangles.

With a journey shown (`--journey`: Zürich HB to Lausanne, planned and opened in the app), over Zürich HB the route's
mask was drawn in every frame of the turn and 10 cells (median) were drawn see-through; over Stadelhofen and
Lausanne's Cité, in none. At rest every view said `idle` 2–49 ms after a repaint and drew no frame in the 3 s after
(`idleOk`; so did the code before these changes): the layer asks for frames only while a cell rises or uploads.

`node apps/web/tests/test_map_geometry.mts` checks the datasets and cells (Zürich HB is `sb3_0/11/1329/1610`), the picking,
the transforms against the map's Mercator (within 5 mm), decodes a real cell (`shared/fixtures/`), and puts flat
floors on land falling every way. `apps/web/tests/test_map_layers.mts` runs `buildings.ts` with the map and the worker
faked: the failed cells tried again with the map still, the worker staying stopped when switched off, and nothing
fetched while the page is hidden.

Not yet: a building is not cut where a tunnel's route runs under it (the route shows through only where it is drawn);
the `sb2_0` leaf level is fixed in the code (a new swisstopo release could change it); the buildings do not cast
shadows.

## The x-ray layer (`apps/web/src/app/buildings.ts`)

One WebGL custom layer, over the map, the route's lines and the buildings in 3D and under the names (see the lean
drape above), draws the journey at its real heights: the walk where it leaves the street and a ride's tunnels under
the land (below). Each is a `LineMesh` (`apps/web/src/bridge-decks.ts`) in its own metres, at its origin and base height,
given by `setDrawable()`.

- **Lines** are quads of constant screen width with a smoothed edge. The pieces of a path carry their neighbours (the
  point before and after), and the shader mitres each join, so a path is one continuous stroke. They are kept in the
  order they are drawn (`LINE_ORDER`: the walk's edge first, its arrows last).
- **Nothing is depth tested**, so what lies under ground shows through the ground and through the buildings. The
  lines fade in between 3° and 12° of tilt.
- **Only what shows is drawn:** a path whose box is off the screen is skipped. Nothing is allocated per frame, and the
  matrix is computed in double precision from the map's mercator matrix into each path's own array.
- **Out of the frames while idle.** With nothing to draw (no journey shown), or the map tilted no more than 3° and every path on the
  GPU, the layer is hidden (`visibility: none`, `syncShown()`). MapLibre then leaves it out of the frame. MapLibre sets
  up and resets the GL state for a custom layer every frame, even when it draws nothing (~25 ms a pan at 4x CPU
  slowdown).

Train stations used to be drawn by this layer too, as glass volumes and outlines of their own (until December 2026).
They are now the buildings in 3D above, like every other building.

## The walk at its floors' heights (`apps/web/src/app/xray.ts`)

Flat, a walk through a station is drawn as before: dashed where it goes under ground, shaded and shifted by depth.
Tilted (past 3°), each stretch of the walk that leaves the street (an underpass, an underground station's platforms,
a footbridge, a deck) is drawn in 3D at its floors' heights, with the street point at either end, so the stairs and
lifts show as the line going down or up:

- **Heights:** the engine gives each point of the walk its level, and the station's model gives each level's real
  height (between levels, as on stairs, it interpolates; outside the model, a storey is 4.5 m). The street level
  under it is the terrain's height where the stretch leaves the street.
- **Stairs:** a change of level is one clean straight slope, no longer than it needs to be: 1.65 m along the walk per
  metre up or down (a real stair's 17 cm rise on 28 cm treads), centred on where the walk changes level and moved
  inwards where the walk begins or ends too soon (`sloped()`). Its steps are drawn across the band as thin dark lines,
  about 0.75 m apart in height, spread evenly over the whole stair even where the walk turns on it
  (`stairTreads()`). A lift (the walk's floor change says `lift`) goes straight up or down, without steps.
- **Arrows:** arrowheads along the level parts, spaced and sized by the flat map's own formulas (18 px apart at zoom
  14.5 to 30 at 18; 0.6 of their size at 14.5 to full at 17), rebuilt when the zoom changes by half a level. On a
  stair, its steps show the way.
- **Look:** exactly the flat map's walk: the yellow band (#FFD34B) in its dark edge, as wide as there at each zoom
  (3.5 → 8 px band, 5 → 10.5 px edge), with crisp edges (no glow), lighter yellow under ground (as its tunnel line).
  It is drawn over everything because it is the way to go.
- **The flat drawing** of those stretches (the dashed tunnel line, the depth shading, their casing) is hidden while
  tilted (`journey-map.ts tiltRoute`), switched once as the map passes 3°, not every frame.

## How deep a tunnel runs (`apps/web/src/bridge-decks.ts`)

The map's data says where a track is in a tunnel, not how deep. A tunnel's height along it (`tunnelProfile()`):

- **No steeper than a railway climbs:** nowhere higher than the ground anywhere along it plus 4 % of the distance
  from there (its envelope). Through a mountain it stays near the valley floors at its ends, straight through,
  never following the land's shape.
- **An even grade from end to end:** at a mouth (a portal) at the ground; at an end that is no known mouth (an
  underground station at the end of a ride, or where the map's tiles end) as high as its envelope lets it.
- **Under a city:** leaving a mouth it goes down to 12 m under that over 300 m, and keeps at least 8 m of ground
  over it.

`node apps/web/tests/test_map_geometry.mts` checks it.

## A journey's rides through tunnels (`apps/web/src/app/xray.ts`)

Flat, a ride's stretch in a tunnel is dashed. Tilted, it is drawn in 3D at the tunnel's depth, in its line's colour
in its edge, seen through the ground. The draped dashed line and its casing are put away while tilted, by their width
only (`journey-map.ts tiltRoute`; the ride's casing has a layer of its own under ground for that).

- **Which stretches:** the base map's rail tracks in its tiles, from **zoom 11** (swisstopo's tiles from zoom 11
  mark tunnels; before, only from 14, so a tilted view of the Alps had none and the line ran over the mountains).
  The coarser a tile, the further its lines lie from the tracks, so a ride is matched to them within 4 m at zoom 14,
  8 m at 13, 15 m at 12 and 30 m at 11.
- **One tunnel, not pieces:** a stretch by no drawn track between two stretches in a tunnel is in the tunnel too (a
  coarse tile's line strays from the way; a long straight piece of the way is matched on its own).
- **Mouths:** only where a drawn tunnel meets a drawn track out of it; the ride's ends and the
  edge of the map's tiles are no mouths.
- Each stretch is a point every 40 m, drawn again when the ground at its ends changes (the terrain coming in).
- The tracks are indexed by the cells along each piece of line, not all the cells of its box, which for a coarse
  tile's straight piece kilometres long would be tens of thousands (`live-lines.ts DrawnLines`).

## The live vehicles in 3D (`apps/web/src/app/vehicle-3d.ts`)

Flat, each vehicle is drawn as seen from above (`live-vehicles.ts`). Tilted (past 3°, from zoom 15), each carriage is
a body standing on the land:

- **Its size:** as long and wide as the vehicle; 3.1 m high for a bus, 3.4 for a tram, 4.1 for a train. Where the
  flat map draws a vehicle wider than it is (to be seen), the body is as much higher, up to twice.
- **Its shape:** not a box, but as it is built: a rounded cross-section (the sides drawn in a little towards the roof
  and rounded into it, a band of windows along them) carried along each carriage, and at a cab a nose, narrower and
  lower at its tip, so the windscreen is raked back: a train's 2.6 m long and streamlined, a tram's 1.1 m, a bus's
  nearly upright. Coupled ends are plain. It is lit by where each part faces (the light from the north-west, above),
  and outlined only round its shape, not along its panels.
- **On the land:** its floor at the ground's height at its back and at its front, so it leans with a slope.
- **In a tunnel:** at the tunnel's depth (as above, from the tunnel flags of its way, per carriage end), seen through
  the ground, paler, its edges dashed. Below zoom 15 its pictogram is there too.
- **On a bridge:** at the deck's height (the base map's `brunnel: bridge` on the tracks and roads its way is matched
  to, from its zoom-14 tiles): linear between the ground at its ends on solid ground; an end at a tunnel mouth is
  ignored (the coarse terrain reads the cliff over the portal) and the solid end's height carried across flat;
  tunnels at both ends: the lower end. A tunnel's mouth at a bridge starts at the deck's height, so a train goes from
  the viaduct into the tunnel without a step. Where the bridge is drawn in 3D (below), its deck is the one
  used (with its measured heights where known), so the train runs on it, and rises with it as it rises.
- **How it is drawn:** on the same canvas as the flat vehicles, every frame while any moves visibly, with MapLibre's own matrix from a point
  and its height to the screen (the one `map.project()` uses): exactly where the map draws the land, and nothing
  makes the map draw again. Only the faces that face the camera, the furthest carriages first, the faces of one
  light in one fill. By its size on the screen: from 40 px long the fine cross-section (13 points), from 10 px a
  coarse one (8), shorter a plain shape in its colour (a tilted view reaches the horizon, with many far off).
- **Taps, badges, following:** a carriage's roof and sides are its tap area; its badge sits on its roof; the vehicle
  followed is where its middle carriage is on the map.
- **Cost:** 120 carriages (half far off, half mid-way) take about 0.6 ms a frame in headless Chromium (3.2 ms with
  the CPU slowed 4×); a few elevation lookups per carriage (about a microsecond each); a tunnel's heights are kept per
  run of its way and worked out again every 2 s.

Not yet: the land hiding a vehicle behind a hill (it hides the bridges: below).

### Bridges (`apps/web/src/app/bridge-layer.ts`, `apps/web/src/bridge-decks.ts`)

Draped, a viaduct's track lies down in the valley it crosses. Tilted (from zoom 14), every bridge of the base map
(`brunnel: bridge` on rail, transit and road lines, footbridges too) stands in 3D:

- **Its deck:** a slab 1.5 m thick at the deck's height, as wide as the line (rail 5 m, tram 4 m, a road as the
  map draws it plus 1 m). Its height is measured where we have it (below), else `bridgeProfile()` from the ground at
  the bridge's ends, as for a train above. It is the one height everything uses (`vehicle-3d.ts deckOf()`): the drawn deck, a train on it (its way is matched to
  the nearest drawn bridge of its kind, a railway's or a road's, within 8 m running its way) and a tunnel's mouth at it. The deck is made again as soon as
  the ground at its ends changes (the terrain coming in). Where no bridge is drawn (or none at all: zoomed out, or
  not tilted), a train keeps its way's own deck.
- **Its ends:** at an end on solid ground the deck runs on 8 m into the land, its top sloping down to 3 m under the
  ground there and its underside to 6 m, so the land hides where it stops and it seems to go into the map. An end at
  a tunnel's mouth or where the map's data stops is cut square.
- **Its real height** (`apps/web/src/app/bridge-layer.ts`): `data/bridges/` holds every bridge's deck line with its height from
  swisstopo's swissTLM3D (its 3D Tiles, `ch.swisstopo.swisstlm3d.3d`), 60,696 bridges in 1004 files of web-Mercator
  zoom-12 tiles, 4.3 MB in all; only the tiles under the loaded base-map tiles are fetched, each once (a failed one
  again after 30 s at the earliest). A drawn bridge takes a measured one of its kind (a railway's or a road's; a tram's
  either) when at least 70% of its points lie within 6 m of it, running its way (`matchReal()`). The measured heights are kept as they rise and fall along the bridge
  (×1.3, as the terrain) and set on the drawn ground at the bridge's solid ends, so they meet the land however the
  two heights differ. The shift at a solid end goes to none toward an end that is not solid (a tunnel's, as by the
  Reuss in Lucerne, whose mouth is not the ground the shift was made for: kept throughout, it put the deck in the
  river); with no solid end the measured heights are used as they are. Along the bridge the deck is never drawn
  under the drawn ground (0.5 m over it at least, looked up every 5 m, again as terrain tiles come in while some of it
  has not, and at another terrain zoom; a point whose ground has not come in is left out): the terrain smooths a quay's wall into a slope
  reaching out into the river, and the Reuss bridges in Lucerne, tunnels at both ends, sank into that slope metres
  short of the shore; now they climb it to the bank. Built by `tools/build_bridges.py` (tested by `tools/test_build_bridges.py`).
- **How it is built:** from OpenStreetMap's `bridge:structure` (the OSM bridge running along it, or the
  `man_made=bridge` outline round it), known for 2,368 bridges, kept with the heights and taken when half the
  bridge's points agree (`apps/web/src/bridge-decks.ts` has the shapes' sums):
  - **arch:** walls down to the ground between the piers, arches about 20 m wide whose tops are 1.5 m under the deck;
  - **truss:** a girder of lines over the deck (5 m on a railway, 4 m on a road), piers every 40 m;
  - **suspension:** towers at a fifth and four fifths, the cable hanging between them, hangers every 10 m;
  - **cable-stayed:** one or two towers with their stays fanned to the deck;
  - **beam** and the rest: the deck on piers.
- **Its piers:** where the deck is over 4 m above the ground, a pier about every 20 m down to the land. Piers and
  towers stand 6 m into the ground (the buildings' walls 15 m), so none floats on a slope.
- **Whole bridges:** the map's tiles cut a bridge at their edges. Each tile's pieces are cut to the tile exactly and
  joined end to end (`bridgeChains()`, the ends kept in cells of about 4 m); a piece along a tile's edge, in the
  tiles on both sides, is kept once. An end is on solid ground unless a tunnel
  ends there (3 m), the map's tiles stop there, or another bridge's piece ends there too (a switch or a ramp on the
  bridge: the ground there is the valley's).
- **The flat map's bridges hidden:** while the 3D bridges are drawn (tilted, from zoom 14; shown again under 13.5),
  the base map's own lines of them (the roads and railways of the classes drawn in 3D, `brunnel: bridge`) are
  filtered out of its line layers in its tiles of zoom 14 and over, the ones the 3D bridges are found in, so no flat
  road shows under a deck; a tilted view's far, coarser tiles keep theirs. Flat again, or zoomed out, the filters are
  as they were (`hideFlat()` in `bridge-layer.ts`; an old-syntax filter is made an expression first, as MapLibre does).
  Each change makes the map read its tiles again, so it is changed only when the camera stops, not mid-gesture. A
  bridge in those tiles shows neither way for up to a second before it is found, or while the ground at its ends has
  not come in.
- **One structure, one deck:** the base map often has a bridge as several lines side by side (a carriageway each
  way, the tram tracks, the footways), each its own bridge. Lines running the same way (within 30°) along at least
  30 m (or half the shorter), their decks' edges at most 3 m apart there, and, both measured, at most 2 m apart in
  height, are one group (`groupBridges()`, in `setBridges()`, again when the heights come in). Each takes the deck
  height of its spine (its longest measured line, else its longest) where it runs along it, going back to its own over 10 m where it leaves (a
  branch at a junction: `memberDeck()`), and is widened by half the gap to its nearest neighbour (at most 1.5 m a
  side), so the decks meet as one.
- **A train's pictogram** (zoom 14 to 15) stands on the deck too: tilted, the vehicles' tracks are loaded from zoom
  14, not 15.
- **When:** found again when the set of loaded zoom-14 tiles has changed (each tile read once): on the map's `idle`,
  and as tiles come in or the camera moves, at most once a second (following a vehicle, the camera never stops).
  Loaded with the tilted map's other extras (`xray.ts`), not at start-up.
- **Drawn** by a WebGL layer of its own, next to the buildings' and as they are drawn: depth tested against the land
  (a hill hides a bridge behind it), lit by the same shader in the same colours, a deck's top as a roof, its sides,
  the piers and the arches as walls, darker towards the foot. A truss's members and the cables are lines 1 px wide.
  Each bridge is made into triangles in metres round its first point when it comes or its deck changes, not in every
  frame (4 ms of that a frame at most), and drawn with one call and one for its lines. Found again, a bridge keeps
  its old mesh (known by an end) until all those in view are made again, one new to the view is drawn as soon as it is
  made; found again before that (following a vehicle), only the newest mesh of each is kept.
- **Rising:** as the buildings, with the tilt, and with the zoom from 13.5 to 14.5; and each bridge over 450 ms when
  it first comes, every point from the ground under it up to its place (a bridge found again, more tiles having
  come, does not rise again). A train on it rises with it.
- **Not done:** heights are taken at the drawn
  line's own points, so a two-point bridge loses a rise in its middle. The shapes are the type's, not the bridge's
  own (the number of arches, the towers' places). A vehicle passing under a bridge is drawn over it, since the
  vehicles are drawn over the map.

### Switching it off

Settings › Map and display › **Your route in 3D when tilted** (`stations3dMap`, on by default). Off, the tilted map
draws the route as the flat map does: no walk at its floors' heights, no ride under the land, no shift by depth, floor
changes as icons only. The terrain, the buildings in 3D (stations among them), the vehicles and bridges in 3D and the
road tunnel icons stay (a train on a bridge is at its deck's height either way).

## Trains on their own tracks (`apps/web/src/track-net.ts`, `apps/web/src/rail-tracks.ts`, `apps/web/src/app/rail-lay.ts`, `apps/web/src/app/rail-desk.ts`)

The web's port of the iPhone's `TrackNet`: a train's way is laid on the surveyed tracks, and one that stands is put at its platform.
It is worked out in the lines worker, not on the page. The build cuts the iPhone's `rails.bin` into tiles of zoom 10
(`railTileFiles`: 1.4 MB in all, the largest 120 KB); only those near the vehicles are loaded, together with `platform-tracks.bin`.
Without them, or where a way fits no track, a train goes as before.

- **When:** only in the new look, tilted, from the zoom at which bridges are drawn; going flat takes the trains off the tracks again. The files load
  only on the public map.
- **Page and worker:** `RailLay` (page) asks for tiles, four at once, and for ways, one batch at a time and always the newest. `RailDesk`
  (worker) lays only what is new or got better tracks, 12 ms at a time so that roads get through, and sends back only what changed.
- **A file that fails** is asked for again after 5 s, then twice as long each time, up to 5 minutes. The platforms have their own readiness:
  once they are there, what was laid without them is laid again.
- **Memory:** ways nobody asked for in 40 batches are forgotten, and there are never more than 1500.

## What is dug into the ground (`apps/web/src/app/map13-dug.ts`, `apps/web/src/dug.ts`, `apps/web/scripts/dug.mts`)

Underpasses, tunnel mouths, retaining walls and quays, from the iPhone's `tunnels.bin`, `walls.bin` and `shores.bin`. Only in the new
look, tilted, from zoom 15.5 and up to 1100 m from the middle of the map (less at a lower `level()`).

- **Files:** the build makes one for each square of zoom 12 (683 files, 4.9 MB; the largest 58 KB, 17 KB packed) and a list of them. A
  square is loaded when it comes into view, only on the public map; what is there already is drawn on every map. Lines are simplified to
  25 cm (quays) and 10 cm (retaining walls), and cut into pieces of 40 m at most, so that a long wall is not lost at a square's edge.
- **Holes:** MapLibre's land has none and is too coarse to be cut. So the pieces of it that lie over something dug (`lids`) are marked
  in the stencil where they are seen, their depth is set to the farthest, and what lies below is drawn as if there were no land. Lids
  are tested two metres nearer to the eye, as the land is drawn some decimetres off; nothing but land is in the depth by then.
- **Heights:** everything goes by the land as it is drawn, and is made again when that becomes finer. A front moves by -3.5 to +1.5 m so that its
  top meets the land behind it; a way down goes on for up to 24 m, at 13 % at most if there is room, until it has come up. A tube never
  comes out of the land. A front or a wall is drawn whole or, until the land under all of it is there, not at all. A wall that was measured in quite another land than the drawn one is left out.
- **A journey's line** lies on the land, which a lid takes away. So where one goes through a square in view, the picture of the land is
  copied before the lids, and the floors take their colour from the place of the land right above them.
- **Vehicles:** `wayDown()` gives them the height of the floor as it is drawn, before the front and in the tube. Of all ways down the best
  one counts: rail for trains, road for the rest, the right direction, the nearest. The height comes in over 4 m and goes out over 12 m in the tube.
- **With a station's levels** (docs/station-levels-web.md): the layer lies right under `levels-land`, whichever comes first. Within the
  outline of an open level nothing dug is drawn, neither lids nor shapes (`levels/cut.ts`), and `wayDown()` says nothing there.
- **Cost:** shapes are made 2 ms at a time (`digging`). 1300 to 4900 triangles in view. Phone's size, processor slowed four times, the
  layer on and off in turns on one page (29 December 2026, a busy computer), middle value of a whole picture: Bern 23.4 and 22.5 ms, Zürich 17.9 and 17.7 ms.
  The copy for a journey's line costs about 2 ms more (1350 × 960, a Mac), only while one goes through a square in view.
- **Not drawn:** the roofs of galleries. The land's own waves along a cutting stay. Android has none of this yet.

## Road tunnel icons (`apps/web/src/app/xray.ts`, `tunnelPortals()`)

From zoom 14, each end of a road tunnel of the base map (swisstopo `transportation` with `brunnel: tunnel`; not
railways or paths) gets a small icon: a tunnel mouth on a round badge, light or dark with the theme.

- **Finding the ends:** the map's tiles cut tunnels into pieces. An end of one piece that lies on another (within
  3 m) joins them, and the ends left over are the portals.
- **Left out:** tunnels shorter than 40 m (underpasses); tunnels of minor roads shorter than 150 m (under a station,
  the underpasses to the platforms are minor roads too); ends within 8 m of a railway track (an underpass's stairs to a platform); and ends where the map's data stops at the edge of the view.

The portals are found again from the tiles the map has whenever it settles somewhere new, reading only their road
tunnels and open railway tracks (reading every road of those classes took 0.1 s with the CPU slowed 4×, a stand-in for a phone).

`node apps/web/tests/test_map_geometry.mts` checks the x-ray layer's lines (joined, in drawing order, their box), the tunnel
portals and the walk's stairs.
