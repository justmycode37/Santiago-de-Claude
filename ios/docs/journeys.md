# Journeys, journey detail and departures (native)

The SwiftUI port of the web app's journey planner (`src/engine-journey.ts`, `src/app/*`, [docs/journeys.md](../../docs/journeys.md),
[docs/less-outside.md](../../docs/less-outside.md), [docs/line-colours.md](../../docs/line-colours.md)). Everything comes from the
Kante engine's `Plan` and `Departures` calls (`Kante/KanteClient.swift`).

## Layout (`Santiago/Journey/`)

| File | What it is |
|---|---|
| `Model/` | Pure logic, no UI, `nonisolated`, tested on the Mac (see below) |
| `JourneyStore.swift` | `@Observable` state, reached as `app.journeys` and in the environment: the trip (`query`, `via`), its journeys, the chosen one, links, joining, live times, sharing, the fare |
| `SavedJourneyStore.swift` | The journeys kept on the device (`app.journeys.saved`) |
| `JourneysScreen.swift`, `JourneyDetailScreen.swift`, `Views/` | The screens, from before the new shell: they show the plan, not yet all the model below says |
| `DeparturesScreen.swift` | A stop's board, refreshed every 30 s |
| `../Map/Layers/JourneyMapLayer.swift` | The chosen journey on the map |

The model, by what it answers:

| Files in `Model/` | Question |
|---|---|
| `JourneyTrip`, `JourneyPlanning`, `OpenShared`, `OnboardPlanning`, `JoinTrip` | What the engine is asked, and which journeys are offered: vias, Less outside, pages, a link's rides, from on board, onto a friend's trains |
| `JourneyModel`, `JourneySteps`, `WalkParts`, `JourneyLive` | A journey as steps (`JourneyTimeline`), its live times, moved platforms, the via's stay, the news of a poll |
| `JourneySheet`, `JourneyList`, `JourneyNotes`, `QuayText`, `TrainSplit` | What the sheet and the list say: rows, ladders, other ways, notes, chains, days |
| `SharedJourney`, `SavedJourneys`, `JourneyShare`, `JourneyActions`, `FareQuote` | Links, saved journeys, the text of a share, the copy for no signal, SBB's ticket link, the standard fare |
| `DepartureBoard` | A stop's board by boarding point, its last minute, top-ups |
| `Outside`, `LineColors`, `JourneyTime` | Time in the cold, lines' colours, Swiss time |

## What other features use

- `app.journeys.plan()` after changing `app.from` / `app.to`, then `app.open(.journeys)`.
- `app.journeys.selected` / `journey(id:)` for the tracking screen (`SheetRoute.tracking(id)` carries the journey's id; ids
  that change when live times move still resolve, see `aliases` in the store).
- `app.journeys.timeline` / `timelines[id]`: the journey as steps with the times, platforms and walks as they are now. The store asks
  `GetTrip` every 30 s for the journey on show while the sheet has a journey route and the app is active, and routes a walk again
  (`PlanWalk`) when its platform or its time to change moves.
- `open(link:)` for any link of a shared journey, `open(saved:)` for a saved one, `joinTrip()` / `leaveJoin()`.
- `notice`: a sentence to show for a moment; call `noticeShown()` after it.
- `returned()` when the app comes to the front (asks for the live times, plans a "Leave now" list again once all of it has left),
  `keepCopy()` when it goes away. The store does the same itself when the network is back.
- `replan(_:part:kmIn:here:)` from under way: leaving now, without the via once it is behind. Like a refresh it leaves the journeys as
  they were where no answer comes, and says so in `notice`.
- `planOnboard(…)` and `showOnboard(_:)` for the journey from on board a vehicle.
- While `isReadingLink`, nothing is planned until the link's record is there or the traveller picks a destination.
- `LineBadge(line)` and `LineColors.color(for:)` anywhere a line is named.
- `SheetRoute.station3D(uic)` is opened with the stop's **UIC number** ("8507000"); `StationModels.model(for:)` says which stops
  have a model (the web's `stations3d/index.js`).

## Where it differs from the web app

- **Line colours** are the operators' own (the web's table, `journey-line-colors.json`) on badges and on the map. A line the table
  does not have is shown in the palette: long-distance trains and trains without a number in rose (the web's board red), the rest in
  navy (its plain grey). Walks are sun, dashed.
- The place search used to edit the two ends is deliberately minimal; the Search feature owns the real one.
- Outside Switzerland walks are the engine's only. The web asks routing.openstreetmap.de where the engine finds no way and does not
  route abroad itself; today's engine does.
- "Replan" drops a via that is behind the traveller without asking "Have you been to …?", and asks only for the rest of a stay begun.
- The copy of the last journey is offered for the first trip after a launch: the app does not reopen its last trip by itself.
- Walks drawn by the 3D station models belong to [station3d.md](station3d.md); a journey's walks here are the engine's.
- GPS following and walk rerouting on the way are in [live.md](live.md).

## Data and scripts

`ios/scripts/build-journey-data.mjs` turns the web app's `line-color-data.ts`, `shelter.js` and `stations3d/index.js` into the JSON
under `Resources/Data/Journey/` (about 460 kB). Run it again when those change.

## Tests

`ios/scripts/test-logic.sh` runs the tests that carry `// LOGIC_TEST` (everything in `Model/`) on the Mac with SwiftPM: it compiles `Kante/`, `Core/AppPlace.swift` and every feature's `Model/` folder, no
simulator needed. `ios/scripts/dev.sh test` runs them too, and `JourneyStoreTests`, which has the whole store with an engine that
answers from the test.
