# The map in 3D: architecture

Aim, in the user's words: mountains, buildings and everything "as accurate as possible", above all the important
buildings (Bundeshaus, ETH, Andreasturm …), "not buggy", no lag while the map loads.

Accuracy comes from measured federal data and from landmark models checked against laser scans. Smoothness comes from
fixed budgets: a frame never waits for the network, a decoder or a memory allocation, and detail gives way before
frames do.

**The style stays the map's own**: whitish in light mode, grey-black in dark. The drawn view is the main one and satellite only a second. True are the shapes, not
the photo: land, roofs, walls, bridges and vehicles are in the palette's neutrals, light and dark, without pictures of roofs. Buildings have no drawn lines at all: each face is one
calm tone, and light alone gives them their form. The map opens in 3D (about 45° at home
from zoom 14, one button for 2D and 3D), so the budgets hold for the normal case and not for a special one.

### Soft, as if cast in plaster
The whole world has one look: every shape, height and place is true, and every edge a little rounded. There is one strength and no switch for it (`WorldShaders.soft`).

- **The light goes over an edge within 0.6 m**, from a wall to the roof, from one wall to the next. It is done once, as the finished picture is put into the map (`WorldShaders.compose`):
  a pixel near an edge takes the mean of the tones on the thing itself within a ball of that size, which is what a rounded edge would show. No triangles, no other shapes; an outline
  stays where it is, and as sharp.
- **A shader says how much of it a thing gets**: `softly(colour, share)` in place of `float4(colour, 1)`. Houses 1, landmarks 0.4 (their ornaments are finer than a wall), a station's walls and
  roofs 1, sheets of glass 0.6, bridges 1 without what is painted on their decks. Ground, tracks, platform edges, letters and trees have none: they are lines, or round already. Nobody has a softening of their own.
- **One light for all**: landmarks and stations take the walls' and roofs' tones of the houses (`WorldLook`). On a dark map lit roofs stand out from their walls; a bridge has none, so its walls are 1.45 times as light there (`bridgeWall`), built from the survey or a landmark. What runs over it has the ground's own tones (`wayTone`).
- Tried and left out: shade drawn from the depth picture (a rim round every outline), corners cut off the houses themselves (many triangles, hardly to be seen), and the same softness for retaining walls and cut edges of the land (hardly to be seen either).

## One map, two pictures

| | Flat (pitch 0) | Tilted |
|---|---|---|
| Drawn by | MapLibre Native (official release), swisstopo's vector map | our own Metal renderer, `World` |
| Camera, gestures, animations | MapLibre | MapLibre, the same view and the same camera |
| Lines, stops, vehicles, pins | the layers' data through `MapHost`'s surface | the same data through the same surface |

- `World` hangs into the map as one `MLNCustomStyleLayer`, so both pictures always have the same camera in the same frame.
  The world comes in with one fade of 150–200 ms at 2° of tilt. At that moment it is as flat as the map: **all heights, land and
  buildings, are multiplied by a factor that grows from 0 at 2° to 1 at 15°**, so the land rises as the map tilts and nothing is seen
  double. (Drawn at its full height at once, land 1,500 m above the middle would sit 65 pt off the flat map before any tilt.)
  On a map that lies flat **the graphics chip still gets a hundredth of all heights** (`WorldFrame.order`), and `clipOf` lays that flat on the screen: so a deck stays above the tracks and its own underside, and a
  roof above its floor. What is drawn as if it stood nearer to the eye, because the land is only roughly known (`forward`), does so by as much less as the heights are smaller, or a station's tracks (1.25 m and more)
  would lie over a bridge (0.7 m).
- **3D comes with the flat map's picture on the land** (`FlatSight`). As soon as there is land, however coarse, and the flat map has drawn a frame with all its tiles, the world is there: it looks as the map just
  did, and rises. The ground's own pictures fade in over it one by one, and the houses grow out of it as they arrive. The picture has no lines, signs or names in it: a layer of ours right above the ground of the
  flat map (`SightLayer`) reads in the map's own pass what is drawn by then, and writes it into a texture. `FlatView` says which place is where in it. Until four fifths of the ground's pictures are there the flat map
  goes on under the world, and its picture is taken anew in each frame: so it follows the camera. Land that is higher or lower than the flat map comes into view beside it: there its colours go on, some points wide, turned back at the edge and softer the further out (`groundFlat`), until a picture is there. At no moment is a spot bare.
  There are two such pictures: whether all tiles were there in a frame is known only when it is drawn, and only a whole one comes into use. Against pages that are too coarse it counts fully as long as the camera is
  where it was taken, less with each step away, and half a screen or a zoom level away it is gone; a frame with tiles missing then fills only what has no page at all. It goes too when 3D is left and when the map gets
  another look. Over the photos the layer lies under the flat map's lines: the world draws its own. After a leap to somewhere far away the flat map comes back under the world in the same way, for as long as the ground there has no pictures. It never comes under a finger. The simulator's chip cannot read in a pass
  what was drawn there; in debug builds a second map takes the picture (`SightStandIn`), so films there show the look and not the cost. What follows is what holds where there is no such picture.
- **Nobody looks at an empty town.** The app opens tilted, and until the world is ready one sees the flat map in that tilt, with its streets, plans of houses, stops and names. The world
  comes in once the land in the middle is right to 12 points, four fifths of the ground's pictures are there and no houses are missing up to a little beyond the middle (`WorldPart.isReady`), or 5 s
  after the land with what there is, as long as that is a picture of the ground everywhere, at most three levels too coarse (`WorldPart.isBare`): over the photos the bare ground
  is green. For those it waits up to 20 s in one and the same view, but not when nothing has been on its way for a second (`WorldEntry`). Meanwhile the flat map is used as ever, and what counts is the view as it is then.
  The pictures are copied to the graphics chip meanwhile, too, or they would never count as there. It never comes under a finger (`WorldRenderer.comes`). It comes as flat as the map and then grows out of it in 0.7 s (`WorldAnchor.grown`). Behind another page nothing grows: it stands at once. Without land, offline somewhere new, the flat map stays.
  Over a place nobody has been to, reached in 3D, the ground's picture with streets and plans comes first, and houses grow out of their plans (`Place.b`).
- After the fade MapLibre's layers are taken out through `minimumZoomLevel`, not `visibility`: a visibility change makes it throw its tiles away
  and parse them again on the way back (`fill_layer_impl.cpp`, `TilePyramid::update`). Measured (scene `world-hide`, 27 tiles, hidden for 2 s): by zoom nothing is loaded
  again and 6 are parsed, by visibility 9 are loaded and 10 parsed. For those 6 the flat map comes back under the world at 6° already, and goes above 8°. A tile made while a layer is hidden lacks it for good (`geometry_tile.cpp`, `setLayers`). So the names, which share their tiles with the lines, are hidden only together with these, and before that they are put aside (`MapHost.hideFlat`). Known limit: on the way in the lines go up to 0.3 s before the names, and a tile made just then lacks them; closing that would mean drawing both maps for longer. The world only fades once the flat map has drawn a frame with all of itself, or after 8 s with the app in front: until then it lies flat and is the map.
- MapLibre's own 3D terrain is not used: it is on an unreleased branch, adds some 600 MB of memory by its authors' own
  measurement, and does not stand buildings of ours on the land.
- The world is drawn into its own targets (4× MSAA, reversed-Z float depth, both memoryless) in `preDrawInMapView`, where the command buffer is open and no
  encoder is, and put into the map's pass in `drawInMapView`. Of MapLibre's matrix the x, y and w rows are kept and only z is replaced, so both pictures match
  exactly (its far plane is made for flat ground and would cut mountains). The command buffer is shared with the map: a completion handler reads its
  error, and after `MTLCommandBufferError.memoryless` the world goes to stored targets and less detail.
  Its resolution can so be lowered under load without touching names and signs, which are drawn after it at full sharpness.
- The land under the middle of the screen lies on the map's plane: the world is shifted down by that height. The shift **stands still while a finger is
  down or the map glides** (or land above the middle would run away under the finger). At rest the ray through the middle is met with the
  land, that point becomes the map's middle, and zoom and shift are worked out anew: the picture stays the same to the pixel. A flight goes from the start's height to the end's in one curve, not over
  the land between; a camera that jumps has the end's height at once.
- **Along with something the plane goes with that** (`WorldAnchor.follow`): with the height the followed vehicle is drawn at (`VehicleLayer.Scene.lead`: its ride's heights, so rails, deck or tunnel; the land where nothing
  else is known), in the same frame. It is with it on a steady climb, calm over bumps, and takes some 1.2 s over to a height that is another at once, as when finer land has come. In a tunnel whose heights are not
  known yet it stays where it is, not up on the mountain. (Up to version 9 it stood still from the moment fine land was there: up the Stoos funicular, 700 m, the car was out of the picture, and in the Gotthard the tilt fell to 15°. The scene `world-climb` shows both rides, `FollowClimbTests` measures them.)
  A followed trip looks ahead of the traveller: the plane is as high as the land under *them* (`MapModel.setCamera(…, over:)`).
- **What follows keeps its tilt.** Where land would come in the camera's way (a wall behind it, the mountain over a tunnel) it goes back along its own line of sight until it is 40 m above it (`WorldAnchor.back`), looking
  four seconds ahead, over 1.5 s, and comes back as near as it was chosen after that (with Reduce Motion too): so what is followed stays in the middle. Seen again after a while, the map is there at once, plane and distance, as soon as
  the vehicle's height is known (`MapWorld.leap`). `MapDolly.lift` is how far it is back; the zoom that was chosen is not touched.
- Else the eye is kept above the land by lowering the highest pitch allowed, eased, never by moving the world. The last resort, where land comes near faster than the
  tilt gives way: the eye is lifted to 15 m above it, softly (0.08 s up, 0.4 s back down), and never drawn inside it.
- Taps, long presses, "pick a spot", markers and names meet the land by ray and height (`MapHost`'s projection), as MapLibre's own conversions only know the plane.
- `World` lives outside the layer object: a change of style (light, dark) takes custom layers with it, and a new one is put in after `didFinishLoadingStyle`.

## Sources

| What | Source | Facts (checked 23 Dec 2026) |
|---|---|---|
| Land | swisstopo terrain, `3d.geo.admin.ch/ch.swisstopo.terrain.3d/v1`, quantized mesh with normals, EPSG:4326 TMS, z 0–18 | heights above sea (LN02): Jungfrau 4158.4 m, Bundesplatz 539.5 m. Triangles where the land bends: 1–6 k in towns, up to 71 k in the high Alps (Matterhorn); 5–560 kB |
| Buildings | swissBUILDINGS3D 3.0, 3D Tiles, `sb3_0` and `sb2_0`, Draco | real walls and roofs (LoD2), an id, an EGID and a class for each building; see `docs/map-terrain.md` |
| Bridges | swissTLM3D, read once by `scripts/make-bridges.py`; how they are built from OpenStreetMap | in the app, `bridges.bin` |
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

**403 means "no tile" and "refused" alike**: an empty tile is only remembered while a file of the same folder that is always there answers 200, and not for ever.

**Land and trees lie in folders with a date** (`DatedSet`). The app knows one of each, and at every start asks the service for the newest (`layer.json` of the land names day and version,
`tileset.json` of the trees the day): it counts from the next start on, once a file in it answers 200, and at once if the old folder is gone. Refused or offline, all stays as it is. What was kept from the last start counts only if its day and version are such as the list can name.

**The buildings' two sets** are asked for in the same way (`BuildingSets.ask`), and only an answer with both counts. A set counts, as it comes and as it was kept, only on swisstopo's server and at the level the
app knows, with cells no smaller than 1/2048° and all of it between 3° and 14° east and 43° and 51° north (`BuildingSet.isPlausible`): the older set may shrink as the newer one grows, but not to cells of which a view
would hold far too many. A list that is said to be on another server is not asked for.

## Modules (`ios/Santiago/World/`)

```
World/
  Model/       pure Swift, tested on macOS: geometry, decoders, tile choice, budgets. No Metal, no UIKit
  Render/      Metal: device, pipelines, frame graph, buffers, shaders
  Ground/      land and what lies on it
  Buildings/   swissBUILDINGS3D, landmarks
  Bridges/     decks from swissTLM3D, and their height for what runs on them
  Cableways/   masts and ropes, and the height of what hangs on them
  Nature/      trees, water, sky and haze
  Traffic/     vehicles, the journey's lines and signs
  Names/       the names of the flat map
  Lines/       the journey and the map's other lines
```

- **`WorldFrame`** (Model): positions are metres east, north and up from an anchor near the camera, in the map's projection
  at the anchor's latitude. Tiles keep their origin in doubles; what the GPU gets is a small float offset per frame. The anchor moves when the
  camera is 4 km away; nothing jumps.
- **`WorldPart`** (Render): what every part of the world is to the renderer.
  `prepare(frame)` chooses what is drawn (on the main thread, at most 0.3 ms, no allocation), `encode(pass, encoder)` draws it.
  Parts do not know each other. What they need of each other goes through `WorldFrame`: `ground.height(at:)`, `ground.texture`, `look`.
- **`TileFeed`** (Model + Ground): one scheduler for all sources. Wanted tiles by priority (nearness, middle of the screen, the
  camera's way), split into a local lane (disk and bundled tiles, up to 24 at once with at most 12 slow, never waiting behind the network or host pauses; a tile found on the disk only after that lane was filled, as when the look into its folder ends just then, sends the feed round once more, or neither lane would load it) and a per-host HTTP/2 network lane
  (up to 16 on `3d.geo.admin.ch` = 8 fast + 8 slow with 4 reserved for slow sources; while visible ground is bare and urgent `isGround` tiles (`rank < 150`) are fetching on the network, slow buildings/trees trim from 8 to 2 (10 seats = 8 fast + 2 slow, keeping fast/slow reservations intact during overshoot within the 16-stream gate) and non-essential network terrain bytes beyond `remainingGroundTiles × meanGroundWireBytes` wait behind bare ground — comparing wire bytes on both sides (`.pbf` halved for gzip, uncompressed `.terrain` and JPEG unhalved), refilling seats freed by over-budget land in the same pump, crediting a share of arriving urgent ground bytes so pans/flights never stall terrain, exempting coarse roots (`<= z9`), the camera-middle `isClear` column (`WorldRenderer.clear`), and all local/disk reads, and staying open after `groundPriorityTimeout` (2 s) until urgency ends — 8 each on `vectortiles` and `wmts`, 24 at most in all; capped at 6 in Low Data Mode). Equal-rank ties order by `(level, x, y, source)` so `base` and `relief` for the same ground page start paired.
  Two to four decoders each (by core count) run for fast sources and for houses and trees (`TileSource.isSlow`), given up when no longer wanted, asked again with growing pauses, empty tiles
  remembered with coalesced 403 proof checks. A bundled availability index (`world-index.bin`, 0.5 MB, `ios/scripts/make-world-index.py`) skips absent building, tree and terrain tiles
  without asking the network, and steps aside automatically whenever swisstopo moves to a new release day or terrain version. Each tile is decoded **once** and written asynchronously
  to disk in our own format (immediately visible via an in-memory journal), read in the background and copied to the GPU the next time. Parts only give it an address, a decoder and a size.
- **`Budget`** (Model): what a frame may cost, see below.

### How a part hangs in
A part is a class of `WorldPart` and one line in `WorldParts.add`. It makes its pipelines in `build` (in the background; the flat map stays until then, and a part
that fails is left out), adds its `TileSource` to the feed, and draws in the passes `solid` (no `discard`), `fading` (dithered), `decal`, `moving` (vehicles) and `glass`.
`WorldMap` is what `MapHost` sees of it all (`MapWorld`); its layer is made anew for each style, the renderer stays.

Shaders are text in Swift, with precompiled `.metallib` libraries shipped in the app (`Resources/Shaders/<platform>/<sha256>.<platform>.metallib`, keyed by the SHA-256 of `WorldShaders.common + source`, compile options (`mathMode = .fast`, `mathFloatingPointFunctions = .fast`), language version (`metal3.2`), and minimum iOS version (`26.0`)). Only the variant for the built platform (`iphoneos` or `iphonesimulator`) goes into the product. `WorldGPU.library` opens the ready-made `.metallib` (`WorldShaderPack`) when its hash is present and falls back to compiling the text when a hash is missing, damaged, empty, or fails pipeline creation (in debug builds it logs via `os_log` whether each library came from `pack` or `text` and how long it took; nothing extra is logged in Release), so a stale pack can only be slower, never wrong, and a Mac still needs no Metal toolchain to build the app. `ios/scripts/shaders/build.sh` (run on GitHub via `gh workflow run iOS --ref native-ios-dev -f only=shaders`, which commits the updated pack to the dispatched branch and uploads it as an artifact) extracts the exact interpolated texts from the Swift sources and compiles both platform packs for iOS 26.0; `ios/scripts/shaders/check.sh` (also enforced by `ios/scripts/dev.sh archive`) checks for missing, corrupt, or stale libraries before each TestFlight build. `WorldRenderTests` and `WorldShaderPackTests` compile and verify all of them.

The parts needed for the first picture (`compose`, `LandPart`, `BuildingPart`, and `LinePart` when lines are shown) build first (`WorldPart.isFirst`, snapshotted once in `WorldRenderer.add`) so the first 3D picture does not wait behind the other parts' pipelines and indexes (`BridgeIndex`, `CablewayIndex`, `StationAlphabet`). As soon as the first-picture parts are ready, the remaining parts build in parallel and enter the renderer together in one go — fading in softly (`BridgePart`, `CablewayPart`, `TreePart`, `NamePart`) or swapping their plain buildings atomically in the same frame (`LandmarkPart`, `StationPart`) — so nothing pops in one by one or leaves a bridge-cut gap (`awaitsDecks` holds back bridge-cut ground pages until `BridgePart` finishes, and the flat map's names and underlay stay until all parts are built). Within each part, file/index loading and independent shader libraries run in parallel with pipeline creation. `MTLBinaryArchive` is intentionally not shipped because archives are GPU-architecture- and OS-version-specific and iOS already caches compiled pipelines across warm starts.

### Before the map is opened
The app opens on Now. 0.4 s after that page is there the world is made behind it, and the map draws its first picture to the end, so that opening it shows 3D in the first frame (`MapHost.makeWorldAhead`).
It is left until the map is opened in Low Power Mode, on a hot phone, and for who has not looked at the map in the last five starts (only starts that somebody sees count). Went the app meanwhile, the next start leaves it, and after
two such falls in a row this build does not try again (`WorldAhead`); only a world made ahead that came to its end lies between two falls, not the start that leaves it. The diary below is not open for it: 3D is not on the screen.

- **It has time until somebody asks.** What is built runs at low priority; is the map opened meanwhile, all of it is lifted (`WorldRenderer.hurry`). While the page in front is scrolled the map draws nothing.
- **It costs no data that somebody pays for** (`WorldDoor`). As long as nobody looks at the map, Low Data Mode and, unless the map was looked at in this start or the last, mobile data mean: only what is in the app and on the disk. As
  the map is opened the rest is asked for at once.
- **It ends with the app out of sight.** Nothing is begun unless the app is in front. In the background the map is hidden, nothing is loaded and no frame asked for (a followed trip keeps the app going there, and iOS ends one whose
  graphics chip works, also with the map open: `WorldMap.asksForFrame` is the one door); it goes on as the app comes back (`MapHost.wentBehind`, `cameBack`).
- **It gives way.** On a memory warning behind another page the map goes to sleep at once. Has nobody looked at it since the app was started, the world goes, and is not made ahead again in this start; the same when the app goes to the
  background. On the way back it is then made again for who used the map the last time, but only if it had not been done yet: not at each return. What goes ends what it has begun (`WorldRenderer.end`).
- **Under the camera (AR), a station in 3D or a piste map** nothing is waited for: they need the phone, and the map sleeps after 2 s, whole or not (`MapModel.Away`).

### The land
A quadtree of the terrain's tiles chosen by screen error, drawn coarse to fine, 4 px at first and finer where the budget allows; at most 380,000 triangles
of land, tiles cut into 4 × 4 parts for culling. The meshes stay irregular (Lauterbrunnen, level 13, worst percent: 9 m off, an even grid of 129 × 129 points 91 m).

- **A missing child leaves only its quarter to its parent**, cut out with two clip planes. The other three show at once, and there is never a hole. (At first
  a tile was to wait for all four: at the edge of the data, and on a slow connection, that keeps large areas coarse.)
- **How far a level reaches** comes from its nominal error × 0.7, the same for all its tiles. Measured, 95 of 100 points are within 0.55 … 0.9 of the nominal error nearly
  everywhere, and with one reach a level neighbours always blend at the same distance.
- Each vertex carries its parent's height and slope there. Between levels they are blended **by distance**; a tile that has just come in also starts on its parent and
  leaves it **within 0.25 s**. By distance alone, a tile that arrives late would jump.
- Within a level the edges fit (≤ 0.12 m); between levels there are steps of up to 27 m, so skirts are as deep as the measured step.
- **On walls steeper than 50° the shade comes from the heights, smoothed over some 8 m**, not from the mesh: there swisstopo's points alternate between the upper and the lower edge, each
  looks another way, and a cliff was a comb. swissALTI3D (2 m grid, Lauterbrunnen's western wall) has no such teeth. The shape is left alone. The picture of the ground is taken
  up to 24 times softer there, or every line of the flat rock drawing would be a stripe from the top of the wall to its foot. In its place there is one plain tone with
  strokes as a draughtsman has them, layers and short clefts, near by only. These strokes are **drawn, not measured**: they say "rock", not which rock.
  Beyond 900 m the tone is a light grey (in the dark a lighter grey than the plain); from there to 400 m it goes over to the ground's own tone, for near by most walls stand among houses. In the dark it goes only halfway, or a cliff would be as black as the plain.
- **Low walls**: nearer than 900 m, and in full within 400 m, the slope of the triangle itself counts as well. At a retaining wall's upper edge the smoothed slope is only half as steep, and
  the kerb above it ran down the wall in zigzags (Spiez, behind the tracks). So the ragged edge the land has at such walls (22 of the 70 largest stations have 40 m or more of it) needs no cuts. Water stays water, however
  steep, and has one colour there as on a lake (a weir, the Rhine Falls), a wall beside it does not mirror the sky, a tile's skirt is no wall, and satellite pictures are left as they are.
- **Paths, trails and the dashes of tunnels are at most 1.5 m wide on the ground** (`GroundStyle.Layer.widest`). The flat map gives them points, which from close by were as wide as a road. From afar they are as the flat map has them, never under some 1.8 pixels of a page.
- **Softer than the flat map** (`GroundStyle.soften`): roads and tracks bend within 12 m of a corner, streams within 10, shores and woods within 4, with round joins. The edge lines of roads are
  fine and fade away the further off a page is. From zoom 13.4 on a track is what the stations' modelled ones are, a pale bed of 3.5 m, nearer by with two rails, so there is no step where a station begins.
- **Light rounds the edges** (`LandMesh.calm`): near by, land that is less steep than a wall takes a good half of its way up from the smoothed heights too. Ridges and the upper edges of cliffs are softer, slopes quieter; the shape is as measured.
  Low, short slopes in otherwise even land (quays, ramps, dams of up to some 5 m; fully lit again from 10 m) take the lie of the land round them: they are a few rough triangles, and drew bright
  streaks along the rivers and the tracks of a town. Water is lit as level.
- Woods, meadows and rock drawing on flat ground have the flat map's own strength, so the ground keeps its colours as the map tilts.

- **Cuts** (`LandCut`): where swisstopo's land is wrong under a landmark, or older than it, the landmark's list has a polygon in which the land is never higher than `max` or never lower
  than `min` (`ground` in `docs/landmarks.md`; first for the Sphinx, whose hollow pavilion had a hump of terrain in it; at Zürich Stadelhofen for the hill that hung over track 3 under the promenade). The mesh gets new points along the polygon and along a line 0.25 m
  outside it, so it stays closed and the step is sharp. It is done as a tile is opened, away from the main thread, from level 13; the stored tile keeps swisstopo's heights, and tiles without a cut cost nothing.
- **Covered bridges are houses in swisstopo's data, and hang over the water** (`BuildingMesh.bridges`). A house's lowest corners go 12 m down into the ground; of 361 covered bridges 221 were taken for such houses, mostly because no house near by has a height of its ground. Their walls went down into the river as if they were dams, and ten had a twisted roof (Bad Säckingen): only the lowest corners of the eaves went down with them.
- **Known, left as it is**: swisstopo's buildings have some that lie in the ground (two water reservoirs behind Montebello); their roofs show as pale, ragged patches. Of 1,553 buildings round the landmarks 13 stand less than 1 m out of it.
  Under Stadelhofen's promenade its path is painted on the lowered land, a pale strip beside track 3.

- **In the dark the light draws, not the shade**: on black there is none to be seen. Slopes that look to the sun rise to the grey of the roofs, the steeper the lighter, ice a step more and slightly cool; the
  others stay near the black of the plain, and cliffs stand out on any side. The same ridges are to be seen as in the light picture.

Out to the horizon; over the last 22 km before the data ends the land goes over into haze. From afar slopes are shaded as if they were steeper (up to 2.6 times from 90 km), as on maps
of small scale. An overview of all of Switzerland (levels 6 to 9, 202 tiles, 2.2 MB, `ios/scripts/make-land-overview.py`; it asks for the newest day, too, and writes nothing if the service refuses or tiles are missing) is in the app: the first tilt shows mountains at once, and
without a connection. On frames that ask for tiles, missing terrain subtrees are predicted breadth-first in parallel (ranked behind near buildings except for the camera-middle `isClear` column, pausing at 32 buffered children and resuming at 16 so stalled parents never churn), and finished GPU-layout meshes are kept on disk (`land-gpu`, 120 MB within the 250 MB land disk limit; validated off-main, published only once their parent is in place, with their height `LandSheet` opened off the main thread).

### What lies on the land
**Pages**: a quadtree of 512 px squares on Mercator's map, of the level the screen needs at each place, all in one texture array with mipmaps. (First
planned was a clipmap, rings of 1,024 px round the camera. On flat ground at 60° of tilt it is too coarse, as a tilted view needs its sharpness in a long wedge, not in a square:)

| 60° of tilt, flat ground | Memory | Pixels of the screen a texel covers: worst, 90 of 100 |
|---|---|---|
| 7 rings of 1,024 px | 39 MB | 5.6, 4.3 |
| 7 rings of 2,048 px | 157 MB | 2.8 |
| 34 pages | 48 MB | 2.0 |
| 46 pages | 64 MB | 1.5 |

- 48 MB at 60 Hz, 64 MB on a Pro, taken at the start and never more. A margin round each page, so that anisotropic filtering shows no seams.
- Multiple ready pages are copied in a single blit pass per frame (starting at 2, adapting up to 6 once the copy frame finishes on the GPU with GPU < 3 ms and copy-loop prepare < 0.25 ms, shrinking under load or light quality, guarded by a 0.15 ms copy-scheduling cap and 10 shared staging buffers). Before the 3D world is visible (`!world.isSeen`), copies burst up to 6 (capped at 2 under light quality, or kept at `batchLimit` if slow GPU frames already lowered it below 2) and land opaque without the 0.25 s fade without steering `batchLimit`; `before` re-checks `world.isSeen` so a frame that turns visible after `prepare` fades normally and tracks GPU timing. Each layer is taken before the frame's table is written, so no frame reads a layer while it is being copied, and skipped frames release every queued layer. Until a page is there the one above it is shown, then the two are blended: never white, never empty.
- Uncounted coarse cover pages (up to three levels above bare pages, taking only free or idle layers, never counted in `wanted`, `bare`, `lacking`, `strain` or `isWaiting`, disabled while `FlatSight` covers the ground or in Low Data Mode, and kept across look switches until the new look finishes) cover leaps, cold views and `z12` zoom-outs before fine pages arrive without changing resting pages or `strain`; a page reclaiming its own cover's layer appears immediately so it never flashes `z6`. For vector maps, `z15`–`z19` pages reuse their `z14` ancestor (zero extra vector tile downloads), while `<= z14` pages request a 3-levels-coarser cover only when at least four bare pages share it. Cold (`minCold = 4`) and stale (`looks = 8` floor) page height lookups share a 0.15 ms time budget up to 128 real lookups per frame, using `shift ± half` stand-ins (never cached, never counted against lookups or `late`) instead of exploding to `z19` on `(150, 4700)`. Streaming land updates never defer ground vector asks on two consecutive frames.
- Light, dark or satellite: the old pages stay, each until its new picture is copied into its place, the nearest first. The vector tiles are the same for light and dark and are kept.
- When more is wanted than there are pages, all of it becomes a little coarser. What is seen in the place of a page that is still missing, coarser or finer, keeps its own until that page is there: with
  nothing free, only those pages are made first that take the place of what is seen there themselves. If there is none of those either, all becomes a little coarser until there is: nothing that can be had stays missing on a map that stands still. As soon as
  less is wanted it becomes sharp again, also on a map that stands still: so when the land's heights are known, for until then far more pages are wanted. While the map moves only once a quarter of the pages is free, or it would
  go to and fro; one that stands still goes back step by step as far as there is room.
- A page whose picture cannot be had just now is asked for after all the others, and one that is two levels coarser (`GroundPages.stead`), or more if that cannot be had either, comes in its place as soon as it would
  have: from level 14 on the drawn ones are all made of the same tile. It takes a free layer or one nobody sees, never another one's that came like this. Where all pages come, none of those is made.
  "Cannot be had" is: one of its tiles was asked for in vain, or its service wants no questions for now, and the page was not drawn at an earlier visit either. What is on the disk comes without its tiles.
- One lookup from a place to its page, used by the land and by the roofs: with satellite pictures every roof has its real photo, at no extra cost.

The normal map in it is **drawn from the flat map's own style**: `ground-light.json` and `ground-dark.json` and swisstopo's vector tiles, their rules worked out for the zoom a page
is seen at, painted with CoreGraphics in parallel across four background workers (at most two parsed vector tiles each, eight in all), given up when the page is no longer wanted.
Finished pages are kept on disk compressed with LZ4 (`ground-page`, 15 MB per look across four looks within the 140 MB base map disk limit, keyed by precomputed hashes of the style files, `bridges.bin` and the app build;
levels below 17 share the bridge-free coarse shelf so warm starts read them before bridges are open). So there is one place for colours and widths, and the ground
does not change as the map tilts. Names, icons and patterns are left out. `GroundStyle.world` adds what makes mountains of white cloth, very quietly: swisstopo's rock drawing
(`hachure`), scree, glaciers as the lightest tone; and it takes the outlines of houses back to a breath, for where no building has come yet. Water is marked in the page's fourth
channel and mirrors the sky a little at a flat angle; it does not move. Satellite comes from SWISSIMAGE tiles, four to a page.
Names are ours too in the world ([below](#names)).

### Buildings
- The rules learned on the web hold (`docs/map-terrain.md`): cells picked by nearness, faces welded, walls on terraces, the journey seen through buildings in its way.
  But buildings stand **at their true height**: the web's feet on the drawn land go, walls are only made longer downwards, with land of z 15 or finer under them.
- To scale, always: the land is not exaggerated (the web's 1.3 goes), so slopes, roofs and terraces fit each other.
- **Every building of swissBUILDINGS3D, not a choice**: from zoom 13.7 each in a simple form, from 16 with its full roof. No holes in a town. Where the limit of
  triangles bites, the far ones get simpler; they do not vanish. The cells are those the view covers, up to 7,600 m from the eye, and 500 m round the middle ahead of time.
- Four levels in one file: all faces; corners within 1.2 m made one; within 3.5 m; and for the far ones the outline on a 6.5 m grid, small houses as a box along
  their longest wall. A cell changes where that is some 1.5 points on the screen, sooner when the cells in view have more than 260,000 triangles
  together (`BuildingDetail`). Levels and arrivals change by a dithered crossfade, never by a jump.
- **No lines on them**, near or far, light or dark: their form comes from light alone. swisstopo's walls and roofs come in many small pieces, so what is one face is
  worked out while a tile is made (`BuildingFaces`): points within 30 cm become one, triangles that look the same way within 8° are one face with one tone, a face too small
  to be seen as one (1.5 m², 70 cm across) takes its neighbour's, and only the narrow strips of a round roof have their light run into each other. Each corner carries its
  face's direction; the coarser levels keep the directions of the first, so a change of level changes no tone.
- What would be a line by accident is none either. The side of a pillar or a ledge up to 1.3 m wide has the tone of its wall, a step in a roof below 70 cm that of the roof.
  Walls that are indoors on both sides (`BuildingRoofs`: a roof over them 0.7, 2 and 3.5 m away to either side), between two houses or inside one, are left out: they end exactly
  in the roofs and fronts and dotted lines through them. A wall that is partly indoors is drawn five pixels' breadth further back, the others 1.5, and roofs are half a pixel wider.
  On `sb2_0` tiles wider than 500 m, `BuildingRoofs`'s stepwise scanline sums can differ by one ULP from direct division; across 3,033 real swisstopo tiles, 2 wide `sb2_0` tiles differ by one wall's indoors flag (`way` 254 vs 255), with zero position, normal, foot, or triangle-count differences.
- That made the towns cheaper too: without the pass for the lines and the hidden walls Bern by the station has 148,000 triangles instead of 203,000,
  the old town at zoom 17 173,000 instead of 305,000, 2.2 ms instead of 3.6 on the graphics chip of a Mac.
- Colour: roofs and walls in the neutrals of the map, light and dark; the two sides of a roof, and walls, differ by how they lie to the sun. A station's walls
  have a breath of petrol, its roofs are like everybody's: a tinted flat roof looks like water. Roofs without walls (`Offenes Gebaeude`, `Flugdach`: the Baldachin in Bern) are a
  sheet of light grey one sees a quarter through (one of the four samples of a pixel stays open, so nothing has to be sorted), with a soft shadow on the ground. Photos on roofs only in satellite, and last of all: up to about 15 m of height; higher ones lean in the photo (the Prime Tower's roof lies 14 m beside
  its foot) and get the colour around, softer with the height. Walls, which no photo from above shows, are plaster with a third of their roof's colour.
- A cell is about 120 × 110 m in `sb3_0`, on average 80 KB on the graphics chip; at most 96 MB are kept.
- Baked contact shade everywhere. A soft shadow from one sun only once a phone has shown there is room for it, and none in satellite, whose photos have their own.

### Landmarks
The buildings people know, modelled by hand in code, each replacing the ids it stands for (`replaces`), at three levels of detail,
in the app, so they are there first. `ios/docs/landmarks.md` has the method, the format, the list and each one's measured error. Well-known bridges are among them (group 8): their decks lie on the lines of `bridges.bin`, so what runs over them stays where it is.

### Bridges
The terrain has no bridges: without them roads and rails dive into every valley. `scripts/make-bridges.py` reads the bridges of swissTLM3D once (73,194 pieces with the ramps) and writes `Data/Map/bridges.bin` (1.9 MB, in the app, so there
is nothing to load): the middle line of each piece with its height, its width, what runs on it, whether another piece goes on at its ends, and the first eight digits of its UUID. How it is built (arch, truss,
ropes …) is OpenStreetMap's word, from the web's `bridges/`; where that has none, a bridge that is of stone for Wikidata (23, as Wiesen, Schmittentobel, Brusio) has arches. Nine bridges in ten have no such word and get a slab with piers. Pieces side by side at one height, two tracks or a road and its pavements, lie on one body (10,856 of them on 5,384 bodies); one that lies more than 0.3 m below the top of the body or 1.1 m above it stands on its own. Where the survey cuts two carriageways at different places, each goes on beside the other, but on the next body; there one of the two bodies stays as wide as up to the other (the A9 by Vevey had a slot of 5 m in its median). A body reaches under the outer edge of all it carries, over a slot of up to 5 m; a way that is further away, or climbs beside it, for more than 12 m leaves it and has a deck of its own (20, most of them one of two carriageways that part). Where a way on it lies lower than its top, the body goes down to it, by half a metre at most. Where the survey has several tracks with their points in one mesh (89 times, as at the Lorraine viaduct in Bern) each track is followed for itself. `scripts/prove-bridges.py` reads the file back, looks at
known bridges, at the height of each piece over its body (187,650 places) and asks swisstopo's height service about all 125,204 ends (`--ends`): half of them are within 7 cm of the land, 99.5 % within 2.5 m. It also asks about each end that was led on (below).

- **Bridges the tiles lack.** The pieces are from swisstopo's 3D tiles, and those lack 3,401 that the survey itself marks as bridges (894 of rails; 1,624 of roads, 187 of them over 100 m long, as the Nydeggbrücke in Bern; the rest are paths and stairs). They come from its lines (`swiss_lines.py`, read from the 3.6 GB archive in parts). **Every piece lies on the survey's own line** (60,719 of 60,731), not on one threaded through the tiles' mesh: the two are the same to the millimetre where the mesh is a plain strip, but where bridges cross, or its end is not square, that one was up to 2 m beside its road and 7 m off at an end. Three long bridges are in the tiles as one piece, while the survey has them in parts by now and keeps the number for one of those: they gave the Osttangente in Basel (2.1 km) and the Sihlhochstrasse in Zurich (1.5 km) a second deck, up to 5 and 2.6 m over or under the first.
  Where the directions of a road are apart, the ground's picture has each a little beside the survey's one line; the deck is moved by the same (`APART`), so that a road goes on from the land to its bridge without a jog, and the file says how wide it is painted there (`Piece.painted`). `--gaps` fails when a deck is more than 1.3 m off the survey's height; of the 36,242 decks of rails and roads it can compare 99.8 % are within 0.3 m.
- **As high as they are** (`bridge_scan.py`). The survey's bridges are compared with swisstopo's laser scan (swissSURFACE3D Raster, half a metre) every 2 m. Where the two are more than 0.5 m apart along 8 m and more, and it is the bridge that the scan has there (not a roof, a railing or trees), it is put at the scan's height: 1,196 bridges, up to 2.1 m, two lanes of the Dreirosenbrücke up to 2.6 m. What joins it goes with it over 30 m, stairs and ramps too, and an end that lies on the land stays there (968 lines; `scripts/bridge-heights.json` has all 2,168). Of the 31,378 it can measure half are within 0.07 m of it. A footbridge of 60 m and more that hangs from ropes, and that the survey draws straight from bank to bank, gets the curve that the scan's places on its deck lie on; where the scan has too few of them it stays straight, no sag is guessed. Two walks under railway bridges (Grandfey, the SBB's at the Sitter), which the raster cannot see, are set by hand to the height of the scan's points. So is the motorway on the lower deck of the Dreirosenbrücke in Basel, of which the survey has only the two ends: the points on that deck's rim lie 2.6 to 4.4 m higher and 6.4 m below the street, and the two decks were designed 6.5 m apart. A lane of a wide bridge may be up to 4.5 m off, where the line beside it on the same deck is as high as the scan says and the lane's own ends are nearly right (that bridge's two). The fifteen a landmark's model stands for keep the line that model was laid on, and six have theirs from the scan's points (Reichenau's gangway, the hanging bridges at Randa and at the Trift glacier, the Polybahn's rails) (`scripts/bridge-marks.json`).
- **As wide as they are** (`bridge_widths.py`): the outline of the bridge in the cadastral survey (Amtliche Vermessung), or OpenStreetMap's (`man_made=bridge`), says how far it reaches to either side, every metre. 20,400 of 67,730 have the first, 1,360 the second; the others are as wide as their kind of way with the usual edge. 911 get wider or narrower on the way, and a path's bridge is as narrow as it is (5,784). **A covered bridge ends at its walls** (`bridge_walls.py`): the outline is that of its roof, so 162 decks stuck out of their house; now each reaches to 0.1 m before the walls that swissBUILDINGS3D has.
- **Bridges no map has.** At Feldstrasse in Zug the survey only calls the road below an underpass; the rails go on over it, 6.9 m above. `bridge_gaps.py` looks for ways that cross a drop: rails all along, every 4 m, roads and paths where they cross something deeper that lies on the land itself (no tunnel far below, no brook in a pipe). What the survey calls an underpass counts to 5 m below the land, a tunnel to 2 m, water in the country as in a town. Where the land falls away by more than 1.5 m and comes back within 70 m, that part of the way's own line
  becomes a deck (2,529; marked in the file as cut from their way, `Piece.isCut`, like the ramps and the pieces of "Ends" below: 9,060 in all). Where OpenStreetMap has a bridge there, drawn by other people, less of a drop will do, and what stays low for longer than 70 m gets its deck, too (`Seen`). A road or a path steeper than its kind may be (`STEEPEST`: a road 0.2, a path 0.6) gets none: that is a lift, a ladder or a step in the survey's line. What stays low for longer is a dam, or a line newer than the land's model, and gets none; nor does a deck that would end in the air. One that goes on from a marked bridge is kept. Of two at one place the longer one stays, and where a way has its bridge already it gets no second deck a little beside it (`doubles`). `scripts/bridge-gaps.json` has each of those with its word.
  `prove-bridges.py --gaps <cache>` fails when a railway or a road hangs more than 2.5 m over the land without a deck and without a word, when a deck ends there though its way goes on to the land within 70 m, lies across its way, has a hook, stops before the next one, lies on another one without being joined to it, or is drawn twice, when a road ends in the air beside a bridge the survey links it to, or a deck is steeper than its kind may be, and compares OpenStreetMap's 5,830 railway bridges: 16 have none here, each looked at (four are newer than the survey).
- **What holds them** (`Build`, `Support` in `BridgeFile`; `bridge_build.py`): of a body, or a piece on its own, where its piers stand along the line and beside it, how thick, how wide and how far turned they are, whether round; where a great arch has its feet, pylons with their height, the depth of a truss and whether the deck runs through it. Measured are the pillars of the cadastral survey (Amtliche Vermessung, single objects, to some centimetres) in the 19 cantons and Liechtenstein that give them freely with the source named; St. Gallen's may not be passed on, and six cantons ask for a permission. A pillar belongs to the lowest deck it lies under by half of its width, and to those beside that one at the same height; where a survey has only the pillars of one of two carriageways, the other stands in line with them. One with nothing of itself over it holds another deck and is left out; one where two pieces of a bridge meet is a pier, no abutment. An opening wider than its bridge may have (`widest`: some two times the others, or as high as the deck is, and never more than 170 m) lacks a pier there and gets the usual ones. Where the measured openings grow towards the widest it is the main span and stays open (`main_spans`: the Biaschina viaduct's 160 m, Basel's bridges over the Rhine). Of 11,559 bridges, each from one end to the other, 2,129 have theirs all measured, 328 in part.
  **8,985 are worked out**: as far apart as is usual for that kind of bridge, structure and height (the medians of some 2,300 measured ones, `usual`), and so that none stands on a road, a track or another bridge below, and in a river only where the span would be too long; where a road runs along below for longer than that they are columns beside it, as far as they are still under the deck, or one stands at the last free place before the road and after it. A track takes 2.8 m to either side of its middle. None stands closer to another pier than that one is long and 3 m more (`crowds`). The survey cuts them into 13,046 parts; 3,119 of those span from end to end and say so. So does a walk through a gorge, which hangs on the rock. The survey cuts a bridge where a border or another way meets it; one with a single great arch, or one that hangs from ropes, lies on one body all the same and is built as one (`as_one`). Of a cable-stayed bridge whose piers are measured those beside the one far widest span are the pylons. The file marks what is measured (`Build.isMeasured`). `scripts/bridges-known.json` has what is published of 301 well-known bridges, each with its source (structure, spans, height; the German and the French Wikipedia and Wikidata; `make-known-bridges.py`, which also names what those pages say in their text only): 260 of them are found, and their structure, spans and openings go before what OpenStreetMap calls them and before the usual ones. The published span counts once, for the widest opening, or for as many as are published; a bridge with one great arch gets one, and the usual piers before and after it. Of four carriageways every opening is published, and the pier the survey lacks stands where they say (both of the Biaschina viaduct's, the Dreirosenbrücke in Basel, the Fridolinsbrücke at Stein).
  `prove-bridges.py` fails when one of those is not as it is published, for a foot without an arch or a pylon without ropes, for a worked-out pier up against another one, and for a measured one beside its deck; with `--before <file>` when a bridge has lost half of its measured piers since that file; with `--last <file>` when one opens more than 1.5 times as wide as in that file, for a worked-out pier is gone; with `--worst` when a pier nobody has measured stands on a road or within 2.2 m of a track's middle, when an opening is more than 2.5 times as wide as is usual for no reason (its limits are its own, not those of `bridge_build.py`), when a way is beside the slab that carries it for more than 12 m, or more of them are in all than in the file of `--before` (`edge_in_lane`), and when a deck for wheels runs right over another one with less than 3.6 m of room, or straight from bank to bank under a bent one (`doubled`). Those that are right all the same stand in it with their reason (`OTHERWISE`, `FEWER`, `WIDE`, `OPENED`).
- **`BridgeMesh`** builds the bridges of a square of 1.7 km away from the main thread, in four layers (`Layer`): what is always drawn; parapets, drawn within 1,800 m, which grow out of the deck on the way there; railings, a veil one sees through, within 1,100 m; and what lies on the land, within 1,800 m. The first two are one call, the others one each and only near by. A square further away than 2,300 m is made with the first layer alone (`isWhole`), once more with all of them as one comes nearer, and plain again once it is further away than 3,000 m (`BridgeUpkeep.wantsAll`; in between it stays as it is). How far away it is counts from its decks, also where they are high over the middle of the map or over the eye (`BridgePart.away`). In that far one a deck is its top and its two sides, one on a slab its top alone, a truss the two sides of its bars, round piers have six sides, and lines leave out what is less than 0.3 m to a side or 5 cm up (near by 5 and 3 cm): a metre is less than two pixels there. A file cannot break a mesh: an arch between two feet at one place is left out, and so is every triangle with a corner that is nowhere; `BridgeTests.noFileEndsTheApp` tries random bridges and damaged files on all that uses them.
  Measured are the deck's line, height and width, and the piers the file has (above). **All the rest is what is usual for its kind and not measured**: thickness, beams, parapets, abutments, the piers and arches of a bridge the file has none for, the height of a truss or a pylon.
- **Where a road meets its bridge** (`BridgeEnds`). The road's deck gets as wide over its last 8 m as the ground's picture has the road (`Piece.painted`; where the file does not say, as `GroundStyle` has its kind), comes down or up to the land over 9 to 24 m, 14 m for each metre, and goes on for 9 m more on the land (a path for 3 m), close to it and in the bend it came in, where it fades into the picture; it begins 0.3 m before the deck's end, on that, for side by side a fine line of the end's wall showed between the two. So neither shows an edge, whichever is a little wider, whiter or further to the side. The lines along its edges end 1.5 m behind the deck, or with the wall that holds the road: the ground has its own from there on, and at a crossroads none. Where the land is higher than a deck before its end already, the deck is drawn over it from there on; a road on a slab from where its slab is, for that lies lower and goes under sooner. The land is drawn more roughly than an abutment's edge is, and has often fallen away at the deck's end already: where it is there again up to 3 m behind that, the deck stays up and its road goes straight on to it (`BridgeMesh.bank`, for what drives there too). Below, the end rests on an abutment where the land is 1.2 m under the deck's underside, and walls hold the bank at both sides as far as it falls away, 6 m at most: for 4 m (2 m beside a path, which fades sooner) as high as the road, whose edges stay as high as its middle there and whose parapets stand on them, then down to the land.
  A deck whose end is more than 2.5 m over the land with nothing going on lies on a bank there, 2 in 3 down to the land all round (up to 14 m high; higher ones keep a wall). `Structure.ramp`, the way behind an abutment that the land's model lacks, is a road on such a bank, and has an upright wall where another deck is in the way of its slope.
- **Parapets**: a wall of 95 cm on roads and on viaducts of stone, a railing of 105 cm for people on foot and for tracks. They stand only where the land is 0.6 m or more below the edge, and not where another deck lies beside it or opens into it, nor where a road on a slab leaves that over its edge; where a deck goes on straight into the next one its parapet does, too. A parapet leaves out every point that lies on the line between its neighbours (2 cm to a side, 1 cm up): that is three fifths of its triangles.
- **What it looks like from below** (`BridgeStand`): a slab; from 45 m on, over spans of more than 18 m, a plate on a beam as deep as a 24th of its span; over spans of more than 65 m high above a valley deeper over its piers (a 17th). A plate on narrow piers has a beam across their heads. A truss under a road or a path is only drawn where its height is known: nearly all the others are in the walls of covered bridges of wood, which are there with the houses, roof and all. Arches go from pier to pier; one that opens wider than 36 m is slim and carries the deck on walls. A truss is a lattice, under the deck or beside it, a pylon goes on over the deck and holds ropes, which are never drawn thinner than 1.3 pixels.
  A low deck lays a soft shade on the land. No pier goes through another deck.
- **Joints** (`BridgeJoints`, made with the mesh, for the decks of roads that the file has joined and that lie within 1.2 m of height). Where two go on into each other, also round a corner or lying on each other by up to 6.5 m, both have one cut, one width and one height there. The road and what lies beside it come to that each for itself: the road's edges go on where they are, and a wide pavement or a hard shoulder comes to the next deck's over 6 m, or 2.5 m for each metre it has to go. A joint knows how far a deck reaches to each side of its line (one with a hard shoulder reaches 5 m on one side and 0.4 m on the other), where it gets wider, and that it ends at its cut: a short part 20 m wide is no round of 20 m. One that comes to the side of a deck that goes through ends at that one's edge, its sides led round into it over 4 m, and covers the line along that edge; over a pavement or a hard shoulder of 1.4 m and more it goes on up to the road, 6 cm above it; where that edge bends away from it, as in a fork, it goes on up to there (`Mouth.gap`; 7 m were open at a ramp in Basel); a short one between two roads does so at both ends, and one that ends up to 6 m past that road does so if it lies on another deck there. It opens over 40 m at the most, and only where the two heights differ by less than 0.5 m: what runs along beside a road, or lies on one slab with it, is no ramp. Carriageways or a lane that go on in a wider deck share its width over their last 15 m; what is painted keeps its distance from both edges there. A slip road's line turns square onto the carriageway's middle over its last 10 to 25 m, for there the survey joins its lines; nobody drives like that (`BridgeJoints.Lane`). Drawn, its lane goes on beside the carriageway from where that turn begins and grows narrower until it is part of it, its hard shoulder first, 110 m on from the survey's end at the most (usual, not measured); between the two is a pointed nose: where 1.2 m are left between them they close over 12 m in one bend, both parapets end beside each other where 70 cm are left, and further on the two painted lines meet. From there on one parapet goes along outside. It is held by what holds the carriageway there, and where another deck is in its way, or there are less than 30 m, it opens like a road. So does a road of less than 30 m, which is the way round a corner of a crossing, and one that is more than 24 m beside the carriageway where its turn begins. A road on a slab ends there on that where the one that goes through comes onto it, too. What only crosses has no joint, and none is made that would take away what a deck lies on. 3,419 ends go on, 248 open into another, 43 run out beside a carriageway, 351 have none and stay as they were: most are short, at a corner where three meet, or meet the road on the land. Along the middle of 39 decks a little is still bare, at crossings of many roads: 1.5 m at one (46.22998, 6.10787), half a metre or a metre at the others. A road on a slab stays as wide as it is there, for the slab has another colour and its parapets stand at its edge; the deck that goes on from it comes to the road's width, and to the slab's edges where no other road lies beside it or comes to the same joint. All bridges of Zürich (58 meshes) take 28 ms on one of a Mac's cores, those of Bern 12, of Basel 20 (16, 7 and 11 without joints, ends and parapets), the slowest mesh 9 ms, away from the main thread, which only copies them (at the Hardbrücke 1.6 MB, 0.1 to 0.5 ms). What drives on a slip road goes as its lane is drawn: the index knows the few of them (`BridgeIndex.led`), and everything that asks for a deck to drive on has them (`asDrawn`), so that no vehicle crosses the open air before the nose. (The scene `world-bus:46.45258,6.89738,19,58,130,75` puts a bus on the nearest one, 75 m before its lane has run out; `world-tour:<seconds>;<place>;<place>…` shows many places in one start of the app, for a script that takes a picture of each.) Else a vehicle's height is still the file's: on the joints it is within 0.3 m of the drawn deck at 99 % of the places, and more than 0.5 m off it at 5, all on one ramp at the Glatt centre.
- **Ramps** (`bridge_ends.py`). Behind an abutment the way often goes on over a bank that the land's model lacks, has too low or some metres too far away: the road dived from the bridge and climbed again. There the survey's own line of the way says where it goes, and a ramp (`Structure.ramp`, earth with slopes of 2:3) follows it to where the land has come up to it: 6,107 of them, 40.4 km, half shorter than 2 m. 265 stand between upright walls (`Structure.dam`), for a slope would lie on a road, a track or a house. 4,824 ends that lay under the land begin where the deck comes out of it.
- **Dams.** Where a railway goes on between two bridges for at most 100 m, more than 2.5 m over the land all along, there is an embankment that the land's model lacks (the tracks at Zug, some 6 m high; a funicular's goes on along its viaduct). It is in the file as a deck of its own kind (`between`, `Structure.dam`) and is drawn closed, with walls down to the land and no piers. At Frutigen, where a road goes under the railway, nothing is made: the land is at the height of the rails there (±0.1 m), so the road below is an underpass in it.
- **Ends.** 70 ends of funiculars and 94 others that led on straight would miss the land go on to it along the survey's own way (`climbing`, `onward`), as stairs where that is a staircase, but never along a lift; 25 stay short, most of them in or beside a house or a station's hall. 119 slip roads ended in the air beside another road's bridge, or touched it with a corner only and stopped more than 2 m before it: they go on to it along the survey's short link (`linked`), which is no deck of its own but the end of the slip road, in one bend (`led_round`). Where one deck ended up to 8 m before the next, they are joined (92, `open_gaps`). An end that lies on another deck is joined to it, also where both end at the very same point (`on_another`), else there would be a wall under the junction. Where no other piece goes on, the last 9 to 24 m come to the land as it is drawn, without a step; one more than 2.5 m off the land stays at its height. Up they come by 0.6 m at most: a higher bank covers the end of the deck, and what drives there is on the bank. The survey ends a bridge at its abutment while the land's model still slopes up to there, which left holes of some metres before the bank (2,009 ends hung more than 2.5 m over the land), and 5,321 roads and rails that hung 0.65 to 2.5 m dived to it in their last metres, by a tenth and up to two fifths.
  `make-bridges.py` leads 5,133 ends on, as steep as they are, to where the land crosses the deck's height: by 2 m in the middle, never into the land; within 15 m, or 8 m where a road or a railway only dived. **When in doubt an end stays as the survey has it: a short gap is better than a deck through a house.** So 70 are left: stairs, paths that need more than 5 m, ends steeper than 0.2, those with another bridge or a house in the way or a road or a railway
  2.5 to 4.5 m below (with more room it is what the bridge crosses, as water is), and of a piece that would more than double the longer end (the houses are those of swisstopo's older map, a new one may be missing). Those led on by more than 7.5 m and high over the land were looked at on the aerial pictures; six are not right and stay (`BY_EYE`). `scripts/bridge-ends.json` has each end with its metres or the word why not.
  Funiculars are too steep for that: where the survey's own track is on the land within 20 m of such an end, a piece of it is added, and the car does not float over a deck that dives.
  `prove-bridges.py --ends` fails when one lies more than 0.3 m under the land, goes through something, is long and has not been looked at, or was left without a word, and when more than 10 roads and rails dive by over a tenth though their bank is near (it finds none). 1,706 still do for a reason: 1,593 are short pieces that hang 0.65 m at most, 72 have no bank within 8 m, 11 a word, 30 are led on to 0.6 m over it.
  **What still hangs.** 448 ends are more than 2.5 m over the land with no deck going on (version 6 had 1,741 by the same rule), 161 of them of roads and rails (904): 67 at a house, 1 where a landmark stands for it, 5 beside another deck, 13 at a lift or a link, 6 at a tunnel, a gallery or a building, 10 at stairs; for 23 the way stays up for 70 m, an embankment the land's model lacks or a road newer than it; for 36 the survey's way ends there. `--gaps` prints them by reason. Nobody has looked at each.
  GitHub's workflow "Bridges" makes the file and measures it in some twenty-five minutes, and fails when one of the provers does (by hand: `gh workflow run Bridges --ref <branch>`).
  `prove-bridges.py --worst <cache>` measures how each end meets the land and its way, decks under the land, piers that stand on a road, and OpenStreetMap's bridges without a deck here, and prints the 30 places that are worst.
  Ends over water and ramps that were never finished stay as they are, too. Such an end lies on a bank, or on a wall where it is too high for one.
- **The ground's picture** leaves the bridges' own roads and rails out of its pages from level 17 on (0.4 m a pixel, up to some 1.5 km away), and what is under a bridge stays. Only what one of these decks carries is left
  out: where the file has no bridge the road stays in the picture (`BridgeIndex.bare`). Rails and roads on a deck no map has are left out just there, but for 2.5 m below its edge (`BridgeIndex.left`). What the maps have as a tunnel below it is drawn as a road where it is under the deck, and only if the survey has it within 2 m of the land there, an underpass within 5 m (`Piece.isOpenBelow`, `BridgeIndex.open`): the motorway tunnel at Seelisberg lies 249 m below such a deck and is 2 km long in one tile. The deck has the road's or the track's colours painted on it. Further out the picture has them, as the flat map does; only
  bridges of 45 m and more are still drawn there, up to 6 km (3.5 km with lighter land). The short ones are drawn as far as such pages reach and 300 m more. When the file is read, only the pages from level 17 on are made again.
- **When a square is made again** (`BridgeUpkeep`): up to two squares mesh in parallel (`parallel = 2`, never the same square concurrently). While land overlapping a square is still streaming or warm height sheets are still attaching, it re-meshes at most once a second; once overlapping land settles (all overlapping wishes fulfilled or failed/paused and sheets attached), it refreshes immediately without waiting out the 1 s debounce. Unrelated distant land arrivals and evictions are skipped via `LandStore`'s 64-entry `(version, rect)` change ring (recording each eviction's rect at `version + 1` and raising a history floor only on ring overflow or `clear`) without waking settled squares, and due squares are scanned longest-waiting first (up to 16 scans per frame, no-op checks not spending a build slot) so near squares cannot starve farther ones; something that stands for a bridge and was not known to before (a station's, for the landmarks' are all known) has its square made again at once (later only in backoff). When there is no room in the store it is tried again after 2, 4, 8 and then every 16 seconds, and what was there stays.
- **Height for what moves**: `WorldContext.decks` (`WorldDecks.deck(at:toward:on:)`) says how high the deck is on which a train, a bus or a walker is, the ends included. The direction tells a deck from the one below it; without one there is an answer only
  where there is no doubt. On a Mac 0.4 to 0.65 µs each.
- **Cost**: a square is one draw for its decks and parapets, near by one more for its railings and one for what lies on the land, and each of those once more for every bridge a landmark may stand for. Zürich HB has the most triangles (118,000 decks, 11,000 parapets, 2,500 railings, 7,500 on the land), then Basel and Bern; they count in the frame's, so the trees make room. `BridgeTests.theTownsStayLight` prints them and fails above 170,000 all round, as far as they are drawn, also just after a flight, when everything up to 3,000 m is still there with all of its layers (a picture has only what is in view): 155,000 in Zürich, 100,000 in Basel, 58,000 in Bern.
- **Not as in reality**: the Sitter viaduct's main span is a steel truss; the data says arch, so it has one of 120 m there while its landmark is not. A bridge the file has no piers for stands at the usual distances, never in another deck, but one of its piers may stand on a road or on water: nothing here knows those. (The piers the file has are kept off the roads, tracks and waters below.) The best known bridges can get models of their own, as the landmarks have.
- A piece whose UUID is in a landmark's `replaces` ("ID_" + UUID, as for buildings) is not drawn while the landmark is there, nor its body. How its road goes over into the land is in the part of the mesh that is always there, behind the plain bridge and behind the model alike: that does not change when the landmark comes or goes. It begins as wide as the model's deck, which has the real width with its pavements, and narrows on the land to the street's width there, over 1.25 times the difference and at least 8 m (`BridgeModelEnds`, `docs/landmarks.md`). Its square's mesh has both, with and without it (`BridgeMesh.Swap`), and in each frame one of them is drawn, as the landmark is there or not: never both bridges, never none, and nothing is made again; `prove-bridges.py` fails when one lies in a landmark's model that does not stand for it. The footbridge of the Welle in Bern, whose model is not in the app yet (`bern-welle`), will be 13 of them; until then they are drawn like any other. The Kirchenfeldbrücke's model stands for its three; what runs over it still takes its height from them. swisstopo's tiles hold
  each piece twice, once under its UUID and once under a "kml_…" name.
- **Tunnels** need nothing: the land is closed over them, and the picture of the ground dashes them.
- **Open**: 36 ends of roads and rails in the air where the survey's way just ends. 19 pairs of roads side by side have a slot between their two bodies though neither goes on in the other's (the Münchensteinerbrücke in Basel): most are one closed deck in reality, but some are two bridges with a gap one looks down through (47.20283, 8.68538), and nothing in the survey tells them apart, so all stay open. At three places both bodies end some metres before each other, which leaves a slot of 1 to 3 m between two decks (the A9 at 46.17685, 7.02618, a road beside its railway at 46.18622, 8.75325, Basel at 47.54351, 7.59909). By the Negrellisteg in Zürich the land's grid of 2 m
  smears the retaining wall into the tracks' space: 1.7 m beside the rail the land is up to 0.9 m above it: that belongs to the land.
- Where a landmark's bridge has its rails itself (`rails` in `landmarks.json`: the Polybahn's), the station's track and the bridge under it are a piece of their own that goes when the landmark comes (`WorldStationMesh.Carrier`).

Retaining walls come later, from the same data.

What goes along on the land asks `WorldContext.way(at:toward:on:)` how high it stands, never the land itself: a station's rails (`WorldRails`), else a deck
(`WorldDecks`, for trains, buses and paths each their own; the direction tells the deck one is on from the one one goes under), else the land.

### Cableways
Masts, ropes, and cabins that hang on them: [cableways.md](cableways.md). Four draws, whatever is there. The ground's pages of level 14 and finer leave out the painted lines of those that are drawn.

### Vehicles
**In 3D the world draws their bodies** (`World/Traffic/`), with its depth: houses, roofs, bridges, land and trees hide them pixel by pixel. Badges, signs, rings and taps stay the map's (`VehicleLayer`), which also says in each
frame where each part of each vehicle is (`Traffic`, handed over with `MapWorld.drive`).

- **Shape and colours** are the real vehicles', by operator and line ([vehicles.md](vehicles.md)): a model near by, its pictures on a box further away. A vehicle without a model, and all that is hidden, is that box alone: its upright edges and the
  edge of its roof round, more so at a cab; the line's colour, a dark band of windows, 78 triangles, 38 from further away, worked out in the shader. With models all vehicles have 100,000 triangles at most; plain boxes alone never have more than
  120,000 (`Budget.triangles.vehicles`): with more, all are drawn with 38. The trees leave them their room. A part goes on a little into the next one: no gap between two of them, in a bend neither.
- **A soft shade** lies under each part on the ground.
- **What is hidden is seen through what hides it**: the same parts drawn once more before the others, only where something is in front, near the map's greys with a fifth of the line's colour. There is one look for all of it: behind a house, under a
  roof or a bridge, in a tunnel. It covers two of the four samples of a pixel, always the same two, so nothing adds up where trains lie over each other, and nothing has to be sorted exactly. Thin roofs leave one sample of four open: just before the vehicles they fill the depth of that one too, so that a train under a platform's roof is as pale as one behind a house. That is one strength for all (three samples with Increase Contrast). In the open, vehicles that step back are drawn with one sample, and all with two while nothing is heard any more; those that step back stay at one when hidden. One that is only in the timetable is solid in the open: its badge says it (map.md).
- **A mountain** between is another matter: a few in each frame are asked whether one is before them, and are gone then, but for the chosen one and those under the ground.
- **Heights**: each part stands at both its ends on the one line of its ride (below); until that is made, where `MapWorld.stand(at:toward:_:under:)` says: on a station's rails, a bridge, in a tunnel, else on the land. It counts as being nearer to the eye by what the land may be off there (`WorldContext.before`), and by twice what the drawn land lies over its line.
- **When 3D comes and goes** both draw, each by its share (`MapWorld.drives`, the world's `blend`). Below 8° of tilt the map's own layers are kept up to date unseen, so that they are there when the world goes.
- **How often**: with the map while it moves; at rest as often as the fastest *in the picture* goes half a point, 30 times a second at most, for each time is a frame of the whole world, and none where nothing has changed; 60 with one that is followed; four times a second where all are slow.
- **What has not moved is left alone**: one that has gone less than a quarter of a point on the resting map lies as it did (`VehicleLayout.Placed.stamp`), and its layers are not touched. While the camera pans, heights and coaches are kept and only their places on the screen are worked out. Each is asked once a second whether a mountain is before it, room for the badges is made ten times a second at most, but frame by frame while one goes along its vehicle.
  One out of the picture is not handed to the world, asks for no frame, moves no badge, and is not laid out again before it can be there (`VehicleLook.away`); a fast one counts as being in it a quarter of a second early, so that it does not come up inside it. With none in it the roofs are not gone through a second time either.
- **A railway station's name goes before a badge** (`MapMarker.isStation`, `MapHost.stationNames`): a badge that would touch it goes along its vehicle to where there is room, or is not shown meanwhile, but for the one that is open or followed. Nothing else on the map has that right, not the traveller's own dot nor an open stop: who stands at the stop is to read which tram comes.

*What is to come:* the world draws them flat, too, and moves them on the graphics chip between two places with their times.

*Open: more frames at rest than are asked for.* With vehicles in the picture and the map at rest more than half of the world's frames are MapLibre's own: it goes on drawing for a moment after each `setNeedsDisplay` of the world's layer (Zürich HB in 3D, 80 vehicles, simulator, frames a second):

| | asked for | not asked for |
| --- | --- | --- |
| Vehicles as they are | 24 | 29 |
| Without fading (`MLNStyle.transition` 0) | 14 | 34 |
| Handed to the world 10 times a second at most | 8 | 38 |
| Both | 8 | 41 |
| Not handed to the world | 0 | 0 |

All that are asked for are the vehicles' (`WorldMap.drive`). So it is not that fading, and to ask less often helps little, as the gaps are filled. What it would save is not measured. To try first: `MLNStyle.performsPlacementTransitions = false`, for it may be the placing of the names, which goes on after each frame apart from `transition`.

### How high a ride is
One smooth line for each way a vehicle goes on (`MapWorld.heights(of:near:)`, `RideHeights`): from the open track down the ramp, through the tunnel to the platform and up again. Until it is made, each part asks for its own place, as above.
- **Which track** (`RideTrack`, once for a way): of the surveyed tracks beside it, every 5 m, those that make one line all the way, with as few changes and no jumps up or down. So a train under a station is not on the
  tracks over it, though they may lie nearer. The engine's ways lie 0.3 m beside the survey in the middle, 1.5 m at most in 99 of 100 places in Bern, Zürich and Zug: they are not moved sideways. To a platform that is not the line's usual one a train goes over the points, in 3D as on the flat map ([map.md](map.md), `TrackNet`).
- **How high** (`RideProfile`): the survey's height, and on top how far what is drawn lies above or below it: a station's rails, a bridge's deck, the land. That is led along without a step, and no steeper than such vehicles climb
  (trains 4 %, trams and metros 8 %, roads 15 %, all of them more where the survey, or most of the land near by, is steeper). Land that lies over a track is not climbed: the train is under the ground there. Nor is every tunnel of the survey one here: where the drawn land is less than 3 m over the rails the train is in the open. *Open:* on the Gotthard line at 46.8652, 8.6350 and 46.8597, 8.6368 the survey and the land differ by 3 to 4 m, and nobody knows which is right: trains go in between, up to 2.9 m over the land.
  And buses have no tunnels: the 624 goes under Brig's station by an underpass (46.31963, 7.98647) and is shown some 3 m too high. (At Stadelhofen the hill is 9 to 14 m over track 3 as it is drawn, so a train there is pale; the cut beside it ends 7 m before that track.)
- **Rough land** (more than 3.9 m off) stays so where nobody looks, tens of metres too high or too low. What is sure (finer land, stations' rails, decks, tunnels) is led by itself; the part on
  rough land goes on from there, no steeper than a train climbs, and moves nothing of it. A hole in rough land is not sure either. Before, one line through both ran as a ramp up to 500 m into a station (Neuchâtel: 5 m over the rails).
- **Without a survey** (buses): the decks and the land as the line with the fewest steps, so what goes under a bridge stays under it. Where the drawn street leaves its deck for up to 40 m and comes to one again, it stays as high, also over a lower deck (the ramp and the ring at Glatt in Wallisellen: 35 m). Where none comes again it goes down at the last one's end.
  *Open:* rough land more than 20 m off needs more than the 500 m that two kilometres of a way share, so there may be a step between them, far from where anybody looks.
- **Beside their way** (`RideProfile.pulls`): the engine's ways and swisstopo's decks are metres apart, so buses hung over the edge of bridges (Basel's Schwarzwaldbrücke 5.5 m, Glatt 4.8 m). On the deck their height is of, and only there, buses drive as far to the side as all of them
  needs to be on it (`BridgeIndex.road`: the deck that holds them, else the nearest), in the middle where there is room for one only. Where the nearest place would be the lane of those that come towards them, on a deck 6 m wide or more, they go on to their own half.
  It comes and goes over 30 m, not round a corner, and nowhere takes a bus more than 0.2 m further off its own deck than it was: where the deck changes sooner than that, the one it is on already counts. 5 m from the engine's line is the most (6.7 m to the left of the lane, 3.3 m to the right);
  further than that it is likely another deck, and nothing is moved (a place or two of a deck do not count, where a road goes over from one to the next). It is made with the heights, one byte for 5 m, and `VehicleLayout` alone adds it: to the parts, the middle the camera
  follows, and the way others look at. From one hop to the next the deck a bus had holds until the new way's is known. Trams and metros stay on their rails (1.3 m over the edge at most).
  Open: a deck of more than 1.9 km is looked at in two windows, which may not agree at a place whether it is too far away (0 against 1.5 m); going from one to the other a bus glides over within half a second.
- **Funiculars** lie on their survey all the way, never on the land or the street under them, on a deck at the height that was measured, not where its end is drawn down to the land (the Polybahn's bridge is a landmark), and climb on at the same slope to the end of both stations and beyond, so a car tilts with its track there too. Their two cars go over
  one line in the engine's data: `FunicularTracks` gives each its own track of the loop half way, the right one in the way it goes, on the flat map as well (`make-funiculars.py`, 43 of them, 11 KB with the upper and the lower end of all 91, by which the flat map knows which way a car faces).
  They hang on one rope, so both are in the middle of that loop at half of their time, wherever it is on the drawn line (`VehicleMotion.onRope`, for a way from one end to the other only). Where a loop is narrower than two
  cars, each goes over to its side by up to 30 cm (`VehicleLayout.pass`).
- **Not for** ships (`RideProfile.isOnGround`), nor for trains when the survey is missing: they keep the heights of their places. Cable cars hang on their ropes, see [cableways.md](cableways.md).
- **Made** away from the main thread (`WorldRides`), for each kilometre of a way that somebody is on, 1.5 km to both sides of its middle; again when other land, rails or bridges come under it, and glided to within half a second.
  What nobody asks for goes after 20 s, the survey (12 MB, read with the first ride in 3D) with the last of it. The trains' tracks need it too (`TrackNet`): `RailTracks.load` gives both the same one, so it lies in memory once. `RideHeightsTests` walks real rides over the real land.

### Nature
Trees as instances, each where swisstopo's laser scan has it and as tall as it is, out to 2.4 km. They are **soft figures as if of clay** (`TreeShape`): plump crowns of two or three
lumps on a short, thick trunk, rounded cones, low bushes; one matte tone, light from above worked out for each pixel, so no facets at any distance, no outlines, and no two quite alike. Which kind a tree is the scan does not say: more cones the higher up, bushes below 3 m.
- 180 triangles near by, 90 from 150 m, 54 from 320 m, 12 from 1,000 m (a round lid that always looks at the eye); up to twice as far where there is room. All kinds of one fineness share their triangles, so a tile of trees is one draw. When there
  is not room for all, they are coarser from nearer on, and only then seen from less far (60,000 to 150,000 triangles, what land and buildings leave).
- **They stand on the land that is drawn** (`TreeStand`), not at the height in their file: worked out in the background from the finest mesh there is, and again when a finer one comes, gliding with it.
  On a slope the lower side counts, and with the distance the foot goes as much deeper as the coarser land may be off. A soft shade lies round each foot.
  In a wall of rock (from 60°) the scan's trees are left out: on its ledges, which the land's mesh does not have, they would hang before the wall.
- Crowns keep out of houses: the outlines come from the map tile the ground is drawn from. A tree beside a wall steps back by up to a few metres or becomes smaller; one on a house is left out.
  No crown reaches over the middle of a drawn road or track either. How wide a crown is the scan does not say; swisstopo's own model of a tree is 0.4 times as wide as it is high, and so are these, more or less.
- A tree grows out of the ground at a distance of its own as one comes nearer, so none ever appears. Where only some are left the crowns are wider, so a wood stays closed.
- With satellite pictures it has the colour the photo has at its place.

### Lines
The journey, a hike, a walk, a recorded track and the edges of areas, on the land (`World/Lines/`, the web's `xray.ts`). They are the flat map's shapes with their colours, widths and dashes.

- **Seen through**: two draws of the same corners. The first comes with the solid things, after houses and trees and before the vehicles, and only where something is in front: about a third as strong. The
  second is the line itself, where one sees it. Nothing is read back from the depth.
- **In a tunnel** a ride goes straight from portal to portal through the mountain, a little stronger than behind a house, with a small sign at both ends. `RailTunnels.stretches` finds where:
  OpenStreetMap's rail tunnels under the ride's own way, those shorter than 40 m left out. Nor where the ride is on a track in the open over one ([Vehicles](map.md#vehicles)). Only the world asks for them; the flat map does nothing for it. The heights are always those of the rails
  just outside of the real portals (at a portal the land is often the top of the rock, and a bridge may lead right up to it), also when the line begins or ends at a train in the middle; where neither is known there is a gap.
  Under a valley it stays below the land, but goes down to it gently: OpenStreetMap's tunnel may begin a few metres before the mouth, where the line is still on its bridge.
- **Over a valley** it is on its bridge: `WorldContext.way` with what the line goes on (`MapShape.on`: rails, a road, a path).
- **Corners** are chosen away from the main thread by how far they are from the eye (`WorldLines`), 12 000 at most, and once more when the eye has gone a tenth of its distance. Their
  heights are looked up for 0.1 ms in a frame (1.5 ms for the first ones); until then, and until there is room for them in the buffers, the old ones are drawn.
- **Width** is the flat map's in the middle of the screen, about half of it far away.
- **Heights in tunnels** for whoever needs them, trains too: `TunnelHeights`. OpenStreetMap's pieces that meet are one tunnel; forks lie between the portals round them.

Not there: what fills an area (the circle of how exact a position is), and overlays of tiles.

### Names
MapLibre's names lie on the flat map. So towns, quarters, summits with their heights, lakes, waterfalls and streets are written once more, upright at the land's height:

- **While 3D comes in** the flat map's own names stay: the world lies under them in the style, over the ground, lines and shapes. They go (`MapHost.showsFlatNames`) once the world is all there and its names stand, every tile
  and letter known (`WorldPart.hasNames`) or, once there are some, nothing they need on its way for a second, as without a network, and at the latest 2 s after the first answer for this place and these colours (`NameStanding`): the flat ones
  lie in the wrong places on the land, and a map that follows a train through a tunnel always lacks some. If the names' part cannot be built the flat ones stay. The world's come in
  all at once then, in 0.2 s, and only after that the flat ones go (`NameShift`). They are the world's until the map
  lies nearly flat: below 6° the flat map's are asked for again, and ours go when a frame with all of those has been drawn, or, once the flat map itself is back, after half a second: without a network that frame may never come. So there is no moment without names.
  Behind another page they change at once, and the map does not fall asleep before (`WorldRenderer.isWhole`).

- **Zoomed out faster than new ones are worked out** the old ones go, half of them seen at 1.25 zooms, none at 1.5 (`NameFade`), or a town's names would lie in a heap. Each answer says for which zoom the names are right, also when none has changed; what
  stays then comes back in 0.2 s, and what goes never shows more than before.
- **What is written** comes from the flat map's own style: `NameStyle` reads the name layers of `ground-….json`, `WorldNames` applies them to the same vector tiles the ground
  is drawn from (one source, one folder on the disk). A name is worked out **for the zoom its place is seen at**: in the middle of the screen that is the map's zoom, so nothing
  changes when the map tilts; far away it is a smaller one, with fewer and smaller names, and coarser tiles.
  Until a tile is there the names of a coarser one of the same place are read, and those that are seen stand until it is known what there is: also without a network.
- **How it looks**: swisstopo's own letters (`NameGlyphs`, from the font files MapLibre reads too), set by the same rules (`NameWriting`): size, colour, halo, line breaks, side of
  the spot. The spot or the summit's line is in the same picture (`NamePicture`). The typeface is not in the app: it is fetched and kept like a tile.
  It has all of Latin-1 and Latin Extended-A; a letter it lacks is written without its accent.
- **On the screen** all names lie in one picture (`NameAtlas`, 8 MB), and a frame draws them with one call: the shader puts each upright at its place, so nothing is done per name on the main thread.
  Where finer land comes a name goes to its new height softly, in the shader too, in 0.3 s as the map's own signs do (`SignGround`; at once with Reduce Motion).
  Pictures of new names are copied into it by the graphics chip between two frames (`NameLoad`), so nothing is written where one on its way reads.
  They are drawn into the map's own pass after the world (`WorldPart.over`): at full sharpness whatever the world is drawn at, and under the map's own signs.
- **Which are shown** is worked out by an actor (`NameMaker`, `NameBoard`) with a copy of the camera and of the land's heights, at most four times a second and once more at the end of a move; other colours at once. The map tells it where
  its own signs and their names are (`MapWorld.laidOut`; while the camera moves it lays those out four times a second, too): those go first, then names by the order of the style's layers; where "© swisstopo" stands there is none. The answer is shown in the next frame in which no tile arrives, after 0.1 s in any, with a fade of 0.2 s.
- **Room**: a name without room takes its spot or line with it. Those that stand somewhere in the middle of a quarter, a wood or a lake may go 13 points up or down for a stop's dot,
  and keep that place while it is free. As the land sinks they go back to where the flat map writes them, and are there before its names come: else such a name was to be read twice for a moment.
- **How many**: 40 at most (`MapLabelLayout.most`), the most important first; names of streets and rivers come after those of places.
- **Vehicles go first**, once they are the world's (until then `MapWorld.labels` is empty and nobody asks for `MapHost.firstLabels`): the world decides which of their badges and signs are seen and says where (`MapWorld.labels`, `MapHost.labelsMoved`), names give way to those, and one that has gone comes
  back only with 8 points to spare. What is chosen and the traveller's own signs go before the vehicles (`MapHost.firstLabels`).
- **Streets and rivers** have their name once, upright, at the middle of the longest line, streets from zoom 15 where the street is about as long as its name. Summits
  stand 14 points above their top on a thin line.
- **Behind a mountain** names and stops fade out: `WorldFrame.hides` goes from the place towards the eye over the land's heights. For names that is part of the
  same answer; of the stops a few are looked at in each frame (0.06 ms), all of them within about a second, and once more when the map has come to rest. The traveller, the journey's own signs and what is chosen are always seen. Buildings hide nothing.

- **What it costs**: measured in the simulator while the map turns (`world-meter:`, and `world-meter-bare:` without names), the main thread needs 0.004 to 0.005 ms for names in a usual frame, 0.05 to 0.06 ms at 95 % and
  0.07 to 0.11 ms at 99 % (Bern station, Lauterbrunnen, Zürich station and all of Zürich, on a busy Mac; by the clock the same). What comes from the feed, collecting the map's signs and `laidOut` are in it.
  The map's own layout of the stops' names, a few times a second, comes on top of that: 0.04 to 0.10 ms a frame on average. In five runs each over Zürich and Lauterbrunnen, just before that layout went on
  during a move too, 0.50 % of the frames were late with names and 0.53 % without: no difference that can be told from the Mac's other work.
- **Short of memory, or behind another page**: names that are seen stay, with the tiles they are from; out of sight all of it goes, picture and letters too. The list of names has a small buffer of its own, so that names
  do not go when the world's big ones are full; and where the picture of all is full, a name stays as it was until there is room for its new look.

Not there: numbers of roads, heights along contour lines, names along glaciers (all lie flat on the ground), and swisstopo's small pictures beside sights and waterfalls (their names are).

## Budgets

On an iPhone 15 (A16, 60 Hz; only the Pro has 120 Hz), central Zürich and the Lauterbrunnen valley at 60° of tilt:

| | Budget |
|---|---|
| Frame | 16.7 ms; 8.3 ms on a Pro, and there only under the finger (flights and following run at 60 Hz); late frames ≤ 1 % while moving |
| World, main thread | ≤ 1.5 ms, no allocation |
| World, GPU | ≤ 5 ms |
| Triangles | ≤ 700,000 drawn in all (beyond, memoryless targets can fail), ≤ 900 draw calls, a stopgap (450 where the phone does not keep up; all of Zürich at zoom 14 takes 800, half a millisecond of the main thread; the goal is 300 with the same picture, by making one draw of neighbouring cells of buildings at zoom 14 and lower): each part counts its own (`WorldContext.calls`), and of the buildings, who come after land, landmarks and stations, the farthest cells are left out (`BuildingDetail.within`) |
| Uploads | ≤ 1 MB a frame, by blit or shared buffers |
| Memory | ≤ 250 MB with everything on, 150 MB after a warning |
| First tilt | land and landmarks in the first frame; near buildings within 1 s from disk, 3 s cold on 4G. Fetched ahead while the flat map rests at zoom 15 or nearer, not in Low Data Mode |
| App size | ≤ 35 MB compressed for all the world adds, bridges and vehicles included (20 MB before the operators' own vehicles: 820 cars with their pictures cannot be fetched when a train is already on the screen, and without a network there would be none). Now 33.4: vehicles 16.7, stations 5.6, tracks 1.3, landmarks 3.3, stops of trams, buses and boats 2.5 (3.1 on the phone; the others are packed as tightly as they get), overview of the land 2.2, bridges 1.3, availability index (`world-index.bin`) 0.5. Before it gets more: pack tighter (quantised coordinates, parts the stops share) |
| At rest | no frames drawn, also when tiles are missing and cannot be had (what comes later wakes the map), except for vehicles that move in view; none are asked for while a page or a sheet covers the map (`MapModel.isCovered`), but for the first picture behind another page (above) |

**Few draws first.** The limit of draws is the phone's own (`Budget.room`): it begins with 450, and gets 150 more, up to 900, for every 3 s of moving frames that were nearly full of them, on time, and took the graphics
chip less than half of the frame. Late frames with more than 450 take 150 back, and the next try waits four times as long. What was reached is kept with the diary (below) for the next start. With 450 a town seen from zoom 14 ends
nearer; beyond, its plans are on the ground.

When frames get late, in this order and with slow returns: world resolution 100 → 85 %, **lighter land** (below), resolution 70 %, radius of buildings, screen error of the
land in two steps. Late is measured against the rate the screen really runs at (`WorldBeat`), which is 60 Hz on a warm Pro, and while the camera goes along with something against the 60 frames a second that asks for (`Budget.due`). A frame that is late as it took in new tiles counts neither as late nor as calm, unless the graphics chip was late too, nor does the first second of the world. At rest the detail comes back within a
second or two, as time without frames counts as calm (`Budget.rest`), more slowly on a phone that did not keep up with it before. Low Power Mode and `thermalState` `.serious` start further down, at 60 Hz. The state is worked out in `Budget`, a pure function of measured frames, tested.

**The land's share, measured** on a Mac in a flight from Bern to the Jungfrau, stored tiles, 23 December 2026. A phone will be slower. The graphics times are from a quiet Mac, as a
range over two or three runs: on a busy one its clock jumps and the same frames take up to twice as long.

| | Median | 95 of 100 | 99 of 100 |
|---|---|---|---|
| Land, `prepare` | 0.09–0.15 ms | 0.17–0.19 | 0.22–0.23 (single frames 0.3–0.9; it is to stay under 0.3) |
| Trees, `prepare` | 0.00 ms | 0.04–0.06 | 0.08–0.09 |
| A page of the ground, on its background thread | 6 ms | 20 | 31–40 |
| Graphics chip, everything, at its high clock | 1.9–2.1 ms | 4.3–4.9 | 5.5–5.7 (over the 5 ms) |
| The same at a lower clock | 3.3 ms | 7.3 | 8.7 |
| Lighter land, at that lower clock | 2.5–3.0 ms | 5.1–5.4 | 7.0–7.1 |

- **While the map flies by, the land may be up to 1.6 times as far off** (`LandTree.haste`: how many times its height above the map the eye moves in a second; nothing up to a slow drag). It gets coarser by at
  most 6 % a frame and finer again by 1 %, until about a second after the map has stopped. As levels blend by distance nothing jumps. So the flight stays under the 380,000 triangles (310,000 to 364,000 at most; 400,000 to 426,000 before).
- **Lighter land** (`Budget.Quality.isLight`, `Budget.light`): some 220,000 triangles of land instead of 380,000 (in a flight up to 250,000), trees up to 80,000 triangles and thinner the further away, and on rock only the main
  strokes. It is the third step for late frames, and where a warm phone or Low Power Mode starts. All of it goes and comes little by little: the strokes in half a second, land and trees by a few per cent a frame. The radius of
  buildings stays. In the table it is measured with the step before it, at 85 % resolution, as the app has it then.
- **Spread across frames** (`GroundMaker.prepare`): up to four background workers draw or unpack cached pages in parallel, while looking for missing tiles and asking the feed are skipped (and deferred to the next frame, with one look at heights instead of six) in alternating subsequent frames where the land asks for its own tiles (`isBusy`); the first ask is never deferred so `GroundMaker` opens its page shelf on Frame 1 and flushes ground vector wishes as soon as the shelf scan completes. Land prediction runs only on frames that ask.
- With one part after the other switched off, trees cost at most 0.1 ms. Of the land in the mountains about a quarter is the ground's picture.
- The strokes on rock are worked out only where one is, and are gone before they are thinner than a pixel: 1.1 ms instead of 1.7 where a wall fills the screen, 0.1 instead of 1.5 from some kilometres away (at the graphics chip's low clock).

Frames are measured round the wait for the drawable, which `preDrawInMapView` already contains. In the background the pages and meshes are let go. GPU times, heat and memory count only from a real iPhone 15;
until then the renderer runs on macOS into a texture, with fixed cameras and stored tiles, as the test of its pictures.

## Threads, memory, and when things go wrong

**Threads.** The state of the world (`WorldRenderer`, the parts, their stores) lives on the main actor, as MapLibre draws there. A frame does arithmetic and writes commands, nothing else.
Loading, reading from the disk, decoding, making the meshes and drawing the ground's pages run in the background and hand over finished bytes (`TileBlob`), at most 1 MB a frame for GPU-uploading sources
(`TileFeed.deliver`; vector and photo tiles for background drawing pass without waiting behind GPU uploads): up to 24 local loads (at most 12 slow), up to 24 per-host HTTP/2 network loads (16 on `3d.geo.admin.ch` with 4 reserved and 8 max for `isSlow`, 8 each on `vectortiles` and `wmts`, capped at 6 in Low Data Mode), two to four decoders each (by core count) for fast sources and for houses and trees, and four ground page workers; a tile that several parts want (ground, names and trees all read the base map) is loaded and decoded once. What the graphics chip still reads is not written to: small numbers go through four buffers in turn (`WorldRing`), and memory given
back is handed out again only after the frame that last read it is done (`WorldArena.sweep`).

**Memory.** Solid things share one store in blocks of 16 MB, 192 MB at most; within it land may have 96 (with the grids that say how high it is; the tiles themselves are mapped from the disk), buildings 96, trees 24, stations 28 and stops 8 MB; landmarks, bridges and the lines take what they need. Together that is more than there is, so when somebody finds no room (`WorldArena.isShort`) land and buildings each give back 16 MB of what is not in the picture, every two seconds at most, and who went without asks again (`WorldPart.makeRoom`). Is all there is in the picture, they ask after 4, 8, 16, 32 s while the map stands still, so that it comes to rest (`WorldArena.pause`). The ground's pages have 48 MB, 64 on a phone with
6 GB or more. The multisampled targets are memoryless. Measured on the Mac: Zürich's 8,988 buildings 57 MB, Bern's 6,429 28 MB. A part that gets no room keeps what it has and asks again later: coarser, not empty.
On the disk each kind has its own limit (land 250 MB, photos 200, buildings 150, base map 140 — 40 each for base and relief vector tiles and 15 per look for LZ4 rendered pages — plus 20 for glyphs, trees 60) and loses its oldest first; iOS may take all of it.

| | What happens |
|---|---|
| Memory warning, or the app goes to the background | each part gives back what is not in the picture, land goes down to half its limit, the pictures drawn into go, too, and empty blocks are freed, once more after the last frame that read them; the rest comes back from the disk |
| In the background | MapLibre draws no frames, so nothing is asked for or handed over; loads under way end and are kept |
| No network | what is on the disk, else coarser land; all of Switzerland is in the app coarsely, and the landmarks. What failed is asked for again after 2, 4, 8, 16, 30 s, and at once when the network is back. When the last try is over the map gets a frame, so what waited for it goes on without |
| 429, or 503 | 429 and 503 with `Retry-After` pause the whole host for as long as it says (five minutes at most); bare 503 backs off that tile and pauses the host starting at 2 s (doubling to 30 s, at most once per pause) after three consecutive network 503s, never reset by disk hits. Tiles that are on the disk come all the same, and of the others it is known at once that they cannot be had, so that something coarser comes in their place |
| Low Data Mode | at most 6 concurrent network requests (`TileFeed.isConstrained`), buildings to 2.5 km instead of 7.6, stations a little less far (`WorldContext.lean`) |
| The map is flat again | loading stops at once; after 20 s, or with a memory warning, all of it goes, but for the coarse land that is in the app |
| Another page is in front of the map (`MapModel.isAway`) | the picture is finished first, at 30 frames a second and for 16 s at most, scrolling not counted (`WorldRenderer.isWhole`; as long as the flat map's picture is needed on the land it is not). Without a network it is finished when nothing is on its way any more, pages being unpacked or drawn among it. Then the map sleeps (`isAsleep`): no frames, no loading, and all goes that a memory warning would take. What was in the picture stays, so that it is there whole in the first frame again. The first position, or another theme, wakes it for one picture |
| 403 | the service says it for "no such tile" and for "not now": taken as empty only while the set's root file answers 200, and for 14 days |
| A damaged tile or model | it is left out, a tile for a day; the decoders check every length and every index before they read |
| A frame lost on the graphics chip (`MTLCommandBufferError.memoryless`) | stored targets for half a minute, and one step less detail; then memoryless ones again; pages it was to copy are made again |
| A shader that does not build | the world goes on without that part; without the first one the flat map stays, tilted |
| Heat, Low Power Mode | detail starts further down (`Budget.strain`) |

## The safety net

- **The diary** (`WorldDiary`, written by `WorldWatch`): frames and how many were late, the most memory, how long the world took to come in and to be all there, tiles from the network and the disk, detail given up, lost
  frames, memory warnings, heat. It is about the last time in 3D, stays on the iPhone, and is a line to copy in Settings › About. Nothing is sent.
- **The mark.** While 3D is on the screen or loading the diary says so (`isOpen`), from before the first big texture is made until the map is flat, another page lies over it (what is made behind that has a mark of its own, `WorldAhead`), or the app is not in front any more. Is the mark still set at the next start of the same
  build, the app was ended or crashed in 3D, or the battery was empty: the map begins flat this one time, and the setting stays. Only at the second time in a row, with no good 10 s in 3D between, the setting goes off and says
  why (`WorldDiary.start`, `MapModel.startAgain`, `fall`). Switching it on again is all it takes.
- **Too slow.** With the least detail and still over a quarter of the frames late in 10 s of moving, the map goes flat by itself (`WorldPatience`, `MapModel.giveUp3D`), and the setting says so.
  Never while it goes along with a vehicle, a trip or the traveller. The first start of another version tries 3D again.
- **Broken: `world-stations/look.sh`** does not compile: `World/Traffic` asks for `VehicleRoster` and `VehicleMake`, which need the engine's types. The same pictures: set `STATION_SHOTS` (a folder that exists) and `STATION_LOOK` ([world-stations.md](world-stations.md)), then `scripts/test-logic.sh --filter StationTests/pictures`.

## Rules

1. Nothing pops: every tile, level and model comes and goes by morph or dither. What has settled is drawn by a pipeline without `discard`, before what fades.
2. Nothing waits: no network, disk, decoding, shader compiling or big allocation on the main thread or in a frame. Pipelines are built at launch in the background.
3. Something is always there: coarse before fine, bundled before fetched, kept before asked again.
4. Every failure has a picture: no buildings → the land; no fine land → the coarse; no world at all → the flat map stays, tilted, and says nothing.
5. Every part has a scene for `dev.sh shot`, a test of its pure half, and its numbers in this file.
6. Reduce Motion: no flights, and no move of ours lets the land rise or sink: the map lies as it should at once (`MapHost.isCalm`), and the world fades in over it. Two fingers that tilt the map are the person's own movement: the land goes along with them. VoiceOver: elements at their place on the land, silent behind a mountain. Increase Contrast: what is hidden of a line, or in a tunnel, is drawn stronger (`LineShader.strong`).

## Order of work

1. The flat map on MapLibre (`ios2/santiago-map`), `CADisableMinimumFrameDurationOnPhone` in Info.plist.
2. A bare land mesh in the custom layer with the rising heights, the shift and the eye's clearance, tried in Lauterbrunnen. It settles most of the risk.
3. Buildings, landmarks and the drawn ground on it.
4. Vehicles, in both views; bridges, viaducts and retaining walls; platforms and their roofs.
5. Names, the journey's ribbon, trees; then shadows if there is room.
6. Satellite, with its photos on the roofs.

The plan was reviewed on 23 December 2026 against MapLibre 7.1.0's source and the live tile servers; the numbers above come from there.
