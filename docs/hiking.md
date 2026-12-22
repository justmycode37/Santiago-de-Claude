# Hiking (add-on)

Switzerland's signed hiking routes and your own GPX hikes, on a sheet over the map, with the journey to the start.
Code: `src/extensions/hiking/` (`index.ts` the sheet and the map, `hikes.ts` the arithmetic), `hiking.css`; tests:
`tools/test_extensions.mts`.

## Using it

- **Hikes** is a chip of the empty search (also found by typing "hike", "wandern", "gpx"…). It opens the sheet:
  a search for routes by name, **Import GPX**, your imported hikes, and the routes crossing the map's view (the
  list follows the map). While the list is open, the map shows every signed route (SchweizMobil's tiles).
- The sheet is the place sheet's: on phones it hugs what it shows (up to 60 % of the screen) and is dragged by its
  handle down to a peek or up to the search card; on wide screens it is a panel on the left. The search field reads
  "Hikes" meanwhile, and its ✕ closes the sheet, as it does a category of places. A search also filters your hikes.
- A signed route wears its number on a green field, as on the trail signs (the signage handbook's route field,
  #4AAC24): one digit a national route, two regional, three local. It is drawn here from the number in the
  route's id (`routeSign`), not SchweizMobil's own route artwork, which is theirs. An imported hike has the hike glyph.
- A hike's card draws its trail on the map with **Start** and **End**, and shows its distance, climb up and down,
  walking time and height profile. **Directions** plans the journey to its first point with the app's
  journey planner; the trail stays on the map through that journey, so you see where to walk once there.
  **Reverse** walks it the other way; **Delete** removes an imported hike.
- Back closes the card, then the sheet. `#hikes` and `#hike/<id>` are their addresses (reload, links); a link while
  the add-on is off offers it in Settings › Add-ons. Opening Hikes again while a trail is kept opens its card (and
  ends a journey on screen); closing the sheet takes the trail off the map (a journey started with it open, e.g. a
  place picked in the search, closes it), and so do ending that journey and planning one elsewhere.

## Data

| What | Where from |
| --- | --- |
| Routes in view | `api3.geo.admin.ch/rest/services/api/MapServer/identify`, layer `ch.astra.wanderland` (SchweizMobil's national, regional and local routes; one feature a stage), without geometry |
| Routes by name | `SearchServer?type=featuresearch&features=ch.astra.wanderland` |
| A route's line | `MapServer/ch.astra.wanderland/<featureId>?geometryFormat=geojson&sr=4326`: its parts joined into one line (`joinParts`) |
| Heights | `profile.json` (POST, LV95 only: points converted with swisstopo's approximate formulas, `toLv95`, at most 300); a GPX file's own `<ele>` when most points have one and they are not all the same (0 for "unknown"), or when the profile cannot be had |
| Route map | WMTS `wmts.geo.admin.ch/1.0.0/ch.astra.wanderland/default/current/3857/{z}/{x}/{y}.png` (to z16) |

All answer with `Access-Control-Allow-Origin: *` and are free under the FSDI terms (fair use, credit: the sheet
says "Routes © FEDRO, cantons, SchweizMobil · heights © swisstopo"). The routes carry only a title and a number, so length, climb and
time are worked out here: climb ignores changes under 3 m, and the walking time is a DIN 33466 estimate (4 km/h on
the flat, 300 m/h up, 500 m/h down; the longer of the two plus half the shorter, to 5 min), not the Swiss trail signs'
own reckoning, so it can differ from a signpost's.

## Kept on the device

Imported hikes are in `ext:hiking:hikes` (the add-on's storage): `[{ id, name, stretch, points: [lng, lat, ele?][] }]`,
each thinned to at most 1,500 points (a kept point without a height takes the nearest one's within half a step, so
thinning never drops a file's heights), and together at most 2 million characters (about 40 hikes: the device's storage
is the whole app's); an import past that is refused until you delete one. Nothing is sent anywhere but the heights'
request for a file without them: their names are marked `translate="no"`, so App language never sends them to its
translator, and the journey to an imported hike's start is called "Start of hike", without its name. A kept hike that is not whole is left out on its own.

## GPX files

Files up to 50 MB, GPX 1.0 and 1.1, as Garmin, Komoot, Strava, swisstopo, SchweizMobil, OsmAnd, Suunto and others
write them (`parseGpx`, checked against 77 real and made-up files):

- Text in UTF-8, UTF-16 (with its byte-order mark), or, when it is not valid UTF-8, the encoding the file declares
  (ISO-8859-1 from older devices; `decodeGpx`).
- The tracks' points (all segments, joined in order), else the route's; waypoints alone are not a hike. Points at
  0,0 (a device without a fix) are left out; a height may use a decimal comma. Prefixed tags (`<gpx:trkpt>`) and
  comments are fine, and nothing inside a comment or a CDATA section is a point; a cut-off file keeps the points
  before the cut.
- The name is the track's (or route's) own, else the file's (`<metadata>`, or GPX 1.0's `<gpx><name>`), else the file
  name; never an author's or a link's. A name like "Säntis (2502 m)" stays whole; only "Name (From - To)" is split.

Several tracks in one file become one hike, the gaps between them (and between a track's segments) drawn
straight but left out of its length and walking time (`gapKm`; a hike imported before this counts them until it is
imported again).

## Not done

Tapping a route on the map (the map's taps are core's), your progress along a trail while walking it, the trail
network's yellow paths (`ch.swisstopo.swisstlm3d-wanderwege`) and KML or GeoJSON import.
