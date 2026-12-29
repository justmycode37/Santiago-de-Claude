# Add-ons, community events, fare optimizer

Port of `apps/web/src/extensions/` (host, page, `events/`, `fares/`). Code: `Santiago/Addons`. Places on the map: below; AR, 3D stations and the outdoor add-ons have pages of their own.

## Add-ons

`Addon` (`Model/Addon.swift`) is the catalogue: id (the web's), name, words, glyph, colour, what it needs and why this device cannot
have it. A new one is a case there, and one in `AddonPreferences` when it has settings. `Addons` keeps which are got and which
of those are on, in the web's shape. A new device has none; one that was used before the add-ons keeps them all. Ask
`addons.isEnabled(.ar)`. Removing keeps what an add-on saved.

`AddonsScreen` lists what is on this iPhone, with a switch, and what there is more of, with a plus ("Add", the web's "Get");
`AddonDetailScreen` is the page of one, with "Remove". One this device cannot have says why in place of its button. Everything is in the
app already, so adding downloads nothing: the web's "Downloading…", "Try again" and update states are gone.

## Community events

`scripts/build-events-json.mjs` writes `Resources/Data/Events/community-events.json` from the web's `data/events/bern-events.js`,
`data/events/community-programmes.js`, `data/events/swiss-workshops.js` and the listings in `events/index.ts`: run it when those change.

- `Model/EventDates.swift` reads the dates out of the listings' words: when one starts and when it is over.
- `Model/EventPhrases.swift`: our own words about price, registration, who may come and the rhythm ("Tuesdays in even-numbered weeks") in
  the app's languages. What the organiser wrote stays as it is, with "Translate" on the event's page.
- `EventFilter.visible`: events with any tag of "Events for you"; with none chosen all of them, except language courses and the others for
  newcomers, which need "New to Switzerland".
- `EventsScreen`: the list, nearest or soonest first, by date and search. The dates of a series (same name, same pin) are one row, at the next of them: "+4 dates". `EventsScreen(topic: .language)` is the search's "Language courses"
  (`SheetRoute.languageCourses`): while it is open the map shows the courses, at most six.
- `EventDetailScreen`: a picture only where the organiser permits it ([app-store.md](app-store.md#pictures-of-events)), facts, the journey (arriving by the start of an event ahead), the calendar (the system's editor, which needs
  no permission), a share of the web app's link, iOS's own translation for a text in another language.

## Places on the map

`PlacesStore` loads the web app's `data/map-places/` tiles for the part of the map in view, keeps them in memory and on disk, and
`PlaceLayout` thins them by zoom. An index with a rank outside 0 to 1000 (there are 1 to 5) is not used. Groups are switched in `MapLayersScreen` (`settings.mapHidden`).

The whole set (`PlaceSet`, some 450 files, 7.3 MB) is loaded once for each build of the data, always all of it in the order of the index, four files at
a time: while the app is in front, after the engine has what it asks for, not in Low Data Mode. It stays in `Caches/map-places`; what is there is not
asked for again, so an interrupted load goes on, and the build before stays in use until the new one is whole. With a position or a trip the map and the
search only read what is kept; a map moved by hand without either also loads the tiles in view at once.

## Fare optimizer

`FareStore` keeps the trips and the travel profile. The journey screen's hook: `findConfirmed(id:)`, `routeFare(from:to:)` and
`confirm(from:to:departure:signature:fare:halfFare:)`, which says `saved`, `duplicate`, `updated` or `unavailable`; the suggestions open with
`app.openSettings(at: .fares)`. What pays off, what the days cost and which price a journey shows is
worked out by the rules all apps share ([fares.md](../../../docs/fares.md)), asked on the phone through `Rules.swift`: `FareRecommender` asks them, `FareWords.swift` puts
the answer into words. They are in the engine's library: an app built [without it](engine.md#building-it) shows no prices and suggests nothing. The travel profile is saved as it is changed, so the web's "Save profile" is gone.

## Tests

`EventRulesTests`, `FaresTests`, `SettingsTests` (add-ons) on the Mac; `EventsTests` in the simulator.
