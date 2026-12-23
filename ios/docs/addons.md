# Add-ons, community events, fare optimizer

Port of `src/extensions/` (host, page, `events/`, `fares/`). Code: `Santiago/Addons`. Places on the map: below; AR, 3D stations and the outdoor add-ons have pages of their own.

## Add-ons

`Addon` (`Model/Addon.swift`) is the catalogue: id (the web's), name, words, glyph, colour, what it needs and why this device cannot
have it. A new one is a case there, and one in `AddonPreferences` when it has settings. `Addons` keeps which are got and which
of those are on, in the web's shape. A new device has none; one that was used before the add-ons keeps them all. Ask
`addons.isEnabled(.ar)`. Removing keeps what an add-on saved.

`AddonsScreen` is one list of all of them, each with its switch; `AddonDetailScreen` is the page of one, with "Remove". Everything is in
the app already, so the switch also gets an add-on: the web's "Get", "Downloading…", "Try again" and update states are gone.

## Community events

`scripts/build-events-json.mjs` writes `Resources/Data/Events/community-events.json` from the web's `bern-events.js`,
`community-programmes.js`, `swiss-workshops.js` and the listings in `events/index.ts`: run it when those change.

- `Model/EventDates.swift` reads the dates out of the listings' words: when one starts and when it is over.
- `EventFilter.visible`: events with any tag of "Events for you"; with none chosen all of them, except language courses and the others for
  newcomers, which need "New to Switzerland".
- `EventsScreen`: the list, nearest or soonest first, by date and search. `EventsScreen(topic: .language)` is the search's "Language courses"
  (`SheetRoute.languageCourses`): while it is open the map shows the courses, at most six.
- `EventDetailScreen`: picture, facts, the journey (arriving by the start of an event ahead), the calendar (the system's editor, which needs
  no permission), a share of the web app's link, the iPhone's own translation for a text in another language.

## Places on the map

`PlacesStore` loads the web app's `map-places/` tiles for the part of the map in view, keeps them in memory and on disk, and
`PlaceLayout` thins them by zoom. Groups are switched in `MapLayersScreen` (`settings.mapHidden`).

## Fare optimizer

`FareStore` keeps the trips and the travel profile. The journey screen's hook: `findConfirmed(id:)`, `routeFare(from:to:)` and
`confirm(from:to:departure:signature:fare:halfFare:)`, which says `saved`, `duplicate`, `updated` or `unavailable`; the suggestions open with
`app.openSettings(at: .fares)`. `FareRecommender` works out the offers of the last 30 days with the tariff of the day;
`FareWords.swift` puts them into words. The travel profile is saved as it is changed, so the web's "Save profile" is gone.

## Tests

`EventRulesTests`, `FaresTests`, `SettingsTests` (add-ons) on the Mac; `EventsTests` in the simulator.
