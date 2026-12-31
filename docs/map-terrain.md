# The tilted map: terrain, buildings, vehicles and bridges in 3D, the journey at its real heights and road tunnel icons

Flat, the map is the plain swisstopo base map. Tilted (a double tap, two fingers under way, the follow camera), it
shows the land's real shape and every building with its real roof, train stations among them. The live
vehicles stand on the land as bodies, go under it in tunnels, as a journey's rides do, and cross bridges that stand
in 3D. Road tunnels have an icon at
each end, flat or tilted.

## Native Android viewer

Tilt the main Android map to see nearby swissBUILDINGS3D roofs and translucent stations.
The [MapLibre Android renderer](https://maplibre.org/maplibre-style-spec/terrain/) uses
flat ground. The app falls back to vector extrusions where detailed geometry is
unavailable. Measured station footprints clear overlapping roofs so platforms
remain visible through the glass.

The roofs, the stations and the indoor walk are drawn inside MapLibre's own frame by a
custom layer (`map/CityLayer.kt` on `rendering/MapLayerBridge.kt`), with that frame's
camera, so they cannot lag behind the map. The layer sits over the route's lines and
under the names. Extrusions give way only where surveyed cells stand on every side, and
only after those cells are drawn. Flat, the layer draws nothing. Without OpenGL ES 3 the
map keeps the extrusions.

The live vehicles and the position marker are drawn by [the map's engine](map-engine.md#vehicles), flat and
tilted. `map/MapMarkers.kt` tells it where they are when one of them moved.

For elevation and bridges, open **More → Views → 3D terrain**, or choose **3D terrain**
under **Maps** on the optional bar. The viewer starts at the current map camera, journey
or outdoor trail. Back carries the centre, zoom and bearing back to the map. Tap a station
label to open its departure board.

The viewer drapes swisstopo tiles over Mapterhorn heights at real scale. At zoom 13 and
closer with buildings enabled, the swissTLM3D base leaves roofs to the meshes. The National
Map preserves footpaths and place names on trails, at wider scales and with buildings off.
It is also available from **More**. Satellite uses SWISSIMAGE. Tile services receive the
viewed tile indices. Routes and the position marker stay on the device.

At a close zoom, the viewer reads the same swissBUILDINGS3D cells as the web renderer
when **Buildings in 3D** is enabled. On the default relief map the buildings stay standing
at any tilt, because that map draws none itself. On Map and Satellite they fade out below
a tilt of 16° and are gone at 3°, where the base map shows them. It decodes the positions and
triangles locally, groups connected pieces and sets them on the downloaded terrain.
The viewer prioritizes cells that cover the visible ground and keeps buildings on screen
while replacements load during a pan. It skips unsupported cells and limits how much it
uploads each frame. Up to 64 cells can be active at once, subject to memory and triangle
limits. Slow connections, Android Data Saver and a followed ride reduce the radius and
cap the selection at 12 cells. Low-memory devices use smaller tile and geometry budgets.

Bridges use the shared `public/bridges` tiles included in the APK. Decks keep the source
heights where they clear the ground. Ends within 3 m of the ground are treated as landings.
Piers, arches, trusses and cables are schematic. The viewer keeps parallel decks separate.
At close zoom it draws live vehicles from [the shared fleet](shared-logic.md#the-vehicles-of-a-map), as the main map does.
Road and rail vehicles use a matching deck within 8 m and 45° of their heading. Ambiguous
crossings and partially loaded decks fall back to terrain height. The indoor station
viewer is a separate screen. [Android parity](android-parity.md#differences-between-apps) lists
the differences between the native map and the web renderer.

## What is drawn where

Off Android, [the map's engine](map-engine.md) draws all of the tilted map: [its land](map-engine.md#land), [the houses](map-engine.md#houses),
[stations](map-engine.md#stations), [trees, landmarks and cableways](map-engine.md#trees-landmarks-and-cableways),
[bridges and what is dug](map-engine.md#bridges-and-what-is-dug-into-the-ground) and [vehicles](map-engine.md#vehicles); on the iPhone
its world still does ([what is left](map-engine.md#what-is-left)).

Settings › Map and display › **Buildings in 3D** (`buildings3d`, on by default) switches off all that stands on the land there.
The service worker keeps up to 1,200 of swisstopo's files of buildings for 30 days, also the answer that there are none (`apps/web/src/sw/sw.ts`).
With the data saver, on a slow connection and while the camera follows a ride, fewer are loaded (`lean`).

## The walk at its floors' heights (`engine/rust/crates/map/src/transit/route.rs`)

The map's engine draws it ([map-engine.md](map-engine.md#the-travellers-layer)), the same dots as on the flat map. Tilted (from 3°, whole at 12°), a walk goes at its floors'
heights, over everything because it is the way to go:

- **Heights:** the engine gives each point of the walk its level, and the station's model gives each level's real
  height (between levels, as on stairs, it interpolates; outside the model, a storey is 4.5 m): `heights()` in [`trip.rs`](../engine/rust/crates/map/src/transit/trip.rs), from the levels that `journey-map.ts` sends.
- **Stairs:** a change of level is one clean straight slope, no longer than it needs to be: 1.65 m along the walk per
  metre up or down (a real stair's 17 cm rise on 28 cm treads), centred on where the walk changes level (`measure()`). A sign says which way it goes and to which level.

## How deep a tunnel runs (`engine/rust/crates/tunnel`)

The map's data says where a track is in a tunnel, not how deep. One rule ([`depth.rs`](../engine/rust/crates/tunnel/src/depth.rs)) says it for a journey's
line and for the vehicles, on every app. A tunnel's height along it:

- **No steeper than a railway climbs:** nowhere higher than the ground anywhere along it plus 4 % of the distance
  from there (its envelope). Through a mountain it stays near the valley floors at its ends, straight through,
  never following the land's shape.
- **An even grade from end to end:** at a mouth (a portal) at the ground; at an end that is no known mouth (an
  underground station at the end of a ride, or where the map's tiles end) as high as its envelope lets it.
- **Under a city:** leaving a mouth it goes down to 12 m under that over 300 m, and keeps at least 8 m of ground
  over it.
- **Where the mouth is drawn open** (36 m on the iPhone) it stays as high as at the mouth; and where the way before a mouth is
  not the ground, as on a bridge, it begins at the height of that.

An app knows a way all along (`depth`, on the web `tunnelProfile()`), or only a place in a tunnel (`portals` and `height`): then the rules say before which
mouths of the whole net it has to look up the height, and the forks lie between those. `cargo test -p kante-tunnel` and
`node apps/web/tests/test_map_geometry.mts` check it.

A vehicle's cars know by themselves which of them are in one (`tunnel` of a row of the fleet): by the tunnels of its way as below, or by the survey's own
where its way was laid on one (`register` with `levels`).

## A journey's rides through tunnels (`engine/rust/crates/map/src/transit/rails.rs`)

In a tunnel a ride's line is pale: over 40 m behind a mouth it turns from its full colour, and back before the end. Tilted, it runs at the
tunnel's depth by the rule above, seen through the ground.

- **Which stretches:** where the ride goes along a rail tunnel of `shared/rail-tunnels.txt` (OpenStreetMap), within 4 m and turned from it by less
  than 35° ([`rails.rs`](../engine/rust/crates/tunnel/src/rails.rs)), at every zoom and for every app alike. Trams and trains apart: a street's trams run over a railway's tunnel.
  A track in the open right over a tunnel (`shared/open-tracks.txt`) is told apart from it over the whole stretch the two share.
- **One tunnel, not pieces:** less than 40 m of either is none.
- **Mouths:** where a tunnel begins or ends on the way; the ride's own ends are no mouths.
- Each way is looked at once. A new live time tells the journey anew, not its tunnels.

## The live vehicles in 3D

Flat and tilted, [the map's engine](map-engine.md#vehicles) draws each carriage as a body and knows [how high it is](map-engine.md#how-high-a-way-lies): `live-vehicles.ts` only
tells it where the vehicles are. On the land a carriage's floor is at the ground's height at its back and at its front, so it leans with a slope; on a bridge
it is on the deck as drawn; in a tunnel at the tunnel's depth (as above), seen through the ground, paler. A hill hides a vehicle behind it, but not one in a tunnel.

## Bridges, tunnel mouths, quays and walls

The engine draws them for every app: [map-engine.md](map-engine.md#bridges-and-what-is-dug-into-the-ground). Android's 3D terrain viewer still has bridges of its own, from `data/bridges/`
(every bridge's deck line with its height from swisstopo's swissTLM3D, in tiles of zoom 12; built by `tools/build_bridges.py`, tested by `tools/test_build_bridges.py`).

### Switching it off

Settings › Map and display › **Your route in 3D when tilted** (`stations3dMap`, on by default). Off, the tilted map
draws the route as the flat map does: no walk at its floors' heights, no ride under the land, no shift by depth, floor
changes as icons only. The terrain, the buildings in 3D (stations among them), the vehicles and bridges in 3D and the
road tunnel icons stay (a train on a bridge is at its deck's height either way).

## Trains on their own tracks (`apps/web/src/track-net.ts`, `apps/web/src/rail-tracks.ts`, `apps/web/src/app/rail-lay.ts`, `apps/web/src/app/rail-desk.ts`)

The web's port of the iPhone's `TrackNet`: a train's way is laid on the surveyed tracks, and one that stands is put at its platform.
It is worked out in the lines worker, not on the page. The build cuts the iPhone's `rails.bin` into tiles of zoom 10
(`railTileFiles`: 1.4 MB in all, the largest 123 KB), each with how fast trains may go there (`rail-speeds.bin`); only those near the vehicles are loaded, together with `platform-tracks.bin`.
Without them, or where a way fits no track, a train goes as before.

- **When:** only in the new look, tilted, from zoom 14; going flat takes the trains off the tracks again. The files load
  only on the public map.
- **Page and worker:** `RailLay` (page) asks for tiles, four at once, and for ways, one batch at a time and always the newest. `RailDesk`
  (worker) lays only what is new or got better tracks, 12 ms at a time so that roads get through, and sends back only what changed.
- **A file that fails** is asked for again after 5 s, then twice as long each time, up to 5 minutes. The platforms have their own readiness:
  once they are there, what was laid without them is laid again.
- **Memory:** ways nobody asked for in 40 batches are forgotten, and there are never more than 1500.

On Android the shared rules do all of this ([shared-logic.md](shared-logic.md#trains-on-their-tracks)), at every zoom, flat or tilted, on the map and in the 3D
terrain. The app has the whole `rails.bin` (1.3 MB) with `rail-speeds.bin` and lets go of them 90 s after the last question, or when the system is short of memory.

## Road tunnel icons ([`tunnels.rs`](../engine/rust/crates/map/src/tunnels.rs))

From zoom 14, each end of a road tunnel of the base map (swisstopo `transportation` with `brunnel: tunnel`; not
railways or paths) gets a small icon: a tunnel mouth on a round badge, light or dark with the map. The engine finds them
as it builds a tile, and they are a layer of the style like others: names and shields have room first, and they are gone
while a journey has the map to itself.

- **Finding the ends:** the map's tiles cut tunnels into pieces. An end of one piece that lies on another (within
  3 m) joins them, and the ends left over are the mouths.
- **Left out:** tunnels shorter than 40 m (underpasses); tunnels of minor roads shorter than 150 m (under a station,
  the underpasses to the platforms are minor roads too); ends within 8 m of a railway track (an underpass's stairs to a platform).
- **At a tile's edge** a tunnel goes on in the next one: no mouth there, and the tunnel counts as a long one.
