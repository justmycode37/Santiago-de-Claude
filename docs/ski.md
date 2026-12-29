# Ski areas (add-on)

The **Ski areas** add-on (`apps/web/src/extensions/ski/`) draws a Swiss ski area's runs, lifts and restaurants on the map once
the map shows it (from zoom 10), and finds the quickest way there on skis.

- **The map**: runs in their colours (blue, red, black, yellow for ski routes and freeride), lifts as dark lines,
  restaurants, cafés and bars as orange dots, names from zoom 14.
- **Arriving**: the first GPS fix inside a ski area says so, once per page. The toast and the cards name the area up to
  the first "/" of its name ("4 Vallées – Verbier"). Area boxes overlap (Davos: Parsenn, Jakobshorn, Schatzalp…): where
  they do, a point belongs to the area whose lifts and runs are nearest (`areasAt`), for the toast (once the areas'
  files have loaded) and the speed measured; a route tries the area tapped first, then the others there (below). Each place of `data/ski/` (December 2026) is in its own
  area (the smallest box put two of Engelberg's in Brunni, one of Gstaad's in Wispile).
- **A route**: tap a restaurant (**Ski here**) or a lift (**Ski to this lift**), or **Ski route** on any place's card in
  a ski area (the map's place popups and the search's cards: the `place.actions` extension point), or a long press
  (right click) within 300 m of a point of a run or a lift's end: its menu says **Start here** · **Ski here** in place of core's From
  here · To here (the `map.press` extension point; farther away, in a village, core's; and core's too when the trip
  starts outside that area: a start picked elsewhere, or you elsewhere, so that To here plans the journey there; where a ski area and a bike area overlap, the menu can hold both an add-on's buttons and core's). The route starts
  at a place, a lift top or a spot picked with a **Start** button (only an area holding it is tried, never your
  position in its place; closing the card forgets it), else at your position when it is in that ski area; where area
  boxes overlap, an area that holds both ends and has a way there comes first, and one that failed to load only
  matters when none has a way there (`pickArea`, shared with the bike add-on). With no such start (a Start picked outside the areas there,
  else you or the trip's start outside them; the long press goes by the same start), a restaurant's or a lift's card says **Go there** instead: the journey there. A
  card that opens partly off the screen moves the map once to bring it in, after any camera move under way and never
  while the map follows you or a vehicle (all the map's cards: `platforms.ts`; a card that grows later is not measured again).
- **The options**, as a card over the bottom of the map: the quickest way on blue runs only, then with red, with
  black, with expert runs, with ski routes, each shown only when it is at least a minute quicker than the easier one
  before it and takes harder runs than it (`skiRouteOptions`). Each says its time, its hardest runs and its lifts; the quickest is picked. The one picked is
  drawn in its colours on a casing as the app's journeys are, its lifts dashed, with a dot where it ends (dark, white in dark mode); the
  others in grey, and a tap on a grey one (or its card) picks it. While they are on the map, the area's runs, lifts,
  restaurants and names fade to a quarter. The map fits the routes between the search card, the buttons on the right
  and the card with the credit above it (on a short screen, the margins shrink to leave some map), and again when the
  steps open or close. Under the options, the speed, three choices (Relaxed 15,
  Steady 25, Fast 40 km/h on an easy run), kept on the device (`ext:ski:kmh`), with a fourth, **Mine**, once your
  speed is measured (below). Then the steps of the one picked, folded away under "n steps" (with Lift busyness on,
  its note on waits and closed lifts in there too). Outside the usual opening hours (08:30 to 16:30, Swiss time:
  `liftHours`) a route opened by hand says "Lifts are usually closed now." under the options. Only the card scrolls.
  While it is open, the place card it came from waits under it, until a new search shows it again (Back closes the route, then the place) and the map's credit stands above it.
- **Ski down**: on a mountain, when the journeys to a place outside its ski area start with a lift (a cable car, a
  gondola, a funicular), a row above them (the `journey.optionRows` extension point) offers skiing down to the stop
  where they leave the lifts instead: the quickest way on skis (no lift ridden down; ending on a run) plus 5 minutes to
  take them off, then the journey from there not cancelled that arrives first, by the live times, of those you are
  down for (planned once per list of journeys, not for "Arrive by"); the row says the time on skis, the arrival to
  the next whole minute. Tapped, the trip's journeys are planned from that stop for when you are down (the start in
  the search and the time chip stay yours: `JourneyOrigin.query`; "Already on board?" is not offered, and you are not
  "off the route" before you have been on it), and the way down is the start of the journey's timeline (the
  `journey.ends` extension point): where you leave from, at the journey's departure less the time on skis and the
  5 minutes, then "Ski down to …" with its time on skis, the kind of runs and the lifts and runs one by one, then the
  journey from the stop. The journey's header (its times, how long, "Leave in …", yours: on foot) and the list's rows
  count from that time too (the `journey.span` extension point); the pill under way and a shared journey's text keep
  the journey's own. The way down is on the map with the journey. Tapped, that part opens its card over the
  journey sheet; another run or speed picked there plans the journeys from the stop again, for when you are down by
  it. Closing the card keeps the way down. With no way down found (say a lift has closed since), the timeline says
  "No way on skis right now" and why, in its place.
- **Ski there**: to a place on the slopes from outside its area, a row offers the journeys to the top station of a
  lift the timetable runs (a cable car, a gondola, a funicular; mid stations too), then skiing on, when that arrives at
  least a minute before the trip's own journeys (they may end with a long walk across the slopes). Not worked out when
  those end with 5 minutes' walk or less (a village by the lifts: there already). Of the stations not closed (Lift
  busyness), the 3 quickest to the place by the way the ski card then offers, with a run in it, are planned to once per
  list (the list on show only: another list meanwhile drops it, the next worked out at once; where areas overlap,
  each loaded first); a journey counts when not cancelled (live data too) and its last ride gets off within 300 m of
  the station; 2 minutes to put skis on. Not for "Arrive by", not to a stop, nor while a trip's Ski down row is
  worked out or drawn (one ski row a trip; the bike add-on's rows are its own: [mtb.md](mtb.md)). Tapped, the trip
  goes to that stop's platform (a journey to another of the station's platforms walks to it), and the way on skis
  from it (the quickest the card offers) is the end of the journey's timeline: "Ski to …" with its time, the kind of
  runs and the lifts and runs one by one, then the place, arriving at the journey's arrival plus the time on skis
  and the 2 minutes, to the whole minute (as the row counts it). The way is on the map with the journey; tapped, it opens its card over the journey sheet (another run or speed there: the timeline follows); none
  found: as Ski down's. The header and the list's rows end at that arrival too. The row's arrival is counted the same
  way, from when the journey's last ride gets to the stop. With a via (journeys.md), the rows' journeys go through it;
  a via at the stop (its station) is left only after its stay: the row counts it, and tapped, the stop takes the via's
  place as the destination would, its row and stay kept in the timeline before the way on skis, the via given back
  when the trip gets its own end back. No Ski down when the via is on the lifts down (skiing passes it by:
  `viaOnLifts`); a via picked elsewhere while a way on skis is on show is another trip (its stay changed, or it gone,
  is not).
- **Only while lifts usually run**: Ski down is offered when you would leave, and Ski there when the journey gets to its
  stop, between 08:30 and 16:30 (Swiss time, `liftHours`): before and after, the lifts stand and the runs are closed. The
  bike add-on's rows do not go by it: trails stay open, and the summer lifts' hours differ.
- **With the bike add-on on too**, Ski down and Ski there are offered only in ski season, December to April, by the
  Swiss date of the journey's departure (the bike rows from May to November: [mtb.md](mtb.md)).
- **A journey's way on skis goes** with its trip (the `journey.changed` extension point): the trip closed, another
  place, or the trip planned again any other way than as it was (Ski there: another start or time, "Arrive by"; from
  you again, wherever you are now, it stays; Ski down: another start or time). The trip then gets its own ends back,
  planned again to the place (Ski there) or from your own start (Ski down) at your own time: also when the way goes
  for another reason, the add-on switched off, or a ski route, Ski here or Start here picked meanwhile (the trip
  first, then that).
- **The piste map**: in an area that has one in `data/ski/maps.json`, a round map button (**Piste map**) under the locate button opens
  the lift company's own piste map over the whole screen (dragged and pinched, or arrow keys and + / −), with a dot
  where you are, moving with each fix. Back, Escape and its ✕ close it. Where area boxes overlap, it is the map that
  has you on it. Where the company publishes only a PDF or a map page, the button opens that in a new tab.

## Ski day (`apps/web/src/extensions/ski/day.ts`, `day-sheet.ts`)

**Ski day**, in the search's Nearby row (the `search.categories` extension point): pick a ski area, and a sheet says
which valley station to go to, when to leave, which lifts are open and the last way home. It starts from the trip's
start, else from you; the day is today before 08:00, else tomorrow; at the lift by 09:00. All three can be changed there.

- **The search** (`findAreas`): by the area's name, hyphens, dots, spaces and accents aside ("St Moritz", "Hochybrig");
  then, from 3 letters, the areas with a stop in their box (about 1 km round) whose name starts with what is typed:
  Davos finds Parsenn and Jakobshorn. Only what no stop there is named after is listed by hand (`ALSO`: the Engadin's
  four areas, and Pontresina for Diavolezza-Lagalb). Other valleys and regions (Goms, Val d'Anniviers) find nothing.
- **Which station** (`valleys`): the feet of lifts with a stop within 800 m (all, where
  none has one: Braunwald, up its funicular), those that reach at least a quarter of
  the runs that the best one reaches (`skiReach`: every run and lift you can get to on skis and lifts, with up to
  300 m on foot at the top of a gondola or cable car, as in Oberterzen). So a small part on its own never wins by a
  minute: Tschentenalp reaches 6 km, Oey 88. Feet a run leads on down from (mid stations) are left out, and lifts
  out of service (below). At most 5 are planned to, one request each: gondolas and cable cars, then chairs, then drag
  lifts; those by a railway stop first; then the longest. When none of the 5 is within 1.5 km of the start, the last
  gives way to the first in that order that is (in Verbier, the Médran gondola).
- **The best one** (`rankTrips`): the one you can leave last for and still be there in time; of those within 10
  minutes of it, one that reaches clearly more, then one with fewer changes. Too late for today, **Plan from now**
  takes the one you are at first. A lift known to be closed on the day planned comes last,
  unless one as big beside it is known to be open (Zermatt: the old cable car to Furi and the Matterhorn Express).
- **Which lifts are open**: from LiftRadar, as below. With Lift busyness off, nothing is asked until you tap **Check
  which lifts are open**; the same once an hour per area holds. Where LiftRadar has no resort it says that it is not
  known; for another day, that today's status says nothing about that day.
- **The last way home**: `lastConnection` (`apps/web/src/last-connection.ts`), from the station picked to where you started,
  one request.
- **Show the journey** and the **Last way home** row open the very journey the sheet speaks of, from the same start; Back
  leads by the list of journeys to the sheet. Times are the journeys' own (`connStart`), so the walk to the platform counts.

Limits: only lifts in the ski data count. Railways that take skiers up (the Parsennbahn from Davos, the Gornergrat)
are not in it, so for Parsenn it offers Klosters only. Where two lifts leave from one place (Le Châble), it is named
after the longer one.

## Your speed, measured

Each app keeps daily totals on the device. The [shared rules](../engine/rust/crates/rules/src/sport/ski.rs) estimate your pace from sums of distance and time by difficulty.

Off until switched on: **Track my skiing speed** in Settings › Add-ons › Ski areas (`ext:ski:track`). While it is on
and you are in a ski area (its box, plus 40 m), each GPS fix (the `position` extension point) is matched to the
nearest rated one-way run within 40 m. Two fixes in a row on the same run, going down it (runs are drawn downhill),
are a stretch skied: its seconds, its metres along the run (the run's length, as the router counts it, not the turns
across it) and the top speed: the phone's own speed when it gives one that fits the stretch (above 0, and under 1.5
times the stretch's speed or 15 km/h more), else the progress along the run over 5 s or more (over 1 s the fixes'
error is most of it). Left out:

- fixes coarser than 25 m, and simulated ones (the developer options' walks);
- going up a run (a lift beside it), and a fix nearer a gondola, cable car or funicular than the run (they also ride
  down; lifts that only go up are told apart by the direction, so a run under a chair lift keeps its fixes);
- a jump faster than 120 km/h from the fix before (that fix is dropped; if it is over 40 m beyond 120 km/h and the
  next fix agrees with the dropped one, the one before was wrong: tracking goes on from the next, its stretch and the
  one after not counted), a gap over 20 s, and under 3 km/h (standing, queueing). A stretch under 3 km/h (or up to
  40 m backwards) shorter than 5 s is not dropped yet: the next fix is measured from the same one, so the fixes'
  error along the run is not counted only when it is forwards (which made slow skiing look fast);
- a stretch further along the run than the fixes are apart (×1.3 + 5 m): a fix snapped onto the run's other leg at a
  hairpin;
- runs without a difficulty, and two-way runs and connections (going up them is not told from skiing them).

Limits: phones stop sending locations with the screen locked, so only skiing with the app open is measured; and a
train, a road or a path within 40 m of a run, going the run's way downhill, can be counted as skiing.

Only sums are kept, per Swiss day and difficulty (`ext:ski:history`: seconds, metres, top km/h), the last 100 days,
on the device; what is read back is checked (`sanitize`). Turning it off keeps them, and so does removing the add-on
(the switch too: tracking resumes when it is added back); **Delete my ski history** under the switch removes them. The settings show
the average and top speed by colour for the last day skied and all days. After 10 minutes on runs, the speed row of
a route offers **Mine**: the easy-run speed that gives the measured time on all runs at the router's pace for each
colour (`measuredKmh`). It is picked only by hand (`ext:ski:kmh` = `mine`) and then follows the measurements; a
speed picked otherwise stays. Measured on the move, it is a little quicker than the presets, which count stops.

## Lift busyness

Each app matches the lift reports to its area. The [shared rules](../engine/rust/crates/rules/src/sport/ski.rs) estimate the waits for all lifts in the area together, using the Swiss date and time supplied by the app.

A switch on the add-on's card in Add-ons, off by default (`ext:ski:busy`). No Swiss resort publishes its lift queues
(searched December 2026: LAAX, Zermatt and Vail's apps keep theirs in the app; Skidata and Axess sell gates, not
data), so what is real and what is guessed are kept apart:

- **Open or closed** is real: [LiftRadar](https://liftradar.eu/api) (CC BY 4.0, from infosnow, which must be
  credited), read from the browser (it allows any origin) about three times a day, and by us once an hour per area, as
  it asks (sooner only after a read that failed, or once a resort's status turns 12 hours old). An area's resorts are
  those LiftRadar links to it or places in its box (2 km round); their lifts are matched to ours by name: the words
  two names share (Dice ≥ 0.6, the lift's kind and ref left out), never a drag lift to a chair, a carpet or a
  funicular, never two names whose numbers differ (Plateau Rosa 3 and 1; I is 1). One left over that LiftRadar names by its
  ends and its own name, "Zermatt - Furi (Matterhorn-Express)", is ours of that own name beside our lift of those ends
  (both ends within 300 m: Matterhorn Express 1, not 2 to 4). Only `open` and `closed` count;
  `unknown`, `preparation` and the like leave the lift as if LiftRadar did not have it. A read that fails is tried
  again at the first ask 5 minutes or more later (not at every pan of the map); a resort that cannot be read leaves
  the area's others, and has them all read again at the first ask 5 minutes or more later. For a resort that gives no time of its own (`updated_at` null: Davos,
  Klosters and Engelberg in December 2026), the time LiftRadar read it counts, and is shown as "read 09:41". A resort's status more than 12 hours old
  is not used (LiftRadar went a day without a read in December 2026): its lifts get the estimated wait only, and are
  no longer drawn closed; an area's read is kept no longer than its oldest status is fresh. In December 2026, 83 of
  our 232 areas had a resort, and 710 of their 1,049 named lifts a match.
- **The wait** is an estimate (`estimateWait`): a peak wait by the kind of lift (cable car 12 min … drag lift 4),
  times the share of the day's crowd (Swiss time: from 08:15, most at 10:00, little at lunch, shut after 16:30), ×1.6
  at weekends and ×1.4 from 24 December to 6 January and in February (the sports holidays); at most 25 min.

With it on: a lift's card says "Open · about 6 min wait (estimate)" (just "Open" outside the usual hours) or
"Closed", with "infosnow via LiftRadar · 08:12" under it; closed lifts
are faded on the map; and routes leave closed lifts out and count each lift's estimated wait instead of 2 minutes
(outside the opening hours there is no estimate: 2 minutes then too; a route waits at most 3 s for LiftRadar, then
goes without it). `apps/web/tests/test_extensions.mts` tests the matching and the estimate.

## The router

The [shared Rust router](../engine/rust/crates/rules/src/sport/ski.rs) runs Dijkstra on the device. It builds a graph for each difficulty level and searches backwards from the destination to compare starting stations.

- **Runs** are one way, the way they are drawn in OpenStreetMap (downhill), unless tagged `oneway=no` or
  `piste:type=connection`. Speed: yours on easy runs, 90 % on red, 75 % on black, 60 % on ski routes. A run without a
  difficulty counts as red, a connection as blue. Runs harder than the option's are left out.
- **Lifts** are ridden end to end (no getting on or off halfway), up only, except gondolas, cable cars and funiculars,
  which also go down. Time: `aerialway:duration` where mapped, else the length at a typical line speed (chair 4 m/s,
  gondola 5.5, cable car 8, drag lifts 2.8), plus 2 minutes' wait (with Lift busyness on: the estimated wait, and
  closed lifts left out); none for a piece that goes on from another piece of the same lift (`j`), as from a station
  on the way. A lift whose name says it is out of service is never ridden (`outOfService`: "Reusch - Oldenegg -
  Hors-service", the only one in December 2026; German and Italian too).
- **On foot** (1 m/s): between vertices of different runs and lifts within 40 m (OpenStreetMap seldom joins a run to
  the lift station it ends at), and from the start and to the end, up to 300 m. One such walk at a time: a walk from a
  vertex leads to a copy of the next one with no walks of its own, so a route never hops on foot from vertex to vertex
  along or across a run it leaves out.

Run areas (closed ways) have no direction and are not routed on. `apps/web/tests/test_extensions.mts` checks the router on a small
made-up area and on every area of `data/ski/` (in December 2026 378 of 422 restaurants were reached from the valley
station of their area's longest lift), and that no option walks further than that or is as hard as another.

## The data (`data/ski/`)

```bash
pip install osmium
python3 tools/build_ski.py        # reads the Geofabrik Switzerland extract (tools/osm_pbf.py finds or caches it)
```

`data/ski/areas.json` lists the areas (id, name, box); `data/ski/<id>.json` holds one area's lifts, runs and places, loaded when
the map first shows it. The build:

- leaves out lifts and runs OpenStreetMap marks as no longer in use (`disused`, `abandoned`, `piste:abandoned`,
  `operational_status=closed|out_of_order|abandoned`; lifts also `access=no`);
- turns lifts drawn summit to valley, and one-way runs drawn uphill, the right way round by swisstopo's terrain
  heights at their ends (the profile service of api3.geo.admin.ch, cached in `~/.cache/osm-extracts/ski-heights.json`;
  `--no-heights` skips it, offline the build keeps what it has);
- marks the pieces of a lift drawn as several ways end to end (same name and kind) when they carry the same ride time
  (`aerialway:duration` is the whole lift's) or a piece is under 50 m with none: they share that time by length, and
  each piece after the first is ridden on with no wait of its own (`"j": 1`). The pieces stay apart, so a station
  between is still one to get on or off at; sections with times of their own and lifts meeting head to head are
  separate lifts;
- takes a run's name, number and difficulty from the downhill `route=piste` relations holding it where the way has
  none and they all agree; `piste:difficulty=extreme` counts as freeride (never offered for easier runs);
- writes a restaurant mapped both as a point and as its building once (the building: the point dropped when it is
  inside or within 10 m of a building of the same name and kind);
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

## The piste maps (`data/ski/maps.json`)

By hand, per area id of `data/ski/areas.json`: a map, a list of them (an area's panels, or the maps of its parts), or a
link only. A map: the picture's address on the lift company's, the resort's or Switzerland Tourism's site (linked to,
never copied into the repository: the maps are the lift companies' artwork; not a PDF, not a signed address), its size in px, and control points
`[lon, lat, x, y]` (`apps/web/src/extensions/ski/route.ts`). A link only, `{ "url": … }`: the operator's PDF or map page,
opened in a new tab, no dot. A piste map is a painting, not a projection, so a point's pixel is the flattest surface
through the control points (an affine fit plus a cone at each point, a linear radial basis): exact at the points,
and between two of them nearly straight, as a painted lift is (measured on the lifts with both ends as points,
December 2026: half stray under 0.4 % of the picture's width; the worst, 7 %, are painted curved; the
inverse-distance fit before it bent them twice as much). You get a dot only within 1.5 km of a control point and on
the picture (further, a perspective painting may not show the place: the dot landed in its sky); an area can reach
beyond its map (Corvatsch is not on Corviglia's). Area boxes overlap (Davos: Parsenn, Jakobshorn, Schatzalp…), so of
the areas you are in (their box, plus `REACH_M`, 300 m north–south), the one with the nearest lift or run first (while
its file loads: a box that has you without the margin, then the smallest), the button opens the first that has you on
a picture, of its panels the one with the nearest control point; else the first map of the best area. If the best area
is not in the list, no map, not a neighbour's: Davos's Bündalift is not on Parsenn's (`pickMap`). Over every lift vertex and every fourth run vertex of the areas in the list
(December 2026): no area got another's map or link.

To add an area: download the picture, read the pixel of at least 8 well-spread lift stations (a lift's first point
in `data/ski/<id>.json` is its valley station, its last its top station), then draw where the fit puts the other
stations on the picture and fix or drop points that are off. `apps/web/tests/test_extensions.mts` checks every entry: an area of the
list, an https address and no keys but `url`, `w`, `h`, `p`; a map: at least 4 points on the picture, each exactly a
vertex of a lift or a run, or a place, of the area (or of an area on the same picture), and each point, left out, put back
within 6 % of the picture's width (median); a link: its address only.
`tools/build_ski.py pistemap` helps: `check` an address will last, `grid` the picture to read pixels off, `stations` lists
the candidate points, and `fit` prints each point's left-out error and draws (`--overlay`) where every lift lands,
each of its vertices, and names the lifts whose middle strays over 2 % of the width off the line between their ends
(a painted lift is straight); aim for at least 8 points and a median within 5 %. A lift that strays needs a point
nearer it: one of its own vertices, read at the same share of the way along the painted line, or at the share of
the run's points beside it: two points close on the ground but far apart on the picture make the dot jump back.
Then draw the runs the same way (`mapPixel` over the `pistes` of `data/ski/<id>.json`): you are on them more than on the
lifts, and a run far from any lift (a valley run, the back of a summit) can land in the painted sky though every lift
fits. Pin those with the run's own vertices, at its hairpins and its end.

Where a picture may come from: one JPG, PNG or WebP of the winter map from the lift company, the resort's tourism
office or their own CDN (a CDN's resized or converted copy counts; so does the painting behind their live map, if
runs and lifts are painted on it); else from Switzerland Tourism's snow report (`snow.myswitzerland.com/schneebericht/`,
an area's page, "Pistenplan"), which has most resorts' maps: `static.stnet.ch/wispo/images/<area>/picture-<n>/<n>-o.jpg`,
and one too big for `check` through its own resizer, `img.myswitzerland.com/ext/w_3000,c_limit,q_80/<that address>`.
Compare its lifts with ours first: some are years old (Obersaxen's is from 2012, with lifts that are gone). Not
third-party copies (skimap.org, bergfex, onthesnow…), not stitched tiles, not
a signed address. `check` asks for 1200 to 4500 px wide, at most 12 MP and about 4 MB (8 MB at most), the same size
whatever the browser accepts (a CDN can send WebP to one and JPEG to another), and nothing that refuses a foreign
page. Without one, an area of 5 lifts or more gets a link to the operator's PDF or map page where there is one; a smaller one gets none.

December 2026: 98 of the 232 areas, 92 with a map and 6 with a link only (of the 90 areas of 5 lifts or more, 85: 79 maps).
The links are those with no picture that is big enough and shows today's lifts: Hoch-Ybrig, Obersaxen Mundaun (both
out of date), Sattel-Hochstuckli, Les Pléiades, Bannalp (too small) and Braunwald (no runs on it). Glacier 3000, Eggli and
Wispile are on Gstaad's map, with Schönried's; Adelboden-Lenk's has Engstligenalp and Betelberg, the Jungfrau's both
Grindelwald areas, Andermatt's Disentis. Of the 98 areas of 2 to 4 lifts, 13 have a map (most others publish none, or one under 1200 px).
How accurate, as that left-out median: 0.2 to 4.7 % of the picture's width (Zermatt 53 px of 3262; Arosa Lenzerheide
1.1 % on 55 points: the painting bends the valley a lot, so it takes many). Points were added on lifts that strayed
off their painted line; those `fit` still names are painted curved, or bend on the ground too. Near a control point it is closer: enough to tell which
lift or run you are on, not which turn. Some pictures are older than this season (Ischgl-Samnaun 2016, Davos 2017/18, Arosa Lenzerheide 2020/21, Scuol
2020, Wildhaus 2020, Kandersteg 2021, Belalp 2023/24, Laax before 2024/25: a
newer one, where there is one, is a PDF or too big); the lifts on them were compared with ours.
The addresses are the operators' own or Switzerland Tourism's, and break when a new edition is uploaded: `node apps/web/tests/test_extensions.mts` does not
fetch them, `python3 tools/build_ski.py pistemap check <url>` does.
