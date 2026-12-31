# One renderer for everything on the map: the plan

Not built yet. Work on it stopped on 31 December 2026 and this file keeps the design. Names marked NEXT do not exist in the code. The [map engine](map-engine.md) says what does.

The first step, `15fe483de` on `t3/consolidate-base-map-tiles-labels-and`, is not merged.

All detailed 3D moves into the shared Rust engine. No app keeps a 3D renderer for the map, and none builds a surface of its own for 3D.

## What a host is, at the end
A surface, a clock, fingers, files by address, storage, permissions, and JSON channels. It shows no 3D and knows no matrix.
- One surface is enough. The second one (`show_above`) stays until the last host has nothing between the two, then it goes.
- `Now::clip`, `Map::height`, `heights`, `land` exist (15fe483de). They are for what is not the map's 3D: AR, UI pinned to a place. Do not build new 3D on them.
- Files that ship with the app or lie on our server are asked for as `app:<path>` (e.g. `app:map/cableways.bin`). The host answers from its bundle, assets or site. NEXT.

## Who draws what (crates/map/src)
| Files | Owner |
|---|---|
| `gpu.rs map.rs land.rs world.rs camera.rs touch.rs host.rs ffi.rs web.rs build.rs photo.rs`, `shaders/world.slang map.slang`: passes, depth, terrain, light, haze, growth with the tilt, picture overlays, picking, jobs, budget, sky | base map |
| `houses.rs trees.rs landmarks.rs cableways.rs` and the shaders of these names, `crates/scenery`: swisstopo's buildings, grey blocks where there are none, landmarks, trees, cableways | scenery |
| `bridges.rs dug.rs ways.rs cut.rs` and the shaders of these names, `crates/works`: bridges, tunnels and what is dug, how high a way lies, what is left out of land and scenery | works |
| `levels.rs levels/* stations.rs viewer.rs viewer/*`, `shaders/levels.slang stations.slang viewer.slang`: station models, open levels, plans, signs, the cut through land and scenery; a station by itself | stations |
| `vehicles.rs vehicles/*`, `shaders/vehicles.slang`: bodies of trains, trams, buses, boats, cabins | vehicles |
| `transit/*`: stops, pins, lines, ski, bike, hikes, circle | transit |

## The interface: `Layer` gets more methods, all with a default. NEXT
One trait for flat and 3D things: same channels, same files, same `hit`.
```rust
pub trait Layer: Send {
    // as today: update, draw, hit, tell, file
    /// 3D, before the passes: choose what is drawn, ask for files, upload. True: another frame has to follow.
    fn stand(&mut self, world: &mut World<'_>) -> bool { false }
    /// Draws what `stand` chose. Called once for each stage.
    fn solid(&self, stage: Stage, pass: &mut Pass<'_>) {}
    /// What `World::work` was asked to make on another thread.
    fn made(&mut self, key: &str, made: Vec<u8>) {}
    /// Ids of swisstopo's buildings that something of this layer stands in place of now.
    fn replaces(&self) -> &FxHashSet<u64> { &NONE }
    /// The nearest thing of this layer on a line of sight: how far away (metres), and what it is.
    fn meets(&self, ray: &Ray) -> Option<(f64, String)> { None }
    /// Memory is short: what is not in the last picture goes.
    fn trim(&mut self) {}
}
pub enum Stage { Solid, Fading, Decal, Moving, Glass }   // in this order, one pass, one depth
```
`World` in `stand`:
- `eye: Eye` (land heights, `see`, `over_sea`), `now`, `calm`, `ratio`, `dark`, `satellite`, `rise` (0 flat .. 1 fully grown), `lean` (save data).
- `place(mercator, metres above the sea) -> Place`: what to put into the uniform of a tile or thing whose corners are in its own metres (x east, y north, z up).
- `uniform(&T) -> Slot`: up to 256 bytes for one draw; `pass.bind(slot)`.
- `sees(place, low, high) -> bool`: a box in sight. `far(place) -> f64`: metres from the eye.
- `ask(address)` -> `Layer::file`; `work(kind, key, bytes)` -> another thread or the browser's worker -> `Layer::made`.
- `room: usize`: bytes that may still be uploaded in this frame; `triangles: usize`: that may still be drawn.
- `eye.way(at, toward, goes)`: where something that goes along here stands ([exists](map-engine.md#how-high-a-way-lies)); `replaced(id)`: asked of all other layers.
- `gpu: &Gpu`: `buffer(..)`, `texture(..)`, `pipeline(&Program)`.
`Program { shader, name, stage, buffers, groups, two_sided }`: name `house` = entry points `houseVertex`, `houseFragment`. Blend, depth, samples and format follow from the stage.

## Shaders
Each owner has `shaders/<name>.slang`, which imports `world.slang`; `shaders/build.sh` makes one checked-in `src/<name>.wgsl` for each.
- group 0: `World` (matrix from metres round the eye, sun, sky, haze, wall, roof, edge, shade, time, focal, rise, dark, satellite) and later the cut; group 1: the `Slot`; groups 2 and 3: yours.
- `world.slang` has `clipOf`, `forward`, `hazed`, `dithered`, `Place.at`: as `World/Render/WorldShaders.swift` has them today.
- Limits are WebGL2's everywhere: no storage buffers, no compute, 16 kB a uniform, 16-bit or normalised attributes, 4 groups.

## Look
Reference = the iPhone's world (`WorldLook`, docs/look-13.md), which the web's new look follows too. Android gets the same.

## Rules
- Nothing of a thing that is not there yet: no placeholder. A tile comes in when it can be drawn, and comes in by `dithered` or by growing.
- Decoding never on the frame's thread. No allocation per frame for what stands still.
- Heights come only from `Eye`; the land grows with `rise`, and so does everything on it (`Place` does it).
- Every client has `land` on. Order in the picture: land, picture overlays, `Frame::below`, the stages, then names and signs.
