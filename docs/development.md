# Working on the app

The app is written in TypeScript, as ES modules. esbuild bundles them: the page loads `main-<hash>.js` and the few
files it imports, and what is used only now and then (the 3D station view, Scan, the fare suggestions) is in files
of its own that are fetched the first time they are needed. Source maps come with every file.

```bash
npm install     # once; needs Node.js 22.18 or newer
npm run dev     # builds apps/web/dist/, serves http://localhost:8000, rebuilds when you save a file
npm run check   # check the types, that the copies of the shared data are up to date and that every file is where it belongs
npm test        # the tests, several at a time (npm test -- walk: only those with "walk" in their name)
npm run shared  # after changing data the apps share: writes the copies (see "Data the apps share")
npm run build   # apps/web/dist/ once, without the dev server
```

`npm run dev -- 8000 0.0.0.0` makes the dev server reachable from other devices. For a phone,
`python3 tools/serve.py` serves the same `apps/web/dist/` gzipped and cached. It needs HTTPS in front (e.g. `tailscale serve`) for GPS, camera and compass.

Copy `apps/web/config.example.js` to `apps/web/config.js` (gitignored) to point `kanteUrl` at a local Kante engine instead of `https://kante.omniroute.app` (or pass `?kante=http://127.0.0.1:8080` / `?kante=off` in the URL).

`?dev` in the address shows the "Developer options" switch at the bottom of Settings (tools to test
"Adjust to how I walk", and dummy trips for the fare suggestions). Once switched on, it stays visible without the
flag. A path walked on the map keeps you at its end until its panel is closed; "Reset all settings" also removes
the dummy trips.

Back, the address and reloads (every layer over the map has a history entry of its own) are in [back.md](back.md).
What the app keeps in the browser (`localStorage`, `sessionStorage`) goes through `apps/web/src/store.ts`: see [storage.md](storage.md).

Developer mode also runs the app at another time ("Test: another time"): a Swiss date and time, from which the
clock runs on in that tab. `?clock=2026-11-23T08:00` in the address does the same, `?clock=off` ends it, and so
does the chip at the bottom of the map that shows it is on. See "Time" below.

## Where things are

The whole repository: [repository.md](repository.md). What the website's build makes of its sources, and under which address:

| Source | Becomes |
| --- | --- |
| `apps/web/src/main.ts` and what it imports | `main-<hash>.js` and `chunks/`: the page's script (`index.html` loads it with `<script type="module">`) |
| `apps/web/src/pages/scan-bench.ts`, `apps/web/src/pages/station3d-solid.page.ts` | `pages/*-<hash>.js`: the scripts of `apps/web/scan-bench.html` and `apps/web/station3d-solid.html`, bundled the same way |
| `apps/web/src/translate.ts` | `translate-<hash>.js`, a plain script (it runs before maplibre has downloaded) |
| `node_modules/maplibre-gl/dist/` (the version in `package.json`) | `maplibre-<hash>/`: MapLibre's library, worker, stylesheet and their source maps, named by their content ("The map" below) |
| `apps/web/src/sw/sw.ts` | `sw.js`, the service worker that keeps the base map on the device (see "The map" below) |
| `apps/web/src/inline/*.ts`, the other `apps/web/src/pages/*.ts` | written into the pages as plain `<script>`s (theme, first visit, early location and map style; the demo pages) |
| `apps/web/src/types/*.d.ts` | nothing: the global types that belong to no module (see below) |
| `apps/web/*.html` | copied, with each line `<!-- build: src/… -->` replaced by that script |
| `apps/web/styles/*.css`, the lists in `data/events/`, `apps/web/config.js` | copied to the top of the site; `config.js` only by a local build (a release publishes none; with `--no-config`, as for GitHub Pages, it also leaves its `<script>` out of the pages) |
| `data/stops/platforms.js` | `platforms-<hash>.bin`: the same data packed and zipped, named by its content (`apps/web/src/platform-pack.ts`, [stop-positions.md](stop-positions.md)) |
| `data/stops/shelter.js` (written by `npm run shared`) | `shelter-<hash>.js`: copied under a name by its content (see "Files and deploys") |
| `data/stations3d/index.js`, `data/stations3d/layouts/index.js` (the stations' two index scripts) | `station-index-<hash>.js`, `station-layout-index-<hash>.js` as well: `index.html` names them so (the files under their own names stay, for a page of the deploy before), and the service worker keeps them with the app's code (it knows them by `STATION_INDEX`, `apps/web/src/sw/names.ts`, which the build checks the names against) |
| `data/map/station-buildings.json` | `station-buildings-<hash>.bin`: the keys of the stations' buildings, sorted, for the buildings in 3D ([map-terrain.md](map-terrain.md)) |
| `shared/i18n/<lang>.json` (the app's own German, French and Italian) | `i18n-<hash>/<lang>.json`: a file a language, in a folder named by their content (`apps/web/src/translate.ts`) |
| `data/event-images/`, `data/stop-images/`, `data/stations3d/`, `data/models/`, `data/map-places/`, `data/ski/`, `data/vehicles3d/`, `data/landmarks3d/` | copied as they are; only the station models lose `shell` and `shellMesh`, which no page reads (`stationModelFile()`) |
| `data/stations3d/layouts/<5 digits>.json` (the station layouts, packs of up to 60) | `stations3d/layouts-<hash>/<uic>.json` as well: a file a station, in a folder named by their content (`apps/web/src/station-route.ts`); the packs stay, for a page of the deploy before |
| `apps/web/manifest.webmanifest`, `apps/web/icons/` | copied as they are: the web app manifest and its icons, which make the app installable (see below) |

`apps/web/scripts/build.mts` does this; its `ENTRIES` are the modules a page loads, its `SCRIPTS` the plain scripts (a page
names both by a marker, and the build writes in their files' names). Add `--release` for exactly what is published:
without the `*-dev.html` pages and a local `config.js`, and minified: the scripts (their source maps still show the
sources), the pages' `<style>`s and the stylesheets, and without the lines of the pages that are only a comment.
The pages still name `config.js`, for one put into `apps/web/dist/` after the build (an app package's, with `appUrl`:
`apps/web/config.example.js`); add `--no-config` as well where none will be, so the pages name none (no 404 at every start).
A release fails if a page names any other script or stylesheet of the site that it does not publish.
The workflow (`.github/workflows/pages.yml`) runs `--release --no-config` on every pull request and publishes it on
every push to `main`; `npm run dev` builds without minifying. The build makes everything before it writes anything, so one that
fails (a syntax error while `npm run dev` runs) leaves `apps/web/dist/` as it was.

### Files and deploys

GitHub Pages serves every file for ten minutes from the browser's cache (`max-age=600`), and each deploy replaces
the whole site. So the files of the bundle and the plain scripts are named by their content (`main-<hash>.js`,
`chunks/station-view-<hash>.js`, `translate-<hash>.js`), and so is the data the build makes (`platforms-<hash>.bin`,
`shelter-<hash>.js`, `station-buildings-<hash>.bin`, `station-index-<hash>.js`), and data a page loads a file at a time is in a folder named by the content of all of its files
(`stations3d/layouts-<hash>/<uic>.json`, `i18n-<hash>/<lang>.json`): the modules know these names through esbuild's
`define` (`NAMED_DATA` and `NAMED_DIRS` in `apps/web/scripts/build.mts`); only the pages and the other data keep their names (the two station index scripts, which `index.html` loads before
its module runs, are written into the page by their hashed names: `page` in `NAMED_DATA`; a request for a name that
does not change would be a round trip at every start, as `config.js` was, a 404 on the site):

- A page and the code it loads are always of one build: a page names its files by their hashes, and they name the
  files they import the same way. A page cached from before a deploy loads the old files or none, never a mix.
- A file that is gone means the site has been updated since the page was loaded. The page's script or a file it
  imports, or one of the stations' two index scripts: the page reloads, once for each file that was missing
  (`scriptFailed()`, `apps/web/src/inline/updated.ts`), and the reload brings the new page. A part loaded later
  (`apps/web/src/lazy.ts`): the traveller is told to reload ("The app has been updated…") instead of getting a button that
  does nothing; that toast, like "A newer version of the app is there…" below, has a **Reload** button
  (`showLoadFailed()`, `reloadAction()` in `apps/web/src/toast.ts`), as an installed app has no reload button of its own.
- An installed app can stay in memory for days. When it comes back to the foreground after an hour hidden, it fetches
  the page again (`cache: 'no-cache'`; a plain fetch, which the service worker leaves to the network) and, if the
  `main-<hash>.js` it names is not the running one, shows that toast. Never while a journey is followed (`body.following`,
  before asking and when the answer is there), nor if the app is hidden again by then, nor twice for one build (also not
  after the service worker's message below), nor in a dev build (no hash); silently nothing without a connection
  (`updateWatcher()` in `apps/web/src/app-update.ts`, wired in `apps/web/src/main.ts`; tested by `apps/web/tests/test_app_update.mts`, which the
  service worker also uses to read a build). The service worker leaves that fetch to the network (a request for the page
  that asks for the server's answer), also in a tab started from the kept copy. The toast is above the settings page.
- A name without a hash would be served from the cache for those ten minutes next to a new page (or the reverse),
  and would mix two builds.
- The service worker keeps these files (`apps/web/src/sw/sw.ts`, "The map" below). A tab opened before a deploy may then go
  on running its build, also the parts it loads later, as long as the worker has them: no "The app has been
  updated…" for those. That is safe for the same reason: they are the files of that page's own build, never another
  one's. A part it does not have is fetched from the server as before (gone: the message). A copy of the page's
  script that fails to load is fetched again from the server, which replaces it, and the page reloads once
  (`scriptFailed()`).
- Without a connection, or with a slow one, the worker answers the page with its last copy (`apps/web/src/sw/sw.ts`). That
  copy is always the page last run online, or there is none: it is kept only together with every file it starts with
  (its scripts and module preloads, the stations' index scripts, MapLibre's files in `maplibre-<hash>/` and its
  stylesheet, the new look's files: [look-13.md](look-13.md)), a different page replaces it at once, and one that cannot be kept whole leaves no copy. (A worker before
  December 2026 stored the stations' index scripts with the named data: the worker moves them to the app's code when it
  needs them, so its copy still starts offline: `inCode()`, `apps/web/tests/test_sw_upgrade.mts`.) The app then starts as on the last visit, with its own build.
  When the server cannot be reached (tried twice, half a second apart, unless the browser knows it is offline), or
  has not answered within 3.5 seconds (`SLOW_MS`: a weak connection, on a train); without a copy the page waits for
  the server as long as it takes, and so does a reload (the user asks for the server's page). The server's late
  answer is never kept: the copy stays the page last run. If it is of another build, the copy's build is marked
  replaced (`staleBuild()`, kept in the page's cache): the next slow start waits for the server rather than start the
  old build again (whose later parts are gone from the server), and the tab is told "A newer version of the app is
  there. Reload the page to use it." The mark goes once the server answers with the copy's build again. The page's
  request starts as the worker does, not once it runs (navigation preload, enabled when the worker takes over; the
  site's other pages are answered with it too). The copy must not fetch the files that keep their names
  (`config.js` in a local build, the add-ons' data) from the server, which may have a newer build than itself:
  a tab started from the copy gets those only from the browser's cache, as within the ten minutes above: the copy
  names its plain scripts and stylesheets with `?sw-offline` (fetched before the page runs, which waits for them: they
  are answered from that cache at once, whatever it holds, else not at all, never from the network), and the worker
  knows the tab by the browser (`resultingClientId`) or because the copy tells it (`data-offline-copy`,
  `apps/web/src/inline/updated.ts`: Safari before 16 does not say). A file it asks for later and not in that cache: once the
  server is reached, of the tab's build still, the tab is left to the network; of a newer build, the file is not
  fetched and the tab is told as above. That cache may hold a newer build's file, fetched by a tab of that build: the
  copy then runs with it, as a page from the browser's cache would. The start files are what the page names (MapLibre's worker among them, by its preload);
  the app's own workers (`lines-worker-<hash>.js`, `buildings-worker-<hash>.js`, `ppocr-worker-<hash>.js`,
  `yolox-worker-<hash>.js`) and the parts loaded later (the 3D view,
  Scan) work offline only if an earlier visit used them, and the worker kept them then. Someone who used the app
  before this worker came has a copy from the second visit after it (the first is still answered by the worker before);
  a first visit has one once the worker has started. The build stops when `index.html` names a plain script or
  stylesheet of the site in another shape than the copy can mark (`checkOfflineMarks()`).

### Libraries and models

The pages ask no CDN for anything: the libraries they load and the image models are published with the site.

- **Libraries** (`LIBRARIES` in `apps/web/scripts/build.mts`): MapLibre ("The map" below), three.js and onnxruntime-web, of
  the versions in `package.json`, are copied from `node_modules` into folders named by their content
  (`maplibre-<hash>/`, `three-<hash>/`, `ort-<hash>/`). Only the files used: three.js's module and the addons a module
  imports (with what they import); onnxruntime's WebAssembly runtime (`ort.wasm.min.js` and the `.mjs` and `.wasm` it
  loads). The pages' import maps name unpkg's addresses of three.js, which the build checks against the installed
  version and writes as `./three-<hash>/…`; the modules know onnxruntime's folder through esbuild's `define`
  (`__ORT_DIST__`) and resolve it against the page's address (the workers made from a `blob:` need full addresses).
  The build stops when a script or page it made still names unpkg, jsDelivr or Hugging Face (`checkNoCdn()`).
- **Models**: PP-OCRv5's detector and recogniser (`PPOCR_MODELS` in `apps/web/src/ppocr.ts`) and Scan's DINOv2
  (`data/stop-images/index.js` `model`) are Hugging Face's at a fixed revision, each with its SHA-256. The repository's
  release `models` holds those files, each named `<sha256>.onnx`; `apps/web/scripts/models.mts` downloads them from there
  when the site is built and checks them (a new model: `gh release upload models <sha256>.onnx`), keeps them in
  `node_modules/.cache/hf-models/` (the deploy keeps that folder between runs, keyed by the SHA-256s), and the build
  publishes them as `models/hf/<repo>/<rev>/<file>`. The page fetches them from there, checks the SHA-256 again and
  keeps them in Cache Storage (`modelBytes()` in `apps/web/src/util.ts`); a copy a page before kept under Hugging Face's
  address moves over instead of being downloaded again. YOLOX is in the repository (`data/models/yolox/`).
- The service worker keeps three.js's and onnxruntime's code once a page has used it, in a small cache of its own; not
  the models (the pages keep them).

### Installing the app

`index.html` links `apps/web/manifest.webmanifest`, so Chrome on Android offers to install the app and Safari on iOS adds it
to the home screen as "Santiago". The site is served from a sub-path (`/Santiago-de-Claude/` on GitHub Pages), so
every address in the manifest (`start_url`, `scope`, the icons) is relative to it. It has no `id`: a relative one
would be read against the domain's root, so the app's id is its `start_url`. Chrome needs a name,
`start_url`, `display: standalone` and icons of 192 and 512 pixels; the maskable one (the launcher cuts its own
shape) keeps the train inside the central safe zone, a circle of 40% of the width. The theme and background colour are
the light page's `#fcfcfc`; the page's `theme-color` follows the theme from there (`apps/web/src/theme.ts`).

`apps/web/icons/icon.svg` is the drawing; `apps/web/scripts/build.mts` renders the PNGs from it with `rsvg-convert` (librsvg).
Run it after changing the SVG and commit the PNGs.

### On a phone

The page is made for a phone first (Chrome and the Android WebView, 360–412 px wide; Safari on iOS):

- **44 px to tap.** A button drawn smaller (a chip, the clear ×, a round button in a sheet) gets an invisible
  `::after` around it, as far as the space beside it allows. Search results with a photo, the star and ↖ show the
  photo in place of the kind's icon below 401 px, so the name and address keep half the row.
- **No text selection by a long press** on buttons and on the map's markers (`user-select: none`): on Android it
  would open the copy bar over the map's own long press. Buttons have `touch-action: manipulation`, no wait for a
  double tap even where the zoom is forced on.
- **TalkBack** reads only what can be seen: the menu's buttons are `inert` while it is closed (they are only faded
  out), the time sheet is `aria-hidden` and `inert` while down. More in *Screen readers* below.
- **The keyboard** covers the page in Chrome (it does not resize it); the results list stops above it (`--vvh`,
  `keepResultsAboveKeyboard()` in `apps/web/src/main.ts`). In the Android app it resizes the page (and `vh` with it), so the
  list's own cap, half the screen, is half of the height without the keyboard (`--fullh`, taken while no text field
  has the focus): some six rows above the keyboard rather than three.
- **Dragging a sheet** measures its detents once, as the drag begins, not on every move (`apps/web/src/app/sheet.ts`,
  `apps/web/src/app/place-sheet.ts`).
- **A short screen** (under 520 px high: a phone held sideways, where the journey sheet stands beside the map under
  the search card; or the app in half of a split screen, where it is below it), the sheet's middle detent showed no
  journey. There, raised (`full`), it takes the whole column from the card's top and the card steps aside (`overSearch()`, `sheetOverSearch()`: `body.sheet-over-search`,
  and the card's children `inert`, so focus and TalkBack leave it at once); the list of journeys opens raised, also
  back from a journey. The low and middle detents stay below the card. Not under way (the progress pill stays), not
  while you type in the card, and back from under way the sheet comes down to the middle. Planned again in place, it
  comes down while it plans; a journey closed clears it. Turning the phone places it again. Under 700 px wide (split
  screen) the sheet is as wide as the window, so the map's buttons (menu, north, locate), which would stand over its
  header, step aside with the card. Checked in Chrome at 914 × 411, 780 × 320, 411 × 380 and 411 × 838.

### Screen readers

Audited in December 2026 in desktop Chromium's accessibility tree (what Chrome hands TalkBack), with a phone's
viewport and touch, light and dark. Not yet with TalkBack itself, nor VoiceOver. The rules the fixes follow:

- **Reading order.** The search card and the progress pill come first in `index.html`, before the map; they are drawn
  over it all the same (each has its own `z-index`).
- **Said, not shown:** `announce()` (`apps/web/src/announce.ts`) puts a sentence in one polite live region, `#srSay`. It says
  the number of search results once the list settles, why there are none ("No connection…"), every toast, and the
  walking direction stepped to. The toast itself is not a live region, and the sentence is put there already
  translated (`APP_LANG.say()`): TalkBack hears it once, not in English and then again in the app's language. It is
  given the English, never words the page's translation has already rewritten; a sentence of parts ("3 of 5.", the
  direction) is translated part by part, so the direction is the same translation as on the screen, not a new text
  sent with the names in it (`apps/web/tests/test_live_transit.mts`). A page that makes the rest inert (Settings, the
  introduction, the time sheet) leaves `#srSay` and the toast out, or they would be silenced.
- **Live data:** `apps/web/src/app/live-engine.ts` tells only what changes for an opened or followed journey: a ride 2 min or
  more later or earlier than last said, a new platform, a cancellation, a stop of yours left out. Each once, not at every poll, nor again when
  the journey is shown again, the live answers lapse for a while, or a poll names no platform
  (`apps/web/tests/test_app_journey.mts`). The header's urgent line is said the same way (`sayTripState()`, from
  `buildHead()`), as the header is no live region: "Next stop · get off" once a ride, under five minutes before (its `alightKey`, as the buzz),
  and "Off the route", "Missed …", "… is cancelled", "Not enough time to change" once each time one appears (not
  again as its distance or time moves on), again after it has cleared. Stop names in it are never sent to be translated.
- **Focus:** a sheet that opens takes the focus at its heading (`focusOn()`): a place's card, a list of places, the
  journeys, an opened journey (its heading is its lines: "Walk 15 min, Tram 7, S44"). Only when the focus is lost or
  already in that sheet, never away from a field being typed in, or from the place's pin pressed on the map. The time
  sheet takes it and gives it back; Escape closes it (as Back and a tap beside it do). A button drawn anew gets it
  back: in the journey's header found by what it does (`data-act`: the page's translation rewrites labels, and the
  bell's changes), else the heading, or the first button that can still be pressed (the last direction: Previous);
  a walking direction pressed in the list keeps it on its row; a place's row that is gone gives it to the list's
  heading.
- **The search list** stays open while the focus is on a button in it (☆, ↖, a category): TalkBack focuses a
  button as it presses it. A button that draws the list anew (×, Clear, "Set home", Cancel) hands the focus to the
  search box first: the button going with the focus on it would close the search and end setting Home. A row's name
  is its title and subtitle, by `aria-labelledby`.
- **No place names in an `aria-label`**: the page's translation sends labels to Google. Name by reference
  (`aria-labelledby`, `aria-describedby`), or with words a screen reader reads but the eye does not (`.sr-only`,
  `kSaid()` in `apps/web/src/app/sheet.ts`). An `aria-label` on a plain `span` is not read at all.
- **Signs are said as words**: a delay drawn "+3′" or "+3 min" is read "3 minutes late" (`lateMark()` in
  `apps/web/src/dom.ts` for the departure boards, `kDelay()` in `apps/web/src/app/sheet.ts` for the trips); TalkBack would say "plus 3
  prime". A level's "−1" is read "minus 1".
- **Small grey text** (`--bar-secondary`) is `#6c6c70` in the light theme: 4.5:1 on the grey rows.

What this did not cover: the map's own content (stops, platforms and their departure boards are drawn in the canvas
and need a tap; the map is one region named "Map"), the 3D station view, the AR and Scan cameras, and the add-ons'
own pages beyond their list. Place names are read in the app's language: their own (German, French, Italian) is not
known per name. The page cannot be zoomed (`user-scalable=no`, for the map's own pinch); Chrome's "Force enable
zoom" overrides it.

### Larger font sizes

The [native Android app](../apps/android/README.md) uses Compose and the system font scale. In Classic,
`WebActivity` applies the Android font size as WebView text zoom. The text
grows, but `px` and `em` lengths do not, so a column sized for "05:04" cut it to "05:0" at 200 %. `ch` and `lh`
grow with the text, by the font that has loaded (not to the pixel). `apps/web/src/inline/text-zoom.ts` puts the zoom on the
page's root as `--tz` (2 at 200 %), measured on a 16 px probe (a desktop browser's larger default font size, which
px text does not follow, does not count) and kept up to date when the font size changes while the app is open. From
115 % the root has the class `big-text` (a few crowded rows give way: the ticket button becomes its icon), from 150 %
also `data-big-text`. A width that must hold its text is `calc(46px * var(--tz, 1))` (the trips' time and
platform columns, a stop's card and its times), a height at least a line (`max(20px, 1lh)`), and what needs a second
line at big text gets it under `:root[data-big-text]` (a trip's "Leave in 5 min +1 min"). At the normal size all of
these are their px. Checked on the Android 17 emulator at 130 % and 200 %: the trips, a stop's card, search.

### Remove animations

Android's "Remove animations" (Accessibility) reaches the WebView as `prefers-reduced-motion: reduce`. MapLibre then
jumps instead of flying (its own check, for every `easeTo`/`flyTo` not marked `essential`); the page's CSS turns its
slides into fades or nothing: the menu's buttons fade in and out at their places, the toast and the journey's pill
appear where they stay, the journey sheet and the settings pages do not slide, the time sheet, the place sheet and an
event's page fade in, the event cards on the map fade rather than grow, the ring round your position and the
skeletons stand still (`index.html`, the `prefers-reduced-motion` blocks); the introduction steps by "Next" ([onboarding.md](onboarding.md)) and the 3D
view's walk goes step by step ([station3d-solid.md](station3d-solid.md)). Checked in headless Chrome with the
media feature emulated: opening the menu, planning, a journey, Start and closing start only fades.

### Tested on Android only

The quality-of-life changes of December 2026 were made with Android in mind and tested only there: Chrome and an
Android app wrapper around the site, on an Android 16 emulator. They are ordinary web changes, not Android code, and
should work elsewhere, but no iPhone or desktop browser has been tried. They are:

- ↖ beside a search suggestion, which puts its name in the box to type on ([search-history.md](search-history.md)).
- Two fingers: a pinch zooms without turning the map, a deliberate twist turns it, and Settings › Map and display ›
  *Turn the map with two fingers* switches turning off ([journeys.md](journeys.md)).
- `appUrl` in `config.js`, the address shared journeys point to when the page itself runs elsewhere (an app wrapper
  at `https://localhost`).
- The phone fixes in *On a phone* above: 44 px tap areas, no text selection by a long press, the closed menu
  hidden from TalkBack, the trip card's chips wrapping, sheets measured once a drag.

## Modules

- A module imports what it uses from the module that has it, with the file's extension
  (`import { SETTINGS } from './settings.ts'`), and types the same way (`import type { Journey } from
  './engine-journey.ts'`). A module's API is what it exports; its type is the type of that export
  (`typeof SETTINGS`), not a second copy.
- What is loaded on first use is loaded with `import()`, through `load()` (`apps/web/src/lazy.ts`), so it stays out of
  `sand.js` and can be asked for again: `load(import.meta.url, () => import('./station-view.ts'))`. A browser
  remembers a module that failed to download until the page is reloaded, so `load()` first fetches the part's files
  and runs `import()` only when they are all there; a part that failed (no connection, a background preload) is
  downloaded again the next time, and a part is loaded once however many callers wait for it. Which files a part
  needs, the build writes into each page (`<script type="application/json" id="bundle-files">`, from esbuild's
  metafile). The build stops if an `import()` in its output does not go through `load()` in that shape.
- Only type syntax that can be erased: annotations, `interface`, `type`, `as`, `!`, generics. No `enum`, no
  `namespace`, no parameter properties (`erasableSyntaxOnly` in `tsconfig.json` reports them). Node runs the
  modules as they are for the tests.

### The order things start in

`apps/web/src/main.ts` imports the modules beside the page's own (settings, the introduction, the engine's client, …) in the
order the page has always run them. Each does its work as it loads (the settings page builds itself, the
introduction opens on a first visit), so each imports only modules above it in that list, or modules that do
nothing as they load (`toast.ts`, `theme.ts`, `map-style.ts`). A module that needs something of the page's own
parts gets it handed over instead: the map's style follows the theme through `onThemeChange()`, the fare optimizer
add-on gives `pricing-history.ts` its Trip history switch (`keepTripsWhen()`).

The add-ons (`apps/web/src/extensions/`) start last: `startExtensions()`, once every part has started, so each add-on finds the
extension points it puts its buttons into ready. On a plain visit they wait for the first map view to draw
(`firstView`, `apps/web/src/app/overlays.ts`), as the platform data and the overlays do, unless the page is touched first. How they are made and what they may use: [extensions.md](extensions.md).

The engine's client waits for the first map view too: `apps/web/src/engine.ts` sends the meta's request as the page starts,
but the client that reads it (`apps/web/src/engine-rpc.ts`: Connect, protobuf's runtime and the schema's descriptors) loads
then, or at the first call before it. So nothing the page starts with imports `@connectrpc/connect`,
`@bufbuild/protobuf` or `apps/web/src/gen/kante/v1/engine_pb.js` (the bundler would load all of it with the page): the enums
come from `engine_api.js` through `apps/web/src/kante-api.ts`, the status codes from `apps/web/src/kante-api.ts`. The build fails if
any of it is among `main.ts`'s first files (`checkInputs()`, `apps/web/scripts/build.mts`).

The indoor router (`apps/web/src/station-route.ts`) waits for it too (`Station3D.fetchRouter()`): the first route then finds it there. What
the start needs to know of a station's key is in `apps/web/src/station-layout.ts`; the build fails if the router is among the first files.

The page's own parts, `apps/web/src/app/`, import from each other both ways (the sheet draws the journey, the journey redraws
the sheet), so the order they load in follows their imports and is not fixed. That is why none of them does anything
as it loads beyond making its own elements and objects: what each does when the page starts (listeners, the first
requests) is in its `start()`, and `main.ts` calls those one after the other. A new listener or first call goes into
its part's `start()`; a new part with one gets its `start()` called in `main.ts`, where it has to run. `map.ts`, which
imports nothing of the page, makes the map as it loads.

### State that several parts change

A module's `let` can only be assigned inside that module. What more than one part of the page sets is in
`apps/web/src/app/state.ts`, as properties of a few objects: `journey` (the journey on show and its plan), `sheet`,
`tracking`, `searchState`, `popup`. `journey.conn = …` works from anywhere. State that only one part sets stays in
that part, exported when others read it. `state.ts` touches nothing of the page, so the tests import it as it is.

### When a piece is missing

A module that throws as it loads stops every module that loads after it, so none may: what it reads of a plain
script (the event data, `config.js`, the station index, `translate.js`) may be missing, and is read with a guard.
A missing data file costs only what it holds. What the page cannot do without is maplibre (no map, as before; the
page's script imports it) and the page's script itself; without that, the first visit's cover still goes (`apps/web/src/inline/early.ts`).

Those two cannot be done without, so the page says so instead of showing a search card over an empty map
(`apps/web/src/inline/start-guard.ts`, the words in `apps/web/src/start-failure.ts`, the look `.start-failure` in `index.html`):

- **A browser too old**: the app and MapLibre 6 are written with syntax that Safari reads only from 16.4 (lookbehind in
  regular expressions, `static {}` blocks in classes), so an older iPhone cannot read the page's script at all. Tried
  first thing in the `<head>`: a full-screen message (`role="alert"`) to update the system or the browser, without a
  Reload button. Only a `SyntaxError` counts, not a Content-Security-Policy that forbids `new Function`. The build
  writes `start-guard.ts` in ES2015, so that those browsers read it.
- **No WebGL 2** (MapLibre throws as the map is made: a blocklisted GPU, hardware acceleration off): checked
  next (the probe's context is given back at once), or, where a picture of the map is kept (`map-picture`: this phone has
  drawn one), only if the page does not start, as the check holds back the first frame. The same kind of message, that the browser cannot draw the map,
  with what to try. For both, `early.ts` then starts nothing (no location prompt, no map
  files fetched ahead), and the message stays whatever `main.ts` throws after it.
- **The page's script did not finish its start-up**: `main.ts` sets `data-started` on `<html>` as the last step of
  its start-up. A module runs before `DOMContentLoaded` (a slow download only delays the event; nothing it imports
  awaits at the top, which `apps/web/tests/test_start_failure.mts` checks), so if it is not set then, the script threw as it
  started, or it or a file it imports (MapLibre too) did not load: "Something went wrong" with a Reload button. A
  script that did not load goes to `scriptFailed()` (`apps/web/src/inline/updated.ts`) first: while that finds out whether a
  reload brings it (`data-recovering` on `<html>`) nothing is shown, and when it does not reload (offline, already
  reloaded once, the files still fail) it tells the guard (`startGaveUp()`), which shows the message then. Not for the
  stations' two index scripts: the app starts without them, so a failed one reloads the page once at most and neither
  shows the message nor holds it back.

Either way the app's `<body>` is hidden behind it (`data-start-failure` on `<html>`), so neither a screen reader nor
the keyboard reaches the dead page, and the focus goes to the Reload button, else the heading. Errors themselves are
not listened to: a browser extension's, a cross-origin script's or one after the start says nothing about whether the
page started. An error after `data-started` (a part that fails later) shows nothing here. The build stops if
`main.ts` no longer sets `data-started` or `index.html` runs `start-guard.ts` after `early.ts` (`apps/web/scripts/build.mts`).

Written in English, German, French and Italian (the app's language setting, else the browser's, else English): the
script runs before `translate.js`, so these messages do not go through it.

## The map

MapLibre GL JS 6 is published with the site: the build copies its files of the version in `package.json`
(`node_modules/maplibre-gl/dist/`: the library, its worker, the stylesheet, their source maps) into a folder named by
their content, `maplibre-<hash>/`, so they come over the page's own connection, not a second one to a CDN that a phone
would first have to open (some three round trips before the first byte). The modules
`import * as maplibregl from 'maplibre-gl'`; the build writes the folder's address into each file of the bundle
(`localMapLibre()` in `apps/web/scripts/build.mts`: `./maplibre-<hash>/…` from `main-<hash>.js`, `../…` from `chunks/`; no
import map, which Safari has only from 16.4). `index.html` names unpkg's addresses of that version for the preloads
and the stylesheet, which the build checks against the installed one and writes as the folder. MapLibre 6 needs WebGL
2 and, for its syntax, Safari 16.4 (iOS 16.4) or later.

The `<head>` starts what the first map needs before the page's script has downloaded (`apps/web/src/inline/early.ts`): the
location, the style, and MapLibre's worker (preloaded in `index.html`: MapLibre starts it only once the map is made,
from its address next to the library, which the browser's cache then has). Once MapLibre's own file is in (until then the
connection is needed for the code), it fetches the tiles of the view the map draws first (where the first location
fix puts it, at zoom 15, else where the user was last time, at 15, else Bern at 13: `apps/web/src/map-style.ts`), the icon
sheet and the fonts of the labels (`apps/web/src/tilejson.ts`). These requests are the same as MapLibre's, so its own are
answered from the browser's cache, or join them while they are on their way. Safari, and every browser on an iPhone,
does not join a download on its way but downloads the file again, so there only the fonts are fetched ahead (the map
asks for them long after they have come). Nothing is fetched ahead when the address opens the map elsewhere (a link,
`?walk=`, a layer open before a reload), on the introduction, or when the service worker already answers the map's
files (a later visit); only the tiles of sources a shown layer draws (the dark map hides the relief). Once those are
in, and only when the first tiles were among them (not on an iPhone or in Safari, in the satellite view, from a link
or the introduction, or with the service worker), it starts the platforms' download too, which the page takes over
later (`EARLY_PLATFORMS`, see [stop-positions.md](stop-positions.md)). `tools/perf/benches.mjs map-load`
measures how long the first map takes to be drawn (see its header). `tools/perf/phone-map.mjs` measures
the map and a planned route as on a phone, on first and later visits ([map-performance.md](map-performance.md)).

When the style's early request fails, `apps/web/src/app/overlays.ts` asks again at once. If that fails too, it says "Map could not
be loaded" and goes on asking after 2 s, 4 s and so on up to a minute apart, and as soon as the phone is back online,
until a map is drawn; the overlays then come back with it. A view picked meanwhile goes first. A style that stops
arriving for 20 s counts as failed (`apps/web/src/steady-fetch.ts`).

The base map is swisstopo's: vector tiles up to zoom 14 (each up to ~220 kB zipped in a city centre), which MapLibre
scales beyond that (`zoomLevelsToOverscale: undefined`, `apps/web/src/app/map.ts`: by default it cuts them into zoom 15–16 tiles, reading the whole tile again for each). The normal
and the satellite style are fetched with their tile sets written in (`apps/web/src/tilejson.ts`), so both ask for the same
tile addresses. The map does not check its styles against the style spec (`validateStyle`, `apps/web/src/app/map.ts`):
it saves ~80 ms of the first view at 4x CPU slowdown. So on the site a mistake in a layer the app puts into the
style is not reported as a style error: MapLibre draws what it can, or throws where the mistake is used. A build
that is not a release (`npm run dev`) still checks them (`__CHECK_STYLES__`, `CHECK_STYLES`), so such a mistake shows while working on it. The same goes for the filter of a
query the app makes at every settle (`xray.ts`), which MapLibre checks by copying the whole style. `apps/web/src/sw/sw.ts` keeps
swisstopo's tiles, satellite photos, fonts and styles in the browser's Cache
Storage: tiles are answered from there without the network (refreshed in the background once a week old), the
rest is refreshed on every use; each cache has a limit on its number of files. On a first visit the worker starts
after the map, so that visit's tiles are only in the browser's own HTTP cache; later visits use the worker. It also
keeps the app's own files named by their content (`main-<hash>.js`, `chunks/…`, the workers, MapLibre's
`maplibre-<hash>/` with its stylesheet: "Files and deploys" above), and in caches of their own the data named so (`platforms-<hash>.bin`, `shelter-<hash>.js` and `station-buildings-<hash>.bin` in a small
one, the stations' layouts and the app's languages in their `…-<hash>/` folders in a larger one), and
answers them from there without the network, not even the check the browser's cache makes once its ten minutes are
up: a name is only ever that content, and a page names the files of its own build, so builds never mix. A file
still in use is moved to its cache's end (deleted and stored again: `touch()`) at most once a day, and only once it is no
longer among the newest half of what the cache may hold, long before the limit reaches it. Moving all of them at the first
start of a day wrote 3 MB and often cost the kept page. With the device's storage full, the files stored first go first. Each is kept
only as the type its name says (JavaScript, JSON, …), never a page a server sends in its place. The page itself
always comes from the server when it can be reached; the worker keeps its last copy for a start without a connection
("Files and deploys" above). It leaves every other request to the browser as without it (but the site's files a tab
started from that copy asks for: only from the browser's cache; and just after the worker starts, until it has read
which tabs those are, the site's requests go through it unchanged): the site's own stylesheets and the data that keep
their names stay the browser's, so a new version of the site is never held back. Raise `VERSION` in it to start with
empty caches.

A camera move with `padding` (`easeTo`, `flyTo`, `jumpTo`: the place card, the locate button, a step) leaves that
padding on the map, and every later move without one is placed within it. `fitBounds` and `cameraForBounds` add their
own `padding` to it: after a place's card a journey's fit asked for more room than the screen has, and MapLibre left
the map where it was ("Map cannot fit within canvas", only in the console). Give a fit `absolutePadding: true`
(MapLibre 6.19): its `padding` then replaces the map's own, which becomes that padding, so no older padding (a
place card's, a side panel's from before the phone turned) is left on the map for later moves. The fit's own padding
does stay, so when the journey ends (`endJourney()`) or a line's vehicles close (`closeLine()`), `dropPadding()` in
`apps/web/src/app/map.ts` sets it back to none, keeping the view: the place in the middle of the whole map becomes its centre.

## Time

Timetables are in Swiss time, so the app shows and takes every time and day in it (`apps/web/src/swiss-time.ts`), whatever
zone the phone is set to: "08:12", "Tomorrow" and the time picker's fields are Swiss for a visitor whose phone is
still on New York time. Opening hours are read on the Swiss wall clock too. The Swiss wall clock is worked out
from the rules (CET, CEST from the last Sunday of March to the last Sunday of October), not with `Intl`: the
browser loads its time zone and locale data at the page's first `Intl` formatter, ~40 ms of the start at 4x CPU
slowdown. Once the first map view has drawn, `checkSwissRules()` compares the rules with `Intl`; should the zone's
rules change, `Intl` answers from then on. `node apps/web/tests/test_clock.mts` compares them from 1990 to 2110.

Anything timed against the timetable (journeys, countdowns, where a vehicle is, departures) asks `apps/web/src/now.ts` what
time it is, not `Date.now()`. That clock (`apps/web/src/now.ts`) is the phone's, with two exceptions:

- the simulated clock of developer mode or `?clock=` (kept in `sessionStorage` for the tab). Every request to the
  engine then carries that time (`time` or `t`; `apps/web/src/engine.ts`), and the live vehicles are polled instead of
  streamed, since the stream has no time of its own. Starting or ending it reloads the page;
- a phone clock more than 20 s off the engine's: every answer's `Date` header is compared with when it was asked
  for, and the engine's time is used, until the two are less than 15 s apart (so one about 20 s off does not switch
  to and fro).

Intervals measured on the phone (how old a GPS fix is, caches, retry pauses) stay on `Date.now()`.
`apps/web/tests/test_clock.mts` tests both modules, also run with `TZ=America/New_York`.

## Geometry

Points on the map are measured with `apps/web/src/geo.ts`: distances, bearings, a line measured once along its length (`cumKm`)
and the point at, the cut at or the projection onto a distance along it, a flat frame in metres round a point, and the
tiles and metres per pixel of Web Mercator. Flat geometry in metres (in a ring, the distance to a segment or a line, a
line measured in metres, and `SegmentGrid` for the segments near a point) is in `apps/web/src/geom2d.ts`. Both are pure and
tested by `apps/web/tests/test_map_geometry.mts`.

One Earth: a sphere of 6371 km, for great circles and flat measures alike. The station models are the exception: their
x/y were written with 111 320 × cos(lat0) m a degree east and 110 540 north (`data/stations3d/SCHEMA.md`), so they are read
with `stationFrame()`, never with `localFrame()`.

## Globals

`window` holds only what is used from outside the bundle:

- the generated data files and `config.js`, plain scripts that put themselves on `window` (`MAP_PLACES`,
  `STATION3D`, …; the events' `BERN_EVENTS` & co. once the events add-on has run them), and the callback
  the stop images' tiles call when they load (`STOP_IMAGES_TILE`);
- `APP_LANG` from `translate.js`, which runs before the bundle;
- `EARLY_GEO`, `EARLY_STYLE`, `EARLY_PLATFORMS` and `scriptFailed` from the scripts in the `<head>` of `index.html` (the location and the
  map style, started before anything else has loaded; what to do when the page's script did not load), and
  `SOLID_READY` on `apps/web/station3d-solid.html`;
- `map` and `showDestinationJourney`, used by the [original pitch recording scripts](https://github.com/justmycode37/Santiago-de-Claude/blob/491dfc228b0b6141003b685bd9db367be5494287/archive/README.md#earlier-snapshots).

`apps/web/src/types/` holds the types of those globals and the ones no module owns (the engine's are generated from its schema
into `apps/web/src/gen/`): the generated data's format, the libraries the pages load (all published with the site: see "Libraries
and models") and
what the browser's own types lack (`app.d.ts`).

A type error never blocks a build or a deploy; `npm run check` and the workflow's check job report it.

## Data the apps share

Each is kept once. Where an app needs it in a form of its own, `npm run shared` (`tools/shared.mts`) writes that copy; the copies are
checked in, never edited by hand, and `npm run check` fails when one is not what its source makes.

| Data | The one copy |
|---|---|
| line colours | `apps/web/src/line-color-data.ts` |
| what is over each boarding point | `engine/rust/crates/answer/src/shelter.json` (built into the engine; `data/stops/shelter.js` is a copy) |
| stops and platforms | `data/stops/platforms.js` |
| events | `data/events/bern-events.js`, `data/events/community-programmes.js`, `data/events/swiss-workshops.js`, the list in `apps/web/src/extensions/events/index.ts` |
| which stations have a 3D model or a layout | `data/stations3d/` |
| the stations' buildings | `data/map/station-buildings.json` |
| the colours both apps have (accent, page, tile, line, ink, alert …) | the two blocks at the top of `apps/web/styles/shell.css`; the iPhone's others are its own (`Palette.swift`) |
| German, French and Italian | `shared/i18n/`; the iPhone's catalog takes what it has the same text for (`apps/ios/scripts/build-string-catalog.mjs`, which needs a build of the app, so it is not checked) |

Which journeys are shown and in what order is for the engine to say, alike for every app that asks it to (the website and the iPhone app do): [journeys.md](journeys.md).

## Outside the site

- `tools/*.mts` are the data builders, `apps/web/tests/` the tests. Node runs them as
  they are: `node tools/build-map-places.mts`. They import the app's modules directly
  (`import { StationRoute } from '../apps/web/src/station-route.ts'`). `apps/web/tests/test_walkrefine.mts` imports
  `apps/web/src/app/routing.ts` with the parts of the page it imports stubbed (`node --experimental-test-module-mocks`,
  as `npm test` runs it).
- They have their own type checks: `tools/tsconfig.json`, and `tools/tsconfig.page.json` for the few that import a
  module of the page that uses the DOM (with the DOM's types, which clash with Node's elsewhere).
- `npm run search-eval` scores the search bar against about 2,100 queries for real targets, offline, from
  recorded answers of the sources (`tools/search-eval/`, [its README](../tools/search-eval/README.md)).
- `tools/perf/` holds benchmarks: `kante.mts latency` times the Kante engine's calls as the app makes them, and
  `kante.mts plans` plans ten trips the app's way and keeps the answers, to compare two engine builds
  (`engine/docs/ARCHITECTURE.md`, API); `kante.mts boards` builds the app's departure boards with and without the
  engine's top-ups and compares them byte for byte.
- `node tools/perf/kante.mts station-route` runs the station router (`apps/web/src/station-route.ts`) on every station model
  from cold and prints its times and a hash of all its answers; `SRC=<another station-route.ts>` runs that one, so a
  change that should keep the routes can be checked against the code before it; `WARM=1` makes each model ready with
  `StationRoute.warm()` first, as the page does while a trip is planned.
- `node tools/perf/interaction.mjs <url> [runs]` times the page once it is open, in headless Chromium: keys typed
  into the search to its rows (and the requests each text made), a tap on a destination to its journey on the map,
  and frame times while the map pans, zooms and tilts; with `--only board,place,follow` also a tap on a platform
  dot to its departures (`board`; taps at least 0.6 s apart, as closer ones are a double tap, which tilts the map), the place sheet from a search, a pin and a row (`place`), and following a journey
  (`follow`: Start, then a GPS fix every second along the way at 4× CPU slowdown, and 20 s without; the page's time,
  redraws and changes to the page per second; it runs at a fixed time of day, `?clock=`). The requests to other
  sites are recorded once with their times and replayed after that with the same delay (`--fast`: none; `--live`:
  the real sites, nothing recorded). `--only search,journey,map` (the default), `--key <ms>` (between two keys,
  90), `--throttle` (CPU 4× slower), `--prof` (where the time went), `--json <file>`. It needs playwright-core and its Chromium: `PLAYWRIGHT_DIR` (where its
  `node_modules` is, `~/perf-bench`), `CHROME` (the browser); `REPLAY_DIR` is where the recordings go, `QUERIES`
  (`Bern,Zürich HB`) replaces the texts typed, `DEBUG=1` shows the page's console.
- `npm run format` gives all code its form, in every language (`npm run format -- swift` only one): Biome for TypeScript, JavaScript and
  CSS, rustfmt, SwiftFormat, ktfmt, google-java-format, Ruff and shfmt, each at one version for all (`tools/format.mts`). GitHub says when
  something is not in that form. The settings change only where lines break, never what the code says. Left as they are: Gradle, PowerShell,
  Metal and the one C++ file, too few for a formatter of their own.
- `npm run check` checks all of it: the types of the app, the other pages, their build, the tests and `tools/`, the copies of the shared data, and that every file is in a place
  [repository.md](repository.md) names.

Still JavaScript, on purpose: the generated data files, `apps/web/config.example.js` (a template for `config.js`, which the
page loads as it is) and the engine's playground page (`engine/rust/playground/`, served by the Rust server without
a build).

## Moving a branch from before the modules

- A change to a file of `apps/web/src/app/` merges into the file without the number (`apps/web/src/app/66-pill.ts` →
  `apps/web/src/app/pill.ts`). A top-level statement that does something (a listener, a first call) goes into that file's
  `start()`.
- A variable of `state.ts` is now a property: `journeyConn` → `journey.conn`, `jFocus` → `sheet.focus`,
  `activeField` → `searchState.field` (`state.ts` has them all).
- What came from `window` or another file's top level is imported now: the type checker names what is missing.
- A new script: a module imported where it is used (`import()` if it is needed only now and then), not a
  `<script>` tag.
