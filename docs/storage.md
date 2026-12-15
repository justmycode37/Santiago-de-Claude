# What the app keeps in the browser

Everything the app keeps in `localStorage` and `sessionStorage` goes through `src/store.ts`. Each key is defined
once, by the module it belongs to: its name, how its stored text is read and checked, and what it gives when
nothing valid is kept.

```ts
import { defineKey, flagKey, jsonKey, storedList, textKey } from './store.ts';

const FLAT_KEY = flagKey('followFlat');           // '1' while on; off removes the key
FLAT_KEY.get();                                   // false when nothing is kept, storage is blocked or it is not valid
FLAT_KEY.set(true);                               // false when it could not be kept (full, blocked)
FLAT_KEY.onChange((elsewhere) => { /* changed here, or in another tab when `elsewhere` */ });
```

- `defineKey(name, { parse, serialize, default, area?, resets? })` is the general form. `parse` turns the stored
  text into the value (`undefined` or a throw: not valid, the default), `serialize` the value into the text
  (`null`: nothing is kept, the key is removed). `area: 'session'` keeps it for the tab. `resets: true`: Settings ›
  Reset all settings removes it (`resetKeys()`).
- `flagKey`, `textKey` and `jsonKey` are the usual shapes; `storedList(name, clean)` is a remembered list kept as
  `{ v: 1, items: [...] }`, each item checked by `clean` (the search history, the saved places).
- Reading never throws, and a write that fails returns `false`: the module keeps the value for this visit only.
- `onChange` hears changes made through the key in this tab, and changes made in another tab (the browser's
  `storage` event, for which the store has one listener). A module exports its key when another one needs it,
  instead of repeating the name.
- The tests keep the values in a stand-in: `useBackend(memory)` (`useBackend(memory, 'session')` for the tab's), and
  `changedElsewhere(name)` stands in for another tab's change.
- The `<head>` scripts (`src/inline/`) run before any module and read their few keys raw; their names come from
  `src/storage-names.ts`, which imports nothing.

Stored formats are those of the versions before the store: a change to one needs a way to read the old one.

## Settings in two tabs

Each tab has its copy of the settings and saves all of them at every change (`src/settings-store.ts`). Before it
saves, and when another tab saved, a tab takes over the settings that were changed in storage since it last read or
wrote it, one by one, and tells its `SETTINGS.onChange` listeners as for any change (`by` is `'tab'`). So a walking
speed set in one tab and an access need set in the other are both kept. `tools/test_store.mts` tests it.

## The keys

`localStorage` unless it says session.

| Key | Module | What |
| --- | --- | --- |
| `app-settings` | `settings-store.ts` | The settings (JSON; `walkChanges: true` marks the current meaning of the change minutes) |
| `event-preferences` | `settings-store.ts` | Event tags from before the settings had them; read once, when no settings are kept |
| `theme` | `theme.ts` | `light` or `dark` picked in Settings; none: the system's. Reset removes it |
| `timeMode` | `app/time-picker.ts` | `arr` when the time sheet was last used for an arrival. Reset removes it |
| `app-language` | `translate.ts` | The app's language |
| `app-translations` | `translate.ts` | Translations fetched, of one language |
| `onboarding` | `onboarding.ts` | `started`, then `done` (written first by `inline/first-visit.ts`) |
| `lastLocation` | `app/map.ts` | `[lng, lat]` where you were, to open the map there |
| `mapView` | `app/map-view.ts` | `map` or `satellite` |
| `mapRegions` | `regions.ts` | The regions the engine named at the last visit (`toStored()` of `regions.ts`), so the next visit opens with them before the engine answers |
| `eventsOn` | `app/overlays.ts` | `1` while the events and places button is on |
| `followFlat` | `app/follow-cam.ts` | `1`: following you on a flat map |
| `compassDenied` | `app/heading.ts` | `1`: iOS compass access was refused |
| `walk-pace`, `walk-pace-dev` | `walk-pace.ts` | Walks measured for "Adjust to how I walk"; the developer walks' speed |
| `search-history-v1` | `search-history.ts` | The search history (`storedList`) |
| `saved-places-v1` | `saved-places.ts` | Home, Work and starred places (`storedList`) |
| `saved-journeys-v1` | `saved-journeys.ts` | Journeys you saved (`storedList`) |
| `journey-copy` | `app/journey-copy.ts` | The journey on show as text (each ride's times, line, stops and platforms), made as the page goes out of sight; shown when it is opened again and cannot be planned (no connection); gone when the journey is closed |
| `resume` | `app/resume.ts` | The Android app: the layers open (a journey, followed or not…) and when, to open them again after Android ended the app in the background and started it again (`?resume=1`) |
| `reminders` | `app/trip-reminders.ts` | The Android app's reminders that are set: the bell's (its trip, time and text) and your stops' notification ids, so the app started again by Android can still take them back |
| `pricing-trip-history-v1`, `pricing-profile-v1` | `pricing-history.ts` | Trips kept for the fare suggestions; the travel profile (Half Fare) |
| `passes-v1` | `passes.ts` | The travel passes of Germany and Austria you hold (Deutschlandticket, a BahnCard, KlimaTicket Ö, Vorteilscard): a journey one covers says so |
| `stv-sheet`, `stv-class` | `station-view.ts` | The 3D station view's card size; the class you travel in |
| `app-extensions` | `extensions/host.ts` | Installed add-ons, on or off |
| `ext:<id>:<key>` | `extensions/host.ts` | An add-on's own (`ctx.storage`) |
| `arOff`, `arDebug`, `arRes`, `arDet` | `extensions/ar/index.ts` | Field-test switches set from the address (`?ar=0`, …) |
| `clock` (session) | `clock.ts` | The simulated clock, for the tab |
| `reloaded-for <file>` (session) | `inline/updated.ts` | The page reloaded once because that file was gone |

The ghost mesh cache of the tilted map is in IndexedDB, not here.

## Station ids

A station is named by the engine's id (`st:…`, [engine-contract.md](engine-contract.md), "Station ids"). Everything
in the app that reads, compares, keeps or builds one goes through `src/station-id.ts`:

| Function | What it gives |
|---|---|
| `stationId(x)` | The one spelling to compare and key by, from an engine id, a stored `st:8507000`, a UIC number, a registry key or a boarding point's id (`de:11000:900003201:2:8`) |
| `sameStation(a, b)` | Whether two spellings are one station |
| `engineIdOf(x)` | The id to **send**: an id the engine gave goes back untouched (a Swiss stop without a parent row is `st:ch:1:sloid:91187` there, which `stationId()` spells with `Parent` and the engine does not take); any other spelling as `stationId(x)` |
| `engineIdsOf(key)` | The ids to ask by, in order: a Swiss number's two (`st:Parentch:1:sloid:N`, then `st:ch:1:sloid:N`), else the one |
| `stopKeyOf(x)` | The key the app's Swiss data goes by (`platforms.bin`, the 3D stations, Scan, the board widget): the UIC number of a Swiss station, else the engine's id |
| `uicOf`, `uicNumberOf`, `stationOfUic`, `registryKeyOf`, `countryOf`, `spellingsOf` | The Swiss number; the number of any country; the station of a Swiss number; the registry key; the lowercase country; every spelling an older build may hold |
| `isStation(x)`, `isStationId(x)` | Whether it names a station; whether it is an engine's id of one |

## Links and saved journeys across timetables

What a browser or a link keeps of a station is the engine's id as the engine gave it (`kanteId`), beside the
place's name and position: in `#journey=`, `#r=` (field 7), `#s=`, `search-history-v1`, `saved-places-v1`,
`saved-journeys-v1`, a plan's history entry, and `#go=board&id=` (a Swiss number or any engine id). German and
Austrian ids (`st:de:11000:900003201`, `st:at:49:1349`) fit every form as they are: no reader looks inside an id,
and the writers escape whatever a feed puts into one. Nothing kept is rewritten, and ids go back to the engine as
kept (`engineIdOf()`).

A station kept under an id the engine does not know (a link made with another timetable, a losing id the engine
has no alias for) is asked for by its id; when the engine answers `unknown station`, the trip is planned to the
place's position, which every form holds (`src/engine-journey.ts`).

`tools/fixtures/stored-forms.mts make` runs the writers of earlier builds (taken out of git) to make
`tools/fixtures/stored-forms.json`; `tools/test_station_storage.mts` reads every form with today's code and checks
that each opens with its station's id and that reading changes nothing. `stored-forms.mts back` checks that the
earlier builds' readers read what today's code writes, so a build the service worker still serves keeps working.
`tools/test_station_storage.mts` and `tools/test_station_requests.mts` test the ids and what is sent.
