# Mountain biking (add-on)

The **Mountain biking** add-on (`apps/web/src/extensions/mtb/`) draws a Swiss bike area's trails, the lifts that carry bikes
and its places on the map once the map shows it (from zoom 10), and finds the quickest way there by bike. It is made
from the [Ski areas](ski.md) add-on and works the same way, without lift busyness and piste maps.

- **The map**: trails by their `mtb:scale` grade: S0 green, S1 blue, S2 red, S3 black, S4 purple and S5 black, both
  dashed (S3 and S5, S2 and S4 are told apart by the dash, not only the colour; white for black in dark mode). Roads
  and tracks without a grade, there for getting about, thinner and grey. Lifts as dark lines. Places from zoom 12:
  restaurants, cafés, bars and mountain huts orange, bike shops, rental and repair stations teal. Names from zoom 14.
  A journey's line is drawn over the trails, roads and lifts.
- **Arriving**: the first GPS fix inside a bike area says so, once per page ("…: bike trails and lifts are
  on the map."). Area boxes overlap: a point belongs to the area whose lifts and trails are nearest (`areasAt`), as
  in the ski add-on.
- **A route**: tap a place (**Ride here**) or a lift (**Ride to this lift**), or **Bike route** on any place's card in
  a bike area (`place.actions`), or a long press (right click) within 300 m of a graded or signposted trail (anywhere
  along it) or a lift's end: its menu says **Ride from here** · **Ride here** in place of core's From here · To here
  (`map.press`; near roads only, as in a town, core's; and core's too when the trip starts outside every bike area
  there, so that To here plans the journey there; where a bike area and a ski area overlap, the menu can hold both an add-on's buttons and core's). The route starts at a place, a lift top or a spot picked
  with a **Start** button (only an area holding it is tried, never your position in its place; closing the card
  forgets it), else at your position when it is in that area; where area boxes overlap, an area that holds both
  ends and has a way there comes first, and one that failed to load only matters when none has a way there. With no
  such start (you or the trip's start outside the areas there), a place's or a lift's card says **Go there** instead:
  the journey there. Opened before your location is known, the card plans again at the first fix in the area. A lift
  with no bike tag in OpenStreetMap (a gondola, cable car or funicular the build takes to carry bikes, `"u": 1`) says
  "Bikes: check with the operator" on its card.
- **The options**, as a card over the bottom of the map: the quickest way on S1 trails only, then up to S2, S3, S4,
  S5, each shown only when it is at least a minute quicker than the easier one before it and takes harder trails than
  it (`mtbRouteOptions`). Each says its time, its hardest grade and its lifts; the quickest is picked. Under them, the
  one picked in numbers: distance, metres up, metres down, hardest trail, lifts. It is drawn in its colours on a
  casing, its lifts dashed, with a dot where it ends; the others in grey, and a tap on one picks it. While they are on
  the map, the area fades to a quarter. Then the speed, three choices kept on the device (`ext:mtb:kmh`,
  `ext:mtb:climb`): Relaxed 12 km/h and 400 m an hour up, Steady 16 and 600, Fast 22 and 900 (on the flat on easy
  gravel, stops included), with a fourth, **Mine**, once your speed is measured (below). Then the steps, folded away
  under "n steps", each trail with its grade, its climb and its time. A journey started meanwhile, or the hikes', the
  places' or a ski route's card opened over it, closes it (and the ski route gives way to a bike route the same way,
  also while it is still loading). One asked for again comes back on top, and the other gives way in turn.
- **Ride down**: on a mountain, when the journeys to a place outside its bike areas start with a lift (a cable car,
  a gondola, a funicular), a row above them (`journey.optionRows`) offers riding down to the stop where they leave the
  lifts instead: the quickest way by bike (no lift ridden down; ending on a trail) plus 2 minutes to get going and
  load the bike at the stop, then the journey from there that arrives first of those you are down for. It works as
  the ski add-on's [Ski down](ski.md): planned once per list, not for "Arrive by"; tapped, the way down is the start of
  the journey's timeline (`journey.ends`, its times in the header and the list: `journey.span`) and on the map, its
  card over the journey sheet when tapped; with none found, "No way by bike right now" and why.
- **Ride there**: to a place near a bike area's graded or signposted trails or lifts from outside the areas there, a
  row offers the journeys to the top station of a lift the timetable runs (a cable car, a gondola, a mixed lift, a
  funicular; mid stations too) that is tagged to carry bikes (not one "not confirmed"), then riding on, when that
  arrives at least a minute before the trip's own journeys. It works as the ski add-on's [Ski there](ski.md): not
  when those end with 5 minutes' walk or less, the 3 stations quickest to the place by the way the bike card then
  offers (with a trail in it) planned to once per list, a journey counting when its last ride gets off within 300 m
  of the station, 2 minutes to get going; not for "Arrive by", not to a stop, nor while a trip's Ride down row is worked out or drawn
  (one bike row a trip). Worked out for the list on show only: another list meanwhile drops it, the next worked out at once. Tapped,
  the trip goes to that stop's platform (a journey to another of the station's platforms walks to it) and the way by
  bike from there is the end of the journey's timeline, its arrival counted as the row's; a via at the stop as Ski
  there's (its stay counted, kept in the timeline, given back with the place), and no Ride down when the via is on
  the lifts down.
- **Bikes on board**: both rows skip journeys with a ride the timetable marks as taking no bikes (no row when none is
  left), and say "bike reservation needed" when a ride takes them only with one; the way by bike in the timeline
  names such rides too. The marks (HRDF codes, `hints` in the timetable's trips.txt) are for a whole trip, and many
  buses and lifts carry none either way: no guarantee. A timetable built before the engine read them has none at
  all, until it is built again. Tapped, the list shows all the trip's journeys.
- **With the ski add-on on too**, Ride down and Ride there are offered only from May to November, by the Swiss date of
  the journey's departure (the ski rows in ski season, December to April: [ski.md](ski.md)).
- **A journey's way by bike goes** with its trip (`journey.changed`), as the ski add-on's way on skis: the trip then
  gets its own ends back, planned again to the place (Ride there) or from your own start (Ride down) at your own
  time, also when the add-on is switched off or a bike route, Ride here or Start here is picked meanwhile.

## Your speed, measured

Each app keeps daily totals on the device. The [shared rules](../engine/rust/crates/rules/src/sport/) estimate your pace from sums of distance and time by difficulty and slope.

Off until switched on: **Track my riding speed** in Settings › Add-ons › Mountain biking (`ext:mtb:track`). While it
is on and you are in a bike area, each GPS fix is matched to the nearest trail within 25 m (roads too). Two fixes in a
row on the same trail are a stretch: its seconds, its metres along the trail, and its height difference from the
trail's smoothed terrain heights (never the phone's altitude). Over +3 % it is a climb, under −3 % a descent, else
flat. Left out, besides the ski add-on's filters (fixes coarser than 25 m, jumps faster than 80 km/h, gaps over
20 s, under 3 km/h, hairpins): a fix nearer a lift than the trail (bikes ride lifts up), against the way of a one-way
trail, a climb faster than 1,800 m an hour (a lift over a zigzag), and a climb steeper than its grade is ridden
(pushing: so nothing is kept for climbs on S4 and S5).

Only sums are kept, per Swiss day, kind and grade (`ext:mtb:history2`: seconds, metres, height, top km/h; the first
version's `ext:mtb:history` is read once into it), the last 100 days, on the device, written at most every 30 s and as
the page closes. **Delete my bike history** under the switch removes them (and marks when, `ext:mtb:deleted`: other
tabs drop what they counted before it, not written back). The settings show the average and
top speed downhill by grade, and the climbing rate and metres climbed, for the last day ridden and all days. After
10 minutes riding down or on the flat, the speed row offers **Mine**: the speed on the flat that gives the measured
time at the router's pace (`measuredKmh`), and the climbing rate the same way from 10 minutes of climbing
(`measuredClimb`; until then, Steady's ratio: 37.5 m an hour per km/h). It is picked only by hand (`ext:mtb:kmh` =
`mine`) and then follows the measurements. Measured on the move, it is a little quicker than the presets, which
count stops, the more so uphill.

## The router

The [shared Rust router](../engine/rust/crates/rules/src/sport/bike.rs) runs Dijkstra on the device. All difficulty levels share one graph per request.

- **Trails** both ways, unless one way (`oneway`, or a bike-park downhill trail). A trail with no grade counts as S0
  on a track, road or cycleway, S1 on a path. Trails harder than the option's are left out.
- **Speed** (`segmentSeconds`), from the grade and the slope of each edge (heights smoothed over 50 m either way,
  slope capped at ±40 %): on the flat a share of your speed by grade (S0 all of it … S5 a fifth); downhill quicker
  up to −6 %, at its best to −15 %, then braking, never slower than walking; uphill, distance over speed and height
  over your climbing rate combined (`hypot`), ridden up to 20 % on S0, 15 % S1, 12 % S2, 5 % S3, pushed steeper (and
  always on S4 and S5) at 0.9 m/s and 60 % of your climbing rate. Steady: 5 km at +8 % on gravel takes 44 min, 3 km
  of S2 at −12 % 12.5 min.
- **Lifts** end to end, up only, except gondolas, cable cars, mixed lifts and funiculars, which also go down (not on
  Ride down's way: `noLiftDown`). Time:
  `aerialway:duration` where mapped, else the length at a typical line speed, plus 4 minutes' wait (loading
  the bike), none for a piece that goes on from another piece of the same lift.
- **On foot**, pushing (0.9 m/s; uphill timed as pushing up a trail, from the trail points' heights, the start's and
  end's taken from the nearest one): between trails and lifts within 40 m, and from the start and to the end, up to
  300 m, one walk at a time.

`apps/web/tests/test_extensions.mts` checks the router and the tracking, and every area of `data/mtb/` (December 2026: 319 of 374 places
reached from the valley station of their area's longest lift, the slowest route 33 ms; no option walks further than
that or is as hard as another).

## The data (`data/mtb/`)

```bash
pip install osmium
python3 tools/build_mtb.py        # reads the Geofabrik Switzerland extract (tools/osm_pbf.py finds or caches it)
```

`data/mtb/areas.json` lists the areas (id, name, box); `data/mtb/<id>.json` holds one area's lifts, trails and places, loaded
when the map first shows it. **An area is the bike lifts near each other and everything rideable within 2 km of
them**, not a cluster of trails:

- **Bike lifts**: gondolas, cable cars, mixed lifts, chair lifts and funiculars tagged `bicycle` (or
  `aerialway:bicycle`) yes, summer, permissive or designated. Untagged gondolas, cable cars, mixed lifts and
  funiculars count too, marked "not confirmed" (`"u": 1`); untagged chair lifts do not (most run in winter only or
  have no hooks), nor small untagged cable cars (farm lifts). Lifts within 1 km of each other are one area.
- **Trails**, within 2 km of the area's lifts: any way with `mtb:scale` (its largest digit, S6 counted as S5), any
  way of a `route=mtb` relation, paths with `mtb:type` or a `bicycle` yes tag, and tracks and small roads for getting
  about. Hiking paths with no bike tag are left out: whether they can be ridden is not in the data. Roads with a dead
  end are pruned (they would be three quarters of the data), and lines simplified (5 m on roads, 2 m on paths).
- **At least** one bike lift and 3 km of trails rated S1 or harder or with `mtb:type`, an untagged lift counting only
  in a ski area or with a rated or route trail within 300 m of its top and a climb of 150 m: town funiculars, boat lifts and
  sightseeing cable cars are left out (a town's paths are often rated). Named as the ski areas are, after the
  `landuse=winter_sports` outline holding most of its lifts, else the town or village nearest its lowest lift station. Lifts within one outline are one area while its file stays under
  300 KB (Verbier–Nendaz and Veysonnaz–La Tzoumaz, Arosa and Lenzerheide are kept apart); a part named so takes the town nearest
  most of its lift stations, or a name from `NAMES` in the build where that town is a neighbour's.
- **Places** within 150 m of a trail or a lift end: restaurants, cafés, bars, mountain huts, bike shops, rental and
  repair stations.
- **Heights** of every vertex from swisstopo's terrain (the profile service of api3.geo.admin.ch, cached in
  `~/.cache/osm-extracts/mtb-heights.json`; `--no-heights` writes 0, for tests only).

126 areas and 7.9 MB in December 2026 (median 50 KB, the largest, 4 Vallées, 262 KB); km of trails by grade, summed
per area: S0 530, S1 912, S2 835, S3 319, S4 71, S5 22, and 7,000 of roads, tracks and paths without one. The files
are served as they are, not kept for offline use by the service worker.

## How accurate it is (December 2026)

In the Swiss data, 10,373 km of ways carry `mtb:scale`, and of 832 cable cars, gondolas, chair and mixed lifts in
use, 301 have a bike tag (250 yes, 51 no): of the 397 lifts in `data/mtb/`, 126 are
untagged and say "check with the operator". The router's times are the model's above; they were not compared with
measured rides.
