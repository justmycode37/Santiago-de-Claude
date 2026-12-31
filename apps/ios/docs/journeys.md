# Journeys, journey detail and departures (native)

The SwiftUI port of the web app's journey planner (`apps/web/src/engine-journey.ts`, `apps/web/src/app/*`, [docs/journeys.md](../../../docs/journeys.md),
[docs/less-outside.md](../../../docs/less-outside.md), [docs/line-colours.md](../../../docs/line-colours.md)). Everything comes from the
Kante engine's `Plan` and `Departures` calls (`Kante/KanteClient.swift`).

## Layout (`Santiago/Journey/`)

| File | What it is |
|---|---|
| `Model/` | Pure logic, no UI, `nonisolated`, tested on the Mac (see below) |
| `JourneyStore.swift` | `@Observable` state, reached as `app.journeys` and in the environment: the trip (`query`, `via`), its journeys, the chosen one, links, joining, live times, sharing, the fare |
| `SavedJourneyStore.swift` | The journeys kept on the device (`app.journeys.saved`) |
| `Views/TripEditor.swift` | The trip on the card at the top of the screen (`TripCard` in `Map/MapTopBar.swift`): from, via, to, time, options. `TripSheets` presents what it opens (`app.tripSheet`) |
| `TimetablePage.swift` | What the timetable's page has of its own (see below): `PageBar`, `PageTitle`, `TimetableStart` |
| `JourneysScreen.swift` | The trip's journeys, over the map and on the page (`isPage`), saved ones, joining, every state without journeys |
| `JourneyDetailScreen.swift` | One journey: head, notices, the timeline (`Views/JourneyStepsView` on `Views/TimelineRail`), and at the bottom (`JourneyActions`) Start, round buttons for the ticket, sharing and saving, and ••• with the rest: join, calendar, AR, fare. Beside a longer name than Start ("Next at 12:34", "Join this trip") and on a screen 320 points wide sharing and saving are in ••• too; from the largest ordinary text size on the filled button has a line of its own |
| `Views/JourneyRow.swift` | A journey in the list, one tile for the page and the sheet, on the ground and with the corners of Now's (`journeyTile()`; what is wrong is said in it, the tile stays neutral): when to leave in the accent (red: cancelled) and how long it takes, from when to when, the legs and the platform, and in grey what else is worth knowing; where nothing is said of when to leave (an hour or more ahead) the duration stands beside the times. The legs stay on one line while they fit, first closer together, then without the minutes of the two shortest walks (`ChainFit`); then they take a second line |
| `Views/JourneyHeader.swift` | The head of both: the name, the round ‹, the round ✕; `ownHeader()` takes the navigation bar away and keeps the swipe back |
| `Views/JourneyPill.swift`, `Model/TripLine.swift` | The bar at the top while a trip is under way (see below) |
| `Views/FareMenu.swift` | What the trip costs, over the buttons of a journey (`FarePrice`, as soon as it is certain, asked for again once the network is back; with trip history on and no live fare, in grey the price of the last trip on this way), its details, and the sheet to keep what was paid (`fareSheet`) |
| `OperatorTexts.swift` | Disruption texts in the language of the app |
| `Views/ShareSheet.swift` | `.sharesJourney($share)`: the system's share sheet with the text and the link |
| `CoachOrder.swift`, `Views/CoachOrderView.swift` | The coaches at the platform and how full they will be |
| `JourneyStation.swift` | A walk of a journey as the 3D station view is asked for it |
| `JourneyLinks.swift` | `.journeyLinks()` (links, the app coming and going) and the bar of a `notice` (shown by `.notices()` in App/Shell/Notices.swift) |
| `Views/PlacePicker.swift` | One end of the trip, with a `SearchStore.makeSession` of its own, or by a tap on the map (`SearchStore.pickOnMap(.trip(…))`) |
| `DeparturesScreen.swift` | A stop's board, or one platform's, asked again every 30 s while it is looked at (nothing opened over it, `isLookedAt`; `BoardTurn`; clocks: `Ticking` in App/Shell/WhileShown.swift) |
| `JourneyScenes.swift` | The scenes for pictures (DEBUG) |
| `../Map/Layers/JourneyMapLayer.swift` | The chosen journey on the map |

**On a page or over the map.** The same two screens, by `EnvironmentValues.page`. "Where to?" from Now and Explore opens the timetable: a large heading, the trip's
ends on a card, chips for when, via and options, and the connections below, from when to when first. While no destination is chosen there are the saved
places and the latest searches (`TimetableOffers`); picking one keeps the time that is set. A connection is a page too, and what needs the map goes there
with the trip: the round map button, a step that is tapped (`store.stepWanted`), Start. Going back from the timetable ends the trip, as ✕ and pulling the sheet down do
over the map (`JourneyLinks`, `PagePaths.isLeft`, `JourneyStore.close`); a trip that is being followed is not ended by either (`followedTrip`: known by its ends, as its journey may be missing from the list). One that came from
a page with the round map button goes back there when it is closed over the map (`AppModel.closeTrip`).

**One trip at a time.** Where a trip opens on a page it leaves the others (`PagePaths.keepOne`). A destination searched on another page than the trip's begins a new
one: from where the traveller is, leaving now, by no stop on the way (`TripHost.isElsewhere`). Not so one from a list of places that was opened over the
trip: that is another destination of the same trip, with its start, its stops on the way and its time (`SearchStore.tripUnder`), until the list is closed.

**How old the list is.** Only the chosen journey is kept up to date live. Back on a list older than three minutes (from a journey, another page or another app) the
journeys are asked for again without a word; until then, without an answer, or where pages were added to it, it says "As of 14:05" (`asOf`).

**More of them.** "Earlier" stands above the list. At its end is one small grey "More" in the middle, without an arrow (VoiceOver: "Later journeys"); a small wheel
takes its place while they come.

**The recommended one.** Over the map the row of the journey that is drawn there has the map's small symbol beside how long it takes (`isOnMap`; VoiceOver: "Shown on the
map", selected); on the page, with no map beside it, no tile is marked. Until another is chosen it is the recommended one. For "arrive by" that stands below the earlier ones: a new list goes to it, once (`JourneyStore.bestToShow`).

**For VoiceOver.** Once a search the traveller asked for has ended, the list says so: "5 journeys found, the first at 12:04", or why there are none
(`JourneyStore.tellOutcome`); after "Earlier" and "More" how many more there are. Nothing is said of what the app asks for by itself, unless they wait for it.

The model, by what it answers:

| Files in `Model/` | Question |
|---|---|
| `JourneyTrip`, `JourneyPlanning`, `OnboardPlanning`, `JoinTrip` | What the engine is asked, and how its choice is shown: vias, Less outside, pages, a link's rides, from on board, onto a friend's trains |
| `JourneyModel`, `JourneySteps`, `WalkParts`, `JourneyLive` | A journey as steps (`JourneyTimeline`), its live times, moved platforms, the via's stay, the news of a poll |
| `JourneySaid` | What the engine says of a journey (cancelled, left out, late, another platform, tight or missed, when to leave), and the question that brings an open one up to date ([the rules](../../../docs/journeys.md)) |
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
  `CachedRefresh` every 30 s for the journey on show while the trip is what was opened last on the page on show, with neither the search nor a cover over it,
  and the app is active (`isOpen`; a trip that is followed goes on asking, and so does one with a reminder to leave, `keepAwaited`, [live.md](live.md)),
  at once where a journey's screen or the list is made anew, and routes a walk again
  (`CachedWalk`) when its platform or its time to change moves.
- `open(link:)` for any link of a [shared journey](../../../docs/shared-trips.md): the rules read it (`LinkTrip`), `Reverse` names its places, and one plan with the names of its rides
  (`Kante_V1_RideLeg.key`, `Journey.ridesKey`) shows it again, whatever the time. `open(saved:)` for a saved one and `reopen` for one that was followed do the same. What has changed (`choice.changes`) is said.
  `share(_:)` needs no network. `joinTrip()` / `leaveJoin()`.
- `notice`: a sentence to show for a moment; call `noticeShown()` after it.
- With "Precise Location" off `app.isStartRough` is true while the trip starts at the traveller's place: the list says so
  (`RoughStartNote`) with a button for the exact position and one for another start, and is planned again once the exact place is known.
- `returned()` when the app comes to the front (asks for the live times, plans a "Leave now" list again once all of it has left),
  `keepCopy()` when it goes away. The store does the same itself when the network is back.
- **"Last connection"** in the time sheet looks for the last sensible one on the evening of the day on the wheels (`lastDeparture(on:)`, `LastConnection`; until 04:00) and plans from when it leaves. It is not offered with a stop on the way.
- **Up to three stops on the way** (`JourneyVia`, `store.vias`; changed as a list by `ViaRows.swift`, shown as one by `ViaStays`): `via` is the first and has those after it (`all`, `JourneyVia.chain`), so what
  keeps, saves, shares or follows a trip has them all; each has a stay, together 12 h at most. In a journey a via is named by its count from the last (`number`):
  the ones already visited go from the front. A change can have two of them. On the trip's card each has a row; "+ Via" adds one while there are fewer than three; they
  are moved by dragging, from the menu of a long press or with VoiceOver's actions, and in "Options" as a list with the stays (drag, swipe).
  The way back turns their order round. One alone that is too close to an end is left out and the app says so; of several none is: the list
  says which rule it is (`JourneyPlanner.viaRefusal`), without "Try again". A plan with several may take 30 s.
- **A pin of the trip can be moved on the map** (`SearchStore.movePin`; [map.md](map.md), "A pin in the hand"): a stop on the way keeps its stay. Both ends at one spot, or one outside Switzerland, are
  refused and the pin goes back.
- **A via is told once** (`Model/ViaHost.swift`): where the traveller gets on or off there anyway, that stop's own row says "Via", or "Via · Stay 30 min", under its name, and there is no second row
  and no pin beside the stop's mark on the map. It is the via's stop by its number, else by its name: "Zürich HB" and the trams at "Zürich, Bahnhofquai/HB" are one station
  (`isSameStation`: under 300 m apart, and the same name but for the words for "station"). A start or a destination that is the via says it on its row too. Reached on foot it has a row of its own;
  ridden through, the ride says so under its stops ("Via Olten 10:02"), or the stop does while they are open. A saved journey's title names a station once (`withoutRepeats`).
- **A pin's name comes later** (`JourneyStore.name`): its spot is set at once, after two seconds at the latest, and planned. The name goes to the page, a plan still under way and the followed
  trip, and is no other trip: nothing is planned again. A journey planned before goes on calling its *destination* "Dropped pin": its reminder is known by that.
- `replan(_:place:here:been:)` from under way: leaving now, without the vias that are behind (`been`, from the first). Like a refresh it leaves the journeys as
  they were where no answer comes, and says so in `notice`.
- On the way they are changed from the followed journey ([live.md](live.md)).
- `planOnboard(…)` and `showOnboard(_:)` for the journey from on board a vehicle. ("Already on board?" ends as another journey is opened or followed (`OnboardStore.end`), and is not asked while one is.)
- While `isReadingLink`, nothing is planned until the places of the link have their names or the traveller picks a destination.
- **What to do first** on a journey's head (`Views/FirstActionRow.swift`): "Leave in 48 min" stays on one line, the platform under it, "Remind me" at the right; without that button the platform stands at the other end. As the letters grow the button goes under both.
- **A journey that cannot be made** says why in the place of "Leave in 5 min", in red: "Cancelled", "S1 no longer stops at Thun", "Not enough time to change at Olten · IC 5 leaves 12:04"
  (`firstAction`, `JourneyTimeline.lostChange`; the web says it in its head too, apps/web/src/app/live-line.ts). Its row has the time in place of "Leave in 5 min" beside the red reason, no card of Now
  counts down to it (`NowOption`), and no reminder to leave is offered. "Start journey" stays in •••, except where a ride is cancelled. A tight change that can be made changes none of this,
  nor does a journey from on board: following it offers "Replan". Whether a change is tight or missed is the engine's word (`JourneyTimeline.spare(at:)`): where only our own walk is too long, by some seconds,
  head, row and step say "Tight connection" ([What a journey says](../../../docs/journeys.md)). Only a walk from where the traveller is now (also late on the way to a via) is the app's own reckoning.
- **On the first train by its times**, the head of a journey that is not followed says where it is: "IC 8 Next stop: Olten · 12:40", "IC 8 Get off at Olten · 2 stops · 12:40", as the web's does (`onWay`).
- Such a journey has "Next at 04:08" in Start's place, unless it is followed or its first ride has left (`needsAnother`; Start then leads to the trip and its "Replan"): of the list what leaves after now and whose rides and changes all work, the first after this one, else the last before it
  ("Next at 05:12 tomorrow" on another day; what is too late for "arrive by" comes last; `JourneyListModel.next`, nothing is asked for to draw it). Where the list has none it is "Other
  journeys": back to the list, which asks for later ones, and for "arrive by" for earlier ones first (`findOthers`). A cancellation stays until a newer answer says otherwise,
  without a signal too, and also one it was planned with (`JourneyRide.cancelled`), as on the web. The line of a ride that does not run
  is grey (`Rail.ink`), and in a pale row of the list the word "Cancelled" keeps its full red.
- **The strip** (`RailLines`) is drawn in full first, with its ring, and then made weaker as one (`RailFade`): a step the map does not look at, or that is behind the
  traveller, has half of it (its words, chips and buttons stay in full: at half their colours cannot be read), and over the edge it goes softly from one to the other within 36 pt of the weaker step. Weak rows end at their edge, full ones reach a point
  into the next: two weak ones over each other would be a bright line, two full ones side by side a gap. Under a ring (`RailRing`) the strip is cut out; aside, a ring is
  only a line of the ride's colour. No blur and no layer of its own: nothing is drawn again while the list scrolls. Scenes `journey-strip:<step>[,open]`,
  `journey-strip-offer:<step>[,ride]` (an add-on's way before it).
- **The way home from there**: a journey that arrives in the evening has a line below its last stop, "Last way home from there · Leave by 00:06", or above the steps that it arrives after it. Asked while its page is on show (`LastWayStore.watchThere`, [now.md](now.md)).
- **Start** opens `.tracking(id)`. The **leave reminder** (`Live/LeaveBell`, [live.md](live.md)) stands at the end of the first-action row. "Options" on the
  trip's card has the stops on the way with their stays, Less outside and the way to the walking settings.
- Add-ons' parts of a trip ([outdoors.md](outdoors.md)): `TripAddons` in the environment. The list shows their `offers` above the
  journeys (`Views/TripOffers`), the timeline their `part` with the trip's own end, and rows, head and "Leave in …" count from
  their times (`SheetContext.span`).
- `JourneyPill`, the web's bar under way: `TripLine(timeline)` makes its line, `line.time(at: tracking.share)` says where on it the
  traveller is. `MapTopBar` shows it (`Live/TripPill`) over the guide; elsewhere the strip has the trip. Like the
  trip's card it tells its lower edge in `app.topCard`: the map keeps clear of it, and the sheet stops below it.
- Opened from a place, a board or an event the list has an arrow back to it, and the trip stays as it is; ✕ ends the trip.
- `app.planTripAgain()` after anything the trip's card changed: from a journey it goes back to the list, whose journeys are other ones now.
- `LineBadge(line)` and `LineColors.color(for:)` anywhere a line is named.
- `SheetRoute.station3D(uic)` is opened with the stop's **UIC number** ("8507000"); `StationModels.model(for:)` says which stops
  have a model (the web's `data/stations3d/index.js`).

## Walks through the 3D stations

As on the web (`refineJourney` in `apps/web/src/app/routing.ts`), a walk or a change that starts or ends inside a station with a 3D model goes the model's own way: its floors,
stairs, escalators and lifts, from coach to coach, with its line on the map. `Model/StationWay` asks for it (`StationAsk`) and puts the streets the engine
knows to its doors; `JourneyStore.walkThroughStations` does so in the background, the chosen journey first, and the list never waits for it. Until then, and wherever
the model has no way, the engine's walk stands. A followed trip has it as well, also where it comes after the start ([live.md](live.md)).

Such a walk begins and ends where the trains stand (`Station3DPoint.isSpot`: the platform's own point of the timetable, which is the middle of its sectors where those are known), so it
leads along the platform to the stairs or the head of the station and along the next one. Asked for the platforms as a whole, the model gives the way between their nearest ends: in Lucerne
30 m at the head building, with both trains' lines ending 200 m away, and a minute where it takes two. Where the timetable has only the station's own position for a platform (`QuayPrecision.edgeAtStation`), that is no place on it: there it stays the platform as a whole. The metres and minutes of the row are those of the way that is drawn. The 3D view, AR
and the directions have the same two ends; once the coaches are known, the 3D view leads from door to door instead. Which coach is best is still asked for the platform as a whole, and the
nearest door is looked for where the walk comes to the platform (the shared rule does that, [`ways/ride.rs`](../../../engine/rust/crates/rules/src/ways/ride.rs)), not where the train's middle is.
On the map the engine adds the last steps between the platform's edge and the train on its track, up to 9 m; what is further apart stays apart, as a line there would cross other tracks.
A walk that got its way only after the start, or leads to another platform by now, has both of them too; one from where the traveller was has only the one onto the train.
As soon as the traveller's position is known, the walk that is followed starts there ([live.md](live.md)).

The walk to the first ride enters the model from the very position the journey was planned from, as on the web (`JourneyStations.ends(ofWalk:)`), or from the beginning of its
line where the start was chosen. The two are centimetres apart, but the engine is told only a point, not its floor: in the middle of Bern's tracks 17 cm decided whether its part of the way ended
on the platform or in the underpass below, without the stairs between them.

The live times never wait for a walk: where a platform has moved, its way is worked out beside them (`rerouteBeside`), one round after the other. `reroute` waits four seconds for the model,
which may have to be fetched first. Then the engine's walk stands in, on the map too, until the model's way comes. A way that is being worked out is
shared: the list, the live times and the start of the trip wait for the same answer (`ways`).

## Swapping, lengths of time

Swapping works with one end empty: the destination becomes the start, and where to is asked. The way back is remembered like any trip.
Lengths of time are `SwissTime.minutes`, `shortDuration` and `exactDuration`: in the language of the app, not the phone's ("1 Std. 05 min", "1 س 05 د").
Beside its two times a length is the difference of the minutes they show (`shortDuration(from:to:)`), so that it always adds up.

## Missing data and refused requests

- A **refused** plan is an answer: OUT_OF_RANGE says which days the timetable covers (`notCovered`) and is not asked again, any other
  code is "no connection". Only `.down` and `.off` are failures with "Try again".
- Past the timetable's edge a page comes back empty and without a token: the list then ends, with "No later journeys: the timetable ends
  on …" where that is why. A page that fails or is refused is said in `notice`, and can be asked for again.
- For a journey in the current public plan, `GetFormation` receives an operator, train number and date.
  The journey strip and 3D station view share the answer. If the service has no coaches for this stop,
  the app can still show timetable sectors and the local occupancy forecast. Missing forecasts stay unknown.
- `transport.opendata.ch` provides ticket quotes for public plans. Personal trips do not request fares or coach orders.

## Words

Models build their sentences with `String(localized:)`, days follow the app's language too. The engine writes the directions of a walk
in English, by a small grammar: `WalkWords` takes them apart and says them in the app's language (the web sends them to a translator); a
sentence it does not know stays English. Alerts come in the language their operator wrote them in: `OperatorTexts` has the
iPhone translate them (Apple's Translation, on the device: no text is sent anywhere), at once where it has both languages, else after a tap on "Translate"; the original
is a tap away. Names that stand for a place in stored trips ("Your location", "Map centre", "Shared start") are kept in English and translated when shown
(`JourneyEnd.shown`). A platform, bay or pier is one word per kind and language: `QuayText.Kind`.

## Where it differs from the web app

- **Line colours** are the operators' own (the shared Rust palette, `kante-line`) on badges and on the map. A line the table
  does not have is petrol, whatever its kind (the web: rose or navy). Walks are grey dots.
- **Native additions**: "Add to calendar" (the system's own page, no permission needed), a word on the row where a train will be
  very full (how full each ride is stands with the ride), platform chips on a stop's board.
- **The map** has no rides in tunnels drawn as such and no depth to a tilted walk: the journey's lines lie flat on the ground.
- **Links** open where the system hands them to the app (`onOpenURL`, a browsing activity). For links tapped elsewhere to do so, the
  team's Associated Domains entitlement and an `apple-app-site-association` file on the website are needed; neither is there yet.
- "Add to home screen" on a board is the web wrapper's; the widget is a feature of its own.
- "Replan" asks only for the rest of a stay begun.
- The copy of the last journey is offered for the first trip after a launch: the app does not reopen its last trip by itself.
- Without a location the timetable asks "Where are you starting from?"; the web plans from the middle of the map. The timetable is a page of its own here, and
  the map behind it is not what the traveller is looking at.
- GPS following and walk rerouting on the way are in [live.md](live.md).

## Data and scripts

Run `apps/ios/scripts/build-journey-data.mjs` after changing `data/stations3d/index.js`.
The Rust library embeds the [line colours](../../../docs/line-colours.md) for all clients.

## Scenes

For `scripts/dev.sh shot` (a trip is `from>to`, or `from>via+30>to` with 30 minutes at a via; nothing: Bern to Zürich HB): `journeys`, `journeys-full`, `-via`, `-arrive`, `-walk`,
`-start`, `-loading`, `-none`, `-busy`, `-time`, `-options`, `-pick:<text>`, `-pick-from`, `-saved`, `-notice`, `-offer` (an add-on's), `-link`, `-gone`, `-join`, `-vias` (three stops on the way), `-back:<UIC>` (asked for on a stop's board); `journey-full`, `-open`
(everything unfolded), `-step`, `-half`, `-offer`, `-shared`, `-track` (a late one, if there is one), `-gone`; `board:<UIC>[/<platform>]`, `board-full`. With
`-- -santiago.scene-scroll 0.5` a screen starts half way down.

## Tests

`apps/ios/scripts/test-logic.sh` runs the tests that carry `// LOGIC_TEST` (everything in `Model/`) on the Mac with SwiftPM: it compiles `Kante/`, `Core/AppPlace.swift` and every feature's `Model/` folder, no
simulator needed. `apps/ios/scripts/dev.sh test` runs them too, with `CoachOrderTests` and `JourneyStoreTests`, which has the whole store with an engine that
answers from the test.
