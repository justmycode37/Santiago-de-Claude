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

## Station ids & cross-timetable links (`src/station-id.ts`)

All station-id handling goes through `src/station-id.ts` ([engine-contract.md](engine-contract.md)): `stationId()`
normalises for keying/comparison; `sameStation()` compares; `engineIdOf()` preserves exact engine-returned ids (incl.
non-parent `st:ch:1:sloid:91187`) when sending back; `engineIdsOf()` yields both CH spellings or the single id;
`stopKeyOf()` gives CH UIC else engine id for CH-only datasets; `uicOf`/`uicNumberOf`/`stationOfUic`/`registryKeyOf`/
`countryOf`/`spellingsOf`/`isStation`/`isStationId` inspect spellings.

Links (`#journey=`, `#r=` field 7, `#s=`, `#go=board&id=`) and stored history/places/journeys keep `kanteId` alongside
name and coordinates untouched (`engineIdOf()`), fitting `st:de:…`/`st:at:…` ids natively. On `unknown station` from a
stale timetable id, `src/engine-journey.ts` falls back to coordinates. Tested against checked-in historical snapshots
(`tools/fixtures/stored-forms.json`) by `tools/test_station_storage.mts` and `tools/test_station_requests.mts`.
