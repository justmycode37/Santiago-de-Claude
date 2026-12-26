# Ski areas, mountain biking, hiking

Port of `src/extensions/sport-core.ts`, `sport-area.ts`, `ski/`, `mtb/` and `hiking/` (docs/ski.md, mtb.md, hiking.md) as three
add-ons (`Addon.ski`, `.mtb`, `.hiking`). Folder: `Santiago/Outdoors`, with `Model/` for what skis and bikes share, and `Ski`,
`Bike` and `Hiking`. `Map/` has the layers, `Screens/` the cards.

## Wiring

`.outdoorStores(app)` (one line in `SantiagoApp`, inside `.addonStores`) puts three things into the environment:

- `Outdoors`: `ski` and `bike` (a `SportStore` each), `hikes` (`HikeStore`) and `skiDays` (`SkiDays`).
- `TripAddons`: what add-ons add to a planned trip (below).
- `PlaceAddons`: what they put on a place's card ([search.md](search.md)).

It hands them every location fix, the map's region, which add-ons are on, the journeys planned, and GPX files opened from other apps.

## Where it shows

| Place | What | Hook |
|---|---|---|
| Map | areas, runs, lifts, places, the way; the hiking network, a hike | `Outdoors.addLayers(_:)` (MapPage) |
| Map | a button for the piste map of where you are | `Outdoors.mapHere` (`MapControls`) |
| Sheet | the cards below | `SheetRoute.outdoor(OutdoorRoute)` |
| Search | the category "Hikes" while Hiking is on, "Ski day" while Skiing is | `SearchStore.offersHikes`, `openSkiDay` |
| A place's card | "Ski route", "Ski here", "Ski from here" and those for bikes | `PlaceAddons` (Search), filled by `SportPlaceActions` |
| Journeys | "Ski down to Furi", the way as a journey's first or last step | `TripAddons`, drawn by the journey screens |
| Over everything | a welcome in an area, a start picked, a GPX file that failed, the piste map | `.outdoorNotices()` (RootView) |
| Settings, Add-ons | the switches, and the speeds measured | `SportPreferences(sport:)` |

Each hook shows nothing while its add-on is off.

## The look

The web's: `ski.css`, `mtb.css`, `hiking.css`. A lift or a place on the map has a card that stands on it (`SportSpotScreens`, `App/Shell/MapCards.swift`), a way a panel at the
foot of the map over the sheet it came from (`SportWayScreen`, `Design/MapPanel.swift`), hikes and a ski day a sheet made of `Design/CardParts.swift`.
`OutdoorRoute.spot` says which is which.

## The map

- `SportMapLayer`: from zoom 10 the runs of each area by difficulty, one shape a colour (`SportMapParts`), the lifts in grey (black is a run),
  from zoom 12 an orange dot for each place (bikes: a teal one for a shop, a rental or a repair station), from 14 the names. An area whose card or ski day is open is
  there from 8 (`OutdoorRoute.whole`), as less of the map is free than on the web. While a journey is on the map (`MapModel.showsJourney`) all that is
  at about a third of its strength and without names, until the journey is closed or a card of the area is open (`SportMapLook`).
  Tapped: a lift, a place. The head of its card, "Gondola · Zermatt", opens the card of the area, which the web does not have. Held: "Ski here" and "Ski from here" on the card of
  the pin.
- Not as on the web: the roads and tracks of a bike area (`SportWay.isRoad`: no grade, not a path, and no name that says
  trail) are drawn only while the card of the area, or of a lift or place in it, is open, thin and faint, and never named.
  The web draws them always. They are two thirds of all the kilometres in the files and there for getting about only: a
  village such as Lauterbrunnen was full of grey lines on top of streets that the map shows anyway. Ways by bike still
  lead over them, and are drawn whole. What two areas share is drawn once (`SportMapParts.apart`), on the web twice.
  The kilometres on the area's card (`SportAreaFigures`; the web has none) leave the roads out by the same rule.
- `SportWayLayer`: the way chosen, with the others faint: a lift is a whole line, a run or trail without
  a grade dashes, a walk dots, all three grey. A dark dot is where it ends.
- `HikeMapLayer`: the network of signed routes while the list is open, a hike's trail, its start and end, and
  the point under the finger on the height profile. That point alone moves (`moveMarkers`), nothing else is drawn again.

## The cards

- `SportAreaScreen`: season and lift hours, kilometres by difficulty, lifts with the switch "Lift busyness" and how many are open, piste
  maps, places. `SportLiftCard`, `SportPlaceCard`: the way there, a start there. Outside the area "Go there" plans a journey.
- `SportWayScreen`: the quickest way at each difficulty to choose from, your speed, the steps (a tap shows one on the map).
  A new way is shown whole over the card once it is found, and again when its steps are opened or closed (`Way.whole`): `app.map.fit` holds
  it there as the card gets its height. Whatever else changes the card leaves the map where it is (`Way.leavesMap`).
- `PisteMapScreen`: the lift company's picture, over the whole screen, to zoom, with you on it. A picture whose size changed is not shown,
  as the places marked on it no longer fit. Maps that are PDFs or pages open in the browser.
  Which one (`PisteMap.pick`): of the nearest area whose picture shows you, the one with a mark nearest to you; else the first of the nearest area,
  and none where that one has no map (a practice lift is not on its big neighbour's painting). The maps are in the site's `ski/maps.json`, so new ones need no new app.
- `HikesScreen`: yours, the routes in view or by name, "Import GPX". `HikeScreen`: figures, the height profile (a finger along it, or VoiceOver's
  adjusting, reads the height and moves the point on the map), "Directions" to the start, the other way round, "Delete"; "Export as GPX" is behind a long press.
  While you walk it, the figures are what is left, a line below them says how far you are, and a dot on the curve is you.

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
  an hour each; or, off, about the one area whose lifts were asked for by a tap in Ski day (`allow`), and only Ski day shows that answer.
  Requests carry nothing of the traveller.
- `SiteFiles`: the areas come from the web app's site, one file at a time. A copy under a day old is used as it is, an older one when
  the site does not answer. What could not be read without a network is asked for again once that is back, and when the app comes to the front (`SportStore.readAgain`).

## Ski day

From the search's category "Ski day": the ski areas, then to which valley station of one, when to leave, which lifts are open, the last way home.
The rules and their numbers are in the website's docs/ski.md, "Ski day"; here they are `SkiDay` and `SkiDayLifts` (pure). `SkiDays` holds the list
(`SkiAreasScreen`) and where from and when, which go along from one area to the next; `SkiDayStore` is the day in one area (`SkiDayScreen`).

- **Opened** by `Outdoors.openSkiDay(from:)` (`SearchStore.openSkiDay`), which opens `.outdoor(.skiDay(nil))`, the list; `.skiDay(areaID)` is an area. Skiing has to be on.
- **The search** (`SkiDay.areas`) goes by the areas' names, and by the stops in them once those are read (`SkiDays.stops`).
- **Asked**: one plan for each of at most five stations, "arrive by" the time at the lift; then the last connection for the station on show, and for
  another one once it is tapped. A changed time waits 0.6 s for the wheels to come to rest.
- **The start** is the trip's (not while a journey is followed), else where you are now: up to 5 s are waited for a new position, and one
  older than 15 minutes counts as none (an hour without "Precise Location", which tells one only now and then). Another one is typed on the page;
  meanwhile no new position starts a plan. The day is today before 08:00, else tomorrow, at 09:00.
- **Lifts**: nothing is asked before the tap, unless "Lift busyness" is on. Where a resort does not say when its report was made (Davos, Klosters, Engelberg), it is as old as LiftRadar's look at it, and called "read 09:41" (`LiftRadar.Time`). A report counts only for the day it was made, and only from
  while lifts run (before that all are closed); of another day the page says that what opens then is not known. A station whose lift is closed today comes last.
- **"Show the journey"** and the way home open the very journey the page speaks of (`JourneyStore.open(planned:)`), over the page: back leads to it.
- **Back on the page** it is compared again where it no longer fits (`SkiDay.isOutdated`): you are over a kilometre from where it started before
  it leaves, or still there after it left. Once you are on your way it stays, for the last way home. Closed, nothing more is asked.
- Left out, as on the web: railways that take skiers up (Parsennbahn, Gornergrat) are no lifts in the data.

Differs: the walk to the very platform, which the web adds a moment after the plan, is on the journey only.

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

**On the way** (`Model/HikeProgress.swift`, after the web's `progress.ts`; the rules and their numbers are in the website's docs/hiking.md, "On the way"):
`HikeWalk.follow` keeps every place on the trail a fix may mean, for each way of walking, with a cost; `HikeNow` is what the page
says of it: how far is left (with the climb, the descent and the time of arrival at your walking speed), that you should walk on
a little, that you have arrived, that you are off the trail, or that it waits for GPS. `HikeStore.underway` is nil until you are on the trail.
It listens to the positions the app has anyway and asks for no permission of its own: with the phone locked none come unless
a journey is followed, and the first ones after that are enough. The exact position (`.measure`) is wanted only while the page is
open and you are within a kilometre of where the trail runs. The last minutes' fixes (`LocationService.recentFixes`) tell
at once where you are when the page is opened. The walk is only in memory, and goes with another hike, and as soon as the app may
no longer know exactly where you are (`HikeStore.know`).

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
`OutdoorsPisteMapTests`, `OutdoorsHikingTests`, `OutdoorsHikeProgressTests`, `OutdoorsSkiDayTests`, `OutdoorsSkiDayStoreTests`, `OutdoorsStoresTests`, `OutdoorsScreensTests`. In the simulator: `OutdoorsDetourTests`, `OutdoorsPlaceActionsTests` (they need the app).

Scenes (`OutdoorScenes`, for `scripts/dev.sh shot`). Each turns on its own add-on and turns the other two off; they read the site, so give them `--wait 12`:

- Skis: `ski-map`, `ski-map-near`, `ski-area[-full]`, `ski-busy`, `ski-lift`, `ski-place`, `ski-pin`, `ski-here`, `ski-way[-full]`, `ski-no-start`,
  `skiday[:name]`, `skiday-plan[:area]`, `skiday-full`, `skiday-from`, `skiday-lifts` (it asks LiftRadar), `skiday-late`, `piste-map`, `ski-trip`, `ski-trip-down`
  (in the season and while the lifts run), `ski-settings`
- Bikes: `mtb-map`, `mtb-area`, `mtb-lift`, `mtb-way`
- Hikes: `hikes`, `hikes-search`, `hike[-full]`, `hike-touched`, `hike-underway[:arrived|:off|:waiting]`, `hike-opened[:parts|:tall|:walked]`

`--loc 46.0045,7.7900` stands on the slopes above Zermatt.
