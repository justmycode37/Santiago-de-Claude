# The map in 3D: architecture

Aim, in the user's words: mountains, buildings and everything "as accurate as possible", above all the important
buildings (Bundeshaus, ETH, Andreasturm …), "not buggy", no lag while the map loads.

Accuracy comes from measured federal data and from landmark models checked against laser scans. Smoothness comes from
fixed budgets: a frame never waits for the network, a decoder or a memory allocation, and detail gives way before
frames do.

## One map, two pictures

| | Flat (pitch 0) | Tilted |
|---|---|---|
| Drawn by | MapLibre Native (official release), swisstopo's vector map | our own Metal renderer, `World` |
| Camera, gestures, animations | MapLibre | MapLibre, the same view and the same camera |
| Lines, stops, vehicles, pins | the layers' data through `MapHost`'s surface | the same data through the same surface |

- `World` hangs into the map as one `MLNCustomStyleLayer`, so both pictures always have the same camera in the same frame.
  From about 2° to 12° of tilt the flat picture gives way to the world; past that MapLibre's own layers are hidden and cost nothing.
- MapLibre's own 3D terrain is not used: it is on an unreleased branch, adds some 600 MB of memory by its authors' own
  measurement, and does not stand buildings of ours on the land.
- The world is drawn into its own targets (4× MSAA, reversed-Z float depth, both memoryless) and then put into the map's pass.
  Its resolution can so be lowered under load without touching names and signs, which are drawn after it at full sharpness.
- The land under the middle of the screen stays at the map's plane: the world is shifted by that height, followed smoothly.
  The eye is kept above the land.

## Sources

| What | Source | Facts (checked 23 Dec 2026) |
|---|---|---|
| Land | swisstopo terrain, `3d.geo.admin.ch/ch.swisstopo.terrain.3d/v1`, quantized mesh with normals, EPSG:4326 TMS, z 0–18 | heights above sea (LN02): Jungfrau 4158.4 m, Bundesplatz 539.5 m. Triangles where the land bends: 1–6 k in towns, up to 56 k in the high Alps; 5–560 kB |
| Buildings | swissBUILDINGS3D 3.0, 3D Tiles, `sb3_0` and `sb2_0`, Draco | real walls and roofs (LoD2), an id, an EGID and a class for each building; see `docs/map-terrain.md` |
| Bridges, walls, masts | swissTLM3D, 3D Tiles `ch.swisstopo.swisstlm3d.3d` | b3dm |
| Trees | `ch.swisstopo.vegetation.3d`, instanced (i3dm) | single trees and woods |
| Ground, normal | swisstopo vector tiles, the flat map's own style | |
| Ground, satellite; true roof colours | SWISSIMAGE 10 cm | |
| Landmarks | our own models, shipped with the app | measured against swissSURFACE3D (laser scan), swissBUILDINGS3D, SWISSIMAGE |

All of swisstopo's data is open with the source named. Heights are all LN02, so land and buildings meet without a correction;
the test suite checks it at known points.

## Modules (`ios/Santiago/World/`)

```
World/
  Model/       pure Swift, tested on macOS: geometry, decoders, tile choice, budgets. No Metal, no UIKit
  Render/      Metal: device, pipelines, frame graph, buffers, shaders
  Ground/      land and what lies on it
  Buildings/   swissBUILDINGS3D, landmarks, TLM bridges
  Nature/      trees, water, sky and haze
  Traffic/     vehicles, the journey's lines, signs and names
```

- **`WorldFrame`** (Model): positions are metres east, north and up from an anchor near the camera, in the map's projection
  at the anchor's latitude. Tiles keep their origin in doubles; what the GPU gets is a small float offset per frame. The anchor moves when the
  camera is 4 km away; nothing jumps.
- **`WorldPart`** (Render): what every part of the world is to the renderer.
  `prepare(frame)` chooses what is drawn (on the main thread, at most 0.3 ms, no allocation), `encode(pass, encoder)` draws it.
  Parts do not know each other. What they need of each other goes through `WorldFrame`: `ground.height(at:)`, `ground.texture`, `look`.
- **`TileFeed`** (Model + Ground): one scheduler for all sources. Wanted tiles by priority (nearness, middle of the screen, the
  camera's way), at most 6 requests and 2 decoders at a time, given up when no longer wanted, asked again with growing pauses, empty tiles
  remembered. Each tile is decoded **once** and written to disk in our own format, which is mapped into memory and
  copied to the GPU the next time. Parts only give it an address, a decoder and a size.
- **`Budget`** (Model): what a frame may cost, see below.

### The land
A quadtree of the terrain's tiles chosen by screen error (2 px, more under load), drawn coarse to fine: a tile is only left for its
children when all of them are there, so there is never a hole. Skirts at the edges. A new level comes in by a 200 ms morph of heights.
Out to the horizon, with haze that hides where data ends. An overview of all of Switzerland (z ≤ 9, a few MB) is in the app: the
first tilt shows mountains at once, and without a connection.

### What lies on the land
A **ground clipmap**: some 7 square textures round the middle of the view, each covering twice the width of the one before, updated only where the
view moved to. The land's shader takes the finest that covers a point. Fixed memory, no seams, no textures per tile, and roofs read the
same texture from above: with satellite pictures every roof has its real photo, at no extra cost. The normal map is drawn into it on the GPU from the vector tiles, without
names; satellite from SWISSIMAGE tiles.

### Buildings
- The rules learned on the web hold (`docs/map-terrain.md`): cells picked by nearness, empty cells remembered, faces welded, feet put on the land as it is drawn,
  walls on terraces, the journey seen through buildings in its way.
- To scale, always: the land is not exaggerated (the web's 1.3 goes), so slopes, roofs and terraces fit each other.
- Three rings: near with fine roof edges and shade at the foot, middle plain, far as merged blocks. Rings and arrivals change by a dithered
  crossfade, never by a jump.
- Colour: normal map in the calm tones of `design.md`, roofs tinted a little with their true colour from the photo; satellite with the photo.
- A soft shadow from one sun for the near ring (one cascade), baked contact shade everywhere.

### Landmarks
The buildings people know, modelled by hand in code, each replacing the ids it stands for (`replaces`), at three levels of detail,
in the app, so they are there first. `ios/docs/landmarks.md` has the method, the format, the list and each one's measured error.

### Nature, traffic, names
Trees as instances (three shapes, sizes from the data), only near and middle. Water flat with a slight sheen. Vehicles instanced on rails and roads at the
land's height, over bridges, under tunnels. The journey's line as a ribbon on the land, seen through what hides it. Names, stops and signs
stand upright at the land's height, faded behind mountains, placed by the same rules as on the flat map.

## Budgets

On an iPhone 15 or newer, central Zürich and the Lauterbrunnen valley at 60° of tilt:

| | Budget |
|---|---|
| Frame | 8.3 ms (120 Hz); late frames ≤ 1 % while moving |
| World, main thread | ≤ 1.5 ms, no allocation |
| World, GPU | ≤ 5 ms |
| Triangles | ≤ 1.2 M drawn, ≤ 300 draw calls |
| Uploads | ≤ 1 MB a frame, by blit or shared buffers |
| Memory | ≤ 250 MB with everything on, 150 MB after a warning |
| First tilt | land and landmarks in the first frame, the near buildings within 1 s on 4G |
| At rest | no frames drawn |

When frames get late, in this order and with slow returns: world resolution 100 → 70 %, far trees, shadow, radius of buildings, screen error of the
land. Low Power Mode and a warm phone start further down, at 60 Hz. The state is worked out in `Budget`, a pure function of measured frames, tested.

## Rules

1. Nothing pops: every tile, level and model comes and goes by morph or dither.
2. Nothing waits: no network, disk, decoding, shader compiling or big allocation on the main thread or in a frame. Pipelines are built at launch in the background.
3. Something is always there: coarse before fine, bundled before fetched, kept before asked again.
4. Every failure has a picture: no buildings → the land; no fine land → the coarse; no world at all → the flat map stays, tilted, and says nothing.
5. Every part has a scene for `dev.sh shot`, a test of its pure half, and its numbers in this file.
