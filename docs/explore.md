# Explore

The third page of the new look ([look-13.md](look-13.md)): what is good for today, tomorrow and the weekend, each on a large photo with when to
leave. It follows the iPhone app's page; **why** each rule is as it is stands in [apps/ios/docs/explore.md](../apps/ios/docs/explore.md). A rule that changes there
changes here too: `apps/web/tests/test_look_explore.mts` has the app's own cases.

## The files

| File (`apps/web/src/explore/`) | What it does |
| --- | --- |
| `index.ts` | the page: cover, tiles, two rows of cards, sources; what lies over it (a list, a suggestion, the photo credits); when it is chosen anew |
| `rules.ts` | Sends raw catalogue rows and travel times to [Rust](../engine/rust/crates/rules/src/explore.rs), which evaluates opening hours, public holidays, daylight and visit duration. |
| `store.ts` | the page over a day: which journeys are asked for, what stays in its place, evening, midnight, weekend |
| `words.ts`, `find.ts` | the lines on a card; the lists and their search |
| `photos.ts` | which photo, and its files |
| `poster.ts`, `shade.ts` | a photo in its place, and the shade under white words |
| `symbols.ts` | the colour and the symbol of a place without a photo |
| `cover.ts`, `list.ts`, `idea.ts` | the cover, a list, an opened suggestion |
| `open.ts` | everything the page asks of the rest of the app: the engine, the add-ons, the map |

Nothing is asked of anybody to choose: the lists are files. Only the way to a suggestion on the page is asked of the engine, at most `MOST_ASKS` a time.

## Lists and photos

`data/explore/` is made by `node tools/explore-from-ios.mts` (macOS, with ffmpeg) from the iPhone app's lists and photos. Run it again when those change.

- **In two widths** each, AVIF, and a small JPEG for browsers without: upright (640, 1080 px), and for the cover of a desktop whole (1400, 2400 px). All together stay below
  12 MB, which the test checks. The service worker does not load them ahead; only what is on the page or next to it is loaded.
- **From Wikimedia Commons** come the photos of all other places, and the larger widths, at the moment they are shown: without a cookie, without the page's address.
- **Author, licence, page** of each are in `data/explore/photos.json`; one without them is not taken. They stand on the opened suggestion and in "Photo credits" at the page's end.
- **The part one sees** is around the photo's `focus` (`wide` in the whole photo). On a desktop a photo whose subject would lie under the sidebar is not used for the cover (`underSidebar`).
- **White words** (`shade.ts`): the photo is multiplied by a deep colour of its own, as deep as 4.5 : 1 needs on the very pixels under the words, and only there. On a desktop the same for the
  sidebar's words. The pixels are read from the loaded photo (96 px, `crossOrigin`); where a browser does not allow that, a fixed shade.
- Organisers' pictures of events are not used.

## Sizes

On a phone it is the iPhone's page to the pixel (402 × 874). From 700 px the lists have two columns, from 1000 px three, with four tiles in a row; the cover runs under the sidebar, and arrow keys,
the arrows and a touchpad turn it. Lists put their rows beside a photo, so "nearest first" is only roughly the order across columns.

## Not as on the iPhone

- **"More ideas near you"** is a full row of three, and what has a photo of its own comes first (`own`), then what one does with an example photo, at the end places without one. For a day
  trip with a photo the way there may take two hours here instead of an hour and a half (`isFar`). The iPhone's version 13 shows only places without a photo there. "For the weekend" takes
  those with a photo of their own first, too. No photo stands for another place.
- A place without a photo stands on the colour of its kind with a large symbol, not on grey.
- Which lifts are open is not asked: on the web LiftRadar is asked only with the ski add-on's switch or a tap.
- No photo grows into the opened page, and the photo does not move slower than its words.
- Neither app knows the weather: nothing on the page says anything of it.
