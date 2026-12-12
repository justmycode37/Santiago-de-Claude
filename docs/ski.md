# Ski areas (add-on)

The **Ski areas** add-on (`src/extensions/ski/`) draws a Swiss ski area's runs, lifts and restaurants on the map once
the map shows it (from zoom 10), and finds the quickest way there on skis.

- **The map**: runs in their colours (blue, red, black, yellow for ski routes and freeride), lifts as dark lines,
  restaurants, cafés and bars as orange dots, names from zoom 14.
- **Arriving**: the first GPS fix inside a ski area says so, once per page.
- **A route**: tap a restaurant (**Ski here**) or a lift (**Ski to this lift**), or **Ski route** on any place's card in
  a ski area (the map's place popups and the search's cards: the `place.actions` extension point). The route starts
  at your position when it is in that ski area, else at a place or a lift top picked with its **Start** button.
- **The options**, as a card over the bottom of the map: the quickest way on blue runs only, then with red, with
  black, with expert runs, with ski routes, each shown only when it is at least a minute quicker than the easier one
  before it and takes harder runs than it (`skiRouteOptions`). Each says its time, its hardest runs and its lifts; the quickest is picked. The one picked is
  drawn in its colours, the others in grey, and a tap on a grey one (or its card) picks it. While they are on the
  map, the area's runs, lifts, restaurants and names fade to a quarter. The steps of the one picked are folded
  away under "n steps". The speed, three choices (Relaxed 15, Steady 25, Fast 40 km/h on an easy run), is kept on
  the device (`ext:ski:kmh`).

## The router (`src/extensions/ski/route.ts`)

Dijkstra over a graph built per request (under 40 ms for the largest area):

- **Runs** are one way, the way they are drawn in OpenStreetMap (downhill), unless tagged `oneway=no` or
  `piste:type=connection`. Speed: yours on easy runs, 90 % on red, 75 % on black, 60 % on ski routes. A run without a
  difficulty counts as red, a connection as blue. Runs harder than the option's are left out.
- **Lifts** are ridden end to end (no getting on or off halfway), up only, except gondolas, cable cars and funiculars,
  which also go down. Time: `aerialway:duration` where mapped, else the length at a typical line speed (chair 4 m/s,
  gondola 5.5, cable car 8, drag lifts 2.8), plus 2 minutes' wait.
- **On foot** (1 m/s): between vertices of different runs and lifts within 40 m (OpenStreetMap seldom joins a run to
  the lift station it ends at), and from the start and to the end, up to 300 m. One such walk at a time: a walk from a
  vertex leads to a copy of the next one with no walks of its own, so a route never hops on foot from vertex to vertex
  along or across a run it leaves out.

Run areas (closed ways) have no direction and are not routed on. `tools/test_ski.mts` checks the router on a small
made-up area and on every area of `ski/` (in December 2026 378 of 422 restaurants were reached from the valley
station of their area's longest lift), and that no option walks further than that or is as hard as another.

## The data (`ski/`)

```bash
pip install osmium
python3 tools/build_ski.py        # reads the Geofabrik Switzerland extract (tools/osm_pbf.py finds or caches it)
```

`ski/areas.json` lists the areas (id, name, box); `ski/<id>.json` holds one area's lifts, runs and places, loaded when
the map first shows it. The build:

- leaves out lifts and runs OpenStreetMap marks as no longer in use (`disused`, `abandoned`, `piste:abandoned`,
  `operational_status=closed|out_of_order|abandoned`; lifts also `access=no`);
- turns lifts drawn summit to valley, and one-way runs drawn uphill, the right way round by swisstopo's terrain
  heights at their ends (the profile service of api3.geo.admin.ch, cached in `~/.cache/osm-extracts/ski-heights.json`;
  `--no-heights` skips it, offline the build keeps what it has);
- groups runs and lifts within about 200 m of each other into one area, leaving out areas with no lift or under
  1 km of runs, and names each after the `landuse=winter_sports` outlines holding most of its runs and lifts (from a
  fifth; two names when both hold a quarter, "Corviglia / Corvatsch-Furtschellas"), else the nearest town or village.

About 230 areas and 3.6 MB in December 2026. The files are served as they are (not named by their content), so they
are not kept for offline use by the service worker.

## How accurate it is (December 2026)

A sample of 25 areas (304 lifts, 1,666 runs), with Zermatt, 4 Vallées, Laax, Davos, Corvatsch and Engelberg, against
swisstopo's official cableways (swissTLM3D) and terrain:

- 94 % of the lifts swisstopo also has lie within 25 m of its line along their whole length, 99 % within 100 m; the
  others are lifts cut into sections differently. A few lifts are in one source only (newer than the other).
- Every run and lift matches its OpenStreetMap way vertex for vertex (rounding moves a point by under 0.7 m).
- In the whole dataset, 16 lifts were drawn summit to valley and 9 runs uphill in OpenStreetMap (turned round now,
  as above), and 4 areas were misnamed by the old rule of overlapping boxes (Espace Liberté was "Champéry…",
  Corviglia was "Corvatsch-Furtschellas").
