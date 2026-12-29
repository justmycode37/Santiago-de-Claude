# The stations of the 3D map

Every railway, rack railway, metro and funicular stop of Switzerland as a solid thing: platforms at their measured height, tracks, roofs on
columns, stairs one can look into, signs. In the drawn map's whites and greys, never photorealistic: every face one even tone, its form only from light and
soft shade, no edge lines and no seams. What is a line in reality stays one: rails, the safety line, wires. Colours: the houses' own, with a breath of petrol on the walls (times (0.97, 1.01, 1.03) dark, (0.97, 0.99, 0.995) light) and none on roofs (`petrol`, `kRoofPetrol` in `WorldShaders.common`, shared with
the houses), platforms and ballast plain grey. Canopies without walls and glass are the houses' see-through sheet (`sheetOf`) with a soft shadow on what lies below. They, the stairs, the letters and the glass may lie beside every platform (Bern's Baldachin on Bubenbergplatz): they have a box of their own (`aside`) and are drawn when that is in view, too.

A script bakes each station once on the Mac into a short description (outlines, lines, heights). The app carries all of them, and builds
the meshes off the main thread when a station comes near. What lies under a big station, and its levels one by one: [world-levels.md](world-levels.md).

## Where each thing comes from

| Thing | Source, checked 23 December 2026 |
|---|---|
| Which stops there are | ATLAS through `data/stops/platforms.js` (1,801 railway stops) and data.sbb.ch (140 funiculars, 28 metro stops) |
| Platform outlines | swissTLM3D 2026: 2,793 surveyed platforms. They lie 0.11 m (median) and 0.45 m (90 %) from SBB's own kerbs, measured at 20,000 points. Where it has none (some 100 stops): `data/stations3d/`, then OpenStreetMap |
| Platform height | swissALTI3D 0.5 m: it holds the platforms themselves, mostly also under roofs. Read off every few metres along the platform and smoothed, so it follows the slope of the line |
| Kerb over the rail | data.sbb.ch `21196_behig-haltekantepunkt`: P55, P35 … for each metre of 500,000 m of kerb; elsewhere measured, platform against track bed |
| Tracks | swissTLM3D: the axis of every track, with gauge, bridge, tunnel, rack; heights measured |
| Roofs, halls, station buildings | swissBUILDINGS3D, the ids in `data/map/station-buildings.json` |
| Stairs, escalators, ramps, lifts, footbridges, underpasses | `data/stations3d/` (235 stations with real floors), `data/stations3d/layouts/` for the rest |
| Clocks, sector signs, ticket machines | data.sbb.ch. Platform numbers: ATLAS and the kerbs |
| Masts, benches, shelters | OpenStreetMap |

## The file

`Resources/Stations/stations.bin` (version 2), 5.6 MB for 1,921 stations: a head, a table (place, reach, lowest and highest point, where its data is), then each
station deflated by itself, so one is read without the others. Numbers are metres round the station's middle in steps of 2 cm, heights above its `level`.
A station is a list of records: platforms (ring, holes, heights, kerb, which sides have a track), tracks (line, gauge, bridge), roofs and buildings (corners,
triangles, thickness, the id they replace), columns, flights, lifts, decks, masts, things (kind, place, direction, text), the ballast between tracks, piers. Each track says where its wire hangs, each platform how deep its walls go. `StationFile` reads it, and
refuses what is damaged.

## From description to picture

- `WorldStationMesh` (Model, pure) builds vertices of 16 bytes in one go for three levels. A long station is cut into pieces of some 100 m, so that its far end is drawn coarsely
  while one stands at the near end.

| Level | From | What |
|---|---|---|
| near | 0–350 m | all: rails, treads, signs with their text, clocks, benches, masts, railings |
| middle | –1,200 m | platforms, tracks as painted ribbons, roofs with columns, buildings, flights as ramps |
| far | –4,000 m | platforms as slabs, roofs, buildings |

- **Painted, not built**: sleepers, ballast, rails far away and the safety line are drawn by the shader along a ribbon, softened by
  the pixel's size. They cost no triangles, do not flicker and never pop; only near by real rails lie on top.
- **Short pieces** between two switches (under 3 m) are kept: without them a track ends there, as at 18 stations until version 12 (Thayngen, Göschenen's last metres to the Gotthard).
- **Ballast** lies right across between neighbouring tracks and up to the kerbs (`beds` in `shape.py`), so no strip of land shows between them.
- **Wires** end where a roof lies below them (`open_sky`), and fade out by 180 m, before they turn into a haze.
- **Above the land** (rebuilt after the scan, or on a bridge the terrain does not know) platforms get walls down to it, tracks piers (`supports`): nothing floats.
- **Looking into a stairwell**: the land has no holes. A well is drawn at the depth of its mouth: each corner is moved along the ray from the eye onto the mouth's plane for its depth
  only, and pixels whose ray does not pass the mouth are dropped. So the steps are seen in front of the land and never beside it.
- **On the land**: heights come from the raster swisstopo's terrain is made from, and bodies go 1.5 m into the ground. For what hides what, all of a station counts as 1.25 m higher
  (`StationPart.before`, `forward` in `StationShader`; up to 5 m while the land there is still coarse), so that the simplified land does not poke through. The way a ray saves by that depends on the ray
  alone, so a station's own things keep their order. The journey's line on its tracks does the same, and lies on the rails' own height (`StationRails`, asked by `WorldContext.way`), not on the drawn land.
- **The ends** of the tracks fade into the lines the ground pages draw.
- Text on signs is quads from one picture of letters made at launch.

## With the others

- **Buildings**: the roofs and buildings a station has itself are hidden in `BuildingPart` by their ids (`WorldContext.replace(station:)`), in the same frame, and are back when the station goes.
- **Landmarks**: a building one in the app `replaces` is a piece of its own in the station's mesh, left out while the landmark stands and drawn when it does not.
- **Underground**: tracks and platforms in tunnels are not drawn, only what comes up to the street.

## Budgets

The station in view: at most 120,000 triangles and 25 draw calls, 0.2 ms in `prepare`, nothing allocated per frame. At most 28 MB of meshes at once.

Measured on 23 December 2026 on a busy Mac (release build, a flight round each station from zoom 16.2 to 19.2 at 1206 × 2622 pixels, `STATION_COST`); on a phone still to be done with `world-meter`:

| | Mesh made in | Its size | Triangles in view, at most | Draw calls, at most | `prepare`, half / 99 % |
|---|---|---|---|---|---|
| Uster | 0.9 ms | 0.4 MB | 9,938 | 11 | 0.010 / 0.075 ms |
| Olten | 3.4 ms | 1.4 MB | 32,818 | 14 | 0.007 / 0.017 ms |
| Zürich HB | 5.9 ms | 3.2 MB | 74,172 | 14 | 0.009 / 0.030 ms |

## Checks

`check.py` compares every station with the laser scan and lists the worst: platform tops within 0.15 m, edges within 0.5 m (medians), nothing floating or sunk,
no outlines crossing, no platform on a track. Classes of errors are mended in the baker, not single stations.

On 23 December 2026, all 1,927 stations (1,921 have something above the ground; half a minute to run), metres off, half / 90 % / 95 % / 99 % of them under:

| | Half | 90 % | 95 % | 99 % | Of |
|---|---|---|---|---|---|
| Platform tops | 0.00 | 0.08 | 0.28 | 1.17 | 2,887 platforms (their height is fitted to the same scan, so this shows where the fit fails, not how true the scan is) |
| Platform edges | 0.10 | 0.34 | 0.48 | 0.89 | 473,258 points of SBB's |
| Roofs | 0.14 | 0.50 | 1.59 | 5.00 | 2,974 roofs and buildings |

No track runs through a platform, and no funicular platform has a step where there is a slope or a stair. What is left, by `check.txt`: 103 roofs and 30 houses the scan has elsewhere (built or pulled down
between the two surveys), 72 platforms over the scan's land (most on bridges, which the scan leaves out) and 23 under it (Le Châble under its deck; Châtel-St-Denis, rebuilt 3.8 m lower than the old land),
52 stations wholly underground, 18 without a platform in any source or with one that is not seen.
A platform for buses is none of the railway's, as the one in the street below the Polybahn at Central. Where no source has a platform, stairs beside a funicular's track are only a guess: they are left out where they would hang more than 2.5 m over the ground.
`look.sh` draws a station from anywhere with the world's renderer on the Mac, in a release build; it compiles only when something changed.

## Making the files anew

In `apps/ios/scripts/world-stations/`, everything kept under `~/Library/Caches/santiago-stations` (1.5 GB at most; the country's OpenStreetMap file, 550 MB, is deleted after use):

```bash
python="$(./setup.sh)"                 # once: a Python 3.12 with requirements.txt, by uv or venv
$python sources.py tlm sbb osm         # the open data; what is there stays, --again fetches it anew
$python rasters.py                     # heights round each station, by range requests
$python buildings.py                   # their roofs, halls and houses
$python bake.py --jobs 4               # Resources/Stations/stations.bin
$python check.py --jobs 4              # against the scan, into check.txt
$python stops.py fetch && $python stops.py bake   # stops.bin: trams, buses, boats
```

Nothing passes silently: `buildings.py` takes a 403 for "no such tile" only while the server answers otherwise, and `bake.py` writes nothing when a station failed or is missing, or when
there would be fewer than the app has (`--fewer` if that is meant). Only stations of the current catalogue are written, whatever older ones lie in the cache.

## Trams, buses and boats

`Resources/Stations/stops.bin`, 3.1 MB: 14,471 platforms, 7,966 shelters, 26,840 stop signs, 3,699 benches, 1,707 ticket machines and 281 landing stages of OpenStreetMap, in the stations' own format by
squares of 640 m. They have no heights: `StopsOnLand` lays each platform, shelter and sign on the land under itself, again when finer land has come; what lies on land that may be more than 12 m off is left out until then, by itself, not its whole square. A second `StationPart` (`StationPart.stops()`) draws them, up to 800 m away.
A platform drawn as a line is made 1.8 m wide, away from its street; a stop only said to have a shelter gets a plain one. Shelters over 25 m² that are buildings are left to `BuildingPart`.
