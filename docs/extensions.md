# Add-ons

The app's fundamentals (the map, search, journeys, live data, walking routes, Settings) are always there. Features
beyond them are **add-ons**: downloaded with **Get** in Settings › **Add-ons** (also in the ••• menu), switched on and
off there without a reload, and removed again. Each is a module of its own under `src/extensions/`.

| Add-on | Folder | What it adds | Kante engine |
| --- | --- | --- | --- |
| 3D stations | `station-3d/` | "3D view" on walks in modelled stations and on their platforms, the view's indoor position, Settings › First-person walk-through ([station3d-solid.md](station3d-solid.md)) | uses `formation` (coaches, how full) |
| AR camera | `ar/` | the AR button in a journey's action bar, Scan ([ar.md](ar.md)) | uses `due` (what is about to stop) |
| Community events | `events/` | event cards on the map, the event page (`#event/…`), "Language courses" in the search, Settings › Events for you; its data (`bern-events.js` & co., ~600 kB) | — |
| Places on the map | `places/` | toilets, water, help… as map icons ([places-data.md](places-data.md#on-the-map)) | — |
| Fare optimizer | `fares/` | Trip history, the fare form in a journey, the fare suggestions | — |
| Hiking | `hiking/` | "Hikes" in the search: Swiss hiking routes and GPX hikes, a hike's trail, figures and journey to its start ([hiking.md](hiking.md)) | — |
| Ski areas | `ski/` | runs, lifts and restaurants of Swiss ski areas on the map, the quickest way on skis, Ski route on place cards, your measured speed (opt-in); its data `ski/` ([ski.md](ski.md)) | — |
| Mountain biking | `mtb/` | trails by difficulty (S0–S5), bike lifts and places of Swiss bike areas on the map, the quickest way by bike, Bike route on place cards, your measured speed (opt-in); its data `mtb/` ([mtb.md](mtb.md)) | — |

## How it works

```
src/extensions/
  api.ts          what an add-on is: ExtensionManifest, activate(ctx), ExtensionContext
  slots.ts        the extension points core owns, and SLOTS (add / list / render / onChange / emit)
  host.ts         installed / on, Get, switching, Remove, what the device and the engine must have (no DOM)
  runtime.ts      the page's host: the catalog, the Kante client, downloading and attaching an add-on's files
  start-time.ts   when they start on a page: after the first map view, or at once (a link, the first input; no DOM)
  catalog.ts      the add-ons this version has
  addons-page.ts  Settings › Add-ons
  settings-ui.ts  rows and sections for an add-on's part of Settings
  <id>/manifest.ts   small, in the page's main script: name, description, icon, requirements, Kante features, files
  <id>/index.ts      export function activate(ctx): its own file in the build, loaded only while installed and on
```

- **Core never imports an add-on's code.** It reaches the page only through the extension points. The build checks
  it: `scripts/build.mts` stops if anything of `src/extensions/<id>/` but `manifest.ts` is in what a page loads as it
  starts. An add-on's code may import core modules freely.
- **Extension points** (`SlotMap` in `slots.ts`): `journey.stepViews`, `journey.actions`, `journey.fare`,
  `journey.optionRows`, `journey.ends` (rows before or after the journey's timeline: the way on skis to or from it),
  `journey.span` (when a journey really starts or ends, for the times, duration and "Leave in" shown: the same way),
  `journey.changed` (a trip planned or ended), `journey.planned`, `journey.started`, `journey.ended`, `platform.views`, `position`, `map.overlays`, `place.actions`, `map.press`, `search.categories`, `settings.parts`. Core draws
  whatever is in them and draws again when an add-on comes or goes (`SLOTS.onChange`). An item that throws is left
  out (`SLOTS.render`), so one add-on cannot break the part of the page that draws it. Two are events, called with
  each new value (`SLOTS.emit`): `journey.planned` and `position`. An add-on that starts later (they start after the
  first map view) gets the last value at once when it contributes, so it does not miss the journey planned or the GPS
  fix that came before it; a journey's `req` tells it whether that journey is still the one shown. So switching
  3D stations on during a journey gets that journey's stations ready in the background, as planning it would have.
  The journey's value is forgotten when it ends (`SLOTS.forget`), and `journey.ended`'s items are called.
  `journey.started`'s items are called with the destination as each plan begins, whether or not it is then found.
  `journey.changed` is called as a trip is planned
  or ends, through `SLOTS.render` (not an event): no value, and nothing for an add-on that starts later.
- **Switching off undoes everything.** `ctx.contribute`, `ctx.listen` and `ctx.onDispose` register what the add-on
  added; off runs it all in reverse order, aborts `ctx.signal`, and anything registered after that (an `activate()`
  still awaiting something) is undone at once. An add-on that throws in `activate()` is undone the same way and shows
  "failed" with Try again.
- **"Get" downloads** the add-on's code (through `load()`, `src/lazy.ts`: every file of its chunk) and the files of its
  manifest's `assets`. While it is installed and on it starts at every start-up, after the page's own parts
  (`startExtensions()` in `main.ts`): data `scripts` run once, `styles` are linked while it is on. Its code and its
  assets are asked for together, `activate()` runs once all are in, and the styles are taken off again when the code
  does not come (`begin()` in `src/extensions/host.ts`). On a plain visit
  the add-ons start once the first map view has drawn and the page is idle, so they do not slow it down; they start
  at once when the address asks for more than the map (a link, a layer open before a reload) and on the first touch
  or key press, so what is opened next has their buttons.
- **What is saved**: `app-extensions` in localStorage, `{ v: 1, on: { <id>: true | false } }` (installed; on or off).
  A new device has it written empty by the first-visit script in the `<head>` (`src/inline/first-visit.ts`), at its
  very first load: it starts [lean](#lean-by-default) and nothing is downloaded. Without it (a device from before the
  add-ons existed: `onboarding` is `done`, or settings, language, location or theme are kept) the first start writes
  all of them, so nobody loses a feature. A device that has it kept is never given or denied add-ons by any of this.
  An add-on's own settings stay in the app's settings (`app-settings`) or under `ext:<id>:<key>` (`ctx.storage`), and
  stay when it is removed.
- **Links**: a manifest's `links` (`'#event/'`) are page addresses it answers; while it is not on, opening one says
  which add-on it needs and opens Settings › Add-ons.
- **Back**: whatever an add-on opens over the map is a layer of the page's one Back stack: `ctx.layer(kind, spec)`
  gives it a history entry and closes it on Back, and `ctx.readAddress(rank, read)` opens it from its link and after
  a reload. Both go away when the add-on is switched off ([back.md](back.md)).
- **Other add-ons**: `ctx.isOn(id)` says whether another add-on is on and running now (with both on, the ski and bike
  rows keep to their season: [ski.md](ski.md)).

## Lean by default

A new device starts with the core: where you are, when it leaves, how you get there. No add-on is installed, so none
of their code or data is downloaded (events alone are ~600 kB), and what else
could bury the core is already off or out of the way: live vehicles on the map are off (`liveVehicles`; a journey shows
its own vehicle), the 3D stations and buildings of the tilted map draw only once the map is tilted (a double tap), and
Settings › Events and places has only events, toilets and water on, which draw nothing until the add-ons that own
them are on. The departures of the nearest stop (`nearbyOnOpen`) are core and stay.

Who counts as new is `src/first-visit-rule.ts` (tested in `tools/test_lean.mts`): the first load of a device with none
of `app-settings`, `app-language`, `lastLocation`, `theme`, `event-preferences` and no `onboarding`. The rule is the
one place that decides it, for the `<head>` script and for the host's first start. A new device that first opens a
shared link (`#s=`, `#r=`, `#journey=`) or `?resume` has no introduction but starts lean all the same (that visit keeps
its location before the add-ons start), and a device with its add-ons decided counts as used: its next visit has no
introduction either. (Before, the host asked "is the
introduction done?" at its first start, which comes after the first map view: a new visitor who got through the
introduction first was given every add-on.)

### Suggestions

Where an add-on fits what you are doing, one small card offers it: **Get** (the host's `install()`: downloads,
installs, switches on), **Not now**, **Never**, ✕. `suggest.ts` has the rules and what is kept (no page, tested in
`tools/test_suggest.mts`), `suggest-ui.ts` the card (`suggest.css`) and where each context is seen; core contributes to
`journey.planned` for it as an add-on would, hears a board open through `onBoardOpened()` of `app/platforms.ts` (read
only: an item of `platform.views` would close the board on show), and `startSuggestions()` runs once the add-ons have
started.

| Add-on | Offered when |
| --- | --- |
| 3D stations | a planned journey changes in a modelled station, or the board of one opens |
| Ski areas | the map, with nothing over it, is at zoom 13 or closer in a ski area (`ski/areas.json`), December to April |
| Mountain biking | the same in a bike area (`mtb/areas.json`), May to November |
| Hiking | the search is sent (Enter, or a phone keyboard's search key) with a hike word (hike, trail, Wanderung, randonnée, sentiero…) |
| Fare optimizer | after 4 journeys planned (each destination counts once in a row) |
| AR camera | a trip is followed on a phone (coarse pointer; needs a camera) with 6 minutes or more before the next ride |
| Community events | "New to Switzerland" is switched on (as Settings closes) |

- At most **one a visit**, and none on the visit the introduction was shown on, while it is open, while Settings is
  open, or at a critical moment of a followed trip (on a ride, or a ride leaving in under 6 minutes); following a
  trip, only the AR camera's. Never for an add-on that is installed (on or off) or that this device cannot run.
- **Taken away** when its moment is over: the board it came from closes, the journey it came from ends, the following
  ends, Settings opens, or a critical moment comes (asked again as the page changes, and every 2 seconds while the card
  is on show). That is not the user's answer: nothing is kept, and a card taken before it was on show leaves the visit
  its suggestion.
- **Not now** leaves that add-on alone for 2 weeks. **Never** stops it for good. The ✕ is Not now the first time and
  Never the second; a card left alone for 20 seconds counts as a ✕. The clock waits while a finger or the focus is on
  the card. Escape is its ✕ (and only its: a board under it stays); the focus goes back where it came from.
- **Get** says what came of it: on, installed and waiting for the engine, or installed but not started (Settings ›
  Add-ons says why).
- The ski and bike lists (19 kB and 11 kB) are fetched once a visit, only when such a card could show; one that did
  not come is asked for again.
- Kept in `suggestions` (`{ v: 1, notes: { <id>: { until?, never?, x? } }, planned }`; `planned` counts journeys for
  the fare optimizer, and stops at 4 or once it is installed). Reset all settings leaves it.
- Settings › Add-ons still lists everything, and switches or removes what Get installed.

## The Kante engine

Add-ons use the page's one client of the engine (`ctx.kante`, `src/engine.ts`): the same engine (`config.js`,
`?kante=`), the same up and down state and retries as the journeys. A manifest names what it does with the engine's
optional features (its `GetMeta` `features`):

- `kante.uses`: better with it. The Add-ons page shows each one and whether this page's engine has it.
- `kante.needs`: cannot work without it. The add-on waits for `GetMeta` (`KANTE.onMeta`) and starts by itself once
  it has answered with the feature; with the engine off, or without the feature, it stays blocked and says why. An
  engine that stops answering later does not switch it off.

`kante serve --app <dir>` serves the app itself: a page address without a file extension gets `index.html`, a file that
is not there a 404 (an add-on's chunk of another build), so `load()` tells "the app was updated" from a download that
failed. `src/lazy.ts` also takes an HTML answer for a script as a 404, for servers that answer every address with the page.

## Writing one

1. `src/extensions/<id>/manifest.ts`:
   ```ts
   import { load } from '../../lazy.ts';
   import type { ExtensionManifest } from '../api.ts';
   export const manifest: ExtensionManifest = {
     id: 'my-addon', name: 'My add-on', version: '1.0.0', summary: '…', description: '…',
     icon: { path: 'M4 4h16v16H4z', color: 'var(--navy)' },
     kante: { uses: [{ feature: 'due', for: 'what is about to stop' }] },
     load: () => load(import.meta.url, () => import('./index.ts')), // always this shape
   };
   ```
2. `src/extensions/<id>/index.ts`:
   ```ts
   import type { ExtensionContext } from '../api.ts';
   export function activate(ctx: ExtensionContext): void {
     ctx.contribute('journey.actions', () => myButton());
     ctx.listen(window, 'resize', onResize);
     ctx.onDispose(() => closeWhatIOpened());
   }
   ```
3. One line in `catalog.ts`.
4. Need a place in the app that has no extension point yet? Add one line to `SlotMap` and have the part of the page
   that owns that place draw `SLOTS.render(name, …)` (and draw again on `SLOTS.onChange(name, …)`).

`npm test` runs `tools/test_extensions.mts` (the host: Get, off and on, failures, switching off while starting, what
the device and the engine must have, storage that throws), `tools/test_lean.mts` (who is a new device) and
`tools/test_suggest.mts` (the suggestions).
