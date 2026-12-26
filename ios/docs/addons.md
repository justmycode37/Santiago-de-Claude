# Add-ons, community events, fare optimizer

Port of `src/extensions/` (host, page, `events/`, `fares/`). Code: `Santiago/Addons`. Places on the map: below; AR, 3D stations and the outdoor add-ons have pages of their own.

## Add-ons

`Addon` (`Model/Addon.swift`) is the catalogue: id (the web's), name, words and why this device cannot have it; its sign and colour
are in `AddonLook.swift`. A new one is a case there, and one in `AddonPreferences` when it has settings. `Addons` keeps which are got
and which of those are on, in the web's shape. A new device has none; one that was used before the add-ons keeps them all. Ask
`addons.isEnabled(.ar)`. Removing keeps what an add-on saved.

`AddonsScreen` is the web's page of cards: one for each add-on with its switch, "What it adds" to unfold, and its own settings under it while it is on. One this
device cannot have says why in place of its switch. Everything is in the app already, so adding downloads nothing: the web's "Downloading…", "Try again" and
update states are gone.

## Community events

`scripts/build-events-json.mjs` writes `Resources/Data/Events/community-events.json` from the web's `bern-events.js`,
`community-programmes.js`, `swiss-workshops.js` and the listings in `events/index.ts`: run it when those change.

- `Model/EventDates.swift` reads the dates out of the listings' words: when one starts and when it is over.
- `Model/EventPhrases.swift`: our own words about price, registration, who may come and the rhythm ("Tuesdays in even-numbered weeks") in
  the app's languages. What the organiser wrote stays as it is, with "Translate" on the event's page.
- `EventFilter.visible`: events with any tag of "Events for you"; with none chosen all of them, except language courses and the others for
  newcomers, which need "New to Switzerland".
- The map's cards (`MapIcon.event`) open the event's page. "Language courses" in the search (`SheetRoute.languageCourses`, `AppModel.showsCourses`) shows the courses on
  the map, at most six, and goes to the nearest where none is in view.
- `EventsScreen`: a list the web does not have, behind "All events" on the add-ons page: nearest or soonest first, by date and search. The dates of a series (same
  name, same pin) are one row, at the next of them: "+4 dates".
- `EventDetailScreen` (`.ev-page`): the category's colour and sign, a picture only where the organiser permits it ([app-store.md](app-store.md#pictures-of-events)), facts, the other events at the pin to choose from, the journey (arriving by the start of an event ahead). Behind its ••• button: the calendar (the system's editor, which needs
  no permission), a share of the web app's link, iOS's own translation for a text in another language.

## Places on the map

`PlacesStore` loads the web app's `map-places/` tiles for the part of the map in view, keeps them in memory and on disk, and
`PlaceLayout` thins them by zoom. An index with a rank outside 0 to 1000 (there are 1 to 5) is not used. Groups are switched under "Map layers" on the add-ons page (`settings.mapHidden`). A tap shows
`Search/MapPlaceCard.swift` on the place (`App/Shell/MapCards.swift`).

## Fare optimizer

`FareStore` keeps the trips and the travel profile. The journey screen's hook: `findConfirmed(id:)`, `routeFare(from:to:)` and
`confirm(from:to:departure:signature:fare:halfFare:)`, which says `saved`, `duplicate`, `updated` or `unavailable`; `JourneyFare` draws it below the fare, with the prices typed kept apart for the full fare and Half Fare (`TypedFares`). The suggestions
(`FareDialog`, `.fare-dialog` of pricing.css) lie over everything: `app.fareDialog = .suggestions`, `.profile` or `.history` for one with that part unfolded. `FareRecommender` works out the offers of the last 30 days with the tariff of the day;
`FareWords.swift` puts them into words.

## Tests

`EventRulesTests`, `FaresTests`, `SettingsTests` (add-ons) on the Mac; `EventsTests` in the simulator.
