# The tilted map: terrain, glass stations and road tunnel icons

Flat, the map is the plain swisstopo base map. Tilted (a double tap, two fingers under way, the follow camera), it
shows the land's real shape and the train stations as glass volumes. No other building stands up. Road tunnels have
an icon at each end, flat or tilted.

## Terrain and an instant tilt (`src/app/terrain.ts`, `src/app/area-cache.ts`)

- **Fewer tiles when tilted:** a tilted view may load at most 1.6 times as many tiles as a flat one (MapLibre's own
  limit is 3; `setSourceTileLodParams`). The far ones come a zoom level coarser, so a tilt has less to fetch, decode
  and draw.

- **Elevation:** [Mapterhorn](https://mapterhorn.com/attribution)'s open terrain tiles (Terrarium, WebP, 512 px). In
  Switzerland these are swisstopo's swissALTI3D. They are fetched up to zoom 13 (about 6 m a pixel), and heights are
  exaggerated ×1.3.
- **Relief shading:** a `hillshade` layer on the same source (its tiles are decoded once for both), over the land and
  under roads and names. It is always there at one gentle strength: the light map has swisstopo's own relief, and the
  aerial images have their own shadows.
- **Nothing changes during a tilt but the camera.** The map's style is never touched while it tilts.
  - **Terrain:** switching it on is the slow part (it rebuilds how the map is drawn and decodes the terrain tiles
    again). So it happens once, 1.5 s after the map first settles, and the terrain then stays on. Seen from straight
    above it changes nothing.
  - **Stations:** their code loads at the same time, and so does the data of the stations near the middle of the map
    (also while the map is flat). Their meshes go to the GPU on the next frame.
  - **Double tap:** eases in 250 ms.
- **The local area, fetched ahead:** tilted, the map sees much further than flat, out to tiles of lower zooms and
  the terrain under all of it. Whenever the map settles somewhere new (from zoom 12), `area-cache.ts` quietly
  fetches the tiles a tilted view of that place would need, in every direction. That's the 3 × 3 tiles round the
  middle at the map's zoom and the two zooms below it, for the base map and for the terrain, two at a time. The
  service worker keeps them (`src/sw/sw.ts`, which now also stores the terrain tiles for 30 days), so a tilt draws
  from the device.

## The glass layer (`src/app/ghost-layer.ts`)

One WebGL custom layer, placed under the route and the names, draws everything `setDrawable()` gives it: a
`GhostMesh` (`src/ghost-geometry.ts`) in its own metres, at its origin and base height. It draws in three passes over
all of them:

1. what lies under ground,
2. the frosted ground (the veil) over it, so the underground is seen through the ground,
3. the rest.

Lines are quads of constant screen width with a soft edge. The pieces of a path carry their neighbours (the point
before and after), and the shader mitres each join, so an outline is one continuous stroke, without a seam or a dot
where its points are. Faces are glass, drawn as one pane: they go into a buffer of their own first, where each pixel keeps only its strongest face (blending by MAX), and that buffer is laid over the map once, so overlapping walls and roofs don't add up to a dark mass. They are lit by where they face: light from the
north-north-west, 50° up, either side alike, so sides facing the light are brighter and clearer and a building reads
as a shape. Nothing is depth tested, so the underground shows through the ground. Each kind fades in over its own
tilt range (the outside first, the floors from 14°), and each station over the first zoom level from 14.3.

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
     station building as they are built (gables, vaults, towers). Built ahead for the modelled stations and the
     larger layout stations by `tools/build_station_exteriors.py` (see below), plus Bern's hand-picked key structures
     (`shellMesh`). The faces are glass, and every edge that shapes the building is drawn, as the architecture has
     it:
     - **Strong:** eaves and gables (a roof meeting a wall, or a roof's border).
     - **Fine:** ridges, hips, valleys, dormers, the corners of the walls.

     The meshes are loose triangle soups with each face given twice, once per side (each face counts once). So for
     each open edge, the tool looks just past it in its own plane: if the surface carries on in the same plane it is a
     seam, not an edge. Folds gentler than 20° (a curved roof's facets) aren't edges. A roof is a thin slab, so of two
     parallel edges closer than 0.5 m only one is drawn. Fine edges under 1 m are left out.
  2. **The station's data**: its buildings as glass volumes, with a strong outline round their top and foot and finer
     lines at their sharpest corners. Canopies become a glass roof with its edge, including the cadastral survey's
     canopies at the modelled stations. A modelled station's shell also contains its neighbours, so only buildings
     over the station's own platforms and halls are kept (the model's area kinds).
  3. **The base map**: halls and platform roofs from swisstopo's `building`, which has `render_height` and marks
     platform roofs as `class: roof`. Those that stand over the station's floors are added once the map has their
     tiles. Their pieces (cut by the tiles) are merged into one shape per height first.

  Kiosks under 60 m² are left out.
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
- **Which stations:** the four train stations nearest the middle of the map, counting a station within 600 m past the
  edge of the view (a big station reaches that far round its middle, so zoomed in on one end it is still drawn). The ten modelled stations use
  `stations3d/<key>.solid.js` with their model, and every other station uses its generated layout
  (`stations3d/layouts/`).

### Building the real outsides (`tools/build_station_exteriors.py`)

swissBUILDINGS3D 3.0 is published as 3D Tiles (`3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/`): tilesets
nested by region, leaf tiles of about 120 m as b3dm, holding glTF with Draco compression. Each building has its
attributes (kind `OBJEKTART`, EGID, heights) in the batch table. For each station the tool:

1. walks the tilesets to the leaf tiles over the station;
2. decodes them (`DracoPy`) and splits each mesh into its buildings by their batch id;
3. places each building: its node turns its local east, north and up into the tile's frame;
4. keeps those that stand over the station's platforms and halls (an open structure, such as a platform roof, at a
   lower share) or that hold one of its entrances (the station building);
5. writes them in the station's own metres, in whole decimetres (`stations3d/exterior/<key>.json`, listed in
   `index.json`), about 5–140 kB a station.

Downloads are cached, so a second run is offline.

```sh
pip install DracoPy numpy
python tools/build_station_exteriors.py --detailed        # the modelled stations
python tools/build_station_exteriors.py --layouts 15      # and layout stations with at least 15 platform pieces
```

## The walk at its floors' heights (`src/app/walk-depth.ts`)

Flat, a walk through a station is drawn as before: dashed where it goes under ground, shaded and shifted by depth.
Tilted (past 3°), each stretch of the walk that leaves the street (an underpass, an underground station's platforms,
a footbridge, a deck) is drawn in 3D at its floors' heights, with the street point at either end, so the stairs and
lifts show as the line going down or up:

- **Heights:** the engine gives each point of the walk its level, and the station's model gives each level's real
  height (between levels, as on stairs, it interpolates; outside the model, a storey is 4.5 m). The street level
  under it is the terrain's height where the stretch leaves the street.
- **Stairs:** a change of level is a flight of stairs, no longer than it needs to be: 1.65 m along the walk per metre
  up or down (a real stair's 17 cm rise on 28 cm treads), in steps of about 0.75 m (fewer and larger than real ones,
  so they read from afar), centred on where the walk changes level and moved inwards where the walk begins or ends
  too soon. A lift (the walk's floor change says `lift`) goes straight up or down (`sloped()`).
- **Arrows:** chevrons along the 3D walk's level parts, pointing the way it goes, spaced and sized like the flat
  map's arrows at the current zoom (rebuilt when the zoom changes by half a level).
- **Look:** the yellow walk band, deeper amber under ground, drawn over everything because it is the way to go.
- **The flat drawing** of those stretches (the dashed tunnel line, the depth shading, their casing) is hidden while
  tilted (`journey-map.ts tiltRoute`), switched once as the map passes 3°, not every frame.

### Switching it off

Settings › Map and display › **3D stations when tilted** (`stations3dMap`, on by default). Off, the tilted map draws
no stations and the route as the flat map does: no walk at its floors' heights, no shift by depth, floor changes as
icons only. The terrain and the road tunnel icons stay.

## Road tunnel icons (`src/app/tunnel-icons.ts`, `tunnelPortals()`)

From zoom 14, each end of a road tunnel of the base map (swisstopo `transportation` with `brunnel: tunnel`; not
railways or paths) gets a small icon: a tunnel mouth on a round badge, light or dark with the theme.

- **Finding the ends:** the map's tiles cut tunnels into pieces. An end of one piece that lies on another (within
  3 m) joins them, and the ends left over are the portals.
- **Left out:** tunnels shorter than 40 m (underpasses); tunnels of minor roads shorter than 150 m (under a station,
  the underpasses to the platforms are minor roads too); ends within 8 m of a railway track (an underpass's stairs to a platform); and ends where the map's data stops at the edge of the view.

The portals are found again from the tiles the map has whenever it settles somewhere new.

`node tools/test_ghost_geometry.mts` checks the stations' shapes, light and roofs, the base map's buildings over a
station, the glass, the tunnel portals, and the helpers.
