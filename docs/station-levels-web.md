# The levels of a station on the website's map

What it does and how it looks is the iPhone's: [apps/ios/docs/world-levels.md](../apps/ios/docs/world-levels.md). Here is only what the website does in its own way. Only in the new look
([look-13.md](look-13.md)); it needs neither the add-on "3D stations" nor the engine's server.

## What is loaded when

| When | What |
| --- | --- |
| The map rests at zoom 15.5 or nearer | `stations3d/places.json`: key, name, place and reach of the 226 stations with two levels or more (`node tools/stations3d-places.mts` writes it, `--check` compares) |
| One of them is near | `src/app/levels/index.ts` with all it needs, `styles/levels.css`, and the model of that station, which a worker makes into a scene |
| "Stations in 3D" in the menu | `src/app/levels/list.ts` and the places |

The last two stations stay in memory. One comes at zoom 16 and goes below 15.7, or when the middle of the map is over 120 m from the box round its floors. The shared rules say so (`near`).

## The files in `apps/web/src/app/levels/`

- `scene.ts` asks the shared rules for the scene ([The level map](shared-logic.md#the-level-map)), in the worker (`worker.ts`); `rim.ts` for the edge of the pit on the land. `field.ts` reads the masks.
- `pit.ts` draws it, with `shaders.ts` and the colours in `tones.ts`; `cut.ts` tells houses, bridges, trees and landmarks where they are open.
- `labels.ts` writes the signs and keeps the map's names away; `sight.ts` asks the shared rules which vehicles are seen, and `vehicles.ts` changes their coaches accordingly.
- `filters.ts` keeps the map's stops out of an open level, and gives the layers their own filters back.
- `words.ts` says which words of a level's name are ours, to be translated (`shared/i18n`), and which are names. A new model with a new word: `test_look_levels.mts` names it.
- `guide.ts` tells the shared rules where the journey is, and they choose the level (our own station router's walks have the model's levels, all others those of OpenStreetMap: `levelsOf`); `button.ts` is the picker, `list.ts` the list.

## The pit

MapLibre draws its land first and lets nobody cut a hole into it. So the hole is painted over it, and looks the same:

1. `levels-land`, before all that stands on the land, keeps a copy of the picture.
2. Houses, bridges, trees and landmarks leave out what is over the pit, by programs of their own that are used only while one is open.
3. `levels`, after all of those, first sets the depth over the pit to far away, then draws the level, the ground round it and the cut.
4. `levels-front`, after the vehicles, draws the copied land over the near wall, so that level and trains shine through it a little.

From one level to another each pixel changes over in 0.45 s, in a fine pattern and not by see-through colours, as depth has no halves. With reduced motion it is there at once. On the flat map
the same shapes are seen from above, with 2 % of their height.

Signs are pictures in a WebGL layer, because MapLibre writes on the land only and a platform 15 m under it would have its number beside it. The map's own names give way to unseen symbols laid over the
pit; stops and platform numbers, which never give way, are filtered out there, half a second later: the map makes their tiles anew for it, which in the middle of the going over was felt
(the worst frame 70 to 170 ms instead of 30 to 50, processor slowed four times).

An error in one of these layers switches the levels off for the visit; the map goes on. When the graphics chip has forgotten all (a lost WebGL context), everything is made anew. A station from the list
whose model does not come is said so, and asked for again once there is a connection.

## Not as on the iPhone

- The camera turns round a point on the land, not on the level.
- The phone's sensors do not choose the level: only how far along the journey one is.
- The station's height comes from the land the map shows, not from the surveyed rails.
- The signs of a level are not read out one by one: the picker says the level and its name.

## Measured

Headless Chrome on a Mac, processor slowed four times, Bern, a turn of 90° in 5 s: median frame 16.7 ms and 95 % under 33.4 ms, both with a level open and without. The levels take 0.2 ms of the
processor a frame. Loaded at Bern: 194 kB compressed, of which the station's model is 164 kB. Before the map is near a station none of that is loaded; the map's own code is about 2 kB larger.
