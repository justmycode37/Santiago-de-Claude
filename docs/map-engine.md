# The map's engine

One engine in Rust draws the map of all three apps: [`engine/rust/crates/map`](../engine/rust/crates/map/src/lib.rs). It owns every pixel. A platform gives it a surface, fingers, files and the time, and draws nothing of the map itself.

**State.** The engine draws all of the map in all three apps, and moves it: the ground, its land, its aerial pictures, its names, and all that stands on the land: houses, trees, landmarks, cableways, bridges, stations and vehicles. So it is with [one station by itself](#one-station-by-itself). Each app has one canvas or surface, which it hands to the engine, and no renderer of its own.

## Rules

1. **One path.** There is no second renderer, no fallback and no "simple mode". What one device cannot do, none does.
2. **The limits of WebGL 2, everywhere.** See [Limits](#limits).
3. **What the map looks like and how it moves is decided in Rust.** A host has no colour, no threshold and no curve of the map.
4. **No frame without a reason.** The engine says after each frame whether another is needed. At rest it draws nothing. Where only signs move (a vehicle, a name that fades), all that lies under them is kept in one picture from the second frame on, and the signs alone are drawn over it.

## Limits

[wgpu](https://wgpu.rs) draws with Metal on iOS, with Vulkan or OpenGL ES 3 on Android and with WebGL 2 in every browser. Every platform asks for `wgpu::Limits::downlevel_webgl2_defaults()` and for no feature ([`gpu.rs`](../engine/rust/crates/map/src/gpu.rs)), so a shader that needs more fails on the developer's computer, not on somebody's phone. This means:

| Not there | Instead |
| --- | --- |
| Compute shaders | Work for the processor, on worker threads, when a tile arrives |
| Storage buffers | Meshes and instances in vertex buffers, small things in uniform buffers, tables in a texture |
| Indirect drawing | Few draws: one for each tile, one for all signs |

A table in a texture costs the shader a `Load` and some arithmetic, about what a storage buffer costs. Its price is the packing by hand, so only [`table.slang`](../engine/rust/crates/map/shaders/table.slang) and [`look.rs`](../engine/rust/crates/map/src/look.rs) know how a row is packed.

## Shaders

They are written in [Slang](https://shader-slang.org), in `shaders/`. `shaders/build.sh` makes `src/*.wgsl`, which are checked in: a build of an app needs no Slang. `shaders/build.sh --check` fails if they differ. wgpu turns the WGSL into what each system reads.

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

**No frame waits for a shader to be compiled** ([`later.rs`](../engine/rust/crates/map/src/later.rs)). The system does that when a kind of thing is first drawn, and keeps it for the next start. It takes as long as it likes, on a busy computer over a minute. So a thread of its own asks for it. Until it is done the kind of thing is missing, and where the ground itself cannot be drawn yet the last picture stays. If a shader cannot be compiled, the map is made anew as after any other error, and given up after the third time. The web has no such thread: there the frame that needs a pipeline first still waits for it.

**Edges are smooth** through four samples a pixel for areas and through the shader for lines.

**The camera** ([`camera.rs`](../engine/rust/crates/map/src/camera.rs)) has the lens MapLibre has, so a zoom means the same as before. The flat map is the world seen from straight above.

**Fingers** ([`touch.rs`](../engine/rust/crates/map/src/touch.rs)): one moves the map, two zoom, turn and tilt it. Two taps tilt it, or go nearer where the map lies flat. What a finger holds stays under it. All moves of the camera go through one spring, so nothing jumps when one move takes over from another. See [The camera](#the-camera).

## Land

With the channel `land` on, the tilted ground lies on the land's heights ([`land.rs`](../engine/rust/crates/map/src/land.rs)). Seen from straight above, nothing changes and nothing is loaded.

- The heights are [Mapterhorn](https://mapterhorn.com/attribution)'s tiles up to zoom 13, in Switzerland swissALTI3D, at their true size.
- The ground in sight is cut into *cells*. Each has a picture of 1024 × 1024 pixels, drawn as the flat map is, with the relief between its areas and its lines. The picture is laid over a mesh of 32 × 32 squares.
- A picture is drawn again when its tiles, photos or heights change, and when the zoom does: at most four a frame, what has changed most first.
- The camera turns about the ground under its middle and follows it softly. Before a steep slope all of it goes up, so the eye is never inside the land.
- `Eye` knows where a place is on the screen, on that land. Names and layers ask it, and what lies behind a hill is not written.

All three apps have it on. Only the web's introduction leaves it off.

### What is left out

Two things leave something out ([`cut.rs`](../engine/rust/crates/map/src/cut.rs)). A layer says so in `Layer::stand`, in each frame.

- `world.leave(holes)`: holes in the land alone, as triangles round a place: a way that goes down into a tunnel, a quay. They go into the pictures of the cells they touch, where they cover nothing (alpha 0) but keep their colours. A picture is drawn again when its holes change. Houses over a hole stay.
- `world.open(cut)`: the level of a station one looks into, with an outline for each level (`Masks`, how far a pixel is from the edge). All that lies or stands over the outline goes, of every layer, and so does what stands between it and the eye. One level goes over into the next in more and more of the pixels, so there is never a gap. `cut.holds(place)` is the same question for the processor; a layer that stands before the one that opens the cut finds that of the last frame in `world.opened()`.

The shader of a solid thing asks with `if (isOut(p)) discard;` ([`world.slang`](../engine/rust/crates/map/shaders/world.slang)). Only things whose box may be cut are drawn with the pipeline that asks: a chip that hides what is behind before it colours anything loses that with `discard`. What belongs into the opening does not ask.

What is long and thin keeps the width of a pixel however far away it is, and gets fainter instead (`least`, `across` and `apart` in the same shader): a chip draws only what lies over one of a pixel's four samples, so of a rail or an edge thinner than that it would leave dots. Wires, the lines and rails of a station by itself, and the walls and platform edges of an open level do that. An upright face that is seen as less than a line gives way to one: of a station by itself to the outline on its upper edge (`Mesh::rim`), of an open level to a strip that lies over the bed of the track beside it, or else on the floor's own rim, as land may cover what lies beside that. There is no way to draw the chip's own lines: they are one pixel wide on every screen, and dashed on some.

`world.lie(…)` gives places to draw a thing with the picture of the ground on it (`groundAt` in the shader), as a floor that a road and the traveller's line go on over: one for each cell it lies in. Its kind says `has_image`.

### How high a way lies

`eye.way(place, toward, goes)` says how high one is who goes along there (a layer has the `Eye` in `World` and `Frame`), in metres above the sea and as it is drawn: on the floor of a short tunnel or an underpass, on a deck, or on the land. What only crosses is another way, so it needs to know where one goes. `eye.rail(…)` is the same for what goes on rails and may be deep in a tunnel ([`crates/tunnel`](../engine/rust/crates/tunnel/src/lib.rs)). `eye.along(line, step, goes)` is the same for a whole line: a bus is in a long tunnel only if it goes in at one mouth and comes out of the other. The bodies of vehicles and the journey's lines ask for it, so a train and its line go over the same bridge.

`eye.rope(place, toward)` says where a cabin hangs that goes along there: its place on the rope to its right, the rope's height and direction, as far as the map is tilted and the ropes are there. A cabin and the journey's line of its ride ask for it. Its way on the map may be 40 metres beside the rope; with no rope there it is on the land. `eye.lanes(part)` says how high a tree may be under cabins.

[`ways.rs`](../engine/rust/crates/map/src/ways.rs) has the bridges, tunnels and cableways for that, by regions of 27 km round what is in sight, each a part of `app:map/works.bin`, and from `app:map/cableways.bin`. [`make-works.py`](../apps/ios/scripts/make-works.py) cuts that file out of the country's `bridges.bin`, `tunnels.bin`, `shores.bin` and `walls.bin`: run it whenever one of them is made anew (a test tells). [`crates/works`](../engine/rust/crates/works/src/lib.rs) reads what is in it and makes its triangles, [`crates/scenery`](../engine/rust/crates/scenery/src/cable/mod.rs) does so for cableways.

## The camera

It is the engine's on every platform. A host says what it wants, and reads after each frame how the map lies (`Now`); it works out no zoom, no pitch and no curve.

| | |
| --- | --- |
| `travel` | Goes to a place: at once, straight there, in a flight, as suits the way, or only if the place is not well in sight. A pitch left open is the one the traveller chose for that zoom |
| `show` (`kante_map_fit`) | The same, to where all given places are seen, `apart` from what covers the edges |
| `update("along", …)` | Goes along with a trip, a vehicle or the traveller ([below](#along-with-somebody)) |
| `cover` | Something else covers the edges: a card came, a sheet goes up or down ([below](#under-a-card-or-a-sheet)) |
| `choose` | The place of what is chosen, which stays in sight |
| `grip` | The finger that is down takes hold of what stands at a place. It moves that and not the map, and the events say where its foot is (`carried`), where it was let go (`dropped`), or that it goes back: let go where it is not seen, not moved, or a second finger came (`put back`) |
| `pan`, `zoom`, `tilt` | For buttons, keys and screen readers |
| `calm` | Reduce Motion, at any time: nothing glides |
| `fit`, `shows`, `holds`, `misses`, `bounds`, `spot`, `place`, `lies` | Questions about a `Now`, on any thread and without the map. `holds`: to show these places would change nothing worth a move |

A hand always wins: what the app asks for ends as soon as one drags the map. `starts` and `rests` are said once for each movement, however many things take part in it, so what waits for the map to rest is not woken in every frame. The flag `MOVES` in `Now` is there from the call that asks for a move, not only from its first frame.

### Under a card or a sheet

A card often comes later than the map was sent to its place, and nobody knows beforehand how high it gets. So a host only says what covers the edges as soon as that changes, in every frame of a sheet if it likes, and the engine decides ([`aim.rs`](../engine/rust/crates/map/src/aim.rs)):

- What the map goes along with, or was sent to a moment ago, comes to the middle of what is free now. "A moment ago" ends with a hand on the map, or three looks at the map at rest, 0.4 s apart. They are looks and not a time: a card whose building holds up the frames is not too late.
- A flight is not begun anew for it: it lands, and then goes on to there.
- Else the picture stays, and only what is chosen comes out from under the card, up or down. What the traveller has moved away from stays away.
- With Reduce Motion, or while nobody sees the map, all of that is there at once.

[`aim/tests.rs`](../engine/rust/crates/map/src/aim/tests.rs) checks it over thousands of screens, cards and late frames, and that the rules the apps had before fail there.

### Along with somebody

Whom the map goes along with, from how near, which way up, how it gets there and when it lets go is decided in [`along.rs`](../engine/rust/crates/map/src/along.rs), for every app. A host says what happened, as JSON on the channel `along`:

| | |
| --- | --- |
| `"press"` | The button that brings the map to the traveller. From elsewhere it goes to them, or back to the trip; pressed again the map turns as the phone does, and once more north is up |
| `{"follow": {"who", "id", "near"}}` | `here`, `facing`, `trip`, `vehicle` (its `id`; `near`: it was chosen in a list, so the map goes near it) or `nobody` |
| `{"here": {"at", "acc", "speed"}}` | Each fix; `null`: nobody knows any more |
| `{"compass": {"deg", "spread"}}` | Where the phone points, and half the angle it may be off; `null`: it does not say |
| `{"trip": …}` | `lead` in what the [rules](shared-logic.md#following-live) say of a journey, handed on unread; `null`: it is over. The first one takes the camera |
| `{"at": [lat, lon]}` | Where the followed vehicle is by its times, for while the map has none such |

The event `follows` says how that stands: 0 nobody, 1 the traveller, 2 …turning as the phone does, 3 a vehicle, 4 a trip, 5 a trip while nobody knows where they are, 6 a trip goes on, but the map is elsewhere. From it an app draws its button; it keeps no such state of its own.

- **It ends** with a hand that drags or turns the map, and with any other move. Two fingers that zoom or tilt do not end it, and it stays as near as they left it.
- **Between two fixes**, one a second and neither even nor exact, it goes on at the pace they have, and over 2 s to what a new one says otherwise. Who stands stays where they are for as long as the fixes tremble within what they may be off.
- **On a trip** they stand 0.7 down the free part, as most of it is what lies ahead. On foot it is as near as the next bend allows, on a ride further away the longer and faster that is, in a station whose level is shown near and tilted. It turns where the phone points, and where that does not know, where the trip goes.
- **While nobody sees the map** (`see`) it stays where it was, and is with them at once afterwards.
- **Which vehicle is where** it reads from the layer that draws them, in the same frame: no host tells it.
- **The traveller's dot.** `hit("along", 0, 0)` is `[lat, lon]` where the camera has who it goes along with, and nothing while it has nobody or a hand holds the map. A dot drawn there stands still on the screen; one that a host moves by itself trembles against the map. The iPhone does that.

[`along/tests.rs`](../engine/rust/crates/map/src/along/tests.rs) rides and walks frame by frame, with poor fixes, stops, tunnels and curves, and limits the pace and the acceleration of each value.

## Layers

What the app puts on the map is a `Layer` ([`layers.rs`](../engine/rust/crates/map/src/layers.rs)). It gets its data as JSON through `update(channel, json)`, draws with a `Frame` and answers `hit(channel, x, y)`. A channel is the layer's name, with a part after a point if it likes: `transit.route`. Layers outlive a change of style, and hosts keep the last of each channel for when the graphics chip was lost.

In a frame, `frame.see(place)` is where a place is on the screen (none behind a hill), `frame.height(place)` its metres over the camera's plane, and `frame.eye` a copy of what knows both. `frame.reserve` keeps the map's names off a spot. `frame.reserve_name` does so for a name, and `frame.names()` gives those of the layers before to the next one. Names of towns and villages come before the small marks of a host: `frame.places()` says where they are, and what was put down with `frame.give` leaves when one needs its room. `frame.is_house(place)` says whether something is under a building.

These channels are the engine's own:

| Channel | |
| --- | --- |
| `viewport` | `[[left, top, right, bottom], turns]`: what covers the map at its edges, and whether two fingers turn it |
| `signs` | `{signs, boxes}`: signs the host draws itself (`id`, `at`, its `icon` and where its name can go, as boxes from its place, and its `order`), and what of the host's lies over the map. `hit` gives a number for each: -2 it has no room, -1 its name has none, else which of `names` it has. The map's own names make room for them |
| `land` | whether the tilted map has heights |
| `shapes.<set>` | lines, areas and dots on the ground ([below](#shapes)) |
| `overlay` | pictures over the ground ([below](#shapes)) |
| `scenery` | houses and all else that stands on the land ([below](#houses)) |
| `hill` | the first metres of a walk (`points` and `bounds` of the shared rule [`slope`](../engine/rust/crates/rules/src/slope.rs)), or `null`. Nothing is drawn: `hit` tells their heights and the streets round them, as that rule takes them, once both are there |

### Shapes

What an add-on or a page lays flat on the ground: pistes, a trail, the plan of a station. [`shapes.rs`](../engine/rust/crates/map/src/shapes.rs) cuts it into the ground's tiles, so it lies on the land too. It is over the ground and under the journey's lines and all names. A message replaces its set, and `[]` takes it away.

```json
[{"lines": [[[7.44, 46.95], [7.45, 46.95]]], "stroke": [0.9, 0.1, 0.1, 1], "width": [[9, 3], [16, 6]], "order": 2, "tap": {"id": 7}}]
```

| Key | |
| --- | --- |
| `lines` | lines of `[lon, lat]` |
| `area` | the outer ring, then its holes |
| `circle` | `[lon, lat, metres]`, an area |
| `dot` | `[lon, lat]`, as large at every tilt as a line is wide |
| `stroke`, `fill` | `[red, green, blue, alpha]`, 0 to 1. What is missing is not drawn |
| `width`, `radius` | points: a number, or `[[zoom, points], …]`. `radius` is a dot's, whose `width` lies round it (of steps the first) |
| `dash` | on, off (and on, off once more), in widths of the line |
| `butt` | a line ends where its last point is, not with a round end |
| `zooms` | from this zoom to before that |
| `order` | the higher lies over the lower, across all sets; of the same order, the set whose name comes later, then the later in the list |
| `tap` | anything: with it, `hit` finds the shape |
| `lift` | `"open"` or `"closed"`: its one line is that of a lift. Where a [cableway](#trees-landmarks-and-cableways) is known along it, only one of the two is seen on the tilted map: from afar the line, from near the ropes (between zoom 13.5 and 14, a drag lift's between 15.5 and 16), which are pale if it is closed |

`hit("shapes", x, y)` is the shape meant by a finger: `{set, tap, place, distance}`, with the `[lon, lat]` nearest to the finger and how many points the edge is away, 44 at most. Inside an area the distance is 0; a line or a dot within 12 points is meant before the area under it.

`overlay` is one set of see-through PNG tiles of 256 pixels, under all shapes, or `null`:

```json
{"address": "https://…/{z}/{x}/{y}.png", "deepest": 18, "box": [5.9, 45.8, 10.5, 47.9], "alpha": 0.7, "from": 8}
```

### Files of the app

A layer asks for what ships with an app as `app:<path>`, e.g. `app:stations/stops.bin`. Of a large file it wants some bytes only: `app:stations/stations.bin#4096-9216` is what goes from the first number to before the second. The host answers with those bytes and nothing else, as every address is answered: a slice of the file in the bundle or the assets, or on the web a request with `Range`.

### Stations

[`stations.rs`](../engine/rust/crates/map/src/stations.rs) stands the railway stations and the stops of trams, buses and boats on the tilted map: platforms, tracks, roofs, stairs, clocks, signs and what is written on them. [`crates/station`](../engine/rust/crates/station/src/lib.rs) reads them and makes their triangles, on the threads for jobs. Its channel is `stations`:

| Key | |
| --- | --- |
| `stations` | whether they are there |
| `much` | how far away they are seen, a share of the usual (1) |
| `lean` | data or the battery have to last |

They come from `app:stations/stations.bin` and `app:stations/stops.bin`, first the table of each and then a few kB for each station that is near. A stop has no heights of its own and is laid on the land, again when finer land is there. Each piece of a station has three levels of detail, and all of them together keep to 120,000 triangles. `World::replace` takes away the houses a station has itself. Over pictures from the air what lies flat has the picture on it. `hit("stations.state", …)` counts, for measuring.

### Levels of a station

[`levels.rs`](../engine/rust/crates/map/src/levels.rs) opens one level of a station: the land is cut round it, and down there are its floors, tracks, stairs, lifts and signs. On the flat map the same is seen from above, with 2% of its height. What it looks like is told in [world-levels.md](../apps/ios/docs/world-levels.md). [`crates/station`](../engine/rust/crates/station/src/architecture/levels/mod.rs) makes a level from its model, on the threads for jobs, and decides which one is open and which vehicles are seen there.

| Channel | |
| --- | --- |
| `levels` | `{on}`: whether stations have levels here |
| `levels.choice` | `{choice}`: `{station, level}` as somebody picks it, `level: null` for the closed land; `null` leaves it to the journey. A choice waits until its station is there |
| `levels.play` | `{play}`: where on the journey one is: `step`, whether it is `followed`, the `walk` as `[{line, levels?, of?}]` with the `metres` along it, and the `ride` it leads to (`mode`, `platform`, `at`); `null` without a journey |
| `levels.indoor` | `{indoor}`: `{level, matched}` as the phone's sensors know it |

`hit("levels.state", …)` is what a picker shows: the `station` with its `floors`, uppermost first, and whose survey it is (`sources`), the open `level`, the one the traveller is on (`here`), whether it was picked `byHand`, and the stations that could not be loaded (`none`) or are `coming`. A floor's `name` has a `kind`: `platform`, `platforms` and `level` go with a word in the app's language, `place` is a name. `hit("levels.places", …)` is the list of all such stations, `hit("levels", x, y)` the platform whose sign is there. Its signs are among the marks of [the traveller's layer](#the-travellers-layer): a platform's is a `call` with its `platform`, and the others (`change`) are there to be read.

The files are `app:stations3d/places.json`, and of a station near the middle, from zoom 16, `<key>.js`, `<key>.solid.js` and `layouts/<number>.json`. Land, photos, houses, trees and stations stay out of the open box (`light.open`, `isOut` and `isOver` in `world.slang`; `World::open`); the map's names and stops do too, and `kante_map_spot` says of a place there that it is hidden. The layer of the vehicles asks it where each coach is (`Vehicles::look`).

A journey there lies on the floors ([`open.rs`](../engine/rust/crates/map/src/levels/open.rs)): its walk is seen on the open level and on the stairs from it, at their heights, and so are its stops, boards and stairs; what is on another level is left out. A platform that has a board of the journey has no sign besides.

### One station by itself

[`viewer.rs`](../engine/rust/crates/map/src/viewer.rs) shows a station with nothing round it: its floors one over the other, the way through it, the trains at its platforms, and the walk at eye height. It is the same engine with another scene. A host makes a second map with a surface of its own and sends `station` first; from then on that map has no ground, no names and no other layer. Light or dark comes with its style, fingers and the space that is covered as with every map. In the station a finger turns one's head.

| Channel | |
| --- | --- |
| `station` | `{open: {key}}`: which one |
| `station.way` | `{way: {n, route, platform?, stays?}}`: the way as the rules answer it (`directions` of the question `station-steps`), or `null`; `n` counts them from 1. `platform` is the traveller's. With `stays` one goes on looking at the same place: only how to get there has changed |
| `station.trains` | `{trains: […]}`: `role` (`board`, `alight`), the `layout` as the rules lay a train, with each car's `coach` (a `sign` in it is written over the coach); the `targets` to use by their numbers, the `door` and whether it is only the `nearest`, `sector` and `sectors`, `title`, `heading`; `usual` for one of which nothing is known |
| `station.how` | `{how: {all, buildings, text, flat}}`: all of the station and not only what is round the way, the buildings round it, how much larger the reader has letters, and whether the floors are only as high as they are |
| `station.do` | `{do: {n, what}}`: what the traveller does, each with a new `n`: `"whole"` (the way, or the station where there is none), `"station"`, `"next"`, `"previous"`, `"play"`, `"pause"`, `"locate"`, `"recentre"`, `"reset"`, `{step}`, `{floor}`, `{train: [idx, …]}` (these coaches of the own train, or all of it), `{eye: true}`, `{stride: metres}` along the way at eye height, `{follow: true}` |
| `station.you` | `{you: {at or xy, level, sure, accuracy, heading}}`: where the phone says one is, as `[longitude, latitude]` or in the station's metres |
| `station.words` | `{words: {…}}`: the English that is written there in the reader's language, places by their names |

What is asked for waits until the station is there. `hit("station.state", …)` is what the buttons round it show: `ready` or why it `failed`, the number of the `way`, the `step` (none: all of it) or the `floor`, the coaches looked at (`train`), whether it is `all` of the station, the next `cue` at eye height as `[step, metres]`, whether it is `playing`, at `eye` height, `following` or `moved` by hand, the `lift` one is in, whether parts are left out (`focused`) and there are buildings (`hasBuildings`), the `levels`, and where `you` are on the way (`visible` or how far `away`, `accuracy`, `onWay`). `hit("station.words", …)` lists all that can be said in another language. `hit("station", x, y)` is what a finger means: `{coach}` of the own train by its number, or `{at, level, platforms}`, a place on a floor in the station's metres and the platforms it belongs to.

The files are `app:stations3d/<key>.js` and `<key>.solid.js`; for a key `rail-<number>` only `app:stations3d/layouts/<first five digits>.json`. [`crates/station`](../engine/rust/crates/station/src/architecture/viewer/mod.rs) makes the floors, the way as one walks it, the framing and the room for the signs; [`make.rs`](../engine/rust/crates/map/src/viewer/make.rs) does that on the threads for jobs, [`walk.rs`](../engine/rust/crates/map/src/viewer/walk.rs) decides what is looked at. Another way, light or height is made while the last one is still shown.

### What lies over what

From the lowest to the highest:

1. the ground, and what layers draw with `frame.below = true`
2. what stands on it in 3D
3. the names, then what layers draw with `frame.below = false`

### The traveller's layer

[`transit/`](../engine/rust/crates/map/src/transit/mod.rs) has the stops and platforms, the pins, places and events, and the journey with its stops, boards and stairs. It decides from which zoom each of them is there, which gives way, where its name goes, how it looks and which one a finger means. It comes before the vehicles, but the pins stand over them.

A host sends records, each under its own key, `transit.<key>` with `{"<key>": …}`. Each message replaces the last one of its key, so being further along costs one small message and not the journey.

| Key | |
| --- | --- |
| `pack` | The stops of Switzerland: the app's `platforms.bin` (PLF2) in base 64 |
| `stops` | `{mode, open, platform, hidden, still}`: `all`, `edges` or `none`; the open board; stations whose level is looked at; whether a whole station's mark opens nothing now |
| `search`, `places`, `events` | `[{id, at, name, spoken, glyph, kinds, selected, count}]`; the glyphs are [`shared/map-glyphs.json`](../shared/map-glyphs.json)'s, `kinds` words for what it is ([`caption.rs`](../engine/rust/crates/map/src/transit/caption.rs) makes less of a name that only says that) |
| `endpoints` | The trip's `start`, `end` and `via…`, `movable` or not |
| `route` | The journey as the planner's own records ([`trip.rs`](../engine/rust/crates/map/src/transit/trip.rs)), in base 64 or as JSON; see below |
| `words` | What the map writes and says in the app's language: `platform`, `bay`, `pier`; `stairs`, `escalator`, `lift`, `ramp`, and `up` and `down` with `{way}` and `{level}` in them, for a screen reader |
| `progress` | `{step, km or fraction, focus}`: how far the traveller is, and which step is looked at |
| `location` | Where they are: at the start it has no pin |
| `drag`, `press` | What a finger holds; a pin that something beside the map points at, such as a row of a list. The pin under a finger on the map answers by itself |
| `reduced` | A setting of the app's own asks for less motion. The device's (`kante_map_calm`) counts anyway |
| `cover` | `{at, side}`: squares of the ground, in metres, where the map writes no names: the web and Android send those over an open station level, which has signs of its own |
| `avoid` | `{edges, boxes}`: how far from each side of the view, and in which boxes of it, controls lie over the map: no name is written there. It moves with a sheet while the camera stands |

`hit('transit', x, y)` is what a finger means: its `kind` (`stop`, `call`, `search`, `place`, `event`, `endpoint`, or `zoom` where that cannot be told), `id` and more; `station` says that it is a whole station, before which a vehicle nearby may come. `hit('transit', -1, -1)` is all the last frame shows, with what a screen reader says and where.

**Seen as a whole.** While a journey or one of its rides is looked at below zoom 16.5, or a walk of it below 12, the map steps back: it leaves out its names, and the lines have no tunnels. The engine decides that on every platform; the way of a single vehicle and a line without stops do not count.

So a host is left with the records, what a tap opens, the finger that drags a pin, and its system's screen reader.

What each host sends and does with it:

| | iPhone | Android | Web |
| --- | --- | --- | --- |
| Stops, search, places | yes | yes | yes |
| Events | venues with their number | venues with their number | venues without room for a photo card; the cards are HTML, say how many events are there and keep the pins' names clear (`avoid`) |
| `kinds` | search, places | search, places | search, places |
| Pins that can be dragged | start, vias, end; under way not the vias | start, vias, end; under way not the vias | start, vias, end |
| The journey's lines in 3D | the engine's own land | the engine's own land | the engine's own land |
| `avoid` | sheet, bars, credit | sheet, bars, credits | credits, clock, event cards (the sheet through `viewport`) |
| `cover` | none | an open level | an open level |
| Screen reader | every mark | every mark | every mark; the keyboard stops at search results |

**The route** is one of two:

- `{journey, friend, trip, raised}`: a whole `kante.v1.Journey` (that of a friend who joins on the way, or one vehicle's `Trip`) as the planner answered. `raised` is `[[step, [[first, last], …]], …]`: what a station model draws on its own floors. Android sends this.
- a list of parts (`Leg` in [`route.rs`](../engine/rust/crates/map/src/transit/route.rs)), for a host that leads a ride over other tracks or a walk another way than planned: `ride` has `legs` (`RideLeg`, several where one stays on board) and `stops` as they are today, `walk` a `Walk`. What a part has of its own comes first (`path`, `color`, `door`, `levels`…). `storeys` are the station's levels with their heights. A path laid on surveyed tracks brings its tunnels with it (`bores`, from `tunnel` in the answer of the rule `railway`): under a mountain it lies up to 45 m beside the map's. The iPhone and the web send this.

The engine makes the rest of it: the way (a broken one goes straight through the stops), colour, stops and platforms, where one stays on board, levels, stairs, roofs and guessed ends, and where a ride is in a tunnel ([`rails.rs`](../engine/rust/crates/tunnel/src/rails.rs), from `shared/rail-tunnels.txt` and `shared/open-tracks.txt`; no map tile is asked). `every_app_tells_the_same_journey` in [`tests.rs`](../engine/rust/crates/map/src/transit/tests.rs) compares what it makes of three example trips in each app's form; the web's is stored in `shared/fixtures/map-routes`.

On the land, lines follow it and shine through a hill before them; a walk goes up and down its stairs, and a tunnel runs as deep as a railway's would ([`depth.rs`](../engine/rust/crates/tunnel/src/depth.rs)).

### Vehicles

[`vehicles.rs`](../engine/rust/crates/map/src/vehicles.rs) draws all vehicles, with their badges and signs, and the ride that is followed. It is a layer on two channels: `vehicles` has the fleet, `follow` the badge of the ride, its estimated dot and the position. A host sends a new picture when something moved, not when the camera did, and draws nothing of it itself. Its rows come from [the shared fleet](shared-logic.md#the-vehicles-of-a-map).

| The host says, as JSON | The engine decides |
| --- | --- |
| Of each vehicle (`rows`): place, mode, line, colours, destination, whether its data is live, and where each car lies (`cars`, rear first, from the shared `vehicle_map`) with its tunnel and level. How high it stands (`z`, `heights`), only where the host shows a level of a station | On what land, deck, tunnel floor or rope all others are ([`eye.way`](#how-high-a-way-lies)), and which are behind a hill; from which zoom on it is a mark or a body, which of its shapes it has, and how large and how strong |
| Which one is open, followed or carried (`open`, `focus`, `carried`), and whether the others step back (`aside`) | What fades, and over how many tenths of a second |
| Whether more contrast or less motion was asked for (`strong`, `reduced`) | Outlines and rims of badges |
| Of each vehicle's `make`, which model each part is (`looks`, from the shared rules' `formation`) | When its files are fetched, how it is lit and what hides it |
| Where the host's own station names lie (`taken`). Those of the layers before this one are known (`frame.names()`) | Where along its train each badge has room, and which destinations are written. The ground's names leave them free |

`rows` with `marker` are drawn as a mark at every zoom. A field that is left out has its natural value.

- **Bodies** ([`solid.rs`](../engine/rust/crates/map/src/vehicles/solid.rs), `shaders/vehicles.slang`) are the same solid shapes at every tilt, from zoom 15, in the pass and depth of the land and the houses. Where the parts are and how they are joined says [`kante-coach`](shared-logic.md#coaches-in-space).
- **Models** ([`model.rs`](../engine/rust/crates/map/src/vehicles/model.rs)) are [`data/vehicles3d`](models-3d.md), asked for as `app:vehicles3d/…` and unpacked where the tiles are built. Until all of a train's files are there it is plain, in its line's colour, and then goes over into the model in a quarter of a second. Files that do not come are asked for again later.
- **Shapes by size.** Under 4.5 pixels a metre a car is a box with its pictures on it, from there the simpler shape, from 17 the whole one; each goes over into the next. At most 100,000 triangles and 120 draws: with more to draw, the finer shapes begin nearer. Pages have 512 pixels, and 1024 only close by. What nobody has seen for a while goes when there is more than 48 MB.
- **Behind houses and hills** a body is seen by half. In a tunnel it lies as deep as the rails, so the land hides it in the same way (8 m under it where only the vehicle's own track goes in); where the map has no heights it is only paler.
- **For another layer** `solid::Bodies` draws trains without the fleet: `stand` takes where their parts are, `draw` puts them into the pass.
- **Badges** ([`signs.rs`](../engine/rust/crates/map/src/vehicles/signs.rs)) keep their place while they can. The open one always has room.
- **Taps.** `hit("vehicles", x, y)` gives what is within 22 points, the nearest first, by the very shapes of the last frame. `hit("vehicles", -1, -1)` gives all that is drawn with its bounds, for screen readers.

A new platform needs a `VehicleSource` of its own (the shared rules say where each car is), these two channels, and what it says to a screen reader.


## Houses

[`houses.rs`](../engine/rust/crates/map/src/houses.rs) stands swisstopo's buildings (swissBUILDINGS3D 3.0, with their real roofs) on the tilted map. [`crates/house`](../engine/rust/crates/house/src/lib.rs) says which files there are, reads them (glTF with Draco, in Rust) and makes their triangles, on the threads for jobs. All that stands on the land is told by one channel, `scenery`, whole each time:

| Key | |
| --- | --- |
| `houses` | all of it is there: houses, trees, landmarks, cableways, bridges, what is dug |
| `much` | how much of it the device can draw in time, up to 1 |
| `lean` | data or the battery have to last |

- **Where.** `https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/tileset.json` names two datasets: a newer one for most of the country and an older, coarser one for the rest (Lausanne, Zermatt). Their lists of files are 5 to 11 MB and are never read: the files lie on a regular grid, so the address follows from the place ([`cells.rs`](../engine/rust/crates/house/src/cells.rs)). Where there are no buildings the answer is 403. A host answers that there is no such file, and keeps that like a file. A square that the coarser dataset has is not asked of the finer one.
- **How many.** Those within 1.1 km of the middle at zoom 16 (0.42 to 1.5 km), in sight and at least 36 points wide, the nearest first: 64 files, 320,000 triangles, 6 on their way at a time. With `lean` 12 files within 300 m. 140 files or 28 MB are kept for the way back.
- **On the land.** Each house stands at the lowest ground under its feet, as the land is drawn, and its walls go 15 m further down. It is put there anew when finer heights come. Houses grow out of the ground in 0.45 s, and shrink towards the end of the circle.
- **In the place of a house** stands what another layer has there: `world.replace` with its number, `world.cover` for all houses whose middle is in an outline.
- **The journey's line** stays readable: solid things are drawn once more, partly, over what lies on the ground behind them, so a line shines through a house as through frosted glass. Only the journey does; streets do not.
- **A tap** on a house means nothing in the apps. `hit('scenery', x, y)` says which one is there: `{house, at}`. `hit('scenery.state', 0, 0)` counts files, triangles and bytes, for measuring.

## Bridges, and what is dug into the ground

They stand on the tilted map with the houses, whenever `scenery` says `houses`, and rise out of the land over 0.3 s once the land under them is known. A square of zoom 14 is one mesh, made by [`crates/works`](../engine/rust/crates/works/src/lib.rs) off the frame's thread, and made again when finer land has come. The [iPhone's document](../apps/ios/docs/map-3d.md) tells where the data is from and how each thing is built.

- **Bridges** ([`bridges.rs`](../engine/rust/crates/map/src/bridges.rs), [`bridge`](../engine/rust/crates/works/src/bridge/mod.rs)) are the survey's (swissTLM3D), at their measured heights, with their piers, arches, trusses, pylons and cables. Near its ends a deck comes to the land as it is drawn. Long ones are there up to 6 km from the eye, the others up to 1.8 km (3.5 and 1 km with `lean`); parapets and railings only from near. A tile of the ground leaves out its own flat lines of bridges in a cell where the engine has built ones, so no host says anything about it. Over the satellite map a deck has the photo on it. A piece that a landmark stands for is not drawn (`World::replace`), and what goes on from it meets the model's end.
- **What is dug** ([`dug.rs`](../engine/rust/crates/map/src/dug.rs), [`dug`](../engine/rust/crates/works/src/dug.rs)): the mouths of tunnels and underpasses with their floors and walls, galleries, quays and retaining walls, up to 2.6 km from the eye (1.2 km with `lean`; underpasses 1.3 km). Each square makes the land round them anew, with their edges in it, and leaves the map's own land out there (`world.leave`). A floor has the ground's picture on it (`world.lie`), so a road and the traveller's line go on into the tunnel.
- **The land at landmarks:** where [`landmarks.json`](../apps/ios/docs/landmarks.md) has a `ground`, the land is lowered to `max` within that outline, in the same mesh (Jungfraujoch, Zürich Stadelhofen, Grand-Pont in Lausanne).

`hit('scenery.bridges')` and `hit('scenery.dug')` count squares, those on their way, and triangles.

## Trees, landmarks and cableways

They stand on the tilted map with the houses, whenever `scenery` says `houses`. No host has anything of its own for them.

- **Trees** ([`trees.rs`](../engine/rust/crates/map/src/trees.rs), read by [`tree.rs`](../engine/rust/crates/scenery/src/tree.rs)) are swisstopo's laser-scanned ones, in squares of zoom 14. A tree in a house, on a street or on tracks is moved aside or left out. Each is one of eight clay forms at three finenesses; 150,000 triangles at most (less with `much`), first by being coarser, then by being seen from less far. Over the satellite map a crown has the photo's colour there. With `lean` there are none. `hit('scenery.trees')` counts them.
- **Landmarks** ([`landmarks.rs`](../engine/rust/crates/map/src/landmarks.rs), read by [`landmark.rs`](../engine/rust/crates/scenery/src/landmark.rs)) are the models made by hand ([how](../apps/ios/docs/landmarks.md)), asked for as `app:landmarks/landmarks.json` and `app:landmarks/<id>.slm`. One is there while it is at least 12 points high, at the coarsest of three levels that is off by no more than 0.6 points. In the drawn map it has the houses' own tones, over the satellite map its true colours. It takes the place of the buildings and pieces of bridges it names (`World::replace`), and of any building whose middle it covers (`World::cover`), because swisstopo gives buildings new numbers. A landmark that is a bridge covers none. `hit('scenery.landmarks')` names those that are drawn.
- **Cableways** ([`cableways.rs`](../engine/rust/crates/map/src/cableways.rs), read and shaped by [`cable`](../engine/rust/crates/scenery/src/cable/mod.rs)) are masts, ropes, wheels and the halls the survey does not have yet ([where the data is from](../apps/ios/docs/cableways.md)): `app:map/cableways.bin`, `app:map/cableway-feet.txt`, `app:map/cableway-halls.txt`. All within some 9 km of the eye is one mesh, made anew when the eye has gone 1.2 km. In each frame the masts and pieces of rope in the picture are chosen. The smallest bars are seen from 900 metres, masts and ropes from 7 km (4 km with `lean`), and up to 15 km a cableway is a line; with more than 36,000 triangles the smallest bars go sooner. The shader makes a bar of each beam and a band of each rope, never thinner than about a pixel but paler instead. While they stand the ground does not have the map's own lines of cableways, those abroad neither; a host's own line of a [`lift`](#shapes) gives way to its ropes from near. `hit('scenery.cableways')` counts them.

## Hosts

| | Host | How it draws |
| --- | --- | --- |
| Web | [`map-engine.ts`](../apps/web/src/map-engine/map-engine.ts), [`tiles-worker.ts`](../apps/web/src/map-engine/tiles-worker.ts) | On the page's thread; two workers build the tiles |
| Android | [`MapEngineView.kt`](../apps/android/app/src/main/kotlin/app/omniroute/santiago/map/MapEngineView.kt) | On a thread of its own (`map`), which has the surface, the clock and the engine to itself; two threads of the engine build the tiles |
| iOS | [`MapEngineView.swift`](../apps/ios/Santiago/Map/MapEngineView.swift) | On the main thread, through [`kante_map.h`](../apps/ios/KanteEngine/include/kante_map.h) like Android; two threads of the engine build the tiles |

Every host does the same: it calls `frame` when it was asked to, fetches what the engine asks for ([Offline](#offline)), and hands over fingers and answers. The phones have the engine in the one Rust library they link (`kante-client`).

### The page

[`map-engine.ts`](../apps/web/src/map-engine/map-engine.ts) is the web's `map`: `go`, `fly`, `fitting`, `spot`, `place`, `update`, `hit`, and events (`starts`, `moves`, `rests`, `follows`, `hand`, `tap`, `tilted`, `resized`, `drawn`, `whole`, `failed`). It passes them on and works nothing out. [`hands.ts`](../apps/web/src/map-engine/hands.ts) hands over fingers, mouse, wheel and keys, and [`marks.ts`](../apps/web/src/map-engine/marks.ts) keeps the few things that are HTML at a place (event cards) where the engine says that place is. A frame that brings the camera to rest says `rests`; `covered` says that all in sight is there, also while vehicles still move.

## Offline

The engine asks for files by address, and a host answers from the phone where it can. What is kept, where and for how long is decided in [`map_files.rs`](../engine/rust/crates/rules/src/map_files.rs). A host has the disk, the network and the permission:

| | Store | Folder |
| --- | --- | --- |
| Android | [`MapFiles.kt`](../apps/android/app/src/main/kotlin/app/omniroute/santiago/map/MapFiles.kt) | `noBackupFilesDir/map-files` |
| Web | [`sw.ts`](../apps/web/src/sw/sw.ts), the service worker | Cache Storage, a cache for each shelf |
| iOS | [`MapFiles.swift`](../apps/ios/Santiago/Map/Model/MapFiles.swift) | `Application Support/MapFiles`, in no backup, not to be read while the phone is locked |

- **One door.** All that loads the map's files goes through the store. What is there is not loaded again, and what two ask for at once is loaded once.
- **There is there.** A file is the answer however old it is. After a week (fonts and signs: a month) it is asked for again behind it, with `If-Modified-Since`. "There is no such tile" is kept too: a tile is built once all of its files have an answer.
- **Shelves.** What was loaded while the app may know the position tells where somebody was, so it lies on shelves of its own: `place` and `located`. Without the permission both go as a whole: they are renamed at once and then deleted, at the next start if the app ended before. What is on its way at that moment is shown and not kept. `common`, `seen` and `journey` stay.
- **Ahead of time**, by itself: the map round the traveller (`place`, not on a ride), and along the journey that is followed (`journey`). Each platform has a small `MapKeep` that hands over fixes and ways and does what it is told: [iOS](../apps/ios/Santiago/Map/MapKeep.swift), [Android](../apps/android/app/src/main/kotlin/app/omniroute/santiago/map/MapKeep.kt), [web](../apps/web/src/app/map-keep.ts). One file after the other, after what is seen, and nothing in Low Data Mode, with Data Saver or without a network.
- **What is wanted, what failed, when it is tried again and what is given up** is decided in Rust too (`Ahead`, `Step`). The host keeps `ahead` as it is from one question to the next. A `Step` says which loads to cancel and which to begin after how many seconds; the host says how each one `ended`, when a network may be used again (`online`), and when the place is to be forgotten (`forget`). So other ways of the same journey are loaded, a failure is tried again by itself (after 30 s, then twice as long each time, at most an hour), and a journey that is not followed any more is given up. A file that fails does not stop the others; `policy` names the answers that count as failures and how many are enough.
- **The last place.** Without the permission no start opens the map where they were: the saved place goes too, and with it its tiles are not asked for again as what is seen. Android: `Planner.forgetLocation`. Web: [`place-kept.ts`](../apps/web/src/place-kept.ts), which asks the browser before anything reads the place, for a permission that was taken back while the page was closed.
- **Room.** 300 MB, the oldest first. What a place or a journey needs is not trimmed.

The web differs where a browser does:

- The worker cannot ask the rules for each file (it has no WebAssembly of ours), so it knows the services and has limits for each cache (`STORES`). `test_map_keep.mts` compares the services with the rules.
- The page tells the worker when the permission is there or gone, and the worker remembers it. A browser that asks anew each time says `prompt` at every start: only one that had said `granted` before counts as taken back.
- Without a worker (no HTTPS, a private window in some browsers) nothing is kept.

A new platform needs a folder, a door to the network, a timer for each `Step`, and calls for a fix, the followed journey's ways (none when it ends), a network that is back and a permission that is gone.

**When to draw.** `frame` says whether the next one is wanted. If not, `due` in `Now` may name a time at which something is to be asked for again or the camera goes back to what it follows: one timer. Otherwise the host sleeps until it tells the engine something.

**How it stands** is `state` in `Now`:

| | | The host |
| --- | --- | --- |
| 0 | no surface yet | gives it one (`show_on`); all it is told before is kept |
| 1 | draws, more is to come | |
| 2 | all in sight is drawn as it stays | shows the map, takes a picture |
| 3 | draws what it has, files cannot be had now | nothing: it asks again by itself |
| 4 | the graphics chip was lost | nothing: the next frame begins again, with the camera, the style and the last of each channel |
| 5 | it cannot draw here | says so once; `show_on` tries again, which the phones do as the app comes to the front |

Until there is a live map `hit` answers nothing.

**When memory is short.** The engine keeps tiles, photos, heights and pictures of the land that are out of sight, so that the way back is there at once. `kante_map_trim` gives back all of it that the last picture was not drawn from; what is seen stays, so the next picture is whole, and the rest is read again from the files the device has. A map that is shown nowhere (`show_on` with no surface) gives back all of it, graphics and tiles: only the camera, the style and the last of each channel stay, and the next `show_on` begins from them. The iPhone calls it at a memory warning and when the app goes to the background, Android with `onLowMemory` and `onTrimMemory` (also as the app is left). On every platform at most this much is kept out of sight, also without being told: 48 tiles (one of a town about 1.2 MB), 48 photos (0.25 MB each), 24 tiles of heights (2 MB) and 8 pictures of the land (4 MB), together some 150 MB. A browser tells a page nothing of its memory, so on the web that is the limit. [`tests/trim.rs`](../engine/rust/crates/map/tests/trim.rs) has the figures.

**When something fails** the host's log says "the map has panicked", with the call, the texture and its size where the graphics chip refused one. wgpu's "Out of Memory" means that Metal or Vulkan gave none, whatever the reason.

### A fourth platform

It needs a surface wgpu can draw on, a clock, files by address and the fingers: [`kante_map.h`](../apps/ios/KanteEngine/include/kante_map.h) is all of it, and no MapLibre. [`tests/host.rs`](../engine/rust/crates/map/tests/host.rs) is such a host without a screen. It moves, fits, follows and turns the map, and loses its surface, through these functions alone.

## Trying it

```sh
cd engine/rust
cargo test -p kante-map
# a picture without a screen: style, file, longitude, latitude, zoom, bearing, pitch
cargo run -p kante-map --example picture -- ../../apps/ios/Santiago/Resources/Data/Map/ground-light.json map.png 7.4474 46.948 14 0 45
```

`engine/client/build-map.sh` makes the browser's program. A debug build of the Android app opens the engine alone with
`adb shell am start -n app.omniroute.santiago/.map.MapEngineActivity --es style dark --ef zoom 15`, and one of the iOS app with `scripts/dev.sh shot map-engine:dark out.png`.

## What is left

It is to be seen on real phones, Android with Vulkan and with OpenGL ES.
