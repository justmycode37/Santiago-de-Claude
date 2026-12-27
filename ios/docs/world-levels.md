# The levels of a station on the map

At a big station the map can be opened: roofs, halls, houses and the street above a level are taken away, and the level
itself lies there in 3D, with its floor, walls, stairs, escalators, lifts, platforms and tracks. The round button under the
others beside the map chooses the level; on a journey the map goes along by itself.

## Where it comes from

The rooms are those of the 3D tour (`stations3d/<key>.js` and `.solid.js`, see [station3d.md](station3d.md)). They are fetched
when the map is near a station (zoom 15.5) and ahead for every station of a chosen journey, with or without the tour's add-on.
Without a model, or with only one level, there is no button and nothing changes.

`LevelsMapLayer` finds the station (`LevelPlaces`), has the `LevelScene` made away from the main thread and keeps the last two.
`MapLevels` (`app.map.levels`) is the state everybody goes by: the station, its levels, the one that is shown (`level`; none:
the station from outside), the one the traveller is on (`here`), and whether somebody chose it by hand.

## Which level is shown

`LevelGuide` decides, without knowing the map (tested by itself):

- By hand: a tap holds until the traveller leaves the station, taps the level they are on, or the next step begins.
- On a followed walk: what the phone's own sensors are sure of for two seconds (`IndoorNavigator`), otherwise how far along the
  walk they are. A change of level is shown once they are 30 % along the stairs, and taken back only 6 m before them.
- Waiting for a train: the level of its platform. On the train: none.
- Looking at a step without following it: the level where its walk ends.

## How the world is opened

The tour's model has no heights above the sea. `StationLevels.street` finds them: the model's tracks are laid on the
surveyed rails of the same place (`stations.bin`), else its doors on the land.

Every level has a region (`LevelField`, a distance field of a metre a pixel). Of a level under the street it is one clean outline
round its floors, stairs and tracks, as if somebody had cut it out of a model; of one at the street or over it, its floors themselves.
While a level is shown, **all other parts of the world leave out what lies in the region, at every height, and whatever stands between
the region and the eye**; `LevelPart` alone draws what is there. So one sees all of the floor from every side and from low down, there is no
hole one looks through, and nothing to fight over a depth.

- A house or a landmark the region reaches under goes whole, not in slices: which those are is worked out when the station comes near
  (`WorldOpening`), a bit for each level. The roofs over the platforms go with the first level.
- Beside the corridors the ground goes on up to a man's height and is cut open there, as in a plan. Round the region stands an upright
  cut up to the land; only its far side is drawn (`LevelRim`).
- The levels its stairs lead down to are seen through the openings, stepped back.
- The regions of a station are one small texture (`texture2d_array`, one channel). `WorldShaders.common` has the test; the
  parts compile their fragment functions a second time with it (`isCut`), and only draws whose box meets the station's use those.
- Another level comes in with one pattern shared by all parts: a pixel belongs either to the old or to the new picture, never
  to neither. It takes 0.45 s, both ways.
- What is round the region is dimmed a little.
- The map's plane lies on the floor that is shown (`WorldContext.foot`): the camera turns round what one looks at, and markers
  and taps are where they seem to be.

`LevelPart` draws the level in one buffer of opaque triangles and one of see-through ones (glass, the levels below),
in the world's own light and tones: a tone a face, no lines.

## The journey, the signs and the vehicles

- A walk's line has the height of its level at every point, on stairs in between (`MapShape.heights`). It is strong on the
  level shown and faint on the others (`LevelStretches`). A ride is seen on its own level only.
- A marker with a height stands on its level. One without is hidden inside the region, as the land it would stand on is.
- `LevelSight` keeps the vehicles of the other levels out, and stands those of this one on its tracks (`LevelRails`: the
  nearest track, not the height alone, as two stations lie under each other at Zürich HB).

## On the flat map

Flat, the world does not draw. There the level is a plan: floors, platforms, walls, stairs and tracks as `MapShape`s (`LevelPlan`).

## Limits

| | |
| --- | --- |
| Graphics memory a station | 12 MB (`LevelPart.limit`), let go of on a memory warning |
| Draws | 1 to 3, and none at all without a level shown |
| Main thread | nothing but handing over what is ready |

What a model does not know is not drawn: Zürich HB has no shops in its data, Lausanne and Luzern no inner walls. Zürich
Flughafen has no model at all.
