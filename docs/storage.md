# What the app keeps in the browser

Everything the app keeps in `localStorage` and `sessionStorage` goes through `apps/web/src/store.ts`. Each key is defined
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
- The `<head>` scripts (`apps/web/src/inline/`) run before any module and read their few keys raw; their names come from
  `apps/web/src/storage-names.ts`, which imports nothing.

Stored formats are those of the versions before the store: a change to one needs a way to read the old one.

## Settings in two tabs

Each tab has its copy of the settings and saves all of them at every change (`apps/web/src/settings-store.ts`). Before it
saves, and when another tab saved, a tab takes over the settings that were changed in storage since it last read or
wrote it, one by one, and tells its `SETTINGS.onChange` listeners as for any change (`by` is `'tab'`). So a walking
speed set in one tab and an access need set in the other are both kept. `apps/web/tests/test_places_storage.mts` tests it.

## The keys

`localStorage` unless it says session.

| Key | Module | What |
| --- | --- | --- |
| `app-settings` | `settings-store.ts` | The settings (JSON; `walkChanges: true` marks the current meaning of the change minutes) |
| `event-preferences` | `settings-store.ts` | Event tags from before the settings had them; read once, when no settings are kept |
| `theme` | `theme.ts` | `light` or `dark` picked in Settings; none: the system's. Reset removes it |
| `look` | `apps/web/src/inline/look.ts` | `old` after `?look=old`, `13` after `?look=13`; without it the default of `apps/web/src/shell/look.ts` ([look-13.md](look-13.md)) |
| `look-vehicles` | `apps/web/src/shell/look-settings.ts` | `on` if the new look switched the live vehicles on (they go off again with the old look), `own` if there were saved settings, which it leaves alone |
| `look-sidebar` | `apps/web/src/shell/frame.ts` | `folded` while the new look's sidebar is folded away on a wide window |
| `look-flat` | `apps/web/src/app/map13-camera.ts` | Set while "Look across in 3D" is off in the new look (`flagKey`) |
| `look-map-hint` | `apps/web/src/shell/map-hint.ts` | Set once the new look has shown how the map is moved (`flagKey`) |
| `timeMode` | `apps/web/src/app/trip-ends.ts` | `arr` when the time sheet was last used for an arrival. Reset removes it |
| `app-language` | `translate.ts` | The app's language |
| `app-translations` | `translate.ts` | Translations fetched, of one language |
| `onboarding` | `onboarding.ts` | Tour completion and migration of add-on defaults for returning users |
| `lastLocation` | `app/map.ts` | `[lng, lat]` where you were, to open the map there |
| `map-picture` | `apps/web/src/app/map-picture.ts` | A picture of the map where the app opens (some 130 kB on a phone, at most 500 kB) and where it belongs, shown at the next start until the map is drawn ([map-performance.md](map-performance.md)) |
| `mapView` | `apps/web/src/app/overlays.ts` | `map` or `satellite` |
| `eventsOn` | `app/overlays.ts` | `1` while the events and places button is on |
| `followFlat` | `app/follow-cam.ts` | `1`: following you on a flat map |
| `compassDenied` | `apps/web/src/app/location.ts` | `1`: iOS compass access was refused |
| `walk-pace`, `walk-pace-dev` | `walk-pace.ts` | Walks measured for "Adjust to how I walk"; the developer walks' speed |
| `search-history-v1` | `search-history.ts` | The search history (`storedList`) |
| `saved-places-v1` | `saved-places.ts` | Home, Work and starred places (`storedList`) |
| `saved-journeys-v1` | `saved-places.ts` | Journeys you saved (`storedList`) |
| `now-pins-v1` | `apps/web/src/shell/now-targets.ts` | The new look's page Now: the pinned cards, the last one first (`storedList`) |
| `now-journey-pins-v1` | `apps/web/src/shell/now-saved.ts` | The pinned cards of saved journeys, by the journey's id (`storedList`) |
| `now-answers-v1` | `apps/web/src/shell/now-cards.ts` | The last connections of its cards and the place they go to, for when there is no network: at most 12 hours old, and gone with the search history |
| `now-enough-places` | `apps/web/src/shell/now.ts` | `1`: do not ask for the missing Home or Work any more |
| `journey-copy` | `apps/web/src/app/journey-actions.ts` | The journey on show as text (each ride's times, line, stops and platforms), made as the page goes out of sight; shown when it is opened again and cannot be planned (no connection); gone when the journey is closed |
| `resume` | `apps/web/src/main.ts` | The Android app: the layers open (a journey, followed or not…) and when, to open them again after Android ended the app in the background and started it again (`?resume=1`) |
| `reminders` | `app/trip-reminders.ts`, Android `DepartureBridge.kt` | The Android app's reminders that are set: the bell's (its trip, time and text) and your stops' notification ids, so the app started again by Android can still take them back. The native app's bridge updates only `leave` while entering Classic, and respects the app's pending alarm when returning; native get-off alerts have their own alarm book |
| `pricing-trip-history-v1`, `pricing-profile-v1` | `pricing-history.ts` | Trips kept for the fare suggestions; the travel profile (Half Fare) |
| `stv-sheet`, `stv-class` | `station-view.ts` | The 3D station view's card size; the class you travel in |
| `app-extensions` | `extensions/host.ts` | Installed add-ons, on or off |
| `ext:<id>:<key>` | `extensions/host.ts` | An add-on's own (`ctx.storage`) |
| `browser-engine` (also session) | `engine.ts` | How often a page ended with the browser's engine open and in sight (twice: it is left alone for a week); for the tab: that it is open now |
| `arOff`, `arDebug`, `arRes`, `arDet` | `extensions/ar/index.ts` | Field-test switches set from the address (`?ar=0`, …) |
| `clock` (session) | `now.ts` | The simulated clock, for the tab |
| `reloaded-for <file>` (session) | `inline/updated.ts` | The page reloaded once because that file was gone |

The engine in the browser keeps its files in Cache Storage: `santiago-engine-<release>` (timetable and
pieces of the map, one release at a time) and `santiago-engine` (which release, and the server's last `GetMeta`).

The empty cells of the tilted map's buildings in 3D are in IndexedDB (`santiago-buildings`), not here.
