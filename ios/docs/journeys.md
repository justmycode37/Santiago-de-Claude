# Journeys, journey detail and departures (native)

The SwiftUI port of the web app's journey planner (`src/engine-journey.ts`, `src/app/*`, [docs/journeys.md](../../docs/journeys.md),
[docs/less-outside.md](../../docs/less-outside.md), [docs/line-colours.md](../../docs/line-colours.md)). Everything comes from the
Kante engine's `Plan` and `Departures` calls (`Kante/KanteClient.swift`).

## Layout (`Santiago/Journey/`)

| File | What it is |
|---|---|
| `Model/` | Pure logic, no UI, `nonisolated`, tested on the Mac (see below) |
| `JourneyStore.swift` | `@Observable` state, reached as `app.journeys` and in the environment: the trip (`query`, `vias`), its journeys, the chosen one, links, joining, live times, sharing, the fare |
| `SavedJourneyStore.swift` | The journeys kept on the device (`app.journeys.saved`) |
| `JourneysScreen.swift` | The trip's journeys (`.kj` of the web): the head with the tabs for transport and on foot, "Earlier" with "Already on board?" beside it, the rows, "Later", the last connection, saved ones, joining, every state without journeys. A trip with a single journey opens it at once |
| `JourneyDetailScreen.swift` | One journey. The head (`JourneyHead`): its lines, from when to when, and what to do now with the platform and the bell; while a direction is looked at, the bar to go through them (`StepNav`). Then what ••• opens (`JourneyMore`: AR, joining, sharing, saving, the calendar, the fare), notices and the steps. At the foot (`JourneyFoot`) Start, the ticket and ••• |
| `Views/JourneyLiveLine.swift`, `Model/JourneyHeadline.swift` | What the head says in place of when to leave: "190 m to Platform 9 · RE 1 in 4 min", "Get off at Bern", "Missed S1?" with "Replan" |
| `Views/JourneyStepsView.swift`, `Views/TimelineRail.swift` | The steps, and the rail beside them that every row draws its own piece of |
| `Views/JourneyRow.swift` | A journey in the list: rows with hairlines, the chosen one on grey with its mark at the start. When to leave and when it arrives, its lines and how long it takes, where to board, and what is wrong |
| `Views/JourneyHeader.swift` | The head of both, pinned: back, the title, the cross |
| `Views/JourneyTimeSheet.swift` | "Leave now", depart at or arrive by, the day and the time (`#tSheet`) |
| `Views/JourneyPill.swift`, `Model/TripLine.swift` | The bar at the top while a trip is under way (see below) |
| `OperatorTexts.swift` | Disruption texts in the language of the app |
| `Views/ShareSheet.swift` | `.sharesJourney($share)`: the link is made, then the system's share sheet |
| `CoachOrder.swift`, `Views/CoachOrderView.swift` | The coaches at the platform and how full they will be |
| `JourneyStation.swift` | A walk of a journey as the 3D station view is asked for it |
| `JourneyLinks.swift` | `.journeyLinks()` (links, the app coming and going) and the bar of a `notice` (shown by `.notices()` in App/Shell/Notices.swift) |
| `DeparturesModel.swift` | A stop's board, or one platform's, asked again every 30 s while it is looked at (nothing opened over it, `isLookedAt`; `BoardTurn`; clocks: `Ticking` in App/Shell/WhileShown.swift) |
| `JourneyScenes.swift` | The scenes for pictures (DEBUG) |
| `../Map/Layers/JourneyMapLayer.swift` | The chosen journey on the map |

<<<<<<< HEAD
**On a page or over the map.** The same two screens, by `EnvironmentValues.page`. "Where to?" from Now and Explore opens the timetable: a large heading, the trip's
ends on a card, chips for when, via and options, and the connections below, from when to when first. While no destination is chosen there are the saved
places and the latest searches (`TimetableOffers`); picking one keeps the time that is set. A connection is a page too, and what needs the map goes there
with the trip: the round map button, a step that is tapped (`store.stepWanted`), Start. Going back from the timetable ends the trip, as ✕ and pulling the sheet down do
over the map (`JourneyLinks`, `PagePaths.isLeft`, `JourneyStore.close`); a trip that is being followed is not ended by either (`followedTrip`: known by its ends, as its journey may be missing from the list). One that came from
a page with the round map button goes back there when it is closed over the map (`AppModel.closeTrip`).

**One trip at a time.** Where a trip opens on a page it leaves the others (`PagePaths.keepOne`). A destination searched on another page than the trip's begins a new
one: from where the traveller is, leaving now, by no stop on the way (`TripHost.isElsewhere`).

||||||| parent of 3f1dd4d1c (Our work)
**On a page or over the map.** The same two screens, by `EnvironmentValues.page`. "Where to?" from Now and Explore opens the timetable: a large heading, the trip's
ends on a card, chips for when, via and options, and the connections below, from when to when first. While no destination is chosen there are the saved
places and the latest searches (`TimetableOffers`); picking one keeps the time that is set. A connection is a page too, and what needs the map goes there
with the trip: the round map button, a step that is tapped (`store.stepWanted`), Start. Going back from the timetable ends the trip, as ✕ and pulling the sheet down do
over the map (`JourneyLinks`, `PagePaths.isLeft`, `JourneyStore.close`); a trip that is being followed is not ended by either (`followedID`). One that came from
a page with the round map button goes back there when it is closed over the map (`AppModel.closeTrip`).

**One trip at a time.** Where a trip opens on a page it leaves the others (`PagePaths.keepOne`). A destination searched on another page than the trip's begins a new
one: from where the traveller is, leaving now, by no stop on the way (`TripHost.isElsewhere`).

=======
>>>>>>> 3f1dd4d1c (Our work)
**How old the list is.** Only the chosen journey is kept up to date live. Back on a list older than three minutes (from a journey, another page or another app) the
journeys are asked for again without a word; until then, without an answer, or where pages were added to it, it says "As of 14:05" (`asOf`).

**The recommended one.** Its row is the marked one, and the map shows it. Until another is chosen it is the recommended
one. For "arrive by" that stands below the earlier ones: a new list goes to it, once (`JourneyStore.bestToShow`).

**For VoiceOver.** Once a search the traveller asked for has ended, the list says so: "5 journeys found, the first at 12:04", or why there are none
(`JourneyStore.tellOutcome`); after "Earlier" and "Later" how many more there are. Nothing is said of what the app asks for by itself, unless they wait for it.

The model, by what it answers:

| Files in `Model/` | Question |
|---|---|
| `JourneyTrip`, `JourneyPlanning`, `OpenShared`, `OnboardPlanning`, `JoinTrip` | What the engine is asked, and which journeys are offered: vias, Less outside, pages, a link's rides, from on board, onto a friend's trains |
| `JourneyModel`, `JourneySteps`, `WalkParts`, `JourneyLive` | A journey as steps (`JourneyTimeline`), its live times, moved platforms, where the vias are and their stays, the news of a poll |
| `JourneySheet`, `JourneyList`, `JourneyNotes`, `QuayText`, `TrainSplit` | What the sheet and the list say: rows, ladders, other ways, notes, chains, days |
| `SharedJourney`, `SavedJourneys`, `JourneyShare`, `JourneyActions`, `FareQuote` | Links, saved journeys, the text of a share, the copy for no signal, SBB's ticket link, the standard fare |
| `DepartureBoard`, `DepartureList` | A stop's board by boarding point, its last minute, top-ups; which rows are listed |
| `WalkWords` | The engine's walking directions in the language of the app |
| `LastConnection` | The last sensible journey from A to B on the evening of a day |
| `JourneyFocus` | From a step to its place on the map, the calendar entry, crowding |
| `Outside`, `LineColors`, `JourneyTime` | Time in the cold, lines' colours, Swiss time |

## What other features use

- `app.journeys.plan()` after changing `app.from` / `app.to`, then `app.open(.journeys)`.
- `app.journeys.selected` / `journey(id:)` for the tracking screen (`SheetRoute.tracking(id)` carries the journey's id; ids
  that change when live times move still resolve, see `aliases` in the store).
- `app.journeys.timeline` / `timelines[id]`: the journey as steps with the times, platforms and walks as they are now. The store asks
  `GetTrip` every 30 s for the journey on show while the trip is what was opened last on the page on show, with neither the search nor a cover over it,
  and the app is active (`isOpen`; a trip that is followed goes on asking, and so does one with a reminder to leave, `keepAwaited`, [live.md](live.md)),
  at once where a journey's screen or the list is made anew, and routes a walk again
  (`PlanWalk`) when its platform or its time to change moves.
- `open(link:)` for any link of a shared journey (what is kept for a link has the pace and the limits its journey was found with, never the sender's accessibility settings:
  `SharedJourney.sent`), `open(saved:)` for a saved one, `joinTrip()` / `leaveJoin()`.
- `lastConnection(from:to:on:)`: the last one that still makes sense on the evening of a Swiss day ("2027-01-15", up to 04:00 of the next), with the traveller's settings: for the last way
  home ([live.md](live.md)) and the ski day. No journey is an answer, no engine is an error.
- `notice`: a sentence to show for a moment; call `noticeShown()` after it.
- With "Precise Location" off `app.isStartRough` is true while the trip starts at the traveller's place: the list says so
  (`RoughStartNote`) with a button for the exact position and one for another start, and is planned again once the exact place is known.
- `returned()` when the app comes to the front (asks for the live times, plans a "Leave now" list again once all of it has left),
  `keepCopy()` when it goes away. The store does the same itself when the network is back.
<<<<<<< HEAD
- **Up to three stops on the way** (`JourneyVia`, `store.vias`; changed as a list by `ViaRows.swift`, shown as one by `ViaStays`): `via` is the first and has those after it (`all`, `JourneyVia.chain`), so what
  keeps, saves, shares or follows a trip has them all; each has a stay, together 12 h at most. In a journey a via is named by its count from the last (`number`):
  the ones already visited go from the front. A change can have two of them. The engine's short link holds one only, so a trip with more is always
  shared with the long one (`fitsRecord`, five fields per via). On the trip's card each has a row; "+ Via" adds one while there are fewer than three; they
  are moved by dragging, from the menu of a long press or with VoiceOver's actions, and in "Options" as a list with the stays (drag, swipe).
  The way back turns their order round. One alone that is too close to an end is left out and the app says so; of several none is: the list
  says which rule it is (`JourneyPlanner.viaRefusal`), without "Try again". A plan with several may take 30 s.
- `replan(_:place:here:been:)` from under way: leaving now, without the vias that are behind (`been`, from the first). Like a refresh it leaves the journeys as
  they were where no answer comes, and says so in `notice`.
- On the way they are changed from the followed journey ([live.md](live.md)).
||||||| parent of 3f1dd4d1c (Our work)
- `replan(_:place:here:isViaDone:)` from under way: leaving now, without the via once it is behind. Like a refresh it leaves the journeys as
  they were where no answer comes, and says so in `notice`.
=======
- `vias`: up to three stops on the way (`JourneyVia.most`), in order and each with its own stay, 12 h for all together; `plan()` after changing
  them. `vias.put(place, isMore: true)` adds one, without `isMore` it takes the place of the only one. Swapping the ends turns them round. The
  engine leaves out a single via that is too close to an end (`viaLeftOut`), but refuses several: `failed` then says which rule they break. It gets
  30 s for several. What was kept, saved or shared with one via still opens (`decodeVias`).
- `replan(_:isFromHere:at:staysWithoutWay:)` for the trip that is followed ("Replan", another via). Like a refresh it leaves the journeys as
  they were where no answer comes, and says so in `notice`. Changing vias under way is `TrackingStore`'s ([live.md](live.md)).
>>>>>>> 3f1dd4d1c (Our work)
- `planOnboard(…)` and `showOnboard(_:)` for the journey from on board a vehicle.
- While `isReadingLink`, nothing is planned until the link's record is there or the traveller picks a destination.
- **A journey that cannot be made** says why in the place of "Leave in 5 min", in red and with "Replan": "S3 is cancelled", "S1 no longer stops at Thun", "Not enough time to change at Olten · IC 5 leaves 12:04"
  (`TripFollower.headline`, as `liveParts` in src/app/live-line.ts). Its row has the time in place of "Leave in 5 min" beside the red reason, no card of Now
  counts down to it (`NowOption`), and no reminder to leave is offered. A tight change that can be made changes none of this,
  nor does a journey from on board: following it offers "Replan". A change is lost only by what is heard of one of its two trains, never by the timetable alone: the engine offered it. Head, row and step then say "Tight connection" (`JourneyRide.isPlannedChange`).
- Such a journey has "Next at 04:08" in Start's place, unless it is followed or its first ride has left (`needsAnother`; Start then leads to the trip and its "Replan"): of the list what leaves after now and whose rides and changes all work, the first after this one, else the last before it
  ("Next at 05:12 tomorrow" on another day; what is too late for "arrive by" comes last; `JourneyListModel.next`, nothing is asked for to draw it). Where the list has none it is "Other
  journeys": back to the list, which asks for later ones, and for "arrive by" for earlier ones first (`findOthers`). A cancellation stays until a newer answer says otherwise,
<<<<<<< HEAD
  without a signal too (`JourneyRide.trouble`); on purpose not as on the web, which drops it after 100 s. The line of a ride that does not run
  is grey (`Rail.ink`), and in a pale row of the list the word "Cancelled" keeps its full red.
- **The way home from there**: a journey that arrives in the evening has a line below its last stop, "Last way home from there · Leave by 00:06", or above the steps that it arrives after it. Asked while its page is on show (`LastWayStore.watchThere`, [now.md](now.md)).
||||||| parent of 3f1dd4d1c (Our work)
  without a signal too (`JourneyRide.trouble`); on purpose not as on the web, which drops it after 100 s. The line of a ride that does not run
  is grey (`Rail.ink`), and in a pale row of the list the word "Cancelled" keeps its full red.
=======
  without a signal too (`JourneyRide.trouble`); on purpose not as on the web, which drops it after 100 s.
>>>>>>> 3f1dd4d1c (Our work)
- **Start** opens `.tracking(id)`. The **leave reminder** (`Live/LeaveBell`, [live.md](live.md)) stands at the end of the first-action row. "Options" on the
<<<<<<< HEAD
  trip's card has the stops on the way with their stays, Less outside and the way to the walking settings.
||||||| parent of 3f1dd4d1c (Our work)
  trip's card has the stay at the via, Less outside and the way to the walking settings.
=======
  trip's card has the stay at each via, Less outside and the way to the walking settings.
>>>>>>> 3f1dd4d1c (Our work)
- Add-ons' parts of a trip ([outdoors.md](outdoors.md)): `TripAddons` in the environment. The list shows their `offers` above the
  journeys (`Views/TripOffers`), the timeline their `part` with the trip's own end, and rows, head and "Leave in …" count from
  their times (`SheetContext.span`).
- `JourneyPill`, the web's bar under way: `TripLine(timeline)` makes its line, `line.time(at: tracking.share)` says where on it the
  traveller is (`Live/TripPill`).
- Opened from a place, a board or an event the list has an arrow back to it, and the trip stays as it is; ✕ ends the trip.
- `app.planTripAgain()` after anything the trip's card changed: from a journey it goes back to the list, whose journeys are other ones now.
- `LineBadge(line)` and `LineColors.color(for:)` anywhere a line is named.
- `SheetRoute.station3D(uic)` is opened with the stop's **UIC number** ("8507000"); `StationModels.model(for:)` says which stops
  have a model (the web's `stations3d/index.js`).

## Walks through the 3D stations

As on the web (`refineJourney` in `src/app/routing.ts`), a walk or a change that starts or ends inside a station with a 3D model goes the model's own way: its floors,
stairs, escalators and lifts, from coach to coach, with its line on the map. `Model/StationWay` asks for it (`StationAsk`) and puts the streets the engine
knows to its doors; `JourneyStore.walkThroughStations` does so in the background, the chosen journey first, and the list never waits for it. Until then, and wherever
the model has no way, the engine's walk stands. A followed trip has it as well, also where it comes after the start ([live.md](live.md)).

Such a walk begins and ends where the trains stand (`Station3DPoint.isSpot`: the platform's own point of the timetable, which is the middle of its sectors where those are known), so it
leads along the platform to the stairs or the head of the station and along the next one. Asked for the platforms as a whole, the model gives the way between their nearest ends: in Lucerne
30 m at the head building, with both trains' lines ending 200 m away, and a minute where it takes two. Where the timetable has only the station's own position for a platform (`QuayPrecision.edgeAtStation`), that is no place on it: there it stays the platform as a whole. The metres and minutes of the row are those of the way that is drawn. The 3D view, AR
and the directions have the same two ends; once the coaches are known, the 3D view leads from door to door instead. Which coach is best is still asked for the platform as a whole, and the
nearest door is looked for where the walk comes to the platform (`Station3DRequest.platformEnd`), not where the train's middle is.
On the map `JourneyMapParts` adds the last steps between the platform's edge and the train on its track, up to 9 m; what is further apart stays apart, as a line there would cross other tracks.
A walk that got its way only after the start, or leads to another platform by now, has both of them too; one from where the traveller was has only the one onto the train.
As soon as the traveller's position is known, the walk that is followed starts there ([live.md](live.md)).

The live times never wait for a walk: where a platform has moved, its way is worked out beside them (`rerouteBeside`), one round after the other. `reroute` waits four seconds for the model,
which may have to be fetched first. Then the engine's walk stands in, on the map too, until the model's way comes. A way that is being worked out is
shared: the list, the live times and the start of the trip wait for the same answer (`ways`).

## Swapping, lengths of time

Swapping works with one end empty: the destination becomes the start, and where to is asked. The way back is remembered like any trip.
Lengths of time are `SwissTime.minutes`, `shortDuration` and `exactDuration`: in the language of the app, not the phone's ("1 Std. 05 min", "1 س 05 د").
Beside its two times a length is the difference of the minutes they show (`shortDuration(from:to:)`), so that it always adds up.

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
sentence it does not know stays English. Alerts come in the language their operator wrote them in: `OperatorTexts` has the
iPhone translate them (Apple's Translation, on the device: no text is sent anywhere), at once where it has both languages, else after a tap on "Translate"; the original
is a tap away. Names that stand for a place in stored trips ("Your location", "Map centre", "Shared start") are kept in English and translated when shown
(`JourneyEnd.shown`). A platform, bay or pier is one word per kind and language: `QuayText.Kind`.

## Where it differs from the web app

- **Native additions**: "Add to calendar" (the system's own page, no permission needed), the system's pickers for the day and the time, "Next at" in Start's place, platform chips on a stop's board. The head of a
  journey stays at the top while its steps scroll.
- **The map** has no rides in tunnels drawn as such and no depth to a tilted walk: the journey's lines lie flat on the ground.
- **Links** open where the system hands them to the app (`onOpenURL`, a browsing activity). For links tapped elsewhere to do so, the
  team's Associated Domains entitlement and an `apple-app-site-association` file on the website are needed; neither is there yet.
- "Add to home screen" on a board is the web wrapper's; the widget is a feature of its own.
- Outside Switzerland walks are the engine's only. The web asks routing.openstreetmap.de where the engine finds no way and does not
  route abroad itself; today's engine does.
- "Replan" asks only for the rest of a stay begun.
<<<<<<< HEAD
||||||| parent of 3f1dd4d1c (Our work)
- "Replan" drops a via that is behind the traveller without asking "Have you been to …?", and asks only for the rest of a stay begun.
=======
- Several vias are shown and taken off on the trip's card. `app.vias`, `app.change(vias:)` and `app.put(via:isMore:)` are those of the trip on show, under way too: it then goes on by them at once
  (`TrackingStore.changeVias`). A share of several is always the long link: the engine's record has room for one.
>>>>>>> 3f1dd4d1c (Our work)
- The copy of the last journey is offered for the first trip after a launch: the app does not reopen its last trip by itself.
- Without a location the timetable asks "Where are you starting from?"; the web plans from the middle of the map.
- GPS following and walk rerouting on the way are in [live.md](live.md).

## Data and scripts

`ios/scripts/build-journey-data.mjs` turns the web app's `line-color-data.ts`, `shelter.js` and `stations3d/index.js` into the JSON
under `Resources/Data/Journey/` (about 460 kB). Run it again when those change.

## Scenes

For `scripts/dev.sh shot` (a trip is `from>to`, nothing: Bern to Zürich HB): `journeys`, `journeys-full`, `-via`, `-arrive`, `-walk`,
<<<<<<< HEAD
`-start`, `-loading`, `-none`, `-busy`, `-time`, `-options`, `-pick:<text>`, `-pick-from`, `-saved`, `-notice`, `-offer` (an add-on's), `-link`, `-gone`, `-join`, `-vias` (three stops on the way), `-back:<UIC>` (asked for on a stop's board); `journey-full`, `-open`
(everything unfolded), `-step`, `-half`, `-offer`, `-shared`, `-track` (a late one, if there is one), `-gone`; `board:<UIC>[/<platform>]`, `board-full`. With
||||||| parent of 3f1dd4d1c (Our work)
`-start`, `-loading`, `-none`, `-busy`, `-time`, `-options`, `-pick:<text>`, `-pick-from`, `-saved`, `-notice`, `-offer` (an add-on's), `-link`, `-gone`, `-join`, `-back:<UIC>` (asked for on a stop's board); `journey-full`, `-open`
(everything unfolded), `-step`, `-half`, `-offer`, `-shared`, `-track` (a late one, if there is one), `-gone`; `board:<UIC>[/<platform>]`, `board-full`. With
=======
`-loading`, `-none`, `-busy`, `-time`, `-pick:<text>`, `-pick-from`, `-notice`, `-offer` (an add-on's), `-link`, `-gone`, `-join`, `-back:<UIC>` (asked for on a stop's board); `journeys-disrupted[:off|:notice]`; `journey-full`, `-more`, `-direction`, `-open`
(everything unfolded), `-step`, `-half`, `-offer`, `-shared`, `-track` (a late one, if there is one), `-gone`; `board:<UIC>[/<platform>]`. With
>>>>>>> 3f1dd4d1c (Our work)
`-- -santiago.scene-scroll 0.5` a screen starts half way down.

## Tests

`ios/scripts/test-logic.sh` runs the tests that carry `// LOGIC_TEST` (everything in `Model/`) on the Mac with SwiftPM: it compiles `Kante/`, `Core/AppPlace.swift` and every feature's `Model/` folder, no
simulator needed. `ios/scripts/dev.sh test` runs them too, with `CoachOrderTests` and `JourneyStoreTests`, which has the whole store with an engine that
answers from the test.
