# Ski areas, mountain biking, hiking

Port of `src/extensions/sport-core.ts`, `sport-area.ts`, `ski/`, `mtb/` and `hiking/` (docs/ski.md, mtb.md, hiking.md) as three
add-ons (`Addon.ski`, `.mtb`, `.hiking`). Folder: `Santiago/Outdoors`, with `Model/` for what skis and bikes share, and `Ski`,
`Bike` and `Hiking`. `Map/` has the layers, `Screens/` the cards.

## Wiring

`.outdoorStores(app)` (one line in `SantiagoApp`, inside `.addonStores`) puts three things into the environment:

- `Outdoors`: `ski` and `bike` (a `SportStore` each) and `hikes` (`HikeStore`).
- `TripAddons`: what add-ons add to a planned trip (below).
- `PlaceAddons`: what they put on a place's card ([search.md](search.md)).

It hands them every location fix, the map's region, which add-ons are on, the journeys planned, and GPX files opened from other apps.

## Where it shows

| Place | What | Hook |
|---|---|---|
| Map | areas, runs, lifts, places, the way; the hiking network, a hike | `Outdoors.addLayers(_:)` (MapPage) |
| Map's layers, side menu | the piste map of where you are | `Outdoors.mapHere` (`MapLayersSheet`, `SideMenu`) |
| Sheet | the cards below | `SheetRoute.outdoor(OutdoorRoute)` |
| Search | the category "Hikes" while Hiking is on | `SearchStore.offersHikes` |
| A place's card | "Ski route", "Ski here", "Ski from here" and those for bikes | `PlaceAddons` (Search), filled by `SportPlaceActions` |
| Journeys | "Ski down to Furi", the way as a journey's first or last step | `TripAddons`, drawn by the journey screens |
| Over everything | a welcome in an area, a start picked, a GPX file that failed, the piste map | `.outdoorNotices()` (RootView) |
| Settings, Add-ons | the switches, and the speeds measured | `OutdoorSettings(sport:)` |

Each hook shows nothing while its add-on is off.

## The look

As [design.md](design.md) has it: large headings, space in place of lines and boxes, rows of words with no icon where the words say it.
A card's head and its one filled button ("Ski here", "Directions") stay; what scrolls between them blurs out at the edges (`OutdoorCard`,
`cardHead`). Colour is information only: the difficulty of runs and trails, the green field of a signed route's number, closed lifts.
The accent is for what is chosen or can be tapped, for an open lift, and for a hike's trail and heights. Signs on the map are plain
symbols on a card's ground, as places are; the open one is in the accent.

## The map

- `SportMapLayer`: a sign for each area from far out (the larger first, none on top of another:
  `SportAreas.signs`), from zoom 10 (the open area from 8) its runs by difficulty, one shape a colour
  (`SportMapParts`), the lifts in grey (black is a run), from zoom 13.2 a sign for each place, then the names. While a journey is on the map (`MapModel.showsJourney`) all that is
  at about a third of its strength and without names, until the journey is closed or a card of the area is open (`SportMapLook`).
  Tapped: an area, a lift, a place. Held: "Ski here" and "Ski from here" on the card of
  the pin.
- Not as on the web: the roads and tracks of a bike area (`SportWay.isRoad`: no grade, not a path, and no name that says
  trail) are drawn only while the card of the area, or of a lift or place in it, is open, thin and faint, and never named.
  The web draws them always. They are two thirds of all the kilometres in the files and there for getting about only: a
  village such as Lauterbrunnen was full of grey lines on top of streets that the map shows anyway. Ways by bike still
  lead over them, and are drawn whole. What two areas share is drawn once (`SportMapParts.apart`), on the web twice.
  The kilometres on the area's card (`SportAreaFigures`; the web has none) leave the roads out by the same rule.
- `SportWayLayer`: the way chosen, with the others faint: a lift is a whole line, a run or trail without
  a grade dashes, a walk dots, all three grey.
- `HikeMapLayer`: the network of signed routes while the list is open (its switch is in the list), a hike's trail, its start and end, and
  the point under the finger on the height profile. That point alone moves (`moveMarkers`), nothing else is drawn again.

## The cards

- `SportAreaScreen`: season and lift hours, kilometres by difficulty, lifts with the switch "Lift busyness" and how many are open, piste
  maps, places. `SportLiftScreen`, `SportPlaceScreen`: the way there, a start there. Outside the area "Go there" plans a journey.
- `SportWayScreen`: the quickest way at each difficulty to choose from, your speed, the steps (a tap shows one on the map).
- `PisteMapScreen`: the lift company's picture, over the whole screen, to zoom, with you on it. A picture whose size changed is not shown,
  as the places marked on it no longer fit. Maps that are PDFs or pages open in the browser.
- `HikesScreen`: yours, the routes in view or by name, "Import a GPX file". `HikeScreen`: figures, the height profile (Swift Charts; a
  finger along it, or VoiceOver's adjusting, reads the height and moves the point on the map), "Directions" to the start, "Reverse",
  "Delete" and "Export as GPX". The curve is a view of its own that holds the profile only; the finger has a small chart
  over it. (Measured with 60 moves over 300 heights: the curve built 0 times, before 120 times.)

## Skis and bikes

- `SportStore`: the areas in view for the map (`inView`, from zoom 9.5), the way asked for (`way`: its options by difficulty, the one
  `chosen`, a `message` where there is none), a start `picked` first, the `pace`, the `welcome` in an area, the `pisteMap` of where
  you are, and what a spot held on the map can do (`press`). `go(to:)`, `start(at:_:)`, `choose`, `close`.
- `SkiRouter`, `BikeRouter` over `SportGraph` give the web's routes to the metre: 180 routes through the real areas were
  compared with the web's while porting.
- `SportRecorder`: "Track my skiing speed". Only sums by day are kept, in a file left out of backups.
- `SportWatch`: when that goes on with the phone locked. It begins within 1 km of an area's run, trail or lift, with the app open or a journey
  followed (iOS lets nothing start in the background), but not on board, nor between 23:00 and 6:00. It ends 2 km from them (and as far again
  as the fix may be off), once two fixes a minute apart say so; one rougher than 500 m says nothing, and one over a minute old is left out.
  After ten minutes in one place only rough fixes are asked for. By itself it ends three hours after the last run, or an hour after the app
  was opened if that is later (20 minutes at the saved Home, where many live beside a trail); before the first run, 1 km or 100 m up in the
  area starts the hour again (a mountain railway is no lift of ours).
  No fix may come while you stay, so `SportStore` also keeps the time. For its timer iOS must keep the app awake: hence no `distanceFilter`
  at rest (`LocationPlan`). A fix may then come every second for three hours: at rest, and while nothing is measured, one is looked at only
  once you moved 50 m or half a minute has passed (`isNews`), and all that is asked about it comes from one pass over the lines of the areas
  there (`SportAround`). On board of a journey that is followed the ride's own, lighter plan holds. Where you are is known for a minute
  after the last fix, no longer: an app put away in the resort may be opened at home the next day.
  It needs "Precise Location". `SportMeasuringRow` says that it goes on, on an area's card and in Settings ›
  Privacy, and stops it for the day (`SportRecorder.stoppedOn`). These numbers are in the privacy text and in app-store.md too.
- `LiftStates`: "Lift busyness", off until switched on. Only then LiftRadar is asked, about the areas in view or on the way, once
  an hour each; while it is off, only about an area whose lifts were asked for in Ski day (`want`). Requests carry nothing of the traveller.
- `PisteMap.pick`: which picture shows you. An area without a map has none, not its neighbour's; else your own area's comes first, and of its
  pictures the one with the nearest mark.
- `SiteFiles`: the areas come from the web app's site, one file at a time. A copy under a day old is used as it is, an older one when
  the site does not answer.

## Ski day

Port of `ski/day.ts` and `day-sheet.ts` (docs/ski.md): the search's category "Ski day". `SkiDay` is what is worked out, `SkiDayStore` what is
asked and answered.

- Which stations (`SkiDay.valleys`): the feet of lifts with a stop within 800 m from which at least a quarter of the most runs is reached
  (`SkiRouter.reach`) and no run leads on down; five at most, a journey is asked for to each at once.
- Which one (`ranked`): where you can leave latest; of those within ten minutes, the one that reaches clearly more, then the one with fewer changes. A
  station whose lift is closed today comes last. "Plan from now" takes the one you reach first.
- `lifts`: nothing is asked before "Check which lifts are open" is tapped, unless "Lift busyness" is on. Only a state from today's lift hours counts:
  before them all are closed.
- `home`: the last connection of that evening (`JourneyStore.lastConnection`), looked up for the station on the card (which asks with `lookUpHome` whenever its station changes).
- Without a position it says so and plans with the first one that comes (`located`), but not while a start is typed.

## With a journey

`TripAddons` is what the journey screens ask, whoever answers (a `TripAddon`):

| Web slot | Native | For |
|---|---|---|
| `journey.optionRows` | `offers(now:)` | "Ski down to Furi", above the journeys; `take()` plans it |
| `journey.ends` | `part(.start / .end, of:)` | the way as a step before the first leg or after the last |
| `journey.span` | `span(of:)` | when the whole trip starts and ends |

`SportTripPlanner` answers for skis and for bikes. Taking an offer sets `JourneyStore.detour`: the journeys are planned from the
valley, or to the lift, while the trip keeps its own ends in the fields. The detour is over when an end or the time changes, or when
the way is closed, or when its plan finds nothing: then the whole trip is planned. Only journeys planned for the detour get its part
(`JourneyStore.timesOnDetour`), with the times as they are now.
On a link's journey, a saved one or a friend's (`isOwnTrip`) nothing is offered: its rides are what counts. A detour's journey is saved and
shared with the trip's own ends. "Replan" from where you are ends a way down that lies behind you. For "Leave now" a later plan leaves later too (`TripDetour.leaves`). Another way chosen moves the journeys down in the valley with it.

## Hikes

`HikeStore`: the list (yours, and swisstopo's signed routes in view or by name), the hike shown with its `profile` (each sample has
its distance, height and place, for a chart that moves a point on the map), `reverse`, `delete`, `importFile`. Yours are in
`Application Support/outdoors/hikes.json`. The app opens `.gpx` files ("Open in"); with the add-on off the file waits, and the
Add-ons screen opens. A file opened where it is stays; only the copies the system puts into the app's own `Documents/Inbox` are
deleted once read. A `hikes.json` that is damaged is set aside as `hikes-damaged-….json` before anything is written.

### Walking it

`HikeWalk` is where you are along the trail (`hiking/progress.ts`): each fix is matched to every place where the trail passes near, either way, and each
of those costs what it does not fit of the fixes before. How far is left is said only when no other place with another rest is as likely: so not at once
on a loop, halfway, or out of the pocket on a way there and back. `HikeNow` is what the card says of it.

`HikeStore.position` takes every fix (coarse ones through `GpsFilter`), `now` is the answer. A hike closed and opened again goes on; reversed it
begins anew. Its card asks for `refresh()` every half a minute, as the time of arrival goes by the clock. Exact fixes are asked for only within
1 km of the trail on show (`isNear`); nothing is measured in the background, and nothing of it is kept.

The heights of swisstopo are measured along the hike's `outline`, whose 300 points cut the bends: each is put back to where it is on the whole way.

## Differs from the web app

- Bikes: the web app moves speeds kept by its first version to the new form. No native version kept any.
- A hike whose parts are known keeps its progress whatever the gaps between them; the web app shows none where they make up over 5 % of it.
- Several tabs that write the same history or hikes at once: there is one app.
- A limit of two million characters for the hikes kept: the browser's storage has one, a file does not. The limits of a file
  (50 MB) and of a hike (1500 points) are the same.
- "Ski down" is offered where the journey starts with a cable car, gondola or funicular, as on the web. A rack railway (Gornergrat, Kleine
  Scheidegg) is a train to both: nothing is offered from there.
- A failed way is said on the way's card, not in a toast that closes it.
- The trip changes its journeys only when planned again, so "Ski there" shows no sooner than the next plan after "Ski down" no longer fits.
- Two resorts that tell of the same lift: closed counts, whoever is read first. The web app takes the first resort's word.
- A difficulty the app does not know counts as the hardest (the files have none today).
- An area has a card of its own; the web app shows its lifts and runs on the map only. The figures on it come from the same files.
- Hikes can be exported as GPX, for a watch or another app. A hike in several parts keeps where each begins and goes out as one segment
  a part, so that the gaps between them do not count as walked: not in its length, its profile, its climb or its time, and the map leaves them
  out. Of a long file 1500 points are kept, the ends of each part among them, the rest shared out by length; parts less than 5 m apart are
  one, and of more than 500 those with the smallest gaps between them. Hikes imported before that go out in one piece.
- The names swisstopo's map writes itself keep clear of the stops' signs, but can lie under a sign of this layer.

## Tests and scenes

On the Mac (`scripts/test-logic.sh`): `OutdoorsSkiRouterTests`, `OutdoorsBikeRouterTests`, `OutdoorsTripTests`, `OutdoorsTrackingTests`,
`OutdoorsPisteMapTests`, `OutdoorsSkiDayTests`, `OutdoorsHikingTests`, `OutdoorsHikeWalkTests`, `OutdoorsStoresTests`, `OutdoorsScreensTests`. In the simulator: `OutdoorsDetourTests`, `OutdoorsPlaceActionsTests` (they need the app).

Scenes (`OutdoorScenes`, for `scripts/dev.sh shot`). Each turns on its own add-on and turns the other two off; they read the site, so give them `--wait 12`:

- Skis: `ski-map`, `ski-map-near`, `ski-signs`, `ski-area[-full]`, `ski-busy`, `ski-lift`, `ski-place`, `ski-pin`, `ski-way[-full]`, `ski-no-start`,
  `piste-map`, `ski-trip`, `ski-trip-down` (in the season and while the lifts run), `ski-settings`
- Bikes: `mtb-map`, `mtb-area`, `mtb-way`
- Hikes: `hikes`, `hikes-search`, `hike[-full]`, `hike-touched`, `hike-opened`

`--loc 46.0045,7.7900` stands on the slopes above Zermatt.
