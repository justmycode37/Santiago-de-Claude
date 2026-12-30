# The map's engine

One engine in Rust draws the map of all three apps: [`engine/rust/crates/map`](../engine/rust/crates/map/src/lib.rs). It owns every pixel. A platform gives it a surface, fingers, files and the time, and draws nothing of the map itself.

**State.** The engine draws the flat and the tilted ground with its names, and moves by touch. The apps still show MapLibre and their own 3D renderers: [what is next](#what-is-next).

## Rules

1. **One path.** There is no second renderer, no fallback and no "simple mode". What one device cannot do, none does.
2. **The limits of WebGL 2, everywhere.** See [Limits](#limits).
3. **What the map looks like and how it moves is decided in Rust.** A host has no colour, no threshold and no curve of the map.
4. **No frame without a reason.** The engine says after each frame whether another is needed. At rest it draws nothing.

## Limits

[wgpu](https://wgpu.rs) draws with Metal on iOS, with Vulkan or OpenGL ES 3 on Android and with WebGL 2 in every browser. Every platform asks for `wgpu::Limits::downlevel_webgl2_defaults()` and for no feature ([`gpu.rs`](../engine/rust/crates/map/src/gpu.rs)), so a shader that needs more fails on the developer's computer, not on somebody's phone. This means:

| Not there | Instead |
| --- | --- |
| Compute shaders | Work for the processor, on worker threads, when a tile arrives |
| Storage buffers | Meshes and instances in vertex buffers, small things in uniform buffers, tables in a texture |
| Indirect drawing | Few draws: one for each tile, one for all signs |

A table in a texture costs the shader a `Load` and some arithmetic, about what a storage buffer costs. Its price is the packing by hand, so only [`table.slang`](../engine/rust/crates/map/shaders/table.slang) and [`look.rs`](../engine/rust/crates/map/src/look.rs) know how a row is packed.

## Shaders

They are written in [Slang](https://shader-slang.org), in `shaders/`. `shaders/build.sh` makes `src/map.wgsl`, which is checked in: a build of an app needs no Slang. `shaders/build.sh --check` fails if the two differ. wgpu turns the WGSL into what each system reads.

## From a file to a pixel

```text
style ─┐                     worker threads │ the map's thread
       ├─ rules settled for each feature ─→ │ looks: the same rest of a rule once
tile ──┘  areas and lines to triangles   ─→ │ one draw a tile
          names and icons to signs       ─→ │ those that have room, one draw for all
```

**Rules are settled once** ([`rule.rs`](../engine/rust/crates/map/src/rule.rs)). A style's expression depends on the feature and on the zoom. While a tile is built the feature is put in, and what remains depends on the zoom alone. Features with the same remainder share a *look*. A town has some 80 of them.

**Looks are worked out in every frame** ([`look.rs`](../engine/rust/crates/map/src/look.rs)) and written to a small texture. Widths and colours follow the zoom exactly, and no triangle changes for it.

**A tile is one draw** ([`build.rs`](../engine/rust/crates/map/src/build.rs)). Its areas and lines lie in one buffer in the order of the style. Each pixel outside the tile's part is dropped, so tiles need no order among each other, and a coarser tile can stand in for a piece until the finer one is there.

**Signs are laid out by the processor** ([`names.rs`](../engine/rust/crates/map/src/names.rs)). Four times a second it is decided which have room, the important ones first, and who was there stays. Between that a frame only moves them. Letters come from distance fields, so they are sharp in every size.

**Edges are smooth** through four samples a pixel for areas and through the shader for lines.

**The camera** ([`camera.rs`](../engine/rust/crates/map/src/camera.rs)) has the lens MapLibre has, so a zoom means the same as before. The flat map is the world seen from straight above.

**Fingers** ([`touch.rs`](../engine/rust/crates/map/src/touch.rs)): one moves the map, two zoom, turn and tilt it. Two taps tilt it, or go nearer where the map lies flat. What a finger holds stays under it. All moves of the camera go through one spring, so nothing jumps when one move takes over from another.

## Vehicles

[`vehicles.rs`](../engine/rust/crates/map/src/vehicles.rs) draws all vehicles, with their badges and signs, and the ride that is followed. It is a layer on two channels: `vehicles` has the fleet, `follow` the badge of the ride, its estimated dot and the position. A host sends a new picture when something moved, not when the camera did, and draws nothing of it itself.

| The host says, as JSON | The engine decides |
| --- | --- |
| Of each vehicle (`rows`): place, mode, line, colours, destination, whether its data is live, and where each car lies (`cars`, rear first, from the shared `vehicle_map`) with its tunnel and level. How high it stands (`z`, `heights`), only where the host knows a bridge or a tunnel | On what land all others stand, and which are behind a hill; from which zoom on it is a mark, a body or a body with doors, and how large and how strong |
| Which one is open, followed or carried (`open`, `focus`, `carried`), and whether the others step back (`aside`) | What fades, and over how many tenths of a second |
| Whether more contrast or less motion was asked for (`strong`, `reduced`) | Outlines and rims of badges |
| How much of the bodies the terrain's own pass draws (`terrain`, 0 to 1) | The rest of them |
| Where the host's own station names lie (`taken`). A layer in Rust says it with `Frame::reserve_first`, and is drawn before the vehicles | Where along its train each badge has room, and which destinations are written. The ground's names leave them free |
| Where the operators' vehicles are (`art`) | Which files are read, and when again |

`rows` with `marker` are drawn as a mark at every zoom. A field that is left out has its natural value.

- **Bodies** ([`body.rs`](../engine/rust/crates/map/src/vehicles/body.rs)) are in metres until they are projected. With `art` a roof is the operator's own picture, from the same `.svm` files as in 3D; until all of a train's files are there it is a plain shape in its line's colour. What is in a tunnel is paler and lies under all others.
- **Badges** ([`signs.rs`](../engine/rust/crates/map/src/vehicles/signs.rs)) keep their place while they can. The open one always has room.
- **Taps.** `hit("vehicles", x, y)` gives what is within 22 points, the nearest first, by the very shapes of the last frame. `hit("vehicles", -1, -1)` gives all that is drawn with its bounds, for screen readers.

A new platform needs a `VehicleSource` of its own (the shared rules say where each car is), these two channels, and what it says to a screen reader.

**Not here yet:** the bodies in the apps' 3D terrain. Each app's terrain renderer still draws them itself and says so with `terrain`; the Android one draws its own badges, too.

## Hosts

| | Host | How it draws |
| --- | --- | --- |
| Web | [`map-engine.ts`](../apps/web/src/map-engine/map-engine.ts), [`tiles-worker.ts`](../apps/web/src/map-engine/tiles-worker.ts) | On the page's thread; two workers build the tiles |
| Android | [`MapEngineView.kt`](../apps/android/app/src/main/kotlin/app/omniroute/santiago/map/MapEngineView.kt) | On a thread of its own; two threads of the engine build the tiles |
| iOS | [`MapEngineView.swift`](../apps/ios/Santiago/Map/MapEngineView.swift) | On the main thread, through [`kante_map.h`](../apps/ios/KanteEngine/include/kante_map.h) like Android; two threads of the engine build the tiles |

Every host does the same: it calls `frame` when it was asked to, fetches what the engine asks for, and hands over fingers and answers. The phones have the engine in the one Rust library they link (`kante-client`).

## Trying it

```sh
cd engine/rust
cargo test -p kante-map
# a picture without a screen: style, file, longitude, latitude, zoom, bearing, pitch
cargo run -p kante-map --example picture -- ../../apps/ios/Santiago/Resources/Data/Map/ground-light.json map.png 7.4474 46.948 14 0 45
```

`engine/client/build-map.sh` makes the browser's program. A debug build of the Android app opens the engine alone with
`adb shell am start -n app.omniroute.santiago/.map.MapEngineActivity --es style dark --ef zoom 15`, and one of the iOS app with `scripts/dev.sh shot map-engine:dark out.png`.

## What is next

1. Both on real phones, Android with Vulkan and with OpenGL ES. So far they have run only in the simulator and the emulator, and nobody has moved the map on iOS yet.
2. The apps' own layers (stops, lines, pins, position) drawn by the engine.
3. The apps' map moves over and MapLibre goes, in one step for each app. It does not stay as a second way.
4. Terrain, then buildings and bridges, then stations and the vehicles in 3D, each in place of the three renderers that draw it today.
5. The style's making. Today [the web](../apps/web/src/app/map13-ground.ts) and [Android](../apps/android/app/src/main/kotlin/app/omniroute/santiago/map/MapStyles.kt) each derive it from swisstopo's when they start, and iOS has it as files.
6. Aerial pictures: the satellite style's raster layers are left out so far.
