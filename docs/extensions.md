# Add-ons

The app's fundamentals (the map, search, journeys, live data, walking routes, Settings) are always there. Features
beyond them are **add-ons**: downloaded with **Get** in Settings › **Add-ons** (also in the ••• menu), switched on and
off there without a reload, and removed again. Each is a module of its own under `apps/web/src/extensions/`.

| Add-on | Folder | What it adds | Kante engine |
| --- | --- | --- | --- |
| 3D stations | `station-3d/` | "3D view" on walks in modelled stations and on their platforms, the view's indoor position, Settings › First-person walk-through ([station3d-solid.md](station3d-solid.md)) | uses `formation` (coaches, how full) |
| AR camera | `ar/` | the AR button in a journey's action bar, Scan ([ar.md](ar.md)) | uses `due` (what is about to stop) |
| Community events | `events/` | event cards on the map, the event page (`#event/…`), "Language courses" in the search, Settings › Events for you; its data (`data/events/bern-events.js` & co., ~600 kB) | — |
| Places on the map | `places/` | toilets, water, help… as map icons ([places-data.md](places-data.md#on-the-map)) | — |
| Fare optimizer | `fares/` | Trip history, the fare form in a journey, the fare suggestions | — |
| Hiking | `hiking/` | "Hikes" in the search: Swiss hiking routes and GPX hikes, a hike's trail, figures and journey to its start, your progress along it ([hiking.md](hiking.md)) | — |
| Ski areas | `data/ski/` | runs, lifts and restaurants of Swiss ski areas on the map, the quickest way on skis, Ski route on place cards, your measured speed (opt-in), Ski day (which station, when to leave, the last way home); its data `data/ski/` ([ski.md](ski.md)) | — |
| Mountain biking | `data/mtb/` | trails by difficulty (S0–S5), bike lifts and places of Swiss bike areas on the map, the quickest way by bike, Bike route on place cards, your measured speed (opt-in); its data `data/mtb/` ([mtb.md](mtb.md)) | — |

## How it works

```
apps/web/src/extensions/
  host.ts         installed / on, Get, switching, Remove, what the device and the engine must have; also
                  what an add-on is (ExtensionManifest, ExtensionContext) and its Settings rows
  slots.ts        the extension points core owns, and SLOTS (add / list / render / onChange / emit)
  runtime.ts      the page's host: the catalog (each add-on's name, description, icon, requirements, Kante
                  features and files), the Kante client, downloading and attaching an add-on's files
  start-time.ts   when they start on a page: after the first map view, or at once (a link, the first input; no DOM)
  addons-page.ts  Settings › Add-ons
  <id>/index.ts      export function activate(ctx): its own file in the build, loaded only while installed and on
```

- **Core never imports an add-on's code.** It reaches the page only through the extension points. The build checks
  it: `apps/web/scripts/build.mts` stops if anything of `apps/web/src/extensions/<id>/` is in what a page loads as it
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
- **Without a connection**: one that failed for lack of a connection (its code, or a file it starts with: a `LoadError`
  with `failure: 'offline'`, `apps/web/src/lazy.ts`) starts by itself on the page's `online` event (`online()` of the host), one try each time
  the connection comes back. Any other failure waits for Try again or the next start. Ski areas started without its
  `data/ski/maps.json` asks for it again then too.
- **"Get" downloads** the add-on's code (through `load()`, `apps/web/src/lazy.ts`: every file of its chunk) and the files of its
  manifest's `assets`. While it is installed and on it starts at every start-up, after the page's own parts
  (`startExtensions()` in `main.ts`): data `scripts` run once, `styles` are linked while it is on. Its code and its
  assets are asked for together, `activate()` runs once all are in, and the styles are taken off again when the code
  does not come (`begin()` in `apps/web/src/extensions/host.ts`). On a plain visit
  the add-ons start once the first map view has drawn and the page is idle, so they do not slow it down; they start
  at once when the address asks for more than the map (a link, a layer open before a reload) and on the first touch
  or key press, so what is opened next has their buttons.
- **What is saved**: `app-extensions` in localStorage, `{ v: 1, on: { <id>: true | false } }` (installed; on or off).
  The first start on a device writes it: a device that had used the app before the add-ons (`onboarding` is `done`)
  gets all of them, so nobody loses a feature; a new device gets none until it picks them. An add-on's own settings
  stay in the app's settings (`app-settings`) or under `ext:<id>:<key>` (`ctx.storage`), and stay when it is removed.
- **Links**: a manifest's `links` (`'#event/'`) are page addresses it answers; while it is not on, opening one says
  which add-on it needs and opens Settings › Add-ons.
- **Back**: whatever an add-on opens over the map is a layer of the page's one Back stack: `ctx.layer(kind, spec)`
  gives it a history entry and closes it on Back, and `ctx.readAddress(rank, read)` opens it from its link and after
  a reload. Both go away when the add-on is switched off ([back.md](back.md)).
- **Other add-ons**: `ctx.isOn(id)` says whether another add-on is on and running now (with both on, the ski and bike
  rows keep to their season: [ski.md](ski.md)).

## The Kante engine

Add-ons use the page's one client of the engine (`ctx.kante`, `apps/web/src/engine.ts`): the same engine (`config.js`,
`?kante=`), the same up and down state and retries as the journeys. A manifest names what it does with the engine's
optional features (its `GetMeta` `features`):

- `kante.uses`: better with it. The Add-ons page shows each one and whether this page's engine has it.
- `kante.needs`: cannot work without it. The add-on waits for `GetMeta` (`KANTE.onMeta`) and starts by itself once
  it has answered with the feature; with the engine off, or without the feature, it stays blocked and says why. An
  engine that stops answering later does not switch it off.

`kante serve --app <dir>` serves the app itself: a page address without a file extension gets `index.html`, a file that
is not there a 404 (an add-on's chunk of another build), so `load()` tells "the app was updated" from a download that
failed. `apps/web/src/lazy.ts` also takes an HTML answer for a script as a 404, for servers that answer every address with the page.

## Writing one

1. An entry in `CATALOG` in `apps/web/src/extensions/runtime.ts` (`ext(id, name, summary, description, icon, load, extra)`):
   ```ts
   ext('my-addon', 'My add-on', '…', '…', { path: 'M4 4h16v16H4z', color: 'var(--navy)' },
     () => load(import.meta.url, () => import('./my-addon/index.ts')), // always this shape
     { kante: { uses: [{ feature: 'due', for: 'what is about to stop' }] } }),
   ```
2. `apps/web/src/extensions/<id>/index.ts`:
   ```ts
   import type { ExtensionContext } from '../host.ts';
   export function activate(ctx: ExtensionContext): void {
     ctx.contribute('journey.actions', () => myButton());
     ctx.listen(window, 'resize', onResize);
     ctx.onDispose(() => closeWhatIOpened());
   }
   ```
3. Need a place in the app that has no extension point yet? Add one line to `SlotMap` and have the part of the page
   that owns that place draw `SLOTS.render(name, …)` (and draw again on `SLOTS.onChange(name, …)`).

`npm test` runs `apps/web/tests/test_extensions.mts` (the host: Get, off and on, failures, switching off while starting, what
the device and the engine must have, storage that throws).
