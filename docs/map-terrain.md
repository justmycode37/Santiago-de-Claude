# The tilted map: terrain, glass stations and road tunnel icons

Flat, the map is the plain swisstopo base map. Tilted (a double tap, two fingers under way, the follow camera), it
shows the land's real shape and the train stations as glass volumes. No other building stands up. Road tunnels have
an icon at each end, flat or tilted.

## Terrain and an instant tilt (`src/app/terrain.ts`, `src/app/area-cache.ts`)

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
where its points are. Faces are glass, lit by where they face: light from the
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

- **Outside:**
  - **Buildings:** each station building is a glass volume, with a strong outline round its top and its foot and
    finer lines at its sharpest corners.
  - **Canopies:** a glass roof with its edge.
  - **Real roofs** (`shellMesh`, Bern): the outline follows the roof's height, traced from its footprint on a grid
    (the mesh's own edges are facets and cracks), and its ridges are drawn.
  - **Which buildings:** a modelled station's shell also contains its neighbours, so only buildings over the
    station's own platforms and halls are kept (the model's area kinds).
  - **Base map buildings:** the halls and platform roofs the station's data doesn't have come from the base map.
    swisstopo's `building` has `render_height` and marks platform roofs as `class: roof`. Those that stand over the
    station's floors are added once the map has their tiles. Their pieces (cut by the tiles) are merged into one
    shape per height first.
  - Kiosks under 60 m² are left out.
- **Inside:** each floor above or below the street becomes one glass plate with one outline. Its pieces are filled
  into a grid and closed (gaps under 1.5 m filled, corners kept square), then the outline is traced (marching squares)
  and simplified. The street level is the map's own and isn't drawn. Rooms, walls, stairs and tracks are left out.
- **Glass ground:** over floors under ground, the ground is frosted (lavender on the light map, blue-grey on the dark
  one), following their shape with an 8 m soft edge.
- **Which stations:** the four train stations nearest the middle of the map. The ten modelled stations use
  `stations3d/<key>.solid.js` with their model, and every other station uses its generated layout
  (`stations3d/layouts/`).

## Road tunnel icons (`src/app/tunnel-icons.ts`, `tunnelPortals()`)

From zoom 14, each end of a road tunnel of the base map (swisstopo `transportation` with `brunnel: tunnel`; not
railways or paths) gets a small icon: a tunnel mouth on a round badge, light or dark with the theme.

- **Finding the ends:** the map's tiles cut tunnels into pieces. An end of one piece that lies on another (within
  3 m) joins them, and the ends left over are the portals.
- **Left out:** tunnels shorter than 40 m (underpasses), and ends where the map's data stops at the edge of the view.

The portals are found again from the tiles the map has whenever it settles somewhere new.

`node tools/test_ghost_geometry.mts` checks the stations' shapes, light and roofs, the base map's buildings over a
station, the glass, the tunnel portals, and the helpers.
