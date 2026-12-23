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
| `Views/TripEditor.swift` | The trip on the card at the top of the screen (`TripCard` in `Map/MapTopBar.swift`): from, via, to, time, options. `TripSheets` presents what it opens (`app.tripSheet`) |
| `TimetablePage.swift` | What the timetable's page has of its own (see below): `PageBar`, `PageTitle`, `TimetableStart`, `TimetableRow` |
| `JourneysScreen.swift` | The trip's journeys, over the map (`Views/JourneyRow`) and on the page (`isPage`), saved ones, joining, every state without journeys |
| `JourneyDetailScreen.swift` | One journey: head, notices, the timeline (`Views/JourneyStepsView` on `Views/TimelineRail`), and at the bottom (`JourneyActions`) Start, round buttons for the ticket, sharing and saving, and ••• with the rest: join, calendar, AR, fare |
| `Views/JourneyHeader.swift` | The head of both: the name, the round arrow, the round ✕; `ownHeader()` takes the navigation bar away and keeps the swipe back |
| `Views/JourneyPill.swift`, `Model/TripLine.swift` | The bar at the top while a trip is under way (see below) |
| `Views/FareMenu.swift` | The standard fare in a journey's ••• menu, and the sheet to keep what was paid (`fareSheet`) |
| `Views/ShareSheet.swift` | `.sharesJourney($share)`: the link is made, then the system's share sheet |
| `CoachOrder.swift`, `Views/CoachOrderView.swift` | The coaches at the platform and how full they will be |
| `JourneyStation.swift` | A walk of a journey as the 3D station view is asked for it |
| `JourneyLinks.swift` | `.journeyLinks()` (links, the app coming and going) and `.journeyNotices()` (`notice` at the foot of the sheet) |
| `Views/PlacePicker.swift` | One end of the trip, with a `SearchStore.makeSession` of its own |
| `DeparturesScreen.swift` | A stop's board, or one platform's, asked again every 30 s |
| `JourneyScenes.swift` | The scenes for pictures (DEBUG) |
| `../Map/Layers/JourneyMapLayer.swift` | The chosen journey on the map |

**On a page or over the map.** The same two screens, by `EnvironmentValues.page`. "Where to?" from Now and Explore opens the timetable: a large heading, the trip's
ends on a card, chips for when, via and options, and the connections below, from when to when first. While no destination is chosen there are the saved
places and the latest searches (`TimetableOffers`); picking one keeps the time that is set. A connection is a page too, and what needs the map goes there
with the trip: the round map button, a step that is tapped (`store.stepWanted`), Start. Going back from the timetable ends the trip, as ✕ and pulling the sheet down do
over the map (`JourneyLinks`, `PagePaths.isLeft`, `JourneyStore.close`); a trip that is being followed is not ended by either (`isFollowed`). One that came from
a page with the round map button goes back there when it is closed over the map (`AppModel.closeTrip`).

**One trip at a time.** Where a trip opens on a page it leaves the others (`PagePaths.keepOne`). A destination searched on another page than the trip's begins a new
one: from where the traveller is, leaving now, by no stop on the way (`TripHost.isElsewhere`).

**How old the list is.** Only the chosen journey is kept up to date live. Back on a list older than three minutes (from a journey, another page or another app) the
journeys are asked for again without a word; until then, without an answer, or where pages were added to it, it says "As of 14:05" (`asOf`).

The model, by what it answers:

| Files in `Model/` | Question |
|---|---|
| `JourneyTrip`, `JourneyPlanning`, `OpenShared`, `OnboardPlanning`, `JoinTrip` | What the engine is asked, and which journeys are offered: vias, Less outside, pages, a link's rides, from on board, onto a friend's trains |
| `JourneyModel`, `JourneySteps`, `WalkParts`, `JourneyLive` | A journey as steps (`JourneyTimeline`), its live times, moved platforms, the via's stay, the news of a poll |
| `JourneySheet`, `JourneyList`, `JourneyNotes`, `QuayText`, `TrainSplit` | What the sheet and the list say: rows, ladders, other ways, notes, chains, days |
| `SharedJourney`, `SavedJourneys`, `JourneyShare`, `JourneyActions`, `FareQuote` | Links, saved journeys, the text of a share, the copy for no signal, SBB's ticket link, the standard fare |
| `DepartureBoard`, `DepartureList` | A stop's board by boarding point, its last minute, top-ups; which rows are listed |
| `WalkWords` | The engine's walking directions in the language of the app |
| `JourneyFocus` | From a step to its place on the map, the calendar entry, crowding |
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
- `followed(_:)`: what following a journey keeps of its trip (both ends, the via, the steps); another trip may be on the timetable by the time it is needed.
- `replan(_:of:part:kmIn:here:)` from under way, with what `followed` gave: leaving now, without the via once it is behind. Like a refresh it leaves the journeys as
  they were where no answer comes, and says so in `notice`.
- `planOnboard(…)` and `showOnboard(_:)` for the journey from on board a vehicle.
- While `isReadingLink`, nothing is planned until the link's record is there or the traveller picks a destination.
- **Start** opens `.tracking(id)`. The **leave reminder** has its place at the end of the first-action row (`JourneyHead.first` in
  `JourneyDetailScreen`): the travelling part (`Live/`) puts its bell there. "Options" on the
  trip's card has the stay at the via, Less outside and the way to the walking settings.
- Add-ons' parts of a trip ([outdoors.md](outdoors.md)): `TripAddons` in the environment. The list shows their `offers` above the
  journeys (`Views/TripOffers`), the timeline their `part` with the trip's own end, and rows, head and "Leave in …" count from
  their times (`SheetContext.span`).
- `JourneyPill(line:at:onBack:)`, the web's bar under way: `TripLine(plan)` makes its line from the `TripPlan` of `Live/`,
  `TripLine.time(of: tracking.place, on: plan, now: tracking.now)` says where on it the traveller is. `MapTopBar` shows it for `.tracking`
  and, like the trip's card, tells its lower edge in `app.topCard`: the map keeps clear of it, and the sheet stops below the card.
- Opened from a place, a board or an event the list has an arrow back to it, and the trip stays as it is; ✕ ends the trip.
- `app.planTripAgain()` after anything the trip's card changed: from a journey it goes back to the list, whose journeys are other ones now.
- `LineBadge(line)` and `LineColors.color(for:)` anywhere a line is named.
- `SheetRoute.station3D(uic)` is opened with the stop's **UIC number** ("8507000"); `StationModels.model(for:)` says which stops
  have a model (the web's `stations3d/index.js`).

## Refusals and fallbacks (as on the web)

- A **refused** plan is an answer: OUT_OF_RANGE says which days the timetable covers (`notCovered`) and is not asked again, any other
  code is "no connection". Only `.down` and `.off` are failures with "Try again".
- Past the timetable's edge a page comes back empty and without a token: the list then ends, with "No later journeys: the timetable ends
  on …" where that is why. A page that fails or is refused is said in `notice`, and can be asked for again.
- `transport.opendata.ch` answers for three things only: the coaches of a train (where the engine has none for this stop,
  whatever its reason), how full a train is (where the engine's list of features has no `occupancy`), and fares. Journeys and boards never fall back to it.

## Words

Models build their sentences with `String(localized:)`, days follow the app's language too. The engine writes the directions of a walk
in English, by a small grammar: `WalkWords` takes them apart and says them in the app's language (the web sends them to a translator); a
sentence it does not know stays English. Alerts are shown as the operators wrote them. Names that stand for a place in stored trips ("Your location", "Map centre", "Shared start") are kept in English and translated when shown
(`JourneyEnd.shown`). A platform, bay or pier is one word per kind and language: `QuayText.Kind`.

## Where it differs from the web app

- **Line colours** are the operators' own (the web's table, `journey-line-colors.json`) on badges and on the map. A line the table
  does not have is petrol, whatever its kind (the web: rose or navy). Walks are grey dots.
- **Native additions**: "Add to calendar" (the system's own page, no permission needed), a word on the row where a train will be
  very full (how full each ride is stands with the ride), platform chips on a stop's board.
- **The map** has no rides in tunnels drawn as such and no depth to a tilted walk: MapKit's overlays lie flat on the ground.
- **Links** open where the system hands them to the app (`onOpenURL`, a browsing activity). For links tapped elsewhere to do so, the
  team's Associated Domains entitlement and an `apple-app-site-association` file on the website are needed; neither is there yet.
- "Add to home screen" on a board is the web wrapper's; the widget is a feature of its own.
- Outside Switzerland walks are the engine's only. The web asks routing.openstreetmap.de where the engine finds no way and does not
  route abroad itself; today's engine does.
- "Replan" drops a via that is behind the traveller without asking "Have you been to …?", and asks only for the rest of a stay begun.
- The copy of the last journey is offered for the first trip after a launch: the app does not reopen its last trip by itself.
- Walks drawn by the 3D station models belong to [station3d.md](station3d.md); a journey's walks here are the engine's.
- GPS following and walk rerouting on the way are in [live.md](live.md).

## Data and scripts

`ios/scripts/build-journey-data.mjs` turns the web app's `line-color-data.ts`, `shelter.js` and `stations3d/index.js` into the JSON
under `Resources/Data/Journey/` (about 460 kB). Run it again when those change.

## Scenes

For `scripts/dev.sh shot` (a trip is `from>to`, nothing: Bern to Zürich HB): `journeys`, `journeys-full`, `-via`, `-arrive`, `-walk`,
`-start`, `-loading`, `-none`, `-busy`, `-time`, `-options`, `-pick:<text>`, `-pick-from`, `-saved`, `-notice`, `-offer` (an add-on's), `-link`, `-gone`, `-join`, `-back:<UIC>` (asked for on a stop's board); `journey-full`, `-open`
(everything unfolded), `-step`, `-half`, `-offer`, `-shared`, `-track` (a late one, if there is one), `-gone`; `board:<UIC>[/<platform>]`, `board-full`. With
`-- -santiago.scene-scroll 0.5` a screen starts half way down.

## Tests

`ios/scripts/test-logic.sh` runs the tests that carry `// LOGIC_TEST` (everything in `Model/`) on the Mac with SwiftPM: it compiles `Kante/`, `Core/AppPlace.swift` and every feature's `Model/` folder, no
simulator needed. `ios/scripts/dev.sh test` runs them too, with `CoachOrderTests` and `JourneyStoreTests`, which has the whole store with an engine that
answers from the test.
