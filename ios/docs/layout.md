# The layout

One map that is always there, and everything else over it, as on the web's phone layout. What it looks like: [design.md](design.md).

## Always there

- **The map**, to all edges of the screen. A tap beside what is open closes the menu, the search or a card.
- **The sheet**, one at a time (`App/Shell/SheetHost`). With nothing open it is the **home sheet**: "Where to?", Home, Work and the starred places, in the evening the last way
  home, below it "Nearby departures". It cannot be closed, only pulled down to its first row.
- **The round menu** in the top corner (`FanMenu`): Events and places (with an add-on that has some), Add-ons, Settings, Views (Normal, Satellite). Under it north, where the map is turned, and
  the locate button (`Map/MapControls`). They go while the sheet is pulled up over them.
- **Under the clock** what lies there is blurred, and by day a little darker: the clock is white (`WhiteClock`).

Portrait only.

## What comes and goes

| | Where | File |
|---|---|---|
| the search | "Where to?" becomes a field at the top, what is found lies under it over the map; the tick on the keyboard (Safari has it for the web), or a tap on the map, leaves it, and without a trip it goes on saying what was typed. What is open in the sheet stays under it; a list or a place goes with the first letter | `TopBar`, `Search/SearchContent` |
| the trip's card: from, vias, to, when, options | at the top, while a trip is open | `TripForm` |
| journeys, one of them, the guide of a trip | the sheet, `SheetKind.journey` | `Journey/`, `Live/` |
| a place, a list of places, a vehicle, a hike | the sheet, `SheetKind.place` | `Search/PlaceSheet`, `PlaceListView` … |
| a stop's departures, a place of the map, "From here / To here" of a long press | a card that stands at its spot of the map and moves with it | `MapCards`, `Search/StopBoard`, `MapPlaceCard` |
| the bar of a trip under way | at the top, on everything but the guide itself | `Live/TripPill` |
| Events, the 3D stations and other lists | pages over everything, a stack of their own | `PageHost` |
| Settings | a page over everything | `PageHost` |
| "Home saved · Undo" and questions | at the foot, above the sheet | `Toasts` |
| the AR camera, a station in 3D, the tour | full-screen covers | `Covers` |

## The sheet

Three heights: low, half and full; each kind has its own (`Design/Model/SheetPositions.swift`, the numbers of `home.ts`, `sheet.ts`, `place-sheet.ts`). Under a finger it follows it one to one and
gives way a little beyond its ends. Let go, it goes to the nearest height, or with a flick to the next one. A tap on the grip goes one up, from the full height all the way down. A list in it scrolls only at
the full height; pulled down at its start it takes the sheet along. For VoiceOver the grip is a button that does the same,
and the sheet comes all the way up once a row below the edge of the screen is read.
`SheetPositionsTests` has the web's numbers, `SheetDragTests` (UI) pulls it with a finger.

## A card on the map

Above its spot, or below it where there is no room, centred as far as the screen allows (`App/Model/MapCardSpot.swift`). When it opens the map moves as far as it takes to see all of it, unless a
finger has moved the map since. A tap on the map beside it closes it.

## Opening something

`AppModel.open(_:)` is the only way: a `SheetRoute` knows whether it is a sheet, a page (`isPage`) or a card on the map (`mapCard`). `app.path` holds what is open over the home sheet, the last
in front, `app.pages` the pages. `back()` takes the last away, and the home sheet is there again when none is left; the map then goes back to where it was before the trip (`Now/MapReturn`).

## The bottom bar

With Settings › "Experimental alternative settings" the round menu gives way to a bar at the foot, as on the web (`MapBar`): satellite, the map, Settings. A finger drawn across it shows each of them
on the way; the pin, held or pulled up, brings what the map shows, and the row the finger lets go over is switched.
Its three signs keep their order where one reads from the right, as the web's do.

## Scenes for pictures

`home`, `home-low`, `home-full`, `home-first`, `menu`, `views`, `bar`, `bar:layers`, `search-empty`, `trip-card`, `trip-card:from`, `under-way`, `stations`, `stations-typing`, `notices`,
`question-on` (`App/Shell/ShellScenes.swift`); the search, a place and a stop: [search.md](search.md).
