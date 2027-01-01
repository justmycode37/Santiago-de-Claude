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

`LevelsMapLayer` finds the station (`LevelPlaces`), has the `LevelScene` made away from the main thread and keeps the last two.
`MapLevels` (`app.map.levels`) is the state everybody goes by: the station, its levels, the one that is shown (`level`; none:
the station from outside), the one the traveller is on (`here`), and whether somebody chose it by hand.

## One number for a level

A level has the same number everywhere: in the steps of a journey, in the directions, on the button, in the station's 3D view, in what is
read out. It is the journey planner's, which is OpenStreetMap's and that of SBB's own plan of Zürich HB (platforms 31 to 34 on −4). The 3D
models count some stations' levels in another way, because their code wants whole numbers: `engine/rust/crates/ways/src/numbers.rs` says for each of those which
number is shown, and the loaded station finds the way back from a journey's level to the model's floor (`StationRules.floors`). Whoever writes a level asks
`levels.tag(…)`, never the model's `id`. `LevelNumberTests` holds every platform of every model against what the planner said of it
(`Fixtures/planner-levels.json`); a new model whose levels differ fails there. At Zürich Hardbrücke the map itself is one off:
the engine puts that right as it answers (`mapped_level`).

## Which level is shown

The shared rules decide, without knowing the map ([The level map](../../../docs/shared-logic.md#the-level-map)); `LevelGuide` keeps what they said last:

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
  boat that of its own stop in the model (`LevelScene.level(of:…)`): its "1" is no platform 1. On the ride: none.
- Looking at a step without following it: the level where its walk ends.

## How the world is opened

The tour's model has no heights above the sea. `LevelScene` looks up the surveyed rails of the same place (`stations.bin`) under
its tracks, and the land at its doors, and the shared rules find its height from them.

Every level has a region (`LevelField`, a distance field of a metre a pixel). Of a level under the street it is one clean outline
round its floors, stairs and tracks, as if somebody had cut it out of a model; of one at the street or over it, its floors themselves.
While a level is shown, **all other parts of the world leave out what lies in the region, at every height, and whatever stands between
the region and the eye**; `LevelPart` alone draws what is there. So there is nothing to fight over a depth, and a level under the street
is a pit one looks into: its front edge hides part of the floor, as a real one does, but only nearly.

- A house or a landmark the region reaches under goes whole, not in slices: which those are is worked out when the station comes near
  (`WorldOpening`), a bit for each level. The roofs over the platforms go with the first level.
- Beside the corridors the ground goes on up to a man's height and is cut open there, as in a plan. Round the region stands an upright
  cut up to the land (`LevelRim`, made by the shared rules for the land there is), darker with its depth. On it lies one smooth rounded edge, a little over the land, whose steps are
  evened out along it.
- The side of the cut before the floor is drawn last and see-through (`levelFront`), exactly where the land was left out: with the land's own picture, as the eye
  has it there, 80 % at the edge, 66 % further down, and all of it at its foot, so that it goes over into the land without a line. The floor shines
  through faintly. (Without it nothing hid the floor, and the station seemed to float over the land.) The journey's line and the vehicles are drawn after it and stay
  clear, also behind it.
- Tones, the lightest first: floors and platforms, blocks and shops, the ground between, tracks. All round it is paler. A soft shadow lies on the
  floor along walls, blocks and stairs (`Floor.near`), and what leads down gets darker on its way. Steps and arrows finer than a
  pixel are drawn as their mean.
- The levels its stairs lead down to are seen through the openings, stepped back.
- The regions of a station are one small texture (`texture2d_array`, one channel). `WorldShaders.common` has the test; the
  larger parts compile their fragment functions a second time with it (`isCut`), and only draws whose box meets the station's use those.
- Another level comes in with one pattern shared by all parts: a pixel belongs either to the old or to the new picture, never
  to neither. It takes 0.45 s, both ways.
- The map's plane lies on the floor that is shown (`WorldContext.foot`): the camera turns round what one looks at, and markers
  and taps are where they seem to be.

`LevelPart` draws the level in one buffer of opaque triangles and one of see-through ones (glass, the levels below),
in the world's own light and tones: a tone a face, no lines.

## The journey, the signs and the vehicles

- A walk's line has the height of its level at every point, on stairs in between (`MapShape.heights`). In the station it is seen on the level shown and on the stairs to it (`LevelStretches`),
  not on the others: a platform's way over an underpass lay on the solid ground beside it. On a walk the level shown is the one they are on (`LevelGuide.go(…, isMatched:)`).
  A ride's is strong on its level and faint on the others. It goes on into its tunnel in one piece: a straight track gets
  points of its own in here (`LevelStretches.fine`), and behind the walls of the open level the line is drawn faintly, after them (`LinePart`).
- What there is to read (`LevelSign`): platform numbers (an island has one sign from afar, "41/42", and one at each edge from near; a tap opens
  the departures; where the journey has its own board, none), sectors, the names of passages and shops, the ways out, and under the street where a flight
  comes out. No street has its name over the region (`NameMaker.Ask.sight`).
- A marker with a height stands on its level. One without is hidden inside the region, as the land it would stand on is.
- **At the rim** a train on another level, or on the land, goes under as if into the ground: `outOf` in the shaders takes the level's mask, the one the land is cut with, and lets each pixel fade over the last 2.5 m (`LevelField.soft`), by the place on the rails under it, its shade
  and what lets it through with it. No coach is dropped or faded as a whole. The shared rules have the same rim for the badges: one goes with the last quarter of its train, but for the one that is followed or open. It goes only as far as the world has opened the pit (`MapWorld.opened`), which begins once its mesh is there. On the flat map it is a whole coach that goes, softly: `VehicleLayer` says which are not on the level (`hidden`).
- `LevelSight` asks the [shared rules](../../../docs/shared-logic.md#what-is-seen-on-an-open-level) which level a train is on, and they stand those of this one on its tracks (the
  nearest track, not the height alone, as two stations lie under each other at Zürich HB). A train is on one level as a whole, the one most of its parts have a
  track on. On this one it stays whole, as clear as the level (`Coach.clear`, for each of its ends), while all round it steps back; past the wall it goes on in its own tunnel, coming to
  that height over 100 m, as the journey's line does. The plan's tracks end before the pit does: each is led straight on to the wall (`lead_out`), and a train
  under the ground that has no part on a track yet, or none any more, is on the level of the one it goes to, from 100 m before the wall on. Should it be
  found on another one it goes over in 0.45 s (`LevelStay`).
- The traveller's dot stands on their level (`MapLevels.height`, [The traveller's dot](map-3d.md#the-travellers-dot)).
- Islands side by side have their numbers at different places along them (the shared rules place them), so that none covers another's.

## On the flat map

Flat, the world does not draw. There the level is a plan: floors, platforms, walls, stairs and tracks as `MapShape`s (`LevelPlan`).

## What a frame reads

What is said of each house (`BuildingInfo`) changes while frames are on their way: once one has read it, what is new goes into a copy, and the old one is
given back after that frame (`StandingCell.change`). A tile whose corners are read for a station's levels away from the main thread keeps its memory until that
is done, also when it is let go of meanwhile (`BuildingStore.floors`).

## Still open

- The levels' triangles are on the graphics chip as soon as the station is near, not only once a level is wanted; after a memory warning they come back with the next
  look at the station.
- The regions' texture is made and filled on the main thread, before there is room for the triangles.
- `StationShader`, `TreeShader` and the canopies' shadow in `BuildingShader` have the test for the region in their only program: what that costs with no level open has not been
  measured.
- `LevelsMapLayer` itself (another station while one is loading, one that could not be had) has no test; what it decides by has (`LevelGuide`, `LevelStep`, `LevelListener`).
- A house that stands before a pit is cut open where the eye has the region behind it, and the front side has the land's picture there, not the house's (Zürich HB −3 at
  the Halle Sihlpost, from the south-west).
- Looked at from low down (65° and more) the front side covers most of a narrow deep level (Zürich HB −2, the SZU's platforms, from the north): the camera could look more from above when
  such a level is opened by hand.
- While they wait at a platform and go to another level all the same, the sensors do not notice: the map stays on the platform's.

## Limits

| | |
| --- | --- |
| Triangles of a station | 12 MB at most (`LevelPart.limit`; the largest has 4.3 MB), else no level is drawn |
| Graphics memory | 5 to 20 MB while the map is at a station, with the regions' texture; let go of on a memory warning |
| Making a station ready | off the main thread, 50 to 600 ms on a Mac |
| Draws | 2 to 4, and none at all without a level shown |
| Main thread | nothing but handing over what is ready |

What a model does not know is not drawn: Zürich HB has no shops and no sectors of its lower platforms in its data, Lausanne and Luzern no inner walls. Zürich
Flughafen has no model, and no hall in its plan.
