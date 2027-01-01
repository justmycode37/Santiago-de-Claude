# 3D stations, trains and the position indoors (iOS)

The 3D station view (`docs/station3d-solid.md`, `docs/train-formation.md`, `docs/indoor-positioning.md`). The map's engine draws
it ([One station by itself](../../../docs/map-engine.md#one-station-by-itself)); the app has the card, the buttons and the sensors. Code in `Santiago/Station3D/`; everything needs the 3D stations add-on.

## Opening it

| From | With |
|---|---|
| a walk or a change of the chosen journey | `StationStepButton(step:)` |
| a stop, a station or a platform | `StationPlaceButton(stationID:name:platform:coordinate:level:style:)` |
| the large buttons of a card | `StationCardAction(stationID:name:platform:coordinate:)` |
| code | `app.open(.station3D(stationID))` to find your way, `app.open(.station3DWalk(Station3DRequest(…)))` for a walk |

`JourneyStations` works out the request: both ends of the walk, the train you come from and the one you take, the walks at the
other ends of the rides, and trains in a row. "Done" on the last step closes the view and goes on in the journey.
`addons.offersStation3D(id)` says whether to offer it. `.stationsAhead(app)` reads the models of a chosen journey ahead. The map's
levels ([world-levels.md](world-levels.md)) use the same files, with the add-on or without.

## Walks for other features

```swift
let walk = await StationWalks.shared.walk(at: "8507000", from: .platform(uic: "8507000", ref: "7"),
                                          to: .entrance("Bahnhofplatz"), prefs: settings.stationPrefs(day: "2026-12-23"))
```

Metres, seconds, directions, changes of floor and the line on the map. `nil`: no model, not loaded, or no way; the engine's walk
stands then. The line is the one somebody walks (`crates/ways/src/shape.rs`): the graph chooses stairs, lifts and doors, and says the time; between them the walk is laid anew on the
floor of `<key>.solid.js`, 2 to 3 m from walls, openings and platform edges where there is room, with few wide bends and straight into the stairs. Without that file, or where the floor has a gap, it is
the graph's line. `cargo run --release -p kante-ways --example shapes` writes both for every station. Where `startsAtPlatform` or `endsAtPlatform` is false the walk stops at the station's edge: the caller adds the street.

## Pieces

| Folder | Does |
|---|---|
| `Model/` | catalogue and loader, `StationRouter` (`station-route.ts`), train formation, layout and coach choice, `JourneyStations`, what the card says |
| `Model/Indoor/` | the particle filter, step detection, signs, `IndoorSession` |
| the folder itself | `Station3DScreen` (scene, glass buttons, card), its store, `StationScene` (what is asked of the engine and what it answers), the entry buttons, `IndoorNavigator` (the sensors) |

- **Stations.** 235 models and the layouts of some 1,560 more stations come from the deployed site on demand, through a disk cache
  that is refreshed after a week. The index is in the app and refreshed weekly too. A layout has no walking graph: it shows the
  journey's own walk. A file with numbers no station has (the shared rules check it, `engine/rust/crates/ways/src/file.rs`: floors, metres, heights, steps, and lines
  that together touch more than a million cells of the grids they are looked up in, ten times Zürich HB's), a layout too, counts as one
  that does not decode: it is not kept, and one on disk is fetched again. One over 16 MB is not read to its end.
- **Drawing.** `StationScene` has a `MapEngineView` of its own. It sends the way, the trains and the position as the rules answer them, and after
  each frame reads `station.state`, by which the buttons and the card go. The engine begins once its view is on the screen, so that lies
  there from the start and is shown when the state says `ready`. Another way, eye height or light is made while the last one is
  shown; `Station3DStore.route` changes only when the new way is on the screen.
- **Opening.** The trains' coaches are asked for beside the station's files. `Station3DCatalog.warm()` reads the lists ahead: on the
  main actor use them where they are read (`ready`). Of `<key>.solid.js` the app reads only names and sources itself.
- **On disk** 100 MB at most: what was not used for the longest goes (a file's date of access is its last use, that of its change its
  download), but never a file of the station being loaded.
- **Memory.** Kept are six stations' files, four prepared graphs and 64 answers of each kind (`AnswerCache`), the ones used last.
  `StationMemory` lets go of them on a memory warning and 20 seconds after the app left the screen; the station on screen stays.
- **Position.** `IndoorNavigator` feeds GPS, compass, steps and air pressure to the filter while a view is open and for ten
  minutes after. `IndoorNavigator.shared.sign(text)` takes what the AR camera reads. Nothing leaves the phone.
  Out of sight the sensors rest, also while a followed journey keeps the app running. Only the view opened last counts (`opened(_:day:by:)`).
- **Half floors.** A few layouts have floors at −0.5 or 0.5: compare levels with `levels.floor(of:)`, not `rounded()`.

## Checks

- `scripts/station3d-parity.mts` asks the web's own code about walks, trains, coaches and signs at real stations and writes
  `Station3DParityData.swift`; `Station3DParityTests` compares. Run it after a change to those web files.
- What a tap does while a station is made is tested with the engine (`engine/rust/crates/map/src/viewer/tests.rs`).
- `scripts/station3d-fixture.mjs` writes the made-up station of `Station3DTests`.
- Scenes: `station-bern`, `station-zurich`, `station-walk`, `station-tram`, `station-firstperson`, `station-layout`,
  `station-way:<uic>,<from>,<to>` (any two platforms), `station:<uic>`. After a colon, with commas: `step=2`, `floor=-1`, `floors`, `eye`, `play`, `low`, `half`, `large`, `close`,
  `words` (all that can stand under a coach).

## Different from the web

- Gestures are the map's own: one finger moves, two turn, tilt and pinch, a double tap goes nearer.
- The card rests at three heights and goes down while the way is played or walked in first person.
- The floors are behind one round button, which shows the floor you look at or are on; it fans out into all of them with their names.
- The directions are in the app's language (English, German, French, Italian).
- Frame rates were not measured on an iPhone 12; the simulator says nothing about them.
