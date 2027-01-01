# The levels of a station on the map

At a big station the map can be opened: roofs, halls, houses and the street above a level are taken away, and the level
itself lies there in 3D, with its floor, walls, stairs, escalators, lifts, platforms and tracks. The round button under the
others beside the map chooses the level; on a journey the map goes along by itself.

## Where it comes from

The rooms are those of the 3D tour (`data/stations3d/<key>.js` and `.solid.js`, see [station3d.md](station3d.md)). They are fetched
when the map is near a station (zoom 15.5) and ahead for every station of a chosen journey, with or without the tour's add-on.
Without a model, or with only one level, there is no button and nothing changes. One station has a plan but no model and is
offered all the same, since the heights of its floors are known: Zürich Flughafen (`measured` in `engine/rust/crates/ways/src/file/derived.rs`), with its platforms
and the street; the hall between them has no floor in the plan and is not offered.

The map's engine does nearly all of it, for every app ([map-engine.md](../../../docs/map-engine.md#levels-of-a-station)): it finds the station, asks for its files
(`Station3DLoader.file` has them on the phone or gets them), decides which level is shown, opens the land and draws the level, its signs, the journey and the vehicles there.
On the iPhone there is only:

- `MapLevels` (`app.map.levels`), what the engine says after a frame: the station, its levels, the one that is shown (`level`; none: the station from outside), the
  one the traveller is on (`here`), and whether somebody chose it by hand. The button and the camera that goes along read it.
- `LevelsMapLayer`, which tells the engine of the step of the journey (`LevelStep`), of what the phone's sensors say (`LevelListener`) and of a choice.

## One number for a level

A level has the same number everywhere: in the steps of a journey, in the directions, on the button, in the station's 3D view, in what is
read out. It is the journey planner's, which is OpenStreetMap's and that of SBB's own plan of Zürich HB (platforms 31 to 34 on −4). The 3D
models count some stations' levels in another way, because their code wants whole numbers: `engine/rust/crates/ways/src/numbers.rs` says for each of those which
number is shown, and the loaded station finds the way back from a journey's level to the model's floor (`StationRules.floors`). Whoever writes a level asks
`levels.tag(…)`, never the model's `id`. `LevelNumberTests` holds every platform of every model against what the planner said of it
(`Fixtures/planner-levels.json`); a new model whose levels differ fails there. At Zürich Hardbrücke the map itself is one off:
the engine puts that right as it answers (`mapped_level`).

## Which level is shown

The shared rules decide ([The level map](../../../docs/shared-logic.md#the-level-map)):

- By hand: a tap holds until the traveller leaves the station, taps the level they are on, or the next step begins.
- On a followed walk: what the phone's own sensors are sure of for two seconds (`IndoorNavigator`), otherwise how far along the
  walk they are. A change of level is shown once they are 30 % along the stairs, and taken back only 6 m before them.
  On stairs the sensors are sure of nothing: what they said last holds for 20 s, or until the walk comes to its next change.
- `LevelListener` hears them twice a second. They say a level only once the air pressure has spoken, and only from a level that was known:
  GPS alone takes everybody in a station for on the street, and is surer of it with every fix. They begin on the level and the place the walk
  has them at, or at the platform they wait at. While they wait only the air pressure is read, no step is counted, and so it is for the ten minutes the
  station is kept after the map has left it. The station's 3D view may take the sensors; once it is closed the map has them again.
- The map uses the sensors only where motion was allowed before (`MotionAccess`). It is asked for once, at "Start" of a journey that changes its level in a
  station with a model, and never on the way. Without it the walk alone says the level.
- Below ground a fix worse than 15 m takes nobody off their walk ([walking routes](../../../docs/walking-routes.md#leaving-the-walks-way)): the engine's walk from there would begin on the street.
  A walk that came after the start, or from where they are, has its levels and stairs on the map like any other (`JourneyMapParts.Moved`).
- Waiting for a train: the level of its platform; without a platform the one the walk before ended on, or that of all its trains. For a tram, a bus or a
  boat that of its own stop in the model: its "1" is no platform 1. On the ride: none.
- Looking at a step without following it: the level where its walk ends.

## What it looks like

- Every level has a region. Of a level under the street it is one clean outline round its floors, stairs and tracks, as if somebody had cut it out of a model; of
  one at the street or over it, its floors themselves. While a level is shown, all other parts of the map leave out what lies in the region, at every height, and
  whatever stands between it and the eye. So a level under the street is a pit one looks into.
- Beside the corridors the ground goes on up to a man's height and is cut open there, as in a plan. Round the region stands an upright cut up to the land, darker with its depth.
- The side of the cut before the floor is see-through, with the land's own picture, so that it goes over into the land without a line and the floor shines through faintly.
  (Without it nothing hid the floor, and the station seemed to float over the land.)
- Tones, the lightest first: floors and platforms, blocks and shops, the ground between, tracks. All round it is paler. The levels its stairs lead down to are seen
  through the openings, stepped back.
- Another level comes in within 0.45 s.
- Flat, the same is seen from above.

## The journey, the signs and the vehicles

- A walk has the height of its level at every point, on stairs in between. In the station it is seen on the level shown and on the stairs to it, not on the others: a
  platform's way over an underpass lay on the solid ground beside it. Its stops, boards and stairs go with their levels too.
- What there is to read: platform numbers (an island has one sign from afar, "41/42", and one at each edge from near; a tap opens the departures; where the journey has
  its own board, none), sectors, the names of passages and shops, the ways out, and under the street where a flight comes out. VoiceOver reads all of it.
- What the app itself puts on the map is out of sight over the region, but for the traveller's dot and what is chosen: these stand on the floor that is shown.
- A train is on one level as a whole, the one most of its parts have a track on. On this one it stays whole, while all round it steps back; past the wall it goes on in
  its own tunnel ([shared rules](../../../docs/shared-logic.md#what-is-seen-on-an-open-level)).

## Still open

- While they wait at a platform and go to another level all the same, the sensors do not notice: the map stays on the platform's.

## Limits

What a model does not know is not drawn: Zürich HB has no shops and no sectors of its lower platforms in its data, Lausanne and Luzern no inner walls. Zürich
Flughafen has no model, and no hall in its plan.
