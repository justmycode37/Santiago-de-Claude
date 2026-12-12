# Hiking (add-on)

Switzerland's signed hiking routes and your own GPX hikes, on a sheet over the map, with the journey to the start.
Code: `src/extensions/hiking/` (`index.ts` the sheet and the map, `hikes.ts` the arithmetic), `hiking.css`; tests:
`tools/test_hiking.mts`.

## Using it

- **Hikes** is a chip of the empty search (also found by typing "hike", "wandern", "gpx"…). It opens the sheet:
  a search for routes by name, **Import GPX**, your imported hikes, and the routes crossing the map's view (the
  list follows the map). While the list is open, the map shows every signed route (SchweizMobil's tiles).
- A hike's card draws its trail on the map with **Start** and **End**, and shows its distance, climb up and down,
  walking time and height profile. **Directions** plans the journey to its first point with the app's
  journey planner; the trail stays on the map through that journey, so you see where to walk once there.
  **Reverse** walks it the other way; **Delete** removes an imported hike.
- Back closes the card, then the sheet. `#hikes` and `#hike/<id>` are their addresses (reload, links); a link while
  the add-on is off offers it in Settings › Add-ons. Opening Hikes again while a trail is kept opens its card (and
  ends a journey on screen); closing the sheet takes the trail off the map, and so does planning a journey elsewhere.

## Data

| What | Where from |
| --- | --- |
| Routes in view | `api3.geo.admin.ch/rest/services/api/MapServer/identify`, layer `ch.astra.wanderland` (SchweizMobil's national, regional and local routes; one feature a stage), without geometry |
| Routes by name | `SearchServer?type=featuresearch&features=ch.astra.wanderland` |
| A route's line | `MapServer/ch.astra.wanderland/<featureId>?geometryFormat=geojson&sr=4326`: its parts joined into one line (`joinParts`) |
| Heights | `profile.json` (POST, LV95 only: points converted with swisstopo's approximate formulas, `toLv95`, at most 300); a GPX file's own `<ele>` when most points have one |
| Route map | WMTS `wmts.geo.admin.ch/1.0.0/ch.astra.wanderland/default/current/3857/{z}/{x}/{y}.png` (to z16) |

All answer with `Access-Control-Allow-Origin: *` and are free under the FSDI terms (fair use, credit: the sheet
says "Routes © SchweizMobil, heights © swisstopo"). The routes carry only a title and a number, so length, climb and
time are worked out here: climb ignores changes under 3 m, and the walking time is the trail signs' reckoning
(DIN 33466: 4 km/h on the flat, 300 m/h up, 500 m/h down; the longer of the two plus half the shorter, to 5 min).

## Kept on the device

Imported hikes are in `ext:hiking:hikes` (the add-on's storage): `[{ id, name, stretch, points: [lng, lat, ele?][] }]`,
each thinned to at most 1,500 points. GPX tracks (all segments) are read, else the route; waypoints alone are not a
hike. Nothing is sent anywhere but the heights' request for a file without them.

## Not done

Tapping a route on the map (the map's taps are core's), your progress along a trail while walking it, the trail
network's yellow paths (`ch.swisstopo.swisstlm3d-wanderwege`) and KML or GeoJSON import.
