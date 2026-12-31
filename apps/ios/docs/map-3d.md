# The map in 3D on the iPhone

Tilted or flat, the map is the shared engine's ([map-engine.md](../../../docs/map-engine.md)): land, houses, trees, landmarks, bridges, tunnels, stations and their levels,
cableways, vehicles, names and the journey, with their looks, detail and budgets. The app draws nothing in 3D itself: no Metal, no shaders, no other map library. How the
pieces of the app fit round it is in [map.md](map.md).

Aim, in the user's words: mountains, buildings and everything "as accurate as possible", above all the important buildings (Bundeshaus, ETH, Andreasturm …), "not buggy", no
lag while the map loads. True are the shapes; the style stays the map's own, whitish in light mode and grey-black in dark. The map opens in 3D (about 45° from zoom 14).

## What the app has to do with it

- **A surface**: `MapEngineView` hands its `CAMetalLayer` to the engine and asks for a frame while something moves. Nothing else touches Metal.
- **Files**: what the engine asks for as `app:…` is in the app's bundle (`MapFiles.own`) or, of the stations' models, on the phone or in the web app (`Station3DLoader.file`).
  Everything else comes by address and is kept by `MapFiles`.
- **How much**: `tellSupply` says how much there may be of houses, trees and stations: less in Low Power Mode or on a hot phone, and less from far away in Low Data Mode.
- **Before it is opened** the map is made behind the first page, in steps, with the main thread free between them (`MapHost.makeInSteps`, `EarlyMap`): not in Low Power Mode or on
  a hot phone until the page has not been touched for a second and a half.
- **Behind another page** the picture is finished and then the map sleeps; on a memory warning and in the background it gives back all that is not in the picture. A trip that is
  followed in the pocket keeps no map: after 20 s all of it goes (`MapEngineView.letGo`), since iOS ends the biggest apps first.
- **What the app puts on the map** (the traveller's dot, an add-on's places) stands where the engine says a place is seen (`kante_map_spot`), and goes behind hills and over an open level.

## The safety net

- **The diary** (`MapDiary`, written by `MapWatch`): frames and how many were late, the most memory, how long the map took to come, memory warnings, heat. It is about the last time
  the map was open, stays on the iPhone, and is a line to copy in Settings › About. Nothing is sent.
- **The mark.** While the tilted map is on the screen the diary says so. Is it still set at the next start of the same build, the app was ended or crashed there: the map begins flat
  this one time. Only at the second time in a row, with no good 10 s between, the setting goes off and says why. Switching it on again is all it takes.
- **Too slow.** With the least detail and still over a quarter of the frames late in 10 s of moving, the map goes flat by itself, and the setting says so. Never while it goes along
  with a vehicle, a trip or the traveller.

## Sources

| What | Source | Facts (checked 23 Dec 2026) |
|---|---|---|
| Land | swisstopo terrain, `3d.geo.admin.ch/ch.swisstopo.terrain.3d/v1`, quantized mesh with normals, EPSG:4326 TMS, z 0–18 | heights above sea (LN02): Jungfrau 4158.4 m, Bundesplatz 539.5 m. Triangles where the land bends: 1–6 k in towns, up to 71 k in the high Alps (Matterhorn); 5–560 kB |
| Buildings | swissBUILDINGS3D 3.0, 3D Tiles, `sb3_0` and `sb2_0`, Draco | real walls and roofs (LoD2), an id, an EGID and a class for each building; see `docs/map-terrain.md` |
| Bridges | swissTLM3D, read once by `scripts/make-bridges.py`; how they are built from OpenStreetMap | in the app, `bridges.bin` |
| Tunnels' mouths, galleries | swissTLM3D and swisstopo's terrain tiles, read once by `scripts/make-tunnels.py` | in the app, `tunnels.bin` (0.4 MB) |
| Quays | swisstopo's vector tiles (the painted water, houses, roads, woods) and its terrain tiles, read once by `scripts/make-shores.py` | in the app, `shores.bin` (0.46 MB) |
| Retaining walls beside railways, round the big stations | swisstopo's terrain at half a metre (swissALTI3D), checked with swissSURFACE3D and SWISSIMAGE, read once by `scripts/make-walls.py` | in the app, `walls.bin` (20 KB) |
| Tracks | swissTLM3D's railways with their heights, in tunnels too, read once by `scripts/make-rails.py` | in the app, `rails.bin` (1.3 MB) |
| Cableways | swissTLM3D's ropes with their supports, how far they hang from swissSURFACE3D, read once by `scripts/make-cableways.py` | in the app, `cableways.bin` (148 KB), see `docs/cableways.md` |
| The land under each leg of a cableway's tower | swisstopo's height service, read once by `scripts/make-cableway-feet.py` | in the app, `cableway-feet.txt` (22 KB, 711 towers), see `docs/cableways.md` |
| Halls of new cableway stations | outlines from OpenStreetMap, where swissBUILDINGS3D has no house yet, read once by `scripts/make-cableway-halls.py`; **the height of their roofs is assumed**, nobody measured it | in the app, `cableway-halls.txt` (44 KB, 13 halls), see `docs/cableways.md` |
| Trees | `ch.swisstopo.vegetation.3d`, instanced (i3dm) | single trees and woods |
| Ground, normal | swisstopo vector tiles, the flat map's own style | |
| Ground, satellite; true roof colours | SWISSIMAGE 10 cm | |
| Landmarks | our own models, shipped with the app | measured against swissSURFACE3D (laser scan), swissBUILDINGS3D, SWISSIMAGE |

All of swisstopo's data is open with the source named. Heights are all LN02, so land and buildings meet without a correction: ground points of the buildings
against the land at z 17 are 0.03–0.06 m off in the median (Zürich HB, Bundesplatz, Mürren), 1.2 m at the worst 5 %. `sb2_0` has no ground points; Zermatt fits, Lausanne spreads
from −16 to +14 m and is looked at by eye.

**Abroad** the land ends at z 14 around Chamonix, Como and Freiburg, is wrong at Milan (z 10, 43 m instead of 120) and missing beyond. A fixed outline round Switzerland
fades the world into haze, and the finest level is capped by region.

Of all these files the app carries only what its engine reads. The scripts are here because this app had them first.

## Measuring

`map-meter` and the other scenes in `Map/MapMeter.swift` turn and move the map over the same places and write what a frame took into the log. Take builds with
`SWIFT_OPTIMIZATION_LEVEL=-O`, turn about, and three rounds at least: on a busy Mac one build differs from itself by half. Heat, the graphics chip's time and memory under pressure
count only from a real iPhone.
