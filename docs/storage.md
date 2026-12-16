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
| `onboarding` | `onboarding.ts` | `started`, then `done` (written first by `inline/first-visit.ts`, which also writes an empty `app-extensions` for a new device: `first-visit-rule.ts`) |
| `first-answers` | `first-answers.ts` | `{ v: 1, state: pending \| done \| skipped, shown }`: whether the walking speed and access needs card is still to be shown after the first journey search. Reset leaves it |
| `lastLocation` | `app/map.ts` | `[lng, lat]` where you were, to open the map there |
| `mapView` | `app/map-view.ts` | `map` or `satellite` |
| `eventsOn` | `app/overlays.ts` | `1` while the events and places button is on |
| `followFlat` | `app/follow-cam.ts` | `1`: following you on a flat map |
| `compassDenied` | `app/heading.ts` | `1`: iOS compass access was refused |
| `walk-pace`, `walk-pace-dev` | `walk-pace.ts` | Walks measured for "Adjust to how I walk"; the developer walks' speed |
| `search-history-v1` | `search-history.ts` | The search history (`storedList`) |
| `saved-places-v1` | `saved-places.ts` | Home, Work and starred places (`storedList`) |
| `saved-journeys-v1` | `saved-journeys.ts` | Journeys you saved (`storedList`) |
| `favourite-stops-v1` | `favourite-stops.ts` | Stops you starred on a board, in your order, with the lines pinned at each (`storedList`) |
| `offline-timetables` | `app/offline-timetables.ts` | Shared by the app's tabs for the [timetables kept for offline use](offline.md#in-several-tabs): when each stop or journey was last asked (`asked`, key → ms), how many times all was removed (`removed`) and how many times a tab changed what is kept (`kept`). Times of targets no longer kept go |
| `journey-copy` | `app/journey-copy.ts` | The journey on show as text (each ride's times, line, stops and platforms), made as the page goes out of sight; shown when it is opened again and cannot be planned (no connection); gone when the journey is closed |
| `resume` | `app/resume.ts` | The Android app: the layers open (a journey, followed or not…) and when, to open them again after Android ended the app in the background and started it again (`?resume=1`) |
| `live-share` | `app/live-share-ui.ts` | The trip shared live from this device: the engine's id and secret token (which update and end it), the link, which journey (its rides and destination), whether the rough position goes along, when it started and ends; gone when it ends ([live-share.md](live-share.md)) |
| `live-share-tab` (session) | `app/live-share-ui.ts` | The id of the live share this tab sends and ends (a reload of it goes on; another tab only shows it) |
| `reminders` | `app/trip-reminders.ts` | The Android app's reminders that are set: the bell's (its trip, time and text) and your stops' notification ids, so the app started again by Android can still take them back |
| `web-bell` | `app/web-push.ts` | A browser: the trip the bell is set for (its `tripId()`), while the engine watches it to say when to leave ([notifications.md](notifications.md)) |
| `web-push-watch` | `app/web-push.ts` | A browser: the watch it asked the engine for last, in any tab (`watchSig()`), so a tab takes back only its own ([notifications.md](notifications.md)) |
| `pricing-trip-history-v1`, `pricing-profile-v1` | `pricing-history.ts` | Trips kept for the fare suggestions; the travel profile (Half Fare, GA, a regional pass's network) |
| `stv-sheet` | `station-view.ts` | The 3D station view's card size |
| `stv-class` | `ticket-class.ts` | The class you travel in (1st or 2nd): the 3D view's coach plan, and the crowding and price of the journey list |
| `app-extensions` | `extensions/host.ts` | Installed add-ons, on or off; empty for a new device from its first load |
| `suggestions` | `extensions/suggest.ts` | Add-on suggestions: `{ v: 1, notes: { <id>: { until?, never?, x? } }, planned }`: Not now (until when), Never, ✕ pressed, journeys planned. Reset leaves it |
| `ext:<id>:<key>` | `extensions/host.ts` | An add-on's own (`ctx.storage`) |
| `arOff`, `arDebug`, `arRes`, `arDet` | `extensions/ar/index.ts` | Field-test switches set from the address (`?ar=0`, …) |
| `clock` (session) | `clock.ts` | The simulated clock, for the tab |
| `reloaded-for <file>` (session) | `inline/updated.ts` | The page reloaded once because that file was gone |

## IndexedDB

What is too large or too many for `localStorage` is in IndexedDB, outside the store:

| Database | Module | What |
| --- | --- | --- |
| `santiago-glass` | `app/ghost-build.ts` | The ghost mesh cache of the tilted map |
| `santiago-offline` (store `timetables`, keyed by `key`) | `app/offline-timetables.ts` | [Timetables kept for offline use](offline.md): one record per stop (`stop:<uic>`: its departures for the next 3 hours as timetabled) and per saved journey (`trip:<id>`: its next connections), each with when it was asked (`at`). Checked as it is read (`clean()` in `src/offline-timetables.ts`); what is not right is deleted. Records go once all they hold has left, 6 h after they were asked, when their stop or journey goes, or past about 512 kB in all (the oldest first); Settings › Offline › Remove, or the switch off, clears the store. On the device only |
