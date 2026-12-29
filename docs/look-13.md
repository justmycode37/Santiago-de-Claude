# The new look (the web app after version 13 of the iPhone app)

It is what everyone has. `?look=old` goes back to the look before it, which is still there whole, and `?look=13` returns;
either is remembered on the device (`look` in [storage.md](storage.md)) and taken off the address, so no shared link carries it.
`apps/web/src/inline/look.ts` sets `<html data-look="13">`, asks for the stylesheets and gives the browser's bars their colour before the page
is drawn; `apps/web/src/main.ts` then starts `apps/web/src/shell/frame.ts` in place of the home sheet (`apps/web/src/app/home.ts`),
through `apps/web/src/shell/start.ts`: if the frame does not load, a message stays with Try again (or Reload after an update) until it is there. With the old look no
file of the new one is loaded.

**To go back for everyone**, change one line, `DEFAULT_LOOK` in `apps/web/src/shell/look.ts`, to `LOOK_OLD`, and publish. Who chose a
look with `?look=…` keeps it. `apps/web/tests/test_look.mts` says what the default is and has to be changed with it.

**What people had stays theirs.** Both looks read the same storage. Only one setting depends on the look: the live vehicles
are on from the start for someone without saved settings, as in the iPhone app (`apps/web/src/shell/look-settings.ts`); saved settings are left
alone, and with the old look they are as they were.

**Its stylesheets** are two files named by their content: `look-shell-<hash>.css` (`apps/web/styles/shell.css`, before the page's own
rules) and `look-pages-<hash>.css` (`search13`, `map13`, `now`, `explore`, `trip`, after them). `index.html` has a marker
for each, where `apps/web/src/inline/look-css.ts` writes the `<link>` while the page is read: nothing of the new look is ever seen
without its styles. If one cannot be loaded, that visit has the old look, whole (`lookIs13()`), and
changes no setting.

**Without a connection**: the list `look-files` in `index.html` (written by the build) names these stylesheets and the
scripts the new look starts with. The service worker keeps them with the page, so its copy starts in either look.
The worker before an update does not know these styles, and Chrome fetches the new one only some ten seconds after the
page: who closes the first visit after an update sooner, and next starts without a connection, has the old look for
that visit, whole. A copy kept without the look's files is answered all the same, marked `data-look-lost`, which means
the old look (`markCopy()` in `apps/web/src/sw/sw.ts`). `tools/look-offline.mjs` tests it in WebKit and Chrome: a first visit, an update in place, phone and desktop.

## How it starts

What the first page needs comes first; the rest waits until it is seen or the page rests.

- `apps/web/src/inline/look.ts` stands before the first stylesheet of `index.html` (a script waits for the stylesheets before it) and
  asks at once for the look's styles, the frame, the map's part and the engine's (`LOOK_FIRST` in `apps/web/scripts/build.mts`).
- On a phone Now lies over the map: the stops (`platforms.bin`), which its departures need, come before the map's tiles
  (`apps/web/src/inline/early.ts`), and the engine's part does not wait for the map's first picture (`apps/web/src/main.ts`).
- **The first picture** on a phone and in between is the frame of Now with nothing in it, written into the page by the build
  (`apps/web/src/shell/still.ts`, `apps/web/src/inline/still.ts`) with the frame's own classes. Nothing in it can be tapped or is read out, and
  `frame.ts` takes it away. It is left out on the desktop, where another page or a link opens, and in a language whose words
  the app has to fetch. **Whoever changes the frame's strip, tabs or title changes it there too.**
- **What stands on the map in 3D** (land, houses, trees, landmarks, vehicles) is asked for once the map is seen, or a second
  after Now has its departures, so that it is there when the map is opened; after ten seconds in any case. Whoever adds to it
  asks `when3dWanted()` (`apps/web/src/app/map13-pace.ts`).

`tools/perf/look13-start.mjs` measures it, both looks in turns on recorded answers (`--cold`: first visits only, six seconds each).

## The frame

- **One map.** `#map` fills the window and is made once. The pages Now and Explore lie over it and only show and hide.
- **Pages** (`apps/web/src/shell/pages.ts`): `go('now' | 'map' | 'explore')`, `currentPage()`, `onPage(fn)`. Back leads to Now.
- **Three sizes**: `phone` up to 699 px and `between` up to 999 px have the symbols at the foot with the strip above
  them, and the menu slides over the page. On a `desktop` that menu is the sidebar (`apps/web/src/shell/menu.ts`): no bar, no edge,
  the page runs on under it and is blurred more the further left (`menu-veil.ts` makes the shape from where the words
  stand). The two lines fold it away (`data-sidebar="open|folded"`, remembered; below 1084 px it starts folded).
- **Beside a column the sidebar is only its icons** (`data-sidebar="narrow"`, `sideOf()` in `pages.ts`): on Now, and on any page
  while something of the app is open (`data-busy`). The column then stands at the window's edge. Under the mouse, with
  the keyboard on it or held by the two lines the sidebar opens over the page (`apps/web/src/shell/side-over.ts`): `--content-left`
  and the map stay as they are. The remembered choice is not touched. The three tools at its foot do not open it: they
  are whole buttons already, and would move away from under the mouse.
- **The desktop's row**: strip, where I am, layers, 54 px high, 420 px wide in all, at `--content-left`; the compass beside
  it. It stands still between Now and the map. Where something is open that reaches the top, its place is taken and the
  buttons stand right of it, in the same order and as far apart (`--l-open`, its width). Below it (`--l-below`) is what is open, `--l-column` wide. The buttons'
  places are in `apps/web/styles/shell.css`; what they do is in `map-buttons.ts`.
- **The sidebar's plus** grows into "New trip" under the mouse or with the keyboard on it; a click opens the trip at once.
- **Over a photo** the sidebar's words are white: what a page shows as `.look-cover`, and the satellite map.
- **On `<html>`** for the styles: `data-look`, `data-page`, `data-size`, and `data-busy` while something of the app
  needs the map or the window (a journey, a place, the search: `BUSY`). The page steps aside until it closes.
- **Room for the map**: `apps/web/src/app/map-space.ts` says how much a sheet or the column covers. The frame sets it; the
  camera reads it.
- **Colours**: the two blocks at the top of `apps/web/styles/shell.css`, light and dark, and nowhere else. The app's older names
  (`--navy`, `--sun`, `--surface` …) point to them, so its sheets, the settings and the station view follow.
- **Where content begins at the left**: `--content-left`, on `<html>`: 0 on a phone and in between; on a desktop 252 px beside
  the sidebar, 76 px while that is folded or narrow. Everything that stands on a page starts there.
- **Corners** are Apple's continuous ones: `border-radius: var(--corner-24); corner-shape: var(--corner);` (6, 8, 10, 14, 16,
  18, 20, 22, 24, 26, 28, 30). The curve lies within 0.1 px on the iPhone's; without `corner-shape` it is the plain radius.
  Capsules and circles keep their `border-radius`.
- **Type**: `font: 600 var(--type-20);` gives the iPhone's size and line height (34, 28, 22, 20, 17, 15, 13, 12).
- **The levels of a station on the map**, their picker and the list behind "Stations in 3D": [station-levels-web.md](station-levels-web.md).
- **The 3D station view**: what is drawn in `apps/web/src/station3d-colours.ts` (the iPhone's `StationLook.swift`), its sheet and signs at the end of `apps/web/styles/station-view.css`.
- **Greys**: `--l-tile`, `--l-quiet`, `--l-chosen`, `--l-line`, `--l-small` (second text), `--l-faint` (third), `--l-fill`,
  `--l-fill-soft`. Red `--l-alert` and orange `--l-warn` only for late, cancelled, tight.
- **Symbols**: `apps/web/src/shell/icons.ts`, drawn for the web. Apple's own may not be used here.

## Which file belongs to which piece

| Piece | Files |
| --- | --- |
| Now | `apps/web/src/shell/now*.ts`, `apps/web/styles/now.css` |
| Explore | `apps/web/src/explore/`, `data/explore/` (photos and lists), `apps/web/styles/explore.css` |
| Search and keys | `apps/web/src/shell/strip.ts`, `apps/web/src/shell/keys.ts`, `apps/web/src/shell/search*.ts` |
| Connections and journeys | `apps/web/src/shell/trip.ts`, `apps/web/styles/trip.css`, `apps/web/src/app/sheet*.ts`, `apps/web/src/app/pill.ts` |
| The map's look | `apps/web/src/app/map13*.ts`, `apps/web/styles/map13.css`, `terrain.ts`, `buildings.ts`, `overlays.ts`, `xray.ts`, `apps/web/src/shell/map-buttons.ts` |
| Vehicles and landmarks | `apps/web/src/app/model-*.ts`, `models-worker.ts`, `fleet.ts`, `traffic.ts`, `vehicle-track.ts`, `vehicle-meet.ts` (`docs/models-3d.md`) |
| Shared: ask first | `index.html`, `apps/web/styles/shell.css`, `apps/web/src/main.ts`, `apps/web/src/shell/frame.ts`, `pages.ts`, `menu.ts`, `icons.ts` |

Each page's file has one entry, `start(host)`, called once by the frame; `strip`, `keys` and `trip` have `start()` as
well. A piece with its own stylesheet is in the build's list (`look-pages.css` in
`apps/web/scripts/build.mts`), and puts `:root[data-look]` before every rule.

`data/explore/` is made by `node tools/explore-from-ios.mts` (macOS) from the iPhone app's lists and photos; how the page works: [explore.md](explore.md).

## A journey, and following it

The app's own sheet, engine and steps (`apps/web/src/app/sheet*.ts`) with another head, foot and place. They meet in one object,
`TRIP.look` (`apps/web/src/shell/trip-seam.ts`), which is empty without the switch.

- **To open one**: `openJourney(journey, from)` in `apps/web/src/shell/trip.ts`, from the list (`'timetable'`) or from Now (`'now'`):
  Back leads there again. It is a layer like the rest (`apps/web/src/layers.ts`), so a reload and the browser's Back keep it.
- **`data-trip` on `<html>`**: `page` (phone and in between: a page of its own with Back and "Show on the map"), `open`
  (half a sheet over the map, or the desktop's column), `follow`.
- **Followed**: the trip on one line at the top, below it what to do now, below that the whole journey, which goes along
  until a finger moves it and again half a minute later. The half sheet is the lowest (`trip-heights.ts`).
- **The foot** (`trip-foot.ts`): one filled button with what to do next, the rest as round ones and under •••.
- **On the map** (`apps/web/src/app/map13-route.ts`, see The map): rides without a dark outline, walks as grey dots, below the
  ground too (`xray.ts`); lines without a colour of their own are petrol (`lineColor`).
- **Sizes** are the iPhone's: 54 px for the time, 40 px for the strip with its middle at 14, a line of 10 px.

## The map

After the iPhone's map: whitish by day, grey-black by night, in 3D from the start. `map13.ts` starts it and gives the style its
last touch (`finish`); without the switch none of the `map13-*.ts` files changes anything.

- **Ground** (`map13-ground.ts`): swisstopo's tiles in the iPhone's greys, its sizes for names and stops, the houses' soft shade.
  The shade is one layer with one strength (`line-layer-opacity`), and `evenShade()` takes the darkest of its lines where they
  meet; added up they made a grey star at each corner. By day all of it keeps 97 % of its light (`SUNLIT`), as the sun on level ground
  has it there, and rock, tunnels and borders are as quiet as in the iPhone's world (`WORLD`). Names are drawn with the device's own typeface (`ownNames`).
- **Stops** are swisstopo's points. Of like-named ones within 250 m only one keeps its name (`map13-twins.ts`, a feature state, so no tile is made anew).
- **Signs** (`map13-signs.ts`): places, stops, badges, platforms and pins, in the sizes of the iPhone's `MapDraw.swift`.
- **The camera** (`map13-tilt.ts`, `map13-camera.ts`): `pitch: 0` in the app's code means "as the map lies": 45° from zoom 14, flat
  up to 11.5. `cameraForBounds` and `fitBounds` make room for the tilt and keep to what the sheet or the column leaves free.
- **Houses** (`buildings.ts`, `CLAY`): their true height, one tone for walls and one for roofs, darker at the foot. What a house
  hides of a way shines through it at 0.36, whole and even (`FAINTLY`); the old look leaves out pixels instead.
  Over the satellite map they are plaster with greyish roofs in both themes (`ON_PHOTO`); the iPhone takes each roof's colour from the photo.
- **Trees** (`map13-trees.ts`; `map13-tree-file.ts` is without the page): swisstopo's own trees as clay, loaded once the map and
  its first houses stand, fewer and simpler the further away. Not over the satellite map. Unlike the iPhone's, crowns are not moved out of houses.
- **What is dug into the ground** (`map13-dug.ts`): underpasses, tunnel mouths, retaining walls and quays, from zoom 15.5 (docs/map-terrain.md).
- **A journey** (`map13-route.ts`): the only drawing of it. No pin at the start while you stand within 60 m of it (`startPin`).
- **Ski and bike add-ons** (`map13-sport.ts`): small white signs from zoom 13.2, no streets, at 0.35 to 0.45 while a journey lies over them.
  From 8.5 to 12.5 each area is one sign with its name, the larger first and 58 points apart (`areaSigns13`); a tap goes there.
- **Keys and calm**: on the map the arrows move it, + and - zoom, Shift with the arrows turns and tilts. Scrolling sideways, two fingers
  on a trackpad, turns it (`map13-turn.ts`; one movement turns or zooms, never both), also while a vehicle is followed. With reduced
  motion it jumps instead of flying, and houses stand at once.
- **How to move it** (`apps/web/src/shell/map-hint.ts`): four lines at the top right with the first touch, click or scroll on the map, once in
  a lifetime, for nine seconds. They also stand in the keyboard's overview (`?`).
- **The credit** (`map13-credit.ts`) fades after 5 s or with the first touch; the sources stay in Settings, "Map sources & licences".
- **Slow frames** (`map13-pace.ts`): when 30 % of the last 45 frames took over 28 ms, it goes down a level, up to three times:
  fewer houses (1, 0.75, 0.55, 0.4 of the most), fewer trees and, from the second, at most 1.5 pixels a point. After 600 calm
  frames one level comes back, once a visit. A phone that saves power gives 30 pictures a second and is not taken for slow. `level()` and `onLevel(fn)` are for every layer that can do with less.

**When something fails:** without its chunk the look goes on with swisstopo's plain map and offers the reload (`orWithout` in `lazy.ts`); an error among
the vehicles or landmarks turns their layers off for the visit (`safely` in `model-layer.ts`). Behind a page that covers the map nothing is drawn (`isCovered`).

**For models on the map:** layers stand in the order `dug`, `levels-land`, `trees`, `bridges`, `buildings`, `xray`; landmarks go before `trees`, vehicles
after `xray`. All of them share MapLibre's depth and one light, from (-0.3807, 0.4568, 0.8037) in east, north, up (`SUN` in `CLAY`).

**What it costs** (M-series Mac, `tools/perf/look13.mjs`; the phone's size at three pixels a point with the processor slowed four times).
One whole picture at zoom 16, 45°, trees and houses in, vehicles left out in both, the two looks drawn in turns so that they
have the same load: middle value and, in brackets, 95 % in ms.

| | old look, tilted | `?look=13` |
| --- | --- | --- |
| Phone, Bern | 9.6 (16.8) | 12.7 (16.1) |
| Phone, Zürich | 14.5 (27.4) | 15.0 (25.5) |
| Desktop, Bern | 11.5 (18.3) | 10.7 (14.7) |
| Desktop, Zürich | 9.8 (15.9) | 9.8 (16.5) |
| Desktop: first houses stand after | 5.5 s | 2.1 s |

The live vehicles cost the processor about 1.3 ms a picture on top (not slowed), in either look. Compare only what was measured in
turns: on a busy computer the same page took twice as long a few minutes later. Two things to keep: no layer that is not a line, area or picture
may stand between those that are, or the land is drawn twice in every picture; and nothing in a frame may ask the page for a size.

## Now

`now.ts` is the page and its one timer (just after each minute, when something shown goes, every second for half a minute
while your place is looked for, else every 15 s). It rests while the page is not on show.

- `now-rules.ts`, `now-targets.ts`: the iPhone app's rules without the page: which card comes first, what it says, when it is
  asked again, pins, "Remove" and its way back. `apps/web/tests/test_look_now.mts` has the app's own test cases; a rule that changes
  there changes here too.
- `now-option.ts`: from a journey of the engine to what a card shows. One that is cancelled or misses a change is none.
- `now-saved.ts` shows a card for each **saved journey**. Tapping it opens the same trip. Pinned trips, journeys under way and
  trips leaving within three hours appear above Home and Work. “Show all” reveals the rest. Arrived trips expire two hours after arrival.
  Each visible card asks the local engine to refresh the whole journey, including its walks. It asks every 90 seconds in the last hour,
  every ten minutes within six hours, hourly within 36 hours and once before that. A cancellation, a skipped stop or a missed connection
  replaces the countdown with a warning. “Remove” deletes the bookmark and “Undo” restores it.
- `now-card.ts`: what both kinds of cards have: the ground behind, pin and bin, menu and keys.
- `now-cards.ts`: the cards. One plan a card, side by side, again after 90 s, when all of them have gone or 200 m further on.
- `now-here.ts`: the boards of the three stops nearest to you, every 30 s. Rows are kept by service, and what is read stays
  where it is on the screen (`steady()` in `now-bits.ts`).
- A card or a board without an answer waits on and is asked again after 2 s, then after 6 s (`questions()` in `now-rules.ts`);
  the second failure in a row is said. A refusal is said at once. Nothing is asked again while the page is hidden or offline.
- `now-swipe.ts` (touch), `now-menu.ts` (right click, long press), `P` on the card with the focus or under the mouse, Delete only on the one the keyboard is on.
  A swipe that begins within 24 px of either edge of the window is left to the browser, for Back and Forward.
- `now-way.ts`: on a desktop the card's way on the map beside it, after the mouse has rested on the card.

## Search, timetable and keys

- **The search** (`apps/web/src/shell/search-page.ts`) is the app's own fields and list (`apps/web/src/app/search*.ts`) as a page. Opened from the
  strip, the strip is its field: on a phone and in between at the foot, on the keyboard (`--s-vt`, `--s-vh` from `visualViewport`),
  the list over it; on a desktop in the row, the panel with the list below it. A place of the trip (start, via, destination) has its field at the top.
  `<html data-list>` and `#searchWrap[data-as]` tell the styles which page is there.
- **The timetable** (`search-trip.ts`, a connection's tile in `search-row.ts`) draws what the planner has (`apps/web/src/app/state.ts`) in place
  of the app's sheet: `sheetPage.draw` in `apps/web/src/app/sheet-content.ts` asks it first. Over the map (page Map, or its map button) the
  sheet has the list, with the same tiles. A connection goes to `openJourney(connection)` in `trip.ts`. On a desktop the connection
  under the mouse or with the focus is the one on the map.
- **Keys** (`keys.ts`): `/` search, `1` `2` `3` pages, `↑` `↓` through the list, Enter, Escape one step back, `?` all of them; on a
  card of Now (`now-card.ts`) `P` pins it (also the one under the mouse), Delete or Backspace removes it. Never
  while someone types or a card is open. Focus rings show for the keys only (`data-touched`). After a choice the focus is on the
  timetable's heading, after Escape back where it was (`focusAim()`).
- **Browsers**: a page cannot open the phone's keyboard by itself, only within a tap; Safari and Chrome say where the keyboard is only once it stands, so
  the field does not ride up with it as in the app.

## New texts without conflicts

New texts are English in the code and go into all three files of `shared/i18n/` (`de.json` with "Sie", `fr.json`, `it.json`).
Never at the end of the file: every piece would meet there. Each piece puts its lines directly **after its own line**,
which is in all three files, and leaves that line as it is:

| Piece | after the line |
| --- | --- |
| Frame, menu, Now | `"Map"` |
| Connections and journeys | `"New trip"` |
| Explore | `"Day trips"` |
| Models, stations in 3D | `"Follow a train"` |
| Search and keys | `"Menu"` |
| The map's look | `"Photo credits"` |

- **A key with a letter in braces** says what stands around a thing that has words of its own or a name: `"Change to {a}"`,
  `"{a} is cancelled."`. Numbers keep `{1}`. `apps/web/src/phrases.ts` puts longer texts together from what is there ("Change to
  Platform 7, 3 min, 12 steps down. Show on map", the walking directions, days, a place with its canton) and leaves a text
  alone when one of its parts has no words, so nothing is half translated.
- **A key that starts with `look:`** is the iPhone app's word where the old look says something else (`"look:Add-ons"`); it counts
  in the new look only and needs the plain key too.
- `apps/web/tests/test_look_texts.mts` checks all of this: every key once, no name lost, parts put together in three languages, and that no
  text in quotes in `apps/web/src/shell` is without words (a file of `apps/web/src/app` is not searched: too much there is never shown).

**Letters and the keyboard.** Letters are in `rem`, so they grow with the browser's own size; from 115 % the root has `.big-text`, from
150 % `data-big-text` (`apps/web/src/inline/text-zoom.ts`), and what has to break then breaks under these, not under a width. `--l-small` keeps
4.5:1 on every ground (the same test measures it). A journey that opens or is followed gives the focus to its heading, one that ended to
its first button (`settle()` in `apps/web/src/shell/trip.ts`); a heading shows its ring to the keyboard only. In forced colours
`apps/web/styles/shell.css` gives buttons an edge and what is chosen the system's colour.

A text that is there already is used as it is (search the file first: a key may be there only once). Tests go into a file
of the piece's own, `apps/web/tests/test_look_<piece>.mts`, not into `apps/web/tests/test_look.mts`.
