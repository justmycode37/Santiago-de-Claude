# The tilted map: terrain, buildings and glass stations, vehicles and bridges in 3D and road tunnel icons

Flat, the map is the plain swisstopo base map. Tilted (a double tap, two fingers under way, the follow camera), it
shows the land's real shape, every building with its real roof, and the train stations as glass volumes. The live
vehicles stand on the land as bodies, go under it in tunnels, as a journey's rides do, and cross bridges that stand
in 3D. Road tunnels have an icon at
each end, flat or tilted.

## Terrain and a fast tilt (`src/app/terrain.ts`)

- **Elevation:** [Mapterhorn](https://mapterhorn.com/attribution)'s open terrain tiles (Terrarium, WebP, 512 px). In
  Switzerland these are swisstopo's swissALTI3D. They are fetched up to zoom 13 (about 6 m a pixel), and heights are
  exaggerated ×1.3.
- **Flat and tilted views:** At zero pitch MapLibre renders the vector map directly. Positive pitch switches on the
  terrain mesh. Directional hillshading reveals slopes on the tilted vector map. Satellite imagery carries its own
  shadows. At zero pitch, hillshading switches off while the elevation source stays loaded for the next tilt: from
  1.5 s after the map first settles (`warmDem()`), not before, so its tiles (some 200 kB for a phone's screen) do not
  hold up the first map. A tilt before that loads them at once.
- **A coarser terrain grid.** MapLibre draws each terrain tile as a 128 × 128 grid (33,000 triangles). The terrain
  model is coarser than that at street level, so the grid is 16 from zoom 15 and 32 further out, on the 512 px drape
  tiles below: about 50 m a square at zoom 15 (its `Terrain.meshSize`; MapLibre has no option for it, and the app pins
  its version).
- **A lean drape.** Tilted, MapLibre draws the flat map (every area and line layer) into a texture for each terrain
  tile and lays those over the land. On a phone that is most of a tilted frame's cost, so (`drapeLean()`,
  `leanPainter()`, `oneDrapeRun()`):
  - **One run of draped layers.** MapLibre drapes each run of area and line layers on its own: a layer of names or
    icons between two of them starts a new run, with a texture of its own for every tile and its own pass over the
    terrain every frame. There were three (the glass stations and the tunnel icons under the route's lines, and the
    base map's hazard areas over its names). The area and line layers over a label are put under the first label
    (`terrainStyle`), and the glass stations and tunnel icons go just over the last area or line layer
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
- **Shaders compiled ahead** (`src/app/terrain-shaders.ts`). MapLibre compiles a shader the first time a frame needs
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
- **The local terrain, fetched ahead:** whenever the map settles somewhere new (from zoom 12), `terrain.ts`
  (`areaTiles()`) quietly fetches the terrain tiles the first tilted view of that place draws, two at a time:
  MapLibre's coarse tile (zoom 5, which it asks for at every first tilt), the 3 × 3 round the middle at the zoom it
  draws the terrain at near (one coarser than the map), and one zoom lower the tiles under those and two tiles
  further the way the map faces. The service worker keeps them (`src/sw/sw.ts`, for 30 days), so a tilt draws its
  land from the device. The base map's tiles are left to the tilt (mostly those the flat view has); so, unlike
  before, its tiles one and two zooms below a place where the map settled are not kept by the service worker, and
  zooming out there without a connection shows only what the flat map had loaded. Measured
  (`tools/perf/tilt-load.mjs`, 9 Mbit/s, CPU 4× slower, four places): 0.9–1.9 MB fetched ahead instead of
  2.3–4.1 MB when the base map's tiles of three zoom levels were fetched too, a tilt as fast (0.5–0.7 s either way,
  and about as fast with nothing fetched ahead), and it then fetches at most some 0.45 MB. Nothing is fetched ahead
  with the data saver on or on a slow connection (`navigator.connection`: 3g or slower), where a tilt fetches what
  it needs itself. (MapLibre says the map is idle after every frame drawn at rest; the area is listed only when the
  map's middle is in a new tile.)

## Buildings in 3D (`src/app/buildings.ts`, `src/building-tiles.ts`)

From zoom 15, tilted, every building stands up with its real walls and roof: swisstopo's swissBUILDINGS3D 3.0 (LoD2),
streamed at runtime from swisstopo's 3D Tiles. Nothing is prebuilt or shipped with the app.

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
- **Fetching and decoding:** a second instance of the ghost worker (`ghost-worker.ts`, `buildings`) fetches a cell, 4 at
  a time, decodes its glTF's Draco meshes with Google's decoder (`draco3d`, its JS and 286 KB of WebAssembly, loaded
  by the worker the first time only), and builds the mesh in `tileMesh()`: the data has each face twice (both sides)
  and its own corners per face, so corners are welded and repeated faces dropped (about half the triangles go).
  Positions are 16-bit, in decimetres round the cell's centre, with each corner's building in the fourth value. Uploads
  to the GPU are spread over frames, at most 400 KB per frame.
- **On the ground:** each building's foot is put on the land as the map draws it where that is lowest under its lowest
  corners, and its walls go 6 m further down, so none floats on a slope; its other walls stand as much higher as the
  data has them. Its lowest corners are those within 0.3 m of its lowest; of them, the 8 furthest out east, north-east,
  north and so on are kept (`BuildingPart.lowest`, `footGround()`). Where the walls follow the slope, they all lie on
  its downhill side. Where the floor is flat (most of `sb2_0`, and many houses of `sb3_0`), they lie all round it, and
  the downhill one is among them. It used to be one corner: the lowest, which on a flat floor was the one furthest
  from the cell's middle (the plane at the middle falls away from the Earth's curve by under a millimetre there; the
  heights are now taken from the curve), uphill as often as downhill. Both houses of the test's cell in Höngg have
  flat floors (42 and 85 m across); on land falling 20%, that one corner was up to 8 and 17 m above the lowest ground
  under them. The land is sampled at most 40 m apart over each cell (16 samples for an
  `sb3_0` cell, 171 for an `sb2_0` one; again when the terrain's tiles change) and taken as plane between them; a
  building reaching over the cell's edge is asked of the map itself. It used to be the land under each building's
  middle, from a 3 × 3 grid (339 m apart in an `sb2_0` cell). Against the map's land at each lowest corner
  (measured in the page with `buildings3d.feet()`, 9 Dec 2026): Lausanne's Cité, 2,743 buildings, median 3.7 m off
  before, 0.6 m after, 90th percentile 20.7 m → 2.4 m, worst +121/−68 m → +11.8/−9.6 m, more than the 6 m sunk
  979 → 28; by Lausanne's station 3.0 → 0.5 m (worst +39/−33 → +9.9/−7.1 m); on the Zürichberg 0.9 → 0.4 m (worst
  +8.7/−5.2 → +6.7/−3.9 m). A building whose lowest point stands clear of its ground (`DACH_MAX` minus its height
  above `GELAENDEPUNKT`: an open roof, a canopy on pillars) keeps that clearance (`feet()`).
- **Look:** matte and quiet, in the map's own tones for light and dark; each pixel is lit by the way its face looks
  (the normal from screen-space derivatives, straight up for a face seen edge-on, which has none; the data's normals
  are not loaded), roofs a little darker than walls, darker towards the foot. Buildings rise in with the tilt, the
  zoom and as each cell arrives (450 ms), and sink and fade into the map's colour towards the edge of the radius. The
  glass stations, the vehicles and the names stay on top.
- **The route through them:** the journey's route (rides not underground, walks) is drawn into a half-resolution mask
  before the frame; a building's pixels over it are left out in a 4 × 4 pattern (up to 70%), so the route shows as
  through frosted glass. Only the route within 1.43 loading radii of the middle of the map goes in (as far as buildings
  stand, and the third of a radius the middle may move before it is worked out again), worked out off the frame (in
  `pick()`) when the route or the land changes, the middle moves a third of the radius or the radius grows. Its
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
  the others once the map is idle, at most 2 ms of work a call (the rest in the next frame, or a moment later); which
  buildings stand under a glass station is found again only when the stations drawn change. The whole view used to
  be done in one call (9–13 ms in the run above; 21.7 ms seen in a review). Now the longest call during a turn is
  0.4–1.8 ms at 4× CPU slowdown; on the first tilt, the code still cold, 2–13 ms (a call does at least one cell).
  Where the land's tiles have not come, the map gives 0 m: a cell worked out then is worked out again in the next
  frame after more of them come. On a ride the follow camera glides all the time and the map is never idle, so such
  a cell used to stand at 0 m, under the land, until the ride stopped.
- **Stations:** where a glass station is drawn, the buildings standing in its footprints (`glassFootprints()` in
  `station-ghost.ts`) are left out, so the glass is never inside an opaque copy of itself.
- **Offline:** the service worker keeps up to 1,200 cells for 30 days (`santiago-map-buildings-v1`, `src/sw/sw.ts`).
- **When something fails:** the worker loads Draco's decoder before any cell is fetched (`buildings-decoder`); if it
  does not load, it is tried again after 20 s and 40 s, and the third time the buildings stop for the visit, as they do
  when the layer's shaders do not build. With the decoder's file failing, a minute used to ask for it 39 times and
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
  (`buildings.mjs --ride`: the follow camera's zoom 15.6, tilt 45 and glides) that is 1.6 MB a km (158 MB an hour);
  with the whole view it was 3.1 MB a km. The setting's description says so.
- **Switching it off:** Settings › Map and display › **Buildings in 3D** (`buildings3d`, on by default).

Measured with `node tools/perf/buildings.mjs --theme light` (headless Chromium, 390 × 844 at DPR 2, CPU slowed 4×,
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

`node tools/test_building_tiles.mts` checks the datasets and cells (Zürich HB is `sb3_0/11/1329/1610`), the picking,
the transforms against the map's Mercator (within 5 mm), decodes a real cell (`tools/fixtures/`), and puts flat
floors on land falling every way. `tools/test_buildings_layer.mts` runs `buildings.ts` with the map and the worker
faked: the failed cells tried again with the map still, the worker staying stopped when switched off, and nothing
fetched while the page is hidden.

Not yet: a building is not cut where a tunnel's route runs under it (the route shows through only where it is drawn);
the `sb2_0` leaf level is fixed in the code (a new swisstopo release could change it); the buildings do not cast
shadows.

## The glass layer (`src/app/ghost-layer.ts`)

One WebGL custom layer, over the map and the route's lines and under the names (see the lean drape above), draws
everything `setDrawable()` gives it: a
`GhostMesh` (`src/ghost-geometry.ts`) in its own metres, at its origin and base height. It draws in three passes over
all of them:

1. what lies under ground,
2. the frosted ground (the veil) over it, so the underground is seen through the ground,
3. the rest.

- **Lines** are quads of constant screen width with a soft edge. The pieces of a path carry their neighbours (the
  point before and after), and the shader mitres each join, so an outline is one continuous stroke.
- **Faces** are glass, drawn as one pane: into a buffer of their own first, where each pixel keeps only its strongest
  face (blending by MAX), and that buffer is laid over the map once. They are lit by where they face.
- **Nothing is depth tested**, so the underground shows through the ground. Each kind fades in over its own tilt
  range, and each thing over its own zoom range.

What keeps it fast:

- **Only what shows is drawn.** A station whose box is off the screen is skipped. Lines are kept in the order their
  kinds fade in (`LINE_ORDER`), with where each kind begins (`lineStarts`), so each pass draws from the first kind
  that shows on: kinds not yet faded in at this tilt, and the fine ones (rooms, walls, stairs, columns) below zoom 16,
  are not drawn at all. Further out, lines are thinner.
- **Out of the flat map's frames.** While the map is tilted no more than 3° (where no kind has begun to fade in) and
  every station is on the GPU, the layer is hidden (`visibility: none`, `syncShown()`). MapLibre then leaves it out of
  the frame. MapLibre sets up and resets the GL state for a custom layer every frame, even when it draws nothing
  (~25 ms a pan at 4x CPU slowdown).
- **The glass buffer** is half the screen's size (the glass is soft), and it is cleared and laid over the map only
  within the box the stations cover on the screen.
- **Nothing is allocated per frame**, and the matrix is computed in double precision from the map's mercator matrix
  into each station's own array.

## Glass stations (`src/app/station-ghost.ts`, `stationGhost()`, `stationExtras()`)

The outside leads; the inside is quieter. Every outline is drawn like a blueprint's, not as the polygon in the data
(`outline()`):

1. It is simplified first, which removes the data's wobbles and the steps of a shape traced on a grid.
2. Gentle bends are then smoothed into flowing curves (Chaikin's corner cutting, three times).
3. Real corners, where the outline turns more than 50°, stay crisp, so a rectangular hall keeps its four sharp
   corners and a curved roof becomes one smooth curve.

The glass faces and plates are filled from the same smoothed outline.

On the light map it is drawn in black ink (near-black outlines, grey glass, softer greys under ground); on the dark
map in pale blue light.

- **Outside**, from the best source there is, in this order (a lower one is left out where a higher one already
  stands):
  1. **Real roofs and walls**, swisstopo's swissBUILDINGS3D 3.0 (LoD2): the station's halls, platform roofs and its
     station building as they are built (gables, vaults, towers). Built ahead wherever the modelled station or
     rail layout matches a surveyed structure, plus Bern's hand-picked key structures
     (`shellMesh`). Those, and which of a modelled station's floors are its own, come in a small file a station the
     build makes from the models (`station-ghosts-<hash>/<key>.json`: Bern's 23 kB zipped, the others 0.2–3.5 kB),
     not with the whole model (Bern's is 140 kB zipped, most of it the routing graph). The faces are glass, and every edge that shapes
     the building is drawn, as the architecture has it:
     - **Strong:** eaves and gables (a roof meeting a wall, or a roof's border).
     - **Fine:** ridges, hips, valleys, dormers, the corners of the walls.

     The source meshes often give each face twice, once per side. The exterior builder stores one copy. For
     each open edge, the renderer looks just past it in its own plane: if the surface carries on in the same plane it is a
     seam, not an edge. Folds gentler than 20° (a curved roof's facets) aren't edges. A roof is a thin slab, so of two
     parallel edges closer than 0.5 m only one is drawn. Fine edges under 1 m are left out.
  2. **The station's data**: its buildings as glass volumes, with a strong outline round their top and foot and finer
     lines at their sharpest corners. Canopies become a glass roof with its edge, including the cadastral survey's
     canopies at the modelled stations. A modelled station's shell also contains its neighbours, so only buildings
     over the station's own platforms and halls are kept (the model's area kinds).
  3. **The base map**: halls and platform roofs from swisstopo's `building`, which has `render_height` and marks
     platform roofs as `class: roof`. Those that stand over the station's floors are added once the map has their
     tiles. Their pieces (cut by the tiles) are merged into one shape per height first. Reading the map's buildings
     reads every one in its tiles, so a station is looked for again only when new tiles come or the map has moved
     (MapLibre says the map is idle after every frame drawn at rest).

  The fallback building volumes have a 60 m² minimum. Surveyed platform shelters can be smaller.
- **Inside**, quieter, and fading in later in the tilt:
  - **Floors:** each floor above or below the street becomes one glass plate with one outline. Its pieces are filled
    into a grid and closed (gaps under 1.5 m filled, corners kept square), then the outline is traced (marching
    squares) and simplified. The street level is the map's own and isn't drawn.
  - **Floor plan:** rooms (shops, waiting rooms, from OpenStreetMap) and walls (OpenStreetMap's, and below ground the
    cadastral survey's).
  - **Connections:** stairs, escalators, ramps and lifts, as lines between the floors.
  - **Columns:** the columns that carry the halls and decks, from the cadastral survey (modelled stations).
- **Glass ground:** over floors under ground, the ground is frosted (white on the light map, blue-grey on the dark
  one), following their shape with an 8 m soft edge.
- **Built off the page and kept:** a station's glass is built in a worker (`ghost-worker.ts`, started by
  `ghost-build.ts`): a big station takes a few hundred milliseconds, which used to freeze the map. The result is kept
  on the device in IndexedDB (named by the station, the geometry's version and the app's build; at most 60 stations,
  the oldest go first), so a station seen before is shown without even loading its data again. The base map's
  buildings over a station are built in the worker too, and kept.
- **Which stations:** the four train stations nearest the middle of the map, counting a station within 600 m past the
  edge of the view (a big station reaches that far round its middle, so zoomed in on one end it is still drawn). The modelled stations use
  `stations3d/<key>.solid.js` with their model, and every other station uses its generated layout
  (`stations3d/layouts/`).

### Building the real outsides (`tools/build_station_exteriors.py`)

swissBUILDINGS3D 3.0 is published as 3D Tiles (`3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/`): tilesets
nested by region, leaf tiles of about 120 m as b3dm, holding glTF with Draco compression. Each building has its
attributes (kind `OBJEKTART`, EGID, heights) in the batch table. The builder processes each station in six steps.

1. Find the leaf tiles over the station.
2. Decode them with `DracoPy` and split each mesh into buildings by batch ID.
3. Transform each building from its node's local coordinates into the tile's frame.
4. Project the triangles onto the ground and compare their combined footprint with mapped floors and station
   structures, preserving courtyards. For structures of at least 40 m², at least 40% must overlap (25% for open roofs),
   or a modelled station entrance must fall inside.
5. Check structures down to 12 m² against additional station evidence. A match can cover at least 75% of a mapped station building or roof if that
   accounts for at least 25% of the mesh footprint. A canopy within 8 m of a mapped track can overhang a narrow
   platform strip if at least 5% overlaps directly and at least half is supported after widening those strips by
   1.5 m. Full-width platform outlines keep their mapped boundary.
6. Store positions in whole decimetres relative to the station ground. Ground comes from surveyed roof altitudes
   minus measured above-ground heights where available, otherwise from the feet of closed buildings. At a station
   with roof surfaces alone, the builder estimates 3.4 m of clearance below the lowest edges (median across roofs).
   Degenerate and duplicate triangles are dropped. A station with no qualifying mesh has no exterior file.

A modelled station has one file. Layout stations share packs in UIC order, capped at 64,000 bytes including JSON
framing. A station that exceeds the cap gets a pack of its own. From zoom 13.8, a cold view loads the index once
and requests files only for the four closest eligible stations within half the view diagonal (capped at 3 km)
plus 600 m. Concurrent requests share a pack. A station already built and kept on the device needs no exterior
fetch. A temporary download failure leaves the layout visible and allows the next visit to retry.

**Coverage.** All 1,791 layouts were checked. The build includes 1,219 layout stations and all 10 detailed stations.
The other 572 layouts keep their existing map geometry. The previous release contained 286 exteriors in 4.00 MB
with 59 layout packs. With the same revised matching rules, the cost of lowering the slab cutoff is:

| Minimum above-ground layout slabs | Stations with exteriors, including detailed | Layout packs | Exterior directory, decimal MB |
| ---: | ---: | ---: | ---: |
| 15 | 298 | 38 | 2.52 |
| 8 | 661 | 58 | 3.76 |
| 4 | 1,021 | 74 | 4.71 |
| 1 | 1,220 | 81 | 5.17 |
| **0** | **1,229** | **81** | **5.19** |

Zero also tests layouts with a mapped station building or roof and no above-ground slab. Those last nine matches
cost 27,636 bytes. Two single-station packs exceed the usual cap at 88,006 and 99,643 bytes.

**Models added since.** A station that gets a detailed model later has its exterior built on its own (`--keys`), which
writes the packs again unchanged: Winterthur, Zürich Oerlikon, Olten, Aarau, Chur, Zollikofen, Zürich Stadelhofen,
Zürich Hardbrücke, Zürich Enge, Zürich Wiedikon, Zürich Wipkingen, Zürich Tiefenbrunnen, Stettbach, Zürich Altstetten,
Zürich Wollishofen, Zürich Selnau, Zürich Affoltern, Zürich Seebach, Zürich Leimbach, Zürich Saalsporthalle, Wetzikon,
Uster, Dietikon, Wädenswil, Thalwil, Effretikon, Bülach, Wallisellen, Rüti ZH, Schwerzenbach ZH, Horgen, Oberglatt ZH,
Affoltern am Albis, Bassersdorf, Pfäffikon ZH, Dietlikon, Dübendorf, Meilen, Stäfa, Kloten, Richterswil, Männedorf,
Nänikon-Greifensee, Rümlang, Uetikon, Birmensdorf ZH, Kilchberg ZH, Herrliberg-Feldmeilen, Erlenbach ZH, Oberwinterthur,
Bonstetten-Wettswil, Dielsdorf, Fehraltorf, Rüschlikon, Andelfingen, Buchs-Dällikon, Horgen Oberdorf, Hedingen, Urdorf,
Illnau, Opfikon, Eglisau, Uerikon, Urdorf Weihermatt, Elgg, Marthalen, Rafz, Zollikon, Henggart, Niederglatt ZH, Otelfingen, Seuzach, Knonau, Winkel am Zürichsee, Glattfelden, Winterthur Hegi, Samstagern, Feldbach, Au ZH, Wiesendangen, Burghalden, Aathal, Otelfingen Golfpark, Adliswil, Langnau-Gattikon, Biel/Bienne, Renens VD, St. Gallen, Zug, Baden, Rapperswil SG, Lugano, Thun, Fribourg/Freiburg, Neuchâtel, Lenzburg, Vevey, Schaffhausen, Brugg AG, Visp, Brig, Pfäffikon SZ, Ziegelbrücke, Nyon, Bellinzona, Yverdon-les-Bains, Solothurn, Montreux, Morges, Frauenfeld, Wil SG, Weinfelden, Spiez, Burgdorf, Interlaken Ost, Sion, Sargans, Arth-Goldau, Liestal, Muttenz, Pratteln, Rotkreuz, Baar, Sursee, Romanshorn, Kreuzlingen, Rorschach, Zofingen, Langenthal, Wettingen, Locarno, Mendrisio, Chiasso, Martigny, Sierre/Siders, Aigle, Landquart, Buchs SG, Gossau SG, La Chaux-de-Fonds, Delémont, Emmenbrücke, Basel Bad Bf, Rheinfelden, Dornach-Arlesheim, Lancy-Pont-Rouge, Grenchen Süd, Grenchen Nord, Lyss, Interlaken West, Lauterbrunnen, Ostermundigen, Wohlen AG, Turgi, Altdorf UR, Schwyz, Cham, Glarus, Lachen SZ, Sissach, Laufen, Möhlin, Münsingen, Herzogenbuchsee, Aarburg-Oftringen, Erstfeld, Göschenen, Andermatt, Giubiasco, Biasca, Appenzell, Wildegg, Konolfingen, Frutigen, Zweisimmen, Belp, Amriswil, Arbon, Gelterkinden, Payerne, Palézieux, Davos Platz, St. Gallen St. Fiden, St. Moritz, Wattwil, Uznach, St. Margrethen SG, Stein am Rhein, Frick, Muri AG, Oensingen, Worblaufen, Niederbipp, Romont FR, Stein-Säckingen, St-Maurice, Ins, Kerzers and Murten/Morat (1.03 MB). The index now lists 1,428 stations in 6.22 MB. Their layouts' entries stay in the
packs, unused, until the next full build leaves them out (it re-splits every pack after them). A detailed model's
exterior matches against its own floors, platforms and entrances, so it can hold fewer structures than its layout's
entry did (Oerlikon: its six platform roofs, against eleven structures). Winterthur Seen, Niederhasli, Hüntwangen-Wil,
Küsnacht Goldbach, Steinmaur, Winterthur Wallrüti, Sennhof-Kyburg, Niederweningen Dorf, Rikon, Dachsen, Kemptthal,
Winterthur Töss, Räterschen, Rämismühle-Zell, Stammheim, Schottikon, Tann-Dürnten, Reutlingen, Langwiesen, Saland,
Grüenfeld, Sood-Oberleimbach, Wildpark-Höfli, Sihlau and Basel Dreispitz have no exterior file: swissBUILDINGS3D has no roof over
Winterthur Seen's or Winterthur Töss's platforms (their station buildings lie beside them), and none of its structures
overlaps Niederhasli's, Hüntwangen-Wil's, Küsnacht Goldbach's, Steinmaur's, Winterthur Wallrüti's, Sennhof-Kyburg's,
Niederweningen Dorf's, Rikon's, Dachsen's, Kemptthal's, Räterschen's, Rämismühle-Zell's, Stammheim's, Schottikon's,
Tann-Dürnten's, Reutlingen's, Langwiesen's, Saland's, Grüenfeld's, Sood-Oberleimbach's, Wildpark-Höfli's, Sihlau's or
Basel Dreispitz's platforms.

For a 1 km diagonal view centred on each of the 1,801 stations, the median cold view needs one exterior file
(59,909 bytes) after the shared 38,174-byte index. The 95th percentile is two files and 121,232 bytes. Gzipping
the same files gives 18,753 and 38,164 bytes respectively, plus 3,927 bytes for the index. These figures exclude
the base map and station layouts.

SWISSIMAGE spot checks covered Gampel-Steg, Rafz, Turbenthal, Frick, Bex and Payerne. Comparing the platform
edges at Unterentfelden Oberdorf and Fribourg Poya also confirmed roofs that overhang schematic strips. At 4× CPU
throttling in desktop Chromium, pack parsing and coordinate scaling for the six sample stations took 0.6–7.3 ms
(per-station medians of five runs with the JSON already in memory). Their geometry took 19–60 ms to build once
using the code that runs in the map's worker. These are CPU timings. Physical Android frame rates are unmeasured.

```sh
pip install DracoPy numpy "shapely>=2"
python tools/build_station_exteriors.py --detailed --layouts 0 --cache .cache/swissbuildings3d
python tools/build_station_exteriors.py --keys oerlikon --cache .cache/swissbuildings3d   # one new model
```

## The walk at its floors' heights (`src/app/xray.ts`)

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

## How deep a tunnel runs (`src/tunnel-depth.ts`)

The map's data says where a track is in a tunnel, not how deep. A tunnel's height along it (`tunnelProfile()`):

- **No steeper than a railway climbs:** nowhere higher than the ground anywhere along it plus 4 % of the distance
  from there (its envelope). Through a mountain it stays near the valley floors at its ends, straight through,
  never following the land's shape.
- **An even grade from end to end:** at a mouth (a portal) at the ground; at an end that is no known mouth (an
  underground station at the end of a ride, or where the map's tiles end) as high as its envelope lets it.
- **Under a city:** leaving a mouth it goes down to 12 m under that over 300 m, and keeps at least 8 m of ground
  over it.

`node tools/test_tunnel_depth.mts` checks it.

## A journey's rides through tunnels (`src/app/xray.ts`)

Flat, a ride's stretch in a tunnel is dashed. Tilted, it is drawn in 3D at the tunnel's depth, in its line's colour
in its edge, seen through the ground. The draped dashed line and its casing are put away while tilted, by their width
only (`journey-map.ts tiltRoute`; the ride's casing has a layer of its own under ground for that).

- **Which stretches:** the base map's rail tracks in its tiles, from **zoom 11** (swisstopo's tiles from zoom 11
  mark tunnels; before, only from 14, so a tilted view of the Alps had none and the line ran over the mountains).
  The coarser a tile, the further its lines lie from the tracks, so a ride is matched to them within 4 m at zoom 14,
  8 m at 13, 15 m at 12 and 30 m at 11.
- **One tunnel, not pieces:** a stretch by no drawn track between two stretches in a tunnel is in the tunnel too (a
  coarse tile's line strays from the way; a long straight piece of the way is matched on its own).
- **Mouths:** only where a drawn tunnel meets a drawn track out of it (as the portal icons); the ride's ends and the
  edge of the map's tiles are no mouths.
- Each stretch is a point every 40 m, drawn again when the ground at its ends changes (the terrain coming in).
- The tracks are indexed by the cells along each piece of line, not all the cells of its box, which for a coarse
  tile's straight piece kilometres long would be tens of thousands (`live-lines.ts DrawnLines`).

## The live vehicles in 3D (`src/app/vehicle-3d.ts`)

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
- **How it is drawn:** on the same canvas as the flat vehicles, every frame, with MapLibre's own matrix from a point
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

### Bridges (`src/app/bridge-3d.ts`, `src/app/bridge-layer.ts`, `src/bridge-decks.ts`)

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
- **Its real height** (`src/app/bridge-heights.ts`): `bridges/` holds every bridge's deck line with its height from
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
  bridge's points agree (`src/bridge-shapes.ts` has the shapes' sums):
  - **arch:** walls down to the ground between the piers, arches about 20 m wide whose tops are 1.5 m under the deck;
  - **truss:** a girder of lines over the deck (5 m on a railway, 4 m on a road), piers every 40 m;
  - **suspension:** towers at a fifth and four fifths, the cable hanging between them, hangers every 10 m;
  - **cable-stayed:** one or two towers with their stays fanned to the deck;
  - **beam** and the rest: the deck on piers.
- **Its piers:** where the deck is over 4 m above the ground, a pier about every 20 m down to the land. Piers and
  towers stand 6 m into the ground, as the buildings' walls do, so none floats on a slope.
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

Settings › Map and display › **3D stations when tilted** (`stations3dMap`, on by default). Off, the tilted map draws
no stations and the route as the flat map does: no walk at its floors' heights, no ride under the land, no shift by
depth, floor changes as icons only. The terrain, the buildings in 3D (they then stand at the stations too), the
vehicles and bridges in 3D and the road tunnel icons stay (a train on a bridge is at its deck's height either
way).

## Road tunnel icons (`src/app/xray.ts`, `tunnelPortals()`)

From zoom 14, each end of a road tunnel of the base map (swisstopo `transportation` with `brunnel: tunnel`; not
railways or paths) gets a small icon: a tunnel mouth on a round badge, light or dark with the theme.

- **Finding the ends:** the map's tiles cut tunnels into pieces. An end of one piece that lies on another (within
  3 m) joins them, and the ends left over are the portals.
- **Left out:** tunnels shorter than 40 m (underpasses); tunnels of minor roads shorter than 150 m (under a station,
  the underpasses to the platforms are minor roads too); ends within 8 m of a railway track (an underpass's stairs to a platform); and ends where the map's data stops at the edge of the view.

The portals are found again from the tiles the map has whenever it settles somewhere new, reading only their road
tunnels and open railway tracks (reading every road of those classes took 0.1 s with the CPU slowed 4×, a stand-in for a phone).

`node tools/test_ghost_geometry.mts` checks the stations' shapes, light and roofs, the base map's buildings over a
station, the glass, the tunnel portals, and the helpers.

## Beyond the border

swisstopo's base map has full detail only in Switzerland and Liechtenstein, at every zoom (its tiles outside are
empty or 404). Once the engine covers Germany or Austria, the map beyond the border is drawn from **OpenFreeMap**'s
tiles in OpenMapTiles' schema, which swisstopo's schema is derived from. **Why this source**: it has the same layer
and property names the app reads (`transportation` with `class`, `brunnel`, `oneway`; `building` with
`render_height`; `poi` stops by `class`/`subclass`), it covers both countries, and it needs no key. basemap.de has
German AAA-style layers that would need a mapping table and covers Germany only; basemap.at is a cartographic
product without classes, tunnels or heights. The price: OpenFreeMap's city tiles are up to twice swisstopo's bytes
(mostly translated names), its stops have no ids, and it is run on donations ("may discontinue at any time"), so the
source is kept swappable: `src/map-outside-source.ts` is the one place that names it (its TileJSON, which names this
week's tiles, its highest zoom and its credit). Another OpenMapTiles set is a change there, in `tools/test_hosts.mts`
and in [external-services.md](external-services.md).

**Switzerland alone is untouched**: while the engine's meta lists no other region, the page builds the style it
always built and contacts no new host.

### Which regions

`src/regions.ts` holds the regions of the engine's meta ([engine-contract.md](engine-contract.md), "Regions in
`GetMeta`"); `src/regions.ts` makes of them the bounds the map can move in, the first view, where a location or
pin counts, the wording ("outside the area covered") and `swissOnly()`. The regions of the last visit are kept
(`mapRegions`), so the next visit starts with them before the meta answers.

### One style from two tile sets

`withOutside()` (`src/map-outside.ts`) builds one style, from the bottom: the background; swisstopo's fill and line
layers copied onto the outside source (`out_…`); `swiss_ground`, a fill in the shape of Switzerland and
Liechtenstein from the polygons swisstopo's own tiles carry, so it ends exactly where swisstopo's data ends;
swisstopo's fills and lines; the outside names and icons; swisstopo's names and icons. Being swisstopo's own layers,
both sides look alike, there is one icon sheet and one glyph address, and the dark theme's rules apply by layer name.
`outsideLayer()` adapts the copy where the schemas differ (a road's class for `is_route`, `rank` for `population`,
`station`/`subway` for swisstopo's stop kinds; no contours, dams or hazard areas outside). Deliberately different
outside: stations above town names (in Konstanz a town's name hid its station), no castles (Vienna's 293 palaces
crowded the stops out), and a border tile's buildings and names inside Switzerland taken out (`withoutInside()` in
`src/vector-lines.ts`), so nothing is drawn twice.

**The outside map joins only near the border.** A view inside Switzerland keeps swisstopo's style as it came (122
layers). The outside source, its 47 layers and the mask come in when the view, with half a view more on every side,
touches a tile not wholly inside swisstopo's data (`nearBorder()` in `src/app/map-view.ts`, by the border table
`allInside()` in `src/map-border.ts`), checked at the first view, ten times a second while moving, and when the
regions change; then they stay for the visit. Having them from the start cost every Swiss first view about a tenth
(the layers are made on the page and in every worker and gone through for every tile and frame) and 1.8 MB of heap.
They join **in place** (`join()`, `addMissing()`): adding the source and layers to the shown style, not setting the
style whole, which made the joining frame 660–1040 ms instead of 215–240 ms (at four times CPU slowdown).
`wanted()` is the one place that picks a style: for the view drawn, of the theme, with or without the outside map.
`restyle()` and `applyMapTheme()` set the style whole when the last one set has not loaded yet (`styleLoading()`):
MapLibre cannot add to or diff an unloaded style.

### Which tiles are fetched

A table of the border at zoom 14 (`src/map-border-data.ts`, made by `tools/build-map-border.mts` from swisstopo's
zoom 8 tiles) says whether each tile is inside, outside or on the border. Every request for a swisstopo tile is
looked at as it is made (`baseRequests()` in `src/map-tiles.ts`): inside, untouched (fetched in MapLibre's worker as
always); outside, answered empty without a request; on the border, fetched by the page, which reads Switzerland's
polygons from it for the outside tile of the same address. A photo outside, or below zoom 6, is answered see-through.
The outside source (`outbase://`) answers a tile wholly inside Switzerland empty and fetches the others. Every tile
fetched is fetched from its real address, so the browser's cache, the service worker and the `<head>`'s early
requests match. A view in Bern asks OpenFreeMap nothing; one in Berlin asks swisstopo nothing.

`baseSources(kind)` in `src/app/map.ts` (the style's sources with a given layer, swisstopo's first), `baseLines()`
in `src/map-tiles.ts` (a zoom 14 tile's roads and rails from either source, or both cut at the border) and
`inSwissData(ll)` let the tunnels, station ghosts, journey rails, introduction and live vehicles read both.

### Satellite, terrain and buildings

swisstopo's photos cover Switzerland and Liechtenstein only. The satellite view shows them in the tiles swisstopo's
data is in and **the plain map of the theme everywhere else**; a photo tile beyond is answered see-through without a
request, so the reveal (`src/app/satellite-reveal.ts`) has nothing to wait for there. The view stays selected
across the border: it is a choice for the map, not the place. Terrain is Mapterhorn's everywhere (its credit names
the models outside Switzerland). Buildings outside are OpenFreeMap's footprints raised by `render_height`
(`src/app/buildings-outside.ts`), blocks in the Swiss models' colours under the same setting; swissBUILDINGS3D stays
inside, and on the border each side draws its own.

### Credits

The line under the map names the sources of what the view shows (`credit()` and `basesInView()` in
`src/app/map-view.ts`, by the border table's tiles): swisstopo where the view has its data, OpenFreeMap and
OpenMapTiles where it has ground beyond, OpenStreetMap with either. Bern reads "© swisstopo · © OpenStreetMap",
Berlin "© OpenStreetMap · OpenFreeMap · © OpenMapTiles".

### When the outside host is down

The Swiss map must not notice, and in Switzerland it cannot (the host is not asked). On the border
(`src/map-tiles.ts`): a host that refuses or fails is drawn empty and asked again 15 s later at the earliest, not per
tile; a host that never answers gets 6 s for the TileJSON and 10 s for a tile's first byte, then fails as an error of
its own (an `AbortError` would leave MapLibre waiting for ever, and the map would never rest); the `<head>`'s early
TileJSON request is waited for 3 s at most; a border tile's roads and rails are swisstopo's half alone.
`tools/test_map_dach.mts` tests the rules without a browser; `tools/perf/outside-down.mjs <url>` checks them in
the page (host refused, 503, silent; in Bern and in Konstanz).

The service worker (`src/sw/sw.ts`) keeps outside tiles in a store of their own (250 tiles, 14 days), answers a
kept tile at once and fetches it again after 14 days, answers a kept tile when offline or when the host fails, never
keeps a failed answer, and fetches the TileJSON every time (its tile address changes weekly), falling back to the
kept one. `tools/test_sw.mts` tests it.

### A stop beyond the border

swisstopo's stops carry the station's number; OpenFreeMap's have a name and a place only. A tap on one
(`openOutsideStop()` in `src/app/platforms.ts`, over the outside `poi` layers: `outsideStopLayers()`,
`OUTSIDE_PREFIX`) asks the engine's `Search` for the name around the place, inside a box reaching 400 m, and opens
the nearest **station of the stop's kind** whose name is the stop's (`src/stop-resolve.ts`):

- names are compared as words: lower case, no accents, "ß" as "ss", "Hbf" as "Hauptbahnhof", "Bf"/"Bhf" as
  "Bahnhof", "Str." as "Straße"; "S", "U", "S+U", "(Tram)", "ZOB" are passed over; a word that says which place it
  is ("…straße", "Bahnhof", "Haupt", "Ost") may not be the difference ("Rathaus" is not "Rathausstraße");
- the kind is the map's `class`/`subclass` against `Place.modes` (`stopModes()`): the map's "Konstanz", a railway
  station, is "Konstanz Bahnhof", not the pier "Konstanz Hafen" nor the bus stop "Konstanz, Bahnhof";
- failing that, a station of the kind within 40 m, then one of another kind whose name ends with the stop's, then
  any within 40 m, then the platform tiles' stop at that spot.

One `Search` request, none where the engine's regions do not reach. What the map must keep: `name`, `class` and
`subclass` on those layers' features, and the `out_` prefix on their ids. `tools/test_dach_core.mts` has the
rules.
