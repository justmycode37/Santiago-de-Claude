# Ski areas, mountain biking, hiking

Port of `src/extensions/sport-core.ts`, `sport-area.ts`, `ski/`, `mtb/` and `hiking/` (docs/ski.md, mtb.md, hiking.md) as three
add-ons (`Addon.ski`, `.mtb`, `.hiking`). Folder: `Santiago/Outdoors`, with `Model/` for what skis and bikes share, and `Ski`,
`Bike` and `Hiking`. The logic, the data and the stores are here; the map layers and the screens come next.

## Wiring

`.outdoorStores(app)` (one line in `SantiagoApp`, inside `.addonStores`) puts two things into the environment:

- `Outdoors`: `ski` and `bike` (a `SportStore` each) and `hikes` (`HikeStore`).
- `TripAddons`: what add-ons add to a planned trip (below).

It hands them every location fix, the map's region, which add-ons are on, the journeys planned, and GPX files opened from other apps.

## Skis and bikes

- `SportStore`: the areas in view for the map (`inView`, from zoom 9.5), the way asked for (`way`: its options by difficulty, the one
  `chosen`, a `message` where there is none), a start `picked` first, the `pace`, the `welcome` in an area, the `pisteMap` of where
  you are, and what a spot held on the map can do (`press`). `go(to:)`, `start(at:_:)`, `choose`, `close`.
- `SkiRouter`, `BikeRouter` over `SportGraph` give the web's routes to the metre: 180 routes through the real areas were
  compared with the web's while porting.
- `SportRecorder`: "Track my skiing speed". Only sums by day are kept, in a file left out of backups.
- `LiftStates`: "Lift busyness", off until switched on. Only then LiftRadar is asked, about the areas in view or on the way, once
  an hour each. Requests carry nothing of the traveller.
- `SiteFiles`: the areas come from the web app's site, one file at a time. A copy under a day old is used as it is, an older one when
  the site does not answer.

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

## Differs from the web app

- Bikes: the web app moves speeds kept by its first version to the new form. No native version kept any.
- Several tabs that write the same history or hikes at once: there is one app.
- A limit of two million characters for the hikes kept: the browser's storage has one, a file does not. The limits of a file
  (50 MB) and of a hike (1500 points) are the same.
- A failed way is said on the way's card, not in a toast that closes it.
- The trip changes its journeys only when planned again, so "Ski there" shows no sooner than the next plan after "Ski down" no longer fits.
- These texts are English, as other text built from values; names, summaries and settings are in the string catalog.

- Two resorts that tell of the same lift: closed counts, whoever is read first. The web app takes the first resort's word.
- A difficulty the app does not know counts as the hardest (the files have none today).

## Tests

`Outdoors…Tests`: all but `OutdoorsDetourTests` (the journey store needs the app) also run on the Mac with `scripts/test-logic.sh --filter Outdoors`.
