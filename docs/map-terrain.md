# The tilted map: terrain and ghost stations

Flat, the map is the plain swisstopo base map. Tilted (a double tap, two fingers under way, the follow camera), it
shows the land's real shape and the train stations as ghosts. No other building stands up.

## Terrain (`src/app/terrain.ts`)

- **Elevation:** [Mapterhorn](https://mapterhorn.com/attribution)'s open terrain tiles (Terrarium, WebP, 512 px). In
  Switzerland these are swisstopo's swissALTI3D. They are fetched up to zoom 13 (about 6 m a pixel); closer views
  scale them up. Heights are exaggerated ×1.3 so that towns on gentle slopes don't read as flat.
- **Relief shading:** a `hillshade` layer from a second source with the same tiles, placed over the land and under
  roads and names. Its strength fades in with the tilt, from 3° to 30°. It is weaker in the satellite view, where the
  photos have their own shadows.
- **On and off:** the terrain switches on at `pitchstart`. That's the first frame of a tilt, so the land rises with
  it instead of popping up afterwards. It switches off at `moveend` once the map lies flat again. Seen from straight
  above, terrain would change nothing and would still cost a render-to-texture pass every frame. `terrainStyle()`
  adds the sources and the shading layer to every style the map gets (`map-view.ts`), plus the terrain itself while
  the map is tilted. This means a theme or view change keeps it.

## Ghost stations (`src/app/station-ghost.ts`, `src/station-ghost-geometry.ts`)

Each train station is shown as an outline, both outside and inside, so you can tell its shape at a glance. The walk
itself is still drawn as the route on the map.

- **Which stations:** the four train stations (`PLATFORMS`, mode `train`) nearest the middle of the map, from zoom
  14.3 on. The data is what the 3D station view reads. The ten modelled stations use `stations3d/<key>.solid.js`,
  plus the model's real roofs (`shellMesh`) where it has them. Every other station uses its generated layout
  (`stations3d/layouts/`). The code loads on the first tilt close enough to need it (`lazy.ts`).
- **Lines (`ghostGeometry`):**
  - **Outside:** station buildings as wire boxes (top outline and sharpest corners), and the folds of real roofs.
    Canopy edges are their own, quieter kind, and gentle roof creases are as faint as the floor plan. A modelled
    station's shell also contains its neighbours, so only buildings that stand over the station's own platforms and
    halls are kept, going by the model's area kinds (not the squares round it). Kiosks and stair houses under 60 m²
    are left out.
  - **Inside:** the outlines of floors above and below the street, with their wells, walls and rooms.
  - **Connections:** stairs, escalators, ramps and lifts between floors.
  - **Underground tracks:** drawn only within 40 m of the station's underground floors, not down the tunnel.
  - **Left out:** the street level itself (platforms, squares, kerbs). The map already shows those.
  - **Cleanup:** coincident edges are drawn once, and rings are simplified to 0.5 m.
- **Glass ground (`veilGrid`):** where floors lie under ground, the ground over them is frosted: lavender on the
  light map, blue-grey on the dark one. It follows the floors' shape with an 8 m soft edge. The floors are filled into
  a grid, the grid is blurred, and the result is drawn as triangles.
- **Drawing:** one WebGL custom layer, placed under the route and the names. Each line is a quad of constant screen
  width with a soft glow, drawn without depth so it shows through the ground and through itself. Underground lines
  are violet and fade with depth. Lines that reach under ground are drawn first, then the glass over them, then the
  rest, so the underground is seen through the ground; within each part the outside comes last. Each kind of line
  fades in over its own tilt range: the silhouette first, then the floors and stairs, rooms and roof creases last.
  Everything also fades in over the first zoom level. The station's level 0 sits on the terrain at the station's
  origin (`queryTerrainElevation`). The matrix is computed in double precision from the map's mercator matrix.

`node tools/test_station_ghost.mts` checks which lines a station gets, the glass, and the helpers.
