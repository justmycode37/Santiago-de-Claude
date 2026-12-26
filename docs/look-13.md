# The new look (`?look=13`)

The web app after version 13 of the iPhone app. It is there only with the switch: `?look=13` turns it on and is
remembered on the device, `?look=old` goes back. Without it the page is the one it was: no file of the new look is
loaded (`src/inline/look.ts` sets `<html data-look="13">` and adds `shell.css`; `src/main.ts` then starts
`src/shell/frame.ts` in place of the home sheet, `src/app/home.ts`).

## The frame

- **One map.** `#map` fills the window and is made once. The pages Now and Explore lie over it and only show and hide.
- **Pages** (`src/shell/pages.ts`): `go('now' | 'map' | 'explore')`, `currentPage()`, `onPage(fn)`. Back leads to Now.
- **Three sizes**: `phone` up to 699 px and `between` up to 999 px have the symbols at the foot with the strip above
  them; `desktop` has a rail (72 px), a column (420 px) and the map beside it.
- **On `<html>`** for the styles: `data-look`, `data-page`, `data-size`, and `data-busy` while something of the app
  needs the map or the window (a journey, a place, the search: `BUSY`). The page steps aside until it closes.
- **Room for the map**: `src/app/map-space.ts` says how much a sheet or the column covers. The frame sets it; the
  camera reads it.
- **Colours**: the two blocks at the top of `shell.css`, light and dark, and nowhere else. The app's older names
  (`--navy`, `--sun`, `--surface` …) point to them, so its sheets, the settings and the station view follow.
- **Symbols**: `src/shell/icons.ts`, drawn for the web. Apple's own may not be used here.

## Which file belongs to which piece

| Piece | Files |
| --- | --- |
| Now | `src/shell/now*.ts`, `now.css` |
| Explore | `src/explore/`, `explore/` (photos and lists), `explore.css` |
| Search and keys | `src/shell/strip.ts`, `src/shell/keys.ts`, `src/shell/search*.ts` |
| Connections and journeys | `src/shell/trip.ts`, `trip.css`, `src/app/sheet*.ts`, `src/app/pill.ts` |
| The map's look | `src/app/map-style.ts`, `terrain.ts`, `buildings.ts`, `overlays.ts`, `src/shell/map-buttons.ts` |
| Shared: ask first | `index.html`, `shell.css`, `src/main.ts`, `src/shell/frame.ts`, `pages.ts`, `menu.ts`, `icons.ts` |

Each page's file has one entry, `start(host)`, called once by the frame; `strip`, `keys` and `trip` have `start()` as
well. A piece with its own stylesheet loads it from that entry, and puts `:root[data-look]` before every rule.

`explore/` and `src/explore/photos.ts` are made by `node tools/explore-from-ios.mts` (macOS) from the iPhone app's
lists and photos. Each photo's author and licence are in `photos.ts` and at the end of the page.

## New texts without conflicts

New texts are English in the code and go into all three files of `src/i18n/` (`de.json` with "Sie", `fr.json`, `it.json`).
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

A text that is there already is used as it is (search the file first: a key may be there only once). Tests go into a file
of the piece's own, `tools/test_look_<piece>.mts`, not into `tools/test_look.mts`.
