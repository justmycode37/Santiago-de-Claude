# Ski areas (add-on)

The **Ski areas** add-on (`src/extensions/ski/`) draws a Swiss ski area's runs, lifts and restaurants on the map once
the map shows it (from zoom 10), and finds the quickest way there on skis.

- **The map**: runs in their colours (blue, red, black, yellow for ski routes and freeride), lifts as dark lines,
  restaurants, cafés and bars as orange dots, names from zoom 14.
- **Arriving**: the first GPS fix inside a ski area says so, once per page.
- **A route**: tap a restaurant (**Ski here**) or a lift (**Ski to this lift**), or **Ski route** on any place's card in
  a ski area (the map's place popups and the search's cards: the `place.actions` extension point). The route starts
  at your position when it is in that ski area, else at a place or a lift top picked with its **Start** button. A
  panel shows the time, the distance, each lift and run, and two settings kept on the device (`ext:ski:kmh`,
  `ext:ski:max`): your speed on an easy run (10 to 60 km/h, 25 by default) and the hardest runs you take.

## The router (`src/extensions/ski/route.ts`)

Dijkstra over a graph built per request (under 40 ms for the largest area):

- **Runs** are one way, the way they are drawn in OpenStreetMap (downhill), unless tagged `oneway=no` or
  `piste:type=connection`. Speed: yours on easy runs, 90 % on red, 75 % on black, 60 % on ski routes. A run without a
  difficulty counts as red, a connection as blue. Runs harder than you take are left out.
- **Lifts** are ridden end to end (no getting on or off halfway), up only, except gondolas, cable cars and funiculars,
  which also go down. Time: `aerialway:duration` where mapped, else the length at a typical line speed (chair 4 m/s,
  gondola 5.5, cable car 8, drag lifts 2.8), plus 2 minutes' wait.
- **On foot** (1 m/s): between vertices of different runs and lifts within 40 m (OpenStreetMap seldom joins a run to
  the lift station it ends at), and from the start and to the end, up to 300 m.

Run areas (closed ways) have no direction and are not routed on. `tools/test_ski.mts` checks the router on a small
made-up area and on every area of `ski/` (in December 2026 374 of 423 restaurants were reached from the valley
station of their area's longest lift).

## The data (`ski/`)

```bash
pip install osmium
python3 tools/build_ski.py        # reads the Geofabrik Switzerland extract (tools/osm_pbf.py finds or caches it)
```

`ski/areas.json` lists the areas (id, name, box); `ski/<id>.json` holds one area's lifts, runs and places, loaded when
the map first shows it. Runs and lifts within about 200 m of each other make one area; areas with no lift or under
1 km of runs are left out. An area is named after the `landuse=winter_sports` area it overlaps most, else the
nearest town or village. About 240 areas and 3.6 MB in December 2026. The files are served as they are (not named
by their content), so they are not kept for offline use by the service worker.
