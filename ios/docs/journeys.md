# Journeys, journey detail and departures (native)

The SwiftUI port of the web app's journey planner (`src/engine-journey.ts`, `src/app/*`, [docs/journeys.md](../../docs/journeys.md),
[docs/less-outside.md](../../docs/less-outside.md), [docs/line-colours.md](../../docs/line-colours.md)). Everything comes from the
Kante engine's `Plan` and `Departures` calls (`Kante/KanteClient.swift`).

## Layout (`Santiago/Journey/`)

| File | What it is |
|---|---|
| `Model/` | Pure logic, no UI, `nonisolated`, tested on the Mac (see below) |
| `JourneyStore.swift` | `@Observable` state: `journeys`, `walkOnly`, `selected`, `journey(id:)`, `plan()`, `select(_:)`, `loadMore(earlier:)`, `shareURL(for:)`. Reached as `app.journeys` and in the environment |
| `JourneysScreen.swift` | From/to fields (swap), leave-at / arrive-by, Less outside, the list, earlier / later |
| `JourneyDetailScreen.swift` | The steps; Start, ticket, share, 3D station |
| `DeparturesScreen.swift` | A stop's board, refreshed every 30 s |
| `Views/` | `LineBadge`, `JourneyRow`, the time sheet, a small place search for the two ends |
| `../Map/Layers/JourneyMapLayer.swift` | The chosen journey on the map |

## What other features use

- `app.journeys.plan()` after changing `app.from` / `app.to`, then `app.open(.journeys)`.
- `app.journeys.selected` / `journey(id:)` for the tracking screen (`SheetRoute.tracking(id)` carries the journey's id; ids
  that change when live times move still resolve, see `aliases` in the store).
- `LineBadge(line)` and `LineColors.color(for:)` anywhere a line is named.
- `SheetRoute.station3D(uic)` is opened with the stop's **UIC number** ("8507000"); `StationModels.model(for:)` says which stops
  have a model (the web's `stations3d/index.js`).

## Where it differs from the web app

- **Line colours** are the operators' own (the web's table, `journey-line-colors.json`) on badges and on the map. A line the table
  does not have is shown in the palette: long-distance trains and trains without a number in rose (the web's board red), the rest in
  navy (its plain grey). Walks are sun, dashed.
- The place search used to edit the two ends is deliberately minimal; the Search feature owns the real one.
- Not ported: the fare quote (transport.opendata.ch), walking routes redrawn by the 3D station models, the ladder drawing of a
  change that works at two stops (it is said in a line instead). Live data while a journey is open is the plan asked again every
  30 s; once it is followed (Start), `GetTrip` per ride instead. GPS following, walk rerouting and "already on board" planning are
  in [live.md](live.md).

## Data and scripts

`ios/scripts/build-journey-data.mjs` turns the web app's `line-color-data.ts`, `shelter.js` and `stations3d/index.js` into the JSON
under `Resources/Data/Journey/` (about 460 kB). Run it again when those change.

## Tests

`ios/scripts/test-logic.sh` runs the tests that carry `// LOGIC_TEST` (planning, less-outside choice, notes, ticket link, line
colours, times, boards) on the Mac with SwiftPM: it compiles `Kante/`, `Core/AppPlace.swift` and every feature's `Model/` folder, no
simulator needed. `xcodebuild … test` runs them too.
