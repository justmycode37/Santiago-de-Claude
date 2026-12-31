# One renderer for everything on the map

An app supplies a surface, fingers, files and a clock. It has no 3D renderer of its own, and none builds a surface of its own for 3D.
What the engine does, and how, is in [map-engine.md](map-engine.md). This page says who owns what, what the first slices showed, and what is next.

## Where it stands

| | Web | iPhone | Android |
| --- | --- | --- | --- |
| Land, houses, trees, landmarks, cableways, bridges, what is dug, vehicles, stations and levels on the map | the engine | to be handed over | to be handed over |
| One station by itself (`station`) | the engine | to be handed over | to be handed over |
| Renderer of the app's own, MapLibre | none | the world in 3D | the city layer and the terrain viewer |

## Who draws what (`crates/map/src`)

| Files | |
| --- | --- |
| `gpu.rs map.rs land.rs world.rs cut.rs camera.rs touch.rs layers.rs host.rs ffi.rs web.rs build.rs`, `shaders/world.slang land.slang` | the base: one pass and one depth, light, haze, growth with the tilt, holes and openings, what stands in place of what, picking, jobs |
| `houses.rs`, `crates/house` | swisstopo's buildings |
| `trees.rs landmarks.rs cableways.rs`, `crates/scenery` | what else stands on the land |
| `bridges.rs dug.rs ways.rs`, `crates/works` | bridges, tunnels, quays, walls, and how high a way lies |
| `stations.rs levels.rs viewer.rs`, `crates/station` | stations on the map, an open level, one station by itself |
| `vehicles.rs vehicles/*`, `crates/coach` | bodies of vehicles |
| `transit/*` | stops, pins, the journey's lines |

## A layer that stands on the land

[`Layer`](../engine/rust/crates/map/src/layers.rs) is one trait for flat and 3D things: the same channels, files and `hit`. Its methods for 3D all have a default.

1. `stand(world)` comes before anything of the frame is drawn. The layer chooses what is seen, asks for what is missing and says where each thing stands: `world.stand(place, box, lift, reach)` gives a number, or nothing if the box is not in sight. Places are web mercator, boxes metres east, north and above the sea.
2. `world.make(what, id, address)` has a file fetched and made ready on a thread for jobs (in the browser a worker). It comes back to `made`, where `Stage` puts it on the chip. `world.ask(address)` brings a file as it is, to `file`.
3. `solid(pass)` draws what is chosen: `pass.with(program)`, `pass.at(number)`, `pass.draw(solid)`. `moving` is for what moves, `over` for what is mixed with what is there.
4. `world.replace` and `world.cover` say in place of which houses it stands, `world.leave` and `world.open` what is left out of the land.
5. `meets(eye, ray)` answers a finger, `tell(part)` a question for measuring, `trim` a phone short of memory.

Each owner has `shaders/<name>.slang`, which imports `world.slang` and has one vertex and one fragment entry. `shaders/build.sh` makes the checked-in WGSL of it. Group 0 is the light and the place, group 1 the thing's own values, group 2 its picture.

## What the first slices showed

Different from the first plan, because the code turned out simpler so:

- **No matrix for hosts.** Nothing needs the map's matrix or a function for heights any more: the app gives places, the engine gives points on the screen (`spot`) on the land.
- **No budget handed round.** Each layer keeps to its own number of triangles and files. `much` and `lean` of `scenery` make all of them less.
- **Stages are when, not what.** Four calls (`solid`, `moving`, `over`, and flat things in `draw`) replaced the five stages of the plan. What fades does so by a pattern of pixels in the solid pass, so nothing is sorted.
- **What shines through is one rule of the base** (`Pass` with `How::Through`), so houses, trees and bridges need not know of the journey.
- **The clip of the land is in the base** (`world.leave`, `world.open`), not in each shader's owner.

## Rules

- Nothing of a thing that is not there yet: no placeholder. It comes in once it can be drawn, by growing or by a pattern of pixels.
- Decoding never on the frame's thread. What stands still allocates nothing in a frame.
- Heights come only from `Eye`. The land grows with the tilt, and so does everything on it.
- The look's reference is the iPhone's world ([look-13.md](look-13.md)).

## Next: the phones

A phone is done when it has one surface, no renderer of its own and no MapLibre. It then sends what the web does:

- `land: true`, and `scenery` with `houses`, `much` (1, less where frames are slow) and `lean` (a data saver, a slow connection, a followed ride). `gone` and `open` only while it still draws something itself.
- `stations`, `levels` and its parts, and for a station by itself a second map with `station` ([how](map-engine.md#one-station-by-itself)).
- For files `app:<path>` out of the bundle or the assets, with `#<from>-<to>` for a part of one: `map/works.bin`, `map/bridge-mouths.txt`, `map/cableways.bin`, `map/cableway-feet.txt`, `map/cableway-halls.txt`, `landmarks/`, `stations/`, `stations3d/`, `vehicles3d/`.
- For swisstopo's houses the answer 403 means that there are none. It is kept.

What was there only for hosts with a renderer of their own goes with the last of them: the second surface (`show_above`, `set_upper`), `kante_map_ground_changed`, the channel `hides`, `transit.laid`, `transit.lines`, `terrain` of the vehicles, `gone` and `open` of `scenery`, and in the shared rules what makes meshes for the apps (`scene`, `tunnels`).
