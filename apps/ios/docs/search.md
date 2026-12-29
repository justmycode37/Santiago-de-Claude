# Search, places and saved places (iOS)

The native port of the web app's place and address search, the place card and the places you keep. The spec is
`apps/web/src/app/search*.ts`, `apps/web/src/app/categories.ts`, `apps/web/src/places.ts`, `apps/web/src/opening-hours.ts`, `apps/web/src/saved-places.ts`,
`apps/web/src/search-history.ts` and `docs/search-history.md`; the Swift files are in `Santiago/Search/`, pure logic in its `Model/`.

## How a search runs

`SearchSession` is one field being typed in: the text, the rows, and what to say while there are none. It pauses 200 ms (60 when
the answer is in memory), asks the engine ahead while the letters come in (at once where no row on show fits, else after 120 to 160 ms), and shows each source as it answers.

| Source | Asked |
|---|---|
| Kante engine (`KanteSearch`, `PlaceSearch`) | always first; stops, addresses, places |
| The map's places (`BundledPlaces`, tiles of `PlacesStore`) | always; also without a connection once they are on the device. Until the whole set is there "The places are still loading." stands for "No results" ([addons.md](addons.md)) |
| swisstopo (`SwisstopoSearch`) | only when the engine did not answer |
| Photon (`PhotonSearch`) | places and a point's name, only when the engine did not answer. Places also while the server is away: the engine in the app has none. As of swisstopo, a result nowhere on earth is left out |
| The stops that come with the app (`PlatformStore`) | the platform's row of "Bern Gleis 7" |
| OpenStreetMap API, Wikidata (`PlaceEnrichment`) | hours and photos of the places Photon found |

`SearchRank` combines them. Answers are kept in memory for ten minutes, nothing asked is written to disk. After a failure the
engine rests for 30 s. Once the network is back (`ConnectionWatch`) it is asked again at once, and a search that found no
connection runs again; a search that was overtaken asks for nothing more (what is under way already still goes into the memory); any answer of the engine asks for what it says of itself, where that is not known yet. Enter takes the first row as soon as
no source still missing can change it: a stop, town or address of the engine at once, a place once all have answered.

## What is where

| File | What it does |
|---|---|
| `SearchStore` (+`Places`, +`Saved`) | The one store (environment): typing, picking, Enter; lists, pins, "Search this area"; stars, Home and Work |
| `Now/NowPage`, `App/Shell/Strip` | The first page ([now.md](now.md)), and "Where to?" over the tabs, which is the search's field ([layout.md](layout.md)) |
| `SearchContent`, `SearchRows`, `CategoryChips` | The search: nothing typed, typing, the rows with their star, swipes and menu |
| `SavedPlacesBar`, `SavedPlacesScreen`, `SearchHistoryScreen` | Home, Work and stars as chips; edit, order, name and symbol; the history with its switch |
| `PlaceListView`, `PlaceSheet`, `PlacePhoto` | A list with "Open now" and "Search this area" over the map; the card; photos |
| `StopCardBoard` | On a stop's card: the stops beside it and its next departures (`DeparturesModel`) |
| `SearchNoticeBar`, `SearchWords` | "Home saved", "Undo" (`.searchNotices()` on a screen of its own; page and map sheet: `.notices()` in App/Shell/Notices.swift, those of the journeys above); words known only while the app runs |
| `Model/PictureSize` | A photo is decoded only if its file says how large it is, up to 100 million pixels; a larger one is not fetched again while the app runs, or until the search history is cleared |
| `Model/PhotoCredit` | Whose photo the card shows: its page on Wikimedia Commons (author, licence), else its website |
| `Model/PlaceLinks` | The link a place is shared with |
| `Model/PlaceList` | Which places a list shows, when the map moves, its words; what Enter takes |
| `Model/TripEnds` | The trip's ends from what was picked, its time, what the history keeps of it |
| `Model/LineSearch` | "Bus 10", "S1": the line's vehicles on the way nearby |
| `Model/SearchFill` | The arrow that puts a row's name into the field |
| `Model/PlaceDetails`, `Model/OpeningHours` | The card's details; `opening_hours`, Swiss public holidays |
| `Model/SearchHistory`, `Model/SavedPlaces` | What is kept on the device (UserDefaults) |
| `Model/SharedPlace` | Places shared by other apps: geo:, map links, coordinates, addresses. Foundation only, for a share extension |
| `Model/RecentShortcuts` | The app icon's recent searches |

## Other features can use

- `SearchStore.makeSession(_ field:)`: a search of its own for "from" or "via".
- `SearchStore.openLine`: set it to show a line's vehicles; the line rows ("Bus 10") are offered once it is set (`Map/MapPage` does).
- `openShared(_:)`, `openRecent(_:)`: a place from another app, a shortcut of the icon (`Outside/AppRouter` calls them).
- `plan(to:)`, `plan(from:to:)`: refuse two ends at one spot, remember the place and the trip, open the journeys.
- `history` and `saved` for Settings (`clear()`, `list`, `rename(_:_:)`, `remove(_:)`). The history honours
  `settings.searchHistory`; saved places do not depend on it.
- `mapPins`: the pins for the map; none while a trip is planned or followed, back with the list.
- `AppPlace.info` holds what a place knows under the keys of `PlaceInfo`.

## Different from the web

- **Google Places** (a web-only configuration): no ratings, prices, reviews or Google photos.
- **Language courses** open the events add-on and are offered while it is on. "Hikes" is offered while the Hiking add-on is on (`offersHikes`), "Ski day" while Skiing is (`offersSkiDay`): it opens the ski areas (`ExploreList.skiDay`: up to five larger ones first, the best by the measure of Explore's suggestions, `ExploreRow.worthADay`), and one of them its Ski day. A kind of place that is found counts as a result: "No results" is not said under it.
- **A new build of the places data**: the index is read again by itself; the web asks to reload the page.
- **Saved journeys** are kept by `JourneyStore.saved`; the search and the saved places list them (`SearchStore.savedTrips`).
- **A place on the map** (the add-on's toilets, fountains, benches …) says on its card all the add-on knows: short facts in one line ("Fee CHF 1.00 · Eurokey"),
  rows for fee, floor, about and who runs it, and the source. `MapPlace.appPlace` writes them under the keys of `PlaceInfo`, `PlaceDetails` reads them.
- **Sharing a place** sends an Apple Maps link, which Santiago reads too, and the card opens the place in Apple Maps.
- **Starred places** have an order and a symbol of their own, and what is removed (also a recent search, a card of the Now page, a kept fare trip) can be
  brought back for six seconds, with VoiceOver or Switch Control for 30 (`Model/NoticeRules`).
- **Add-ons on a place's card** ("Ski route"): `PlaceAddons` in the environment, the web's slot `place.actions`. An add-on is a `PlaceAddon`
  that gives its `PlaceAction`s for a place; they stand on the card as chips ([outdoors.md](outdoors.md)).
- **The arrow that fills a row's name in** is in the row's menu and among VoiceOver's actions, not on every row.
- **A long press** opens the pin's card (Directions, Start from here; "Via here" while a trip is planned or followed that can have one more stop) instead of a menu "From here / To here".

## A list on the map

A category's list is there at once, over the map, and its places come into it. Who has gone elsewhere by then (another page, a stop opened over it, the search) stays there, and the map
as it is (`SearchStore.isListInFront`).

## Scenes

For `scripts/dev.sh shot` (`SearchScenes`, which also has the previews): `search-start`, `search-first`, `search-newcomer`,
`search:<text>`, `search-place`, `search-category`, `search-none`, `search-set-home`, `search-pick-on-map`, `list:<category>`,
`list-open-now`, `list-search-area`, `place:<name>`, `place-full`, `place-stop`, `place-pin`, `place-map`, `saved-bar`, `saved-undo`,
`saved-places`, `search-history`.

## Words

Tables (kinds of place, modes, days) stay English in the model, because the search compares them; `SearchWords.string`, `.line` and
`OpenText` put them into the app's language where they are shown. Sentences are made with `String(localized:)`; the kind in them comes
from `KindWord.inSentence`, which keeps German nouns large. What the engine names in English ("Pharmacy", "Italian") is listed in
`Model/PlaceKindWords`, from where the string catalog has it, and so is what the map calls its places (`scripts/check-strings.mjs` compares
them with `apps/web/src/map-layers.ts`); a rare kind that is not there stays in English.
A name made of the app's words ("Public toilet", "Bern, platform 7", "Zytglogge, bay B", "Dropped pin") is kept as an `OwnName` (`Core/Model`) in `AppPlace`,
`SearchResult` and `HistoryPlace`: their `name` or `title` looks it up when it is read, so the card, the saved places and the recent searches follow
the language. Kept with it is the English, for ids and comparisons: a saved place is never taken for another one because both are called the same in
a language (`HistoryRules.sameKept`).
A platform asked for ("Bern Gleis 7") is a "bay" only at a stop with nothing but buses and trams and a "pier" only at one with nothing but boats
(`QuayText.Kind(stopOf:)`, from the modes of the engine's station); everywhere else it is a "platform".
Whole sentences about a place on the map are in `Model/PlaceNotes`, where they are the app's own; what a city or a mapper wrote stays as it is, with
"Translate" under it where it is surely in another language.
A fee is named once: the price at the top is read from the words of the city or the railway (`tools/build-toilets.mts`), so `PlaceCard` leaves these out
where they say no more ("Fr. 1.-- oder Eurokey"), and leaves the price at the top out where they say more or another one. Opening hours in the free text go
when the place has its own that can be read (`PlaceNotes.withoutHours`).

## Tests

The search's pauses and time limits go through `Within.sleep`. The tests stop it (`StoppedClock` in `SearchFakes.swift`) and let a pause
end when they need it, so nothing depends on how fast the machine is; `eventually` waits for a state.

`scripts/test-logic.sh` runs them on the Mac, without a network. They have the web's own cases (`apps/web/tests/test_places*.mts`,
`test_search_rank.mts`, `test_search_history.mts`, `test_saved_places.mts`, the line cases of `test_live_transit.mts`).
`SearchReplayTests` compares the rows with the web's for 43 queries of `tools/search-eval`, with the services' recorded answers;
`SEARCH_REPLAY=<file>` runs another recording.
