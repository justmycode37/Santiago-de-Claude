# The tilted map: terrain, glass stations and tunnels in x-ray

Flat, the map is the plain swisstopo base map. Tilted (a double tap, two fingers under way, the follow camera), it
shows the land's real shape, train stations as glass volumes and tunnels inside the hills. No other building stands
up.

## Terrain and a fast tilt (`src/app/terrain.ts`)

- **Elevation:** [Mapterhorn](https://mapterhorn.com/attribution)'s open terrain tiles (Terrarium, WebP, 512 px). In
  Switzerland these are swisstopo's swissALTI3D. They are fetched up to zoom 13 (about 6 m a pixel), and heights are
  exaggerated ×1.3.
- **Relief shading:** a `hillshade` layer on the same source (its tiles are decoded once for both), over the land and
  under roads and names. It fades in with one paint transition (250 ms) as the tilt passes 8°, and out again the same
  way. It is weaker in the satellite view.
- **Nothing is set up during a tilt.** Switching terrain on is the slow part: it rebuilds how the map is drawn and
  decodes the terrain tiles again. So it happens once, 1.5 s after the map first settles, and the terrain then stays
  on. Seen from straight above it changes nothing. The x-ray code loads at the same time, and so does the data of
  the stations near the middle of the map, also while the map is flat. Their meshes go to the GPU on the next frame.
  Flat, the shading is kept at a strength too faint to see (not 0), so its per-tile preparation is already done when
  the map tilts. During a tilt only the camera moves; the double tap eases in 250 ms.

## The x-ray layer (`src/app/ghost-layer.ts`)

One WebGL custom layer, placed under the route and the names, draws everything `setDrawable()` gives it: a
`GhostMesh` (`src/ghost-geometry.ts`) in its own metres, at its origin and base height. It draws in three passes over
all of them:

1. what lies under ground,
2. the frosted ground (the veil) over it, so the underground is seen through the ground,
3. the rest.

Lines are quads of constant screen width with a soft edge. Faces are faint glass. Nothing is depth tested, so a
ghost shows through the hill and through itself. Each kind fades in over its own tilt range, and each thing over its
own zoom range. The matrix is computed in double precision from the map's mercator matrix.

## Glass stations (`src/app/station-ghost.ts`, `stationGhost()`)

The stations are drawn so you can recognise their shape at a glance, with few lines, each following the true shape:

- **Outside:** each station building is a glass volume (faint walls and roof) with one crisp outline round its top.
  Canopies get a glass roof and its edge. Where the model has real roofs (`shellMesh`, Bern), the footprint is traced
  on a grid and the outline follows the roof's height. The mesh's own edges are facets and cracks, so they aren't
  used. A modelled station's shell also contains its neighbours, so only buildings over the station's own platforms
  and halls are kept (the model's area kinds). Kiosks under 60 m² are left out.
- **Inside:** each floor above or below the street becomes one glass plate with one outline. The floor's pieces are
  filled into a grid, pieces closer than 1.5 m are merged, and the outline is traced (marching squares) and simplified.
  The street level is the map's own and isn't drawn. Rooms, walls, stairs and tracks are left out.
- **Glass ground:** over floors under ground, the ground is frosted (lavender on the light map, blue-grey on the dark
  one), following their shape with an 8 m soft edge.
- **Which stations:** the four train stations nearest the middle of the map, from zoom 14.3. The ten modelled stations
  use `stations3d/<key>.solid.js` with their model, and every other station uses its generated layout
  (`stations3d/layouts/`).

## Tunnels (`src/app/tunnel-xray.ts`, `tunnelGhost()`)

From zoom 13, the base map's tunnels (swisstopo `transportation` with `brunnel: tunnel`: railways, roads, paths) are
drawn inside the hill with a frosted strip of ground over them. They are rebuilt whenever the map settles somewhere
new, from the tiles it has.

- **Joining the pieces:** the map's tiles cut tunnels into pieces. An end of one piece that lies on another piece
  (within 3 m) joins them. The ends left over are the portals.
- **Depth:** a tunnel runs between its portals' heights (weighted by distance), but always under the ground: 10 m
  deep once past its portals, getting there at a slope of 1:4.
- **Portals:** from zoom 15, each portal gets an arch across the way. Tunnels shorter than 40 m (underpasses) get no
  arches, and neither do ends where the map's data stops at the edge of the view.

`node tools/test_ghost_geometry.mts` checks the stations' shapes, the glass, the tunnels' depth and portals, and the
helpers.
