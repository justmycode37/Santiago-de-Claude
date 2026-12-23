# The stations of the 3D map

Every railway, rack railway, metro and funicular stop of Switzerland as a solid thing: platforms at their measured height, tracks, roofs on
columns, stairs one can look into, signs. In the drawn map's whites and greys, never photorealistic: every face one even tone, its form only from light and
soft shade, no edge lines and no seams. What is a line in reality stays one: rails, the safety line, wires. A light petrol tint of the whole body sets a station off.

A script bakes each station once on the Mac into a short description (outlines, lines, heights). The app carries all of them, and builds
the meshes off the main thread when a station comes near.

## Where each thing comes from

| Thing | Source, checked 23 December 2026 |
|---|---|
| Which stops there are | ATLAS through `platforms.js` (1,801 railway stops) and data.sbb.ch (140 funiculars, 28 metro stops) |
| Platform outlines | swissTLM3D 2026: 2,793 surveyed platforms. They lie 0.11 m (median) and 0.45 m (90 %) from SBB's own kerbs, measured at 20,000 points. Where it has none (some 100 stops): `stations3d/`, then OpenStreetMap |
| Platform height | swissALTI3D 0.5 m: it holds the platforms themselves, mostly also under roofs. Read off every few metres along the platform and smoothed, so it follows the slope of the line |
| Kerb over the rail | data.sbb.ch `21196_behig-haltekantepunkt`: P55, P35 … for each metre of 500,000 m of kerb; elsewhere measured, platform against track bed |
| Tracks | swissTLM3D: the axis of every track, with gauge, bridge, tunnel, rack; heights measured |
| Roofs, halls, station buildings | swissBUILDINGS3D, the ids in `data/station-buildings.json` |
| Stairs, escalators, ramps, lifts, footbridges, underpasses | `stations3d/` (235 stations with real floors), `stations3d/layouts/` for the rest |
| Clocks, sector signs, ticket machines | data.sbb.ch. Platform numbers: ATLAS and the kerbs |
| Masts, benches, shelters | OpenStreetMap |

## The file

`Resources/Stations/stations.bin`, at most 15 MB: a head, a table (place, reach, lowest and highest point, where its data is), then each
station deflated by itself, so one is read without the others. Numbers are metres round the station's middle in steps of 2 cm, heights above its `level`.
A station is a list of records: platforms (ring, holes, heights, kerb, which sides have a track), tracks (line, gauge, bridge), roofs and buildings (corners,
triangles, thickness, the id they replace), columns, flights, lifts, decks, masts, things (kind, place, direction, text). `StationFile` reads it, and
refuses what is damaged.

## From description to picture

- `StationMesh` (Model, pure) builds vertices of 16 bytes in one go for three levels. A long station is cut into pieces of some 100 m, so that its far end is drawn coarsely
  while one stands at the near end.

| Level | From | What |
|---|---|---|
| near | 0–350 m | all: rails, treads, signs with their text, clocks, benches, masts, railings |
| middle | –1,200 m | platforms, tracks as painted ribbons, roofs with columns, buildings, flights as ramps |
| far | –4,000 m | platforms as slabs, roofs, buildings |

- **Painted, not built**: sleepers, ballast, rails far away and the safety line are drawn by the shader along a ribbon, softened by
  the pixel's size. They cost no triangles, do not flicker and never pop; only near by real rails lie on top.
- **Looking into a stairwell**: the land has no holes. A well is drawn at the depth of its mouth: each corner is moved along the ray from the eye onto the mouth's plane for its depth
  only, and pixels whose ray does not pass the mouth are dropped. So the steps are seen in front of the land and never beside it.
- **On the land**: heights come from the raster swisstopo's terrain is made from, and bodies go 1.5 m into the ground. Track beds lie as if 0.4 m nearer to the eye, so that the
  simplified land does not poke through.
- **The ends** of the tracks fade into the lines the ground pages draw.
- Text on signs is quads from one picture of letters made at launch.

## With the others

- **Buildings**: the roofs and buildings a station has itself are hidden in `BuildingPart` by their ids, in the same frame.
- **Landmarks**: whatever a landmark in the app `replaces` is left out here, by its list. Without the model the surveyed roof is drawn.
- **Vehicles** ask `rail height` of a place to stand on the track.
- **Underground**: tracks and platforms in tunnels are not drawn, only what comes up to the street.

## Budgets

The station in view: at most 120,000 triangles and 25 draw calls, 0.2 ms in `prepare`, nothing allocated per frame. At most 24 MB of meshes at once.

## Checks

`check.py` compares every station with the laser scan and lists the worst: platform tops within 0.15 m, edges within 0.5 m (medians), nothing floating or sunk,
no outlines crossing, no platform on a track. Classes of errors are mended in the baker, not single stations.
