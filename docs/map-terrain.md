# The tilted map: terrain, glass stations, vehicles in 3D and road tunnel icons

Flat, the map is the plain swisstopo base map. Tilted (a double tap, two fingers under way, the follow camera), it
shows the land's real shape and the train stations as glass volumes. The live vehicles stand on the land as bodies,
and go under it in tunnels, as a journey's rides do. No other building stands up. Road tunnels have an icon at each
end, flat or tilted.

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
  edge of the view (a big station reaches that far round its middle, so zoomed in on one end it is still drawn). The ten modelled stations use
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

Not yet: bridges (a train on a viaduct is drawn on the ground under it), and the land hiding a vehicle behind a hill.

### Switching it off

Settings › Map and display › **3D stations when tilted** (`stations3dMap`, on by default). Off, the tilted map draws
no stations and the route as the flat map does: no walk at its floors' heights, no ride under the land, no shift by
depth, floor changes as icons only. The terrain, the vehicles in 3D and the road tunnel icons stay.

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
