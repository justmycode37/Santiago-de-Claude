# The inside of a station in 3D (continuous view)

In the app this is the **3D stations** add-on (Settings › Add-ons; `src/extensions/station-3d/`, [extensions.md](extensions.md)): its "3D view" buttons, the view and the indoor position. The walk through a modelled station on the 2D map (the model and its router, `Station3D.loadData`) is core and works without it.

**3D station layout** opens the other train and rack-railway stops in the same viewer. Platform footprints, track curves, mapped rooms and access paths are local geometry in metres. Surveyed platform edges and mapped platform centre lines have schematic widths where outlines are missing. Storey heights and untagged building heights are schematic. The layout identifies missing platform geometry. Where ATLAS gives a platform length, a schematic strip can use that length at the boarding point. Its floor controls support inspection. For a journey through one of these stations, **3D view** draws the planner’s walking directions, including its floor changes, inside the layout. The same walk opens from its platform popup. The standalone viewer also offers a platform-to-platform walk at layouts with two named platforms when the walking network connects them. Indoor positioning uses the separately modelled routing graphs.

The bundled snapshot adds 1,730 layouts. Of these, 1,432 have mapped platform outlines, 241 have edge or centreline geometry, and 33 use recorded lengths. The other 24 have track and boarding locations with no established platform boundary. Five of those include paving traced from SWISSIMAGE.

The November 2026 platform review updated 34 layouts using swissTLM3D. It includes the before-and-after horizontal measurements for all 59 stations originally over 5 m. [Station platform accuracy report](../archive/docs/station-platform-accuracy.md)

### Rebuilding the nationwide layouts

Install Python packages `osmium` and `shapely>=2`. Supply a [Switzerland OSM PBF](https://download.geofabrik.de/europe/switzerland.html), the ATLAS traffic-point CSV used by `tools/build_platforms.py`, and the [SBB platform-edge CSV](https://data.sbb.ch/api/explore/v2.1/catalog/datasets/21196_behig-haltekantepunkt/exports/csv?select=haltekante_fid,punkt_stationierung,geopos,kundengleisnr,bps). The builder uses the checked-in ATLAS catalogue. For cross-border stations and stops with sparse platform mapping it reads what lies around the stop from the Geofabrik extracts of Switzerland and the regions around the border (`tools/osm_pbf.py`, which downloads the regions once to `~/.cache/osm-extracts/`, about 5 GB) and caches it per station in the border cache. Five trackside paved areas are traced from SWISSIMAGE by swisstopo. These surfaces are identified separately from platform outlines.

```sh
python tools/build_station_layouts.py switzerland.osm.pbf --traffic traffic-point.csv --kerbs kerbs.csv --cache station-features.json --border-cache border-extracts
node tools/test_station_layouts.mts
```

Use fresh cache paths when updating inputs. The generated database in `stations3d/layouts/` is available under the [Open Database License](https://opendatacommons.org/licenses/odbl/1-0/), with data from [OpenStreetMap contributors](https://www.openstreetmap.org/copyright), SBB Open Data and ATLAS. Each pack groups station IDs by their first five digits; the build also writes each station as a file of its own (`stations3d/layouts-<hash>/<uic>.json`, the same form with only that station, in a folder named by the content of all of them), and the app fetches only the stations it shows. To open a generated layout directly, use e.g. `station3d-solid.html?key=rail-8509251` for Samedan.

`station3d-solid.html?key=zurich` shows a station as **one building at true heights**, not as floors pulled apart:

- floors as slabs at their real heights (stretched ×2.2 upwards by default, so the floors read; ↕ switches to 1×),
  with the **wells** cut out where stairs and escalators go up or down through them;
- every **escalator** as a band with chevrons in its running direction (teal = up, orange = down, grey = unknown) on a
  closed truss, with glass balustrades and a handrail; every **stair** as a solid flight: all its steps (from
  OpenStreetMap, else its rise; never treads under 28 cm in plan, finer ones alias from afar), the strings along its
  sides down to a sloping underside, and handrails (stairs OpenStreetMap draws steeper than 40° as a striped slope);
  **lifts** as glass shafts between the floors shown, with a quiet ring at each floor they stop at — the lift the way
  rides keeps its shaft in view (the cut does not take it) and has rings in the way's colour where you get on and off;
  ramps as slopes; a landing where a stair ends on no floor of the model (a street bridge, a pavement);
- walls where OpenStreetMap has them (doorways left open), kerbs at the edges of indoor floors, railings round the
  wells, named rooms as low opaque blocks (their height is schematic: they mark the shop without hiding the way), and
  **pins for shops and services** (209 at Zürich HB, all of ShopVille and the passages);
- tracks with their beds, platform numbers, sector letters, the names of the halls and passages, entrances;
- **round the way**: tickets, toilets, information, meeting points and lockers within 35 m of it are named on it, and
  the buildings within 130 m are drawn as faint footprints, the named ones (Sihlpost, KKL, the main hall) as quiet
  landmarks for the way out;
- **your way** as a yellow tube through it all, with small arrowheads every 9 m in the direction you walk; thinner on
  stairs, escalators and ramps so the steps under it show; through the escalators and down the lift shafts. The
  floors above the way are cut open along it (a corridor cutaway: the rest of each floor stays), and a faint copy of
  the tube shows through any floor that still hides it. In a step, the play-through and while following you, whatever
  stands above the floor in focus between the camera and it is cut out too (a round see-through hole), so no floor or
  shop hides the step. Stairs, escalators and ramps are cut or kept whole by where they start (cutaway's `base`): one
  that starts at or below the floor in view shows all the way up to the floor it reaches, not just its first steps.
  On walks the tube follows the same path as the walker and the eye (below), in the open part of a passage.

## The card

The step at hand, the train and the notices are one **sheet** at the bottom. It opens at its smallest (the step in two
lines at most and its buttons first, then where to get on), is dragged up by its grip (or anywhere on it that is not a button) to half the
screen (the coaches, the legend) or to all of it (with the list of steps), and remembers the size. In first person and
while the way plays it drops to its smallest by itself and comes back after. The view frames the way in what the sheet
leaves free (the camera's centre is moved up by an off-centre projection, `setInsets`; not in first person, so the
horizon stays put), and labels under the sheet are not shown.

### Find your way

Opened to look round (a departure board's "3D view": `explore` in `Station3D.open`), the card offers the station's
places (`wayPicker()` in `src/station-view.ts`): from where you are (the default once the position is in the station;
the floor seen, else the likeliest, at the moment of the tap), an entrance or a platform, to a platform (one tile
each), a tram or bus stop (one tile per stop: the pole nearest the start), the nearest ticket machine, toilet,
lockers, information or meeting point, or a way out. Places closed today are left out (`StationRoute.isClosed`). A
pick draws that way as a journey's walk is drawn (Start, ▶, the steps, the floors it uses), with the journey settings
(step-free and the rest). "Other way", Done, Back and Escape go back to the choice; Back again closes the view. The
way a platform's board opens with near the station has "Other way" too. A whole station's board (from the search's
"Departures") opens on the choice: its point is only the middle of its platforms, no place to go to. Not for a
journey's walk, nor for a station shown as a layout only (`layoutNote`).

## Guidance in the model

Labels stay few on purpose. With the whole way shown, each change of floor is a small chip ("Lift ↓ −4"). Once you
go step by step, play the way through or walk it, **one sign** names the manoeuvre at hand: the step's own stair,
escalator, ramp or lift, or on a walk the next change of floor, with the distance to it ("In 25 m **Lift ↓** −4
Löwenstrasse"); in a lift or on an escalator it rides along. The piece of the way the step covers is drawn thicker
with a white casing. The full sentence ("Take the lift down to platform 32") is in the card, with what comes next.

- **Play-through** (▶ in the card): a walker goes the way at about six times walking pace and the camera follows
  behind and above it; the card and the sign change as it reaches each step. The timeline is made of the router's
  seconds per step, so a lift ride (no metres) takes its time too. A drag, a step button or a floor pauses it. With
  reduced motion it goes step by step (every 3.5 s) instead.
- **Where you are** (`setUser`, fed by the app's GPS and the indoor position of `indoornav.ts`): a blue puck with its
  accuracy and heading. On the way (within 25 m, accuracy 40 m or better) it also sets the step at hand: after two
  fixes on a new step or 3 m into it, never within 20 s of you stepping through the way yourself, and without moving
  the camera. The ◎ button follows you (a drag stops it).

- **First person** (👁 in the card, then ▶; in the app only with Settings › *First-person walk-through* on, off by default): the play-through at eye height (1.65 m) and true heights (1×), with fog
  for what is far; below ground the distance is dark (a tunnel, a hall's far end), at street level it is the sky. The
  model is closed and dressed for it (small canvas textures drawn once, `surfaces()`):
  - **walls** as high as the room (to the floor that lies over it, at most 3.4 m — not merely the next level of the
    table: Zürich's −3 is 1.8 m above −4, elsewhere): below ground the walls the **cadastral survey** measured (where
    its outline of an underground building or underpass runs within 1.5 m of the floor's edge; the floor is drawn on up
    to them) and every other edge of a floor except the platform edges along the tracks, at street level and above the
    edges of the indoor floors, and OpenStreetMap's own walls. They are schematic (OpenStreetMap has the outline, not
    the wall; the card says so), in panels with a skirting and soft shade at the foot and under the ceiling. Each wall
    **opens where you walk**: wherever the way, a path of the walking graph, a stair, an escalator or a ramp crosses it,
    so the way never runs through a wall; openings less than 1.2 m apart are one, and what is left between them under
    1 m (a blade) goes;
  - **floors** of stone tiles, open where a stair or an escalator passes under them within head height (so the eye
    never goes through a floor on the way down); a floor with tracks is drawn thick enough to reach below their bed;
  - **ceilings** below ground at the room's height with panels and light strips, open over every stair, escalator,
    ramp and lift that passes through and over the wells of the floor above, seen from below only;
  - **tracks** in a trough: concrete bed, rails, the white safety line 1.2 m in from every platform edge; below ground
    a ceiling over the tracks 4.1 m up (a double-deck coach fits), the drop to it along the platform edge, and a wall
    along the outer side of the outer tracks, so past a platform's edge there is a station, not the void;
  - **shops** as fronts to the ceiling in the colour of their kind (a plinth, glazing between mullions lit from
    inside, a fascia): a room of OpenStreetMap all round its outline, a shop mapped only as a point (all of Zürich's
    ShopVille) as a front 4 m wide on the wall nearest it (within 5 m). A room the way walks through is not drawn
    (OpenStreetMap's path runs through it). Names come from the labels: only of your floor, not behind a wall or a shop
    (tested in the floor's plan, four times a second);
  - **stairs** with closed strings, a balustrade and a handrail on each side; escalators with their handrails;
  - the survey's **pillars** (to the ceiling, or up to the canopy over them) and **platform canopies** (at the height
    of a building or roof of the model over them, else 4.6 m);
  - the eye, the yellow line on the floor (and the walker of the play-through, and the tube in the model) follow one
    smoothed copy of the way: on walks averaged over ±2.5 m (OpenStreetMap's corners and zig-zags rounded; stairs,
    escalators and lifts keep their own line), then moved **into the open**: OpenStreetMap often draws a passage's path
    along one side of it, or a hall's along its wall, so at each point the place square to the way (up to 4 m either
    side, on a floor, not across a wall) with the most room up to 2.8 m round it is taken: the middle of a narrow
    passage, 2.8 m off the walls of a wide one (`centre`, smoothed over ±6 m; it tapers off over 4 m to the ends of a
    walk and to where the way goes through a doorway, so it meets the stairs, lifts and doors where they are). Then it
    is kept 0.65 m off walls, pillars, railings, lift shafts and shops (a point inside a shop is moved out through its
    nearest side), and wherever the result would cross any of them the way keeps its own line.

  First person's shader programs are compiled ahead, while the view is idle (`prewarm`), and the trains' skins are
  uploaded when they are made: entering first person and a train coming into view do not stop the view.

  The eye looks where the way goes 7 m ahead (2.5 m on stairs and escalators, pitch at most 20°), turning by yaw and
  pitch. In a lift you stand in its car, drawn round the eye: steel doors with glass in them, glass sides (the floors
  go by), a handrail, a light in the ceiling, and over the doors its display (the way it goes, the floor it passes);
  the lens widens to 64° in the car, and a small chip at the top says where it goes. Out of a lift at the end the eye
  turns along the platform, or to the door of your coach when a train is there. Paused, a drag looks round; ‹ › go to the start of a
  step; a floor, ⌂, ◎ or 👁 again leave it.

What it does not have: inner walls (the survey has only the outer outlines of what is built below ground, and no
heights), signs at eye level, the survey at Lausanne and Luzern (Vaud and Luzern do not publish it openly). Where such data
could come from (the cadastral survey's underground outlines are open data and the most promising; Google's and
Apple's indoor data cannot be used) is in [station3d-interior-data.md](../archive/docs/station3d-interior-data.md); more open data and
covering every Swiss station in [station3d-research.md](../archive/docs/station3d-research.md).

When the walk ends at a platform to board a train, that train stands at the platform as a hologram: its coaches,
their classes, where to get on (the walk is aimed at that sector) and how full each class is expected to be. See
[train-formation.md](train-formation.md). It stands on its rails (on the track bed, under the platform's edge) and fades into the
fog in first person. When the journey gives no train there (the view opened from a platform, the presets of the
development page), a **typical train** stands at the platform the way ends or starts at: four plain coaches round where
the way arrives, quieter, with no classes and no boarding zone, single-deck on narrow-gauge track; without sectors in the
model (Bern's RBS platforms) it stands along the platform's own walkway. The shimmer redraws the view only while a train
is in view. Trains at other platforms are not drawn: they would read as yours.

Step by step (**Next ›**), the camera looks across each floor change so the climb shows in profile, a stair or an
escalator close up; **Whole way** shows it all. The floor buttons lift away everything above a floor (its outlines stay, as a ghost). Labels are
limited to about 15 at a time, the way's own first.

## Data

Stations with a continuous view: every model (`stations3d/solid-index.js`), see the coverage below.
The Bern-area companions were built from the OpenStreetMap cache of 21 November 2026; their models are unchanged.

### Coverage

A station gets a detailed model only where OpenStreetMap maps it well enough for one: its floors (`level=*`), the
stairs and lifts between them (with their levels or step counts) and its platforms. A model whose floors, stairs and
lifts are wrong is worse than the generated layout it replaces, so busy stations with thin mapping are left out.
Each new model replaces the station's generated layout (`stations3d/layouts/`, whose builder leaves out every stop id
of `stations3d/index.js`).

| Model | Stop ids | Floors | Since |
| --- | --- | --- | --- |
| Zürich HB, Bern, Wankdorf, Europaplatz, Brünnen Westside, Bümpliz Nord, Basel SBB, Luzern, Lausanne, Genève | see `stations3d/index.js` | | November 2026 |
| Winterthur (`winterthur`) | 8506000 trains, 8506899 Bushof, 8588552 Museumstrasse/HB | two underpasses (−1), platforms and streets (0), car park over the platforms (1–3) | December 2026 |
| Zürich Oerlikon (`oerlikon`) | 8503006 trains, 8580449 trams and buses (Bahnhof), 8591062 buses (Bahnhof Nord) | west underpass and east passage (−1), platforms and streets (0); the streets dip 5–7 m under the railway in the north-east | December 2026 |
| Olten (`olten`) | 8500218 trains, 8572352 buses (Bahnhof) | north and south underpasses (−1), platforms and streets (0) | December 2026 |
| Aarau (`aarau`) | 8502113 trains (SBB and AVA), 8502996 buses (Bahnhof), 8511309 buses (Bahnhof Süd) | two underpasses and the shopping level under the hall (−1), platforms and streets (0) | December 2026 |
| Chur (`chur`) | 8509000 trains (SBB and RhB), 8581044 buses (Bahnhofplatz), 8575112 PostAuto (Postautostation) | underpass (−1), platforms and Bahnhofplatz (0), Gürtelstrasse and the stair landing (1), the Postautostation deck over the tracks (2); car park lobby (−2) | December 2026 |
| Zollikofen (`zollikofen`) | 8504410 trains (SBB and RBS), 8571392 buses (Bahnhof) | platforms and Bernstrasse (0), the footbridge over the tracks (2) | December 2026 |
| Zürich Stadelhofen (`stadelhofen`) | 8503003 trains, 8503059 trams (Bahnhof; the Forchbahn's stop, a train stop in ATLAS) | the Stadelhofen Passage (−1), platforms and Stadelhoferplatz (0), the Promenade over platform 2/3 (1) | December 2026 |
| Zürich Hardbrücke (`hardbruecke`) | 8503020 trains, 8591060 trams and buses (Bahnhof, on the bridge) | the underpasses (−1), platforms and the Gleisbogen (0), the Hardbrücke with the tram and bus stops (1); OSM's level 1 for the island platform 2/3 corrected to 0 from step counts and terrain | December 2026 |
| Zürich Enge (`enge`) | 8503010 trains, 8591058 trams (Bahnhof, Tessinerplatz), 8591059 trams and buses (Bahnhof/Bederstrasse, on the bridge) | the two underpasses (−1), platforms and Tessinerplatz (0), Bederstrasse and its bridge over the tracks, Grütlistrasse (1) | December 2026 |
| Zürich Wiedikon (`wiedikon`) | 8503011 trains, 8573710 trams and buses (Bahnhof) | the platforms in their cutting (−1), the station building and the streets (0) | December 2026 |
| Zürich Wipkingen (`wipkingen`) | 8503015 trains, 8591066 buses (Bahnhof) | the underpass from Dammstrasse (−1), platforms (0), Nordbrücke over the tunnel portal (1); the platforms climb 3 m from south to north and are drawn flat | December 2026 |
| Zürich Tiefenbrunnen (`tiefenbrunnen`) | 8503004 trains, 8576182 trams and buses (Bahnhof) | the underpass from the lake side to Seefeldstrasse with a ramp from each platform and a lift at its east end (−1), platforms, the tram loop and the streets (0) | December 2026 |
| Stettbach (`stettbach`) | 8503147 trains, 8591065 trams and buses (Bahnhof) | the platform below ground, its north end in the open cutting (−1), the tram loop with the bus stops, Stettbach Süd and the footbridge at the north end (0); OSM counts the floors from the platform at the north end, corrected from terrain | December 2026 |
| Zürich Altstetten (`altstetten`) | 8503001 trains, 8591056 trams and buses (Bahnhof), 8591057 trams and buses (Bahnhof N) | the underpass (−1), platforms and the streets (0); the island platforms 3/4 and 6/7, which OSM does not map, from the cadastral survey, named by SBB's kerb lines; the foot and cycle tunnel at the west end as a sloping path about 4 m down | December 2026 |
| Zürich Wollishofen (`wollishofen`) | 8503009 trains, 8502495 buses (Bahnhof), 8591080 buses (Bhf/Werft), 8591081 trams and buses (Bhf/Staubstrasse) | the underpass with stairs and ramps from both sides and from the island (−1), platforms and streets (0); Mythenquai and the landing of the Seestrasse ramp at their own heights (−0.2, −0.7) from step counts and terrain | December 2026 |
| Zürich Selnau (`selnau`) | 8503090 trains (SZU), 8591064 trams (Bahnhof, on Selnaustrasse and Kasernenstrasse) | the platform under the bed of the Sihl, 14.7 m down (−2; ATLAS), the south passage (−1), the streets and the north entrance on the Sihl bridge (0); the landing of the north stairs from their lengths in plan (OSM has no step counts there) | December 2026 |
| Zürich Affoltern (`affoltern`) | 8503008 trains, 8591054 buses (Bahnhof) | the west underpass (−1) with open landings 3.4 m down (−0.7) from terrain and step counts, platforms and streets (0); the Kunzweg under the tracks as a sloping path at terrain heights; the level crossing of Zehntenhausstrasse at the platforms' west end | December 2026 |
| Zürich Seebach (`seebach`) | 8503007 trains | the underpass at the east end (−1) with a ramp up to the island in a slot in the platform, stairs and a ramp up to Felsenrainweg and a winding ramp up to Bahnhaldenstrasse, the platform and the streets (0); OSM has no levels there, set from step counts and terrain | December 2026 |
| Zürich Leimbach (`leimbach`) | 8503094 trains (SZU), 8591061 buses (Bahnhof) | the underpass at the north end (−1), 3.5 m down from the step counts, open at its east end onto the bank of the Sihl and the footbridge Leimbachsteg, with stairs and ramps to both platforms and Leimbachstrasse; the platforms and the street (0); OSM has no levels there; the ramp at the north end of platform 1 is about 20 % in OSM and is not step-free | December 2026 |
| Zürich Saalsporthalle (`saalsporthalle`) | 8503087 trains (SZU), 8591329 trams (on Allmendstrasse and Giesshübelstrasse) | the underpass at the south end, level with Allmendstrasse, and the path under the tracks at the north end (−1), and the platforms on the embankment and the bridge over Giesshübelstrasse (0); OSM has levels only on one stair, set from step counts and terrain; the streets round the station, 2.5 m below the platforms, between the two at terrain heights; the platforms fall about 2 m to the north and are drawn flat; Sihlcity and Kalanderplatz left out (OSM gives them the mall's own floor numbers) | December 2026 |
| Zürich Brunau (`brunau`) | 8503086 trains (SZU), 8511410 buses (Bahnhof) | the platforms and Allmendstrasse (0) and the footbridge over the tracks at their north end (1), 5.8 m up from step counts that do not agree (45, 28 and 14 steps: 427.8-429.6 m), sure to about a metre; Muggenbühlstrasse east of it at terrain heights, its climb south left out; platform 2 has stairs only (OSM: wheelchair=limited) | December 2026 |
| Wetzikon (`wetzikon`) | 8503123 trains, 8576105 buses (Bahnhof), 8594731 buses (Bahnhof Süd) | the two underpasses (−1) and the sunken forecourt at the south-west mouth of the main one, platforms and streets (0); OSM has no level here at all; the ramps to the island platforms are step-free, the way from the streets into the underpass is not (stairs, and 17 % slopes from the forecourt) | December 2026 |
| Uster (`uster`) | 8503125 trains, 8573504 buses (Bahnhof) | the three underpasses (−1), the main one rising to its north-east mouth on Industriestrasse, platforms and streets (0); OSM has no level here, heights from step counts and terrain; ramps to both platforms | December 2026 |
| Dietikon (`dietikon`) | 8503508 trains (SBB and Aargau Verkehr), 8587020 trams and buses (Bahnhof) | the south underpass with a lift to every platform (−1), platforms and streets (0); the north underpass is shallower (26 steps against 32–33) and lies on level −0.8, so its ramps come out at 13–14 %; OSM's lifts stand on the underpass's way with no path onto the platforms, which the station table adds | December 2026 |
| Wädenswil (`waedenswil`) | 8503206 trains, 8503798 buses (Bahnhof) | the north underpass with a lift to platform 2/3 and the south underpass (−1), platforms, the bus station and the town (0); the lake side lies 1–1.5 m lower; SBB's kerb of track 9 runs along OSM's platform 1, which carries both numbers | December 2026 |
| Thalwil (`thalwil`) | 8503202 trains, 8573168 buses (Bahnhof) | the underpass (−1), platforms and the lake side (0), the north and south footbridges with lifts to both platforms, level with the town up the hill (1); ATLAS's edge 2, on no platform and no kerb, is left out | December 2026 |
| Effretikon (`effretikon`) | 8503305 trains, 8575918 buses (Bahnhof) | the underpass (−1), platforms, the station building and the bus station (0); OSM maps no lift, so the island platforms have stairs only; the east exit comes up to a landing below the street | December 2026 |
| Bülach (`buelach`) | 8503400 trains, 8503702 buses (Bahnhof) | the underpass (−1), the island platforms and the bus station (0), the upper east exit on Schaffhauserstrasse (+4.1 m); OSM maps no lift: 1/2 and 5/6 have ramps, 3/4 is step-free from the bus station along its south end; the spiral ramps at 3/4 and at the upper exit are drawn too short to be step-free | December 2026 |
| Wallisellen (`wallisellen`) | 8503129 trains, 8587655 trams and buses (Bahnhof) | the west and east underpasses (−1), the island platforms, Bahnhofplatz with the Glattalbahn and bus stops (0) and the Richti quarter south of the tracks (1.2–2.8 m lower); OSM tags no level here: the heights come from step counts and terrain; ramps to both islands (5/6 only from the east underpass, 11.6 %) | December 2026 |
| Rüti ZH (`rueti`) | 8503121 trains, 8576103 buses (Bahnhof) | the west underpass (a foot and cycle tunnel, stairs only) and the east one with a ramp from each platform (−1), platforms and the bus station (0); north of the tracks the ground climbs 1–5 m, and both underpasses also open into cuttings (2.6 and 3.7 m below the platforms); OSM tags no level and maps no lift | December 2026 |
| Schwerzenbach ZH (`schwerzenbach`) | 8503127 trains, 8576127 buses (Bahnhof) | the underpass (−1) with a ramp to each platform and a lift to Kornstrasse, platforms and the bus station (0); OSM tags no level here; a second small underpass to the south-east as the builder infers it | December 2026 |
| Horgen (`horgen`) | 8503204 trains, 8503855 buses (Bahnhof) | the main underpass (−1) and the shallower west underpass (−0.8, 3.7 m down), the island platform, the bus station and the streets (0), the footbridge at the east end with lifts to the platform, the lake side and Bahnhofstrasse, and the Piazza deck it reaches up the hill (1, +6.8 m, from step counts that agree within 0.4 m); OSM tags no level on the underpasses; the path from the bus station down to the west underpass is 15 % steep, so the step-free way to the platform is the footbridge's lifts | December 2026 |
| Oberglatt ZH (`oberglatt`) | 8503312 trains, 8573237 buses (Bahnhof) | the underpass (−1), 4.4 m down as terrain reads it at its open ends (the stairs to 2/3 count 33 steps, 13 cm a step), with an open forecourt at its east end; platform 1, the island platform 2/3 and the bus stop beside platform 1 (0); OSM tags no level and maps no lift; ramps to both platforms (11 and 12 %); the way up to Zürcherstrasse on the hillside in the west is not step-free | December 2026 |
| Affoltern am Albis (`affoltern-albis`) | 8502224 trains, 8573178 buses (Bahnhof) | the underpass (−1), platforms and Bahnhofplatz with the bus station (0), Alte Obfelderstrasse up the hill north-west of the tracks (+2.0–2.4 m, 37 steps up from the underpass, which agree with terrain within 0.1 m); OSM tags no level on the underpass and maps no lift: ramps to both platforms (11.6–11.8 % to platform 1, 13.2 % to 2/3); the foot and cycle tunnel at the south-west end left out (its stairs have no step count) | December 2026 |
| Bassersdorf (`bassersdorf`) | 8503307 trains, 8503700 buses (Bahnhof), 8510517 buses (Bahnhof Süd) | the underpass (−1), open at grade to the lower ground south of the tracks (3.7 m below the platforms), platform 1 along the station building, the island platform 2/3, the bus station and the north side (0); OSM tags no level on the underpass and maps no lift: a 49 m ramp from the north side (8.1 %) and a ramp to 2/3 (11.3 %); platform 1 needs no crossing | December 2026 |
| Pfäffikon ZH (`pfaeffikon`) | 8503301 trains, 8573499 buses (Bahnhof) | the underpass at the north-west end (−1, 4.4 m down: terrain reads its floor at its open south-west mouth; OSM counts no steps on its stairs), the two side platforms, the bus station along platform 2 and the streets (0); OSM tags no level here and draws the platforms as lines; the ramp from platform 2 and the cutting up to Bahnhofstrasse are 14–15 % in OSM's geometry, so the model has no step-free way between the platforms | December 2026 |
| Dietlikon (`dietlikon`) | 8503306 trains, 8588314 buses (Bahnhof West) | the main underpass (−1), out at grade on Claridenstrasse in the east, and the shallower north underpass (−0.74, 3.1 m down, open at both ends), the platforms, the station building and Bahnhofstrasse (0), the footbridge Bahnbrüggli over the south end of the platforms (1, +7.8 m: 46 steps from each platform); the village rises 6–12 m to the west, the east side lies 2.5–4 m lower; OSM tags no level on the footbridge's ends and maps no lift: the ramps to the island are 15–17 % as OSM draws them, so platforms 2 and 3 are not step-free | December 2026 |
| Dübendorf (`duebendorf`) | 8503128 trains, 8587653 buses (Bahnhof), 8590548 buses (Bahnhof Nord) | the foot and cycle underpass (−1), level from its south-west mouth on Bahnhofstrasse, which lies 4.7 m below the platform, and rising to its north-east mouth; the island platform, the station building and the bus station (0); Ueberlandstrasse on the north side, 1.2 m above the platform at the lift up from the underpass (1); stairs from the platform's west end down to the path under the railway bridge, 7.3 m below it; OSM tags no level on the underpass, heights from step counts and terrain; a ramp to the platform (12 %) and the lift to the north side | December 2026 |
| Meilen (`meilen`) | 8503104 trains, 8576080 buses (Bahnhof) | the main underpass and the west underpass (−1), 4.6 m below the platform (27 steps from it to each), the main one rising 0.75 m to its south end, where 19 steps lead up to Dorfstrasse and a sloping path (10 %) runs out west along the tracks; the island platform, the bus station on Dorfstrasse and the north side at the top of the underpass's stairs (0); the north side's pavement climbing the hill above it (auto level 1); OSM tags no level on either underpass, heights from step counts and terrain; no lift, step-free by the ramp from the underpass to the platform (35 m, 13 %) | December 2026 |
| Stäfa (`staefa`) | 8503107 trains, 8576101 buses (Bahnhof) | the east underpass through the embankment (−1), out at grade on both sides (3.9 and 3.2 m below the platform, from terrain), with stairs down to it from both ends of a stairwell in the island platform; the foot and cycle tunnel at the west end, 3.5–4.3 m down, with a ramp up to the platform's west end through an open cutting (27 m, 13 %, read by terrain); the island platform 3/4, the station building, the bus station and the streets (0); OSM tags no level here and maps no lift: step-free only by the west ramp; left out: the west underpass under the platform's middle (stairs only; closed, no step count, so nothing gives its depth) and the pavement through the Goethestrasse road underpass, which does not reach the platform | December 2026 |
| Kloten (`kloten`) | 8503308 trains, 8587420 buses (Bahnhof), 8590693 buses (Breitistrasse/Bahnhof) | the east underpass (−1), 4.6 m below the island at the foot of its 27 steps and 43 m ramp up to it, rising to 3.3 m at its south-east mouth (the step counts of its four exits agree with terrain to 0.1 m), and the west underpass (−1, 15+14 steps up to the island, stairs to both sides); the island platform 3/4, the station building with the forecourt and the bus stops on both sides (0); OSM tags no level here and maps no lift: the island is step-free from the east underpass by its ramp (10.7 %), but the switchback ramp from the forecourt is drawn 16 m long for 4.4 m and the path out of the south-east mouth is 15 %, so in the model no way from the street into the underpass is step-free | December 2026 |
| Richterswil (`richterswil`) | 8503207 trains, 8576106 buses (Bahnhof, A–D) | the underpass at the south-east end (−1), 3.5 m below the platforms in the sunken forecourt it opens into on the town side and 3.1 m where it comes out onto the Strandweg on the lake side (terrain reads both: OSM counts no steps here), with stairs up to platform 2; platform 1 along the station building, at grade with the forecourt and the bus station, platform 2 and the Strandweg (0), the lake side 0.5–1.5 m lower; OSM tags no level and maps no lift: step-free everywhere by the ramp from the sunken forecourt up to the bus station (56 m, 6 %) and the Strandweg, which falls to the underpass at 11 % and reaches platform 2 at grade | December 2026 |
| Männedorf (`maennedorf`) | 8503106 trains, 8576029 buses (Bahnhof) | the Brunngasse (−1), a lane that dips under Bahnhofstrasse and the railway in the middle of the platform, 4.3 m below it where it lies open between the two (terrain reads it, and the stairs on their way up: OSM counts only the upper flight's 9 steps), with stairs up to the platform; the one platform (1) along the station building, at grade with it, Bahnhofstrasse (1 m lower) and the bus station (0.5 m lower) (0); the foot tunnel at the platform's north-west end, 5.2–6.4 m below the platform at the terrain heights of its ends, where Bahnhofstrasse has fallen towards the lake; OSM tags no level and maps no lift: the platform needs none, step-free from the street and the bus station | December 2026 |
| Nänikon-Greifensee (`naenikon`) | 8503126 trains, 8507906 buses (Bahnhof) | the Stationsstrasse foot underpass at the south-east end (−1), 3.6 m below the platforms where terrain reads it at both open mouths (OSM counts no steps here), with stairs up to platform 1, a covered ramp down from the Stationsweg beside platform 2 (23 m for 3.6 m: 16 % as OSM draws it) and sloping paths out to Stationsstrasse on both sides (4 and 13 %); the two side platforms, platform 1's path with the bus stop on Grabenstrasse and the Stationsweg along platform 2 (0); Greifenseestrasse's pavement under the railway bridge at the north-west end, 4.5–4.9 m below the platforms at its terrain heights, with stairs down from both platforms and a ramp from platform 1's side (5–9 %); OSM tags no level and maps no lift: step-free between the platforms through the underpass | December 2026 |
| Rümlang (`ruemlang`) | 8503311 trains, 8573241 buses (Bahnhof) | the underpass in the middle of the island (−1), 3.8 m below it where terrain reads its floor at its open east mouth (426.2 m; OSM counts no steps here), with stairs and a ramp up to the island through two wells in it (41 m: 9 %), stairs up into the station building, a ramp up to the bus stop and a path out east to Klotenerstrasse (10 %); the island platform 3/4, the station building, Bahnhofplatz and the bus stop (0); OSM maps no lift: no stairs between the island and either side, but the ramp to the bus stop ends on a landing 1.4 m below it (terrain reads 427.4 m where it comes out of cover, 428.5 at the landing), with stairs and a path drawn 4.6 m long for the rest (32 %, marked unfit for a wheelchair), so for a wheelchair the island is reached only from Klotenerstrasse in the model | December 2026 |
| Uetikon (`uetikon`) | 8503105 trains, 8587951 buses (Bahnhof) | the west underpass (−1), 3.3 m below the platforms where terrain reads its floor at its open north mouth (411.2 m; its 20 steps up to the station building's side would make it 0.6 m deeper), with stairs and a ramp (36 m: 9 %) up to the island in opposite directions, and a sunken path from the mouth up to the forecourt (5–9 %) and by 10 steps to platform 1; the Weihernweg underpass at the island's east end, open at both ends (411.7 and 411.1 m), with 24 steps up to the island; platform 1 along the station building, the island platform 2/3, the forecourt and the bus stops (0); the lake shore 4 m lower and the village up the hill left out; OSM tags no level and maps no lift: step-free to both platforms from the forecourt | December 2026 |
| Birmensdorf ZH (`birmensdorf`) | 8502221 trains, 8573718 buses (Bahnhof, A–D), 8583870 buses (Bahnhof Süd) | the underpass in the middle (−1), 4.5 m below the platforms at the foot of its stairs and ramp, falling from its north mouth, where the path along platform 2 comes down to it (484.2 m, 46 m at 8 %), to its south mouth above Zürcherstrasse (482.8 m), terrain reading both (OSM counts steps only on the way down to the street and tags no level); from its middle stairs up to platform 1 and the station building, and a ramp that turns back under the building up to the passage through it (56 m: 8 %), with stairs from its landing; the two side platforms, the station building and the path along platform 2 (0); below the station Zürcherstrasse with the bus stops of Bahnhof Süd (−2, 9.5 m down: a path at 8 % and 34 steps from the south mouth) and, rising east, the bus station (4–2 m down; 7 and 11 steps from the platforms' east end, and a path at 6–8 % up to the tip of platform 1); OSM maps no lift: step-free everywhere | December 2026 |
| Kilchberg ZH (`kilchberg`) | 8503200 trains, 8590673 buses (Bahnhof) | the footbridge in the middle (1), 8 m above the platforms where it lands on Weinbergstrasse (terrain 432.3 m; the 47 steps from the same street down to platform 2 make 8.0 m), with a lift down to each platform (OSM draws them 9 and 5 m north of the footbridge with no path to it; linked to it) and stairs down to Bahnhofstrasse; the north underpass (−1), 3.9 m down by its two flights of 23 steps from platform 2 (its stairs lie in cuts too narrow for the terrain model), with 19 steps up to Bahnhofplatz and a path drawn beside the north stairs 16 m long (24 %, marked unfit for a wheelchair); the south underpass, open at both ends, where terrain reads its floor (421.6 and 421.2 m: 2.9-3.3 m down; its steps would make it 3.4-3.7 m), with 20 steps up to platform 2, 17 and 5 steps up to platform 1, and a sunken path from Weinbergstrasse down to its west mouth (24 m at 12 %); the two side platforms, Bahnhofstrasse, Bahnhofplatz and the bus stop (0); 35 steps from Weinbergstrasse down to platform 2's north part (terrain 5.8 m, the steps 6.0 m); step-free to both platforms by the lifts | December 2026 |
| Herrliberg-Feldmeilen (`herrliberg`) | 8503103 trains, 8588011 buses (Bahnhof), 8590647 buses (Bahnhof West), 8595723 buses (Bahnhof Ost) | the north-west underpass (−1), 4.6 m below the island platform, open at its south-west mouth where terrain reads its floor (418.9 m) at grade with Seestrasse's pavement and the stop Bahnhof West; from the island's north-west end a ramp inside the island down to it (43 m: 11 %; terrain reads 422.3 m in its open cut, as the slope gives), 32 steps from its north-east end up to the hill side and a cycle-path tunnel along the tracks from the hillside down to it (46 m: 9 %); the middle underpass from the forecourt (4.1 m down by its 24 and 26 steps; not open), stairs only; the footbridge (1), 42 steps up from the island's middle (7.1 m; terrain 430.8 m where it lands on the hillside); the island platform 2/3, the station building, the forecourt and the bus stops (0); OSM maps no lift: step-free to the island only by the north-west ramp (from the forecourt 120 m along Seestrasse's pavement, falling 4.6 m) | December 2026 |
| Erlenbach ZH (`erlenbach`) | 8503102 trains, 8587965 buses (Bahnhof) | the underpass from the station building into the island (−0.83), 4.4 m below the platform by its 26 steps up to the island (it is closed and its stairs and ramps lie under roofs, so terrain does not reach it), with a ramp inside the island (37 m: 12 %), stairs inside the station building from Bahnhofstrasse (OSM draws them 3.3 m long for 3.8 m; drawn 6.4 m along the underpass's line) and, from the south, a path from Bahnhofstrasse and a covered ramp along track 2 down into it (25 m: 11 %; its head 1.7 m below the platform, where terrain reads it in the open); the island platform 2/3, the station building, Bahnhofstrasse and the bus stop (0); Drusbergstrasse under the railway bridge at the island's north tip (−1, 5.3 m down: terrain 414.3 m; the 29 steps up to the tip make 4.9 m), which Bahnhofstrasse falls north to; OSM maps no lift: step-free to the island by the south path, the covered ramp and the island ramp; the stairs at the island's south tip up to the Lerchenbergstrasse bridge left out (nothing measures the bridge) | December 2026 |
| Oberwinterthur (`oberwinterthur`) | 8506016 trains, 8587017 buses (Bahnhof, A–C) | the middle underpass (−1), 4.3 m below the island platform where terrain reads its floor in the open well at its west mouth (453.4–453.8 m; its 28 steps up to the island would make it 0.5 m deeper), with the 28 steps and a ramp inside the island up to it (37 m: 11.5 %), and from its west mouth a ramp under the canopy of the sunken forecourt up to the street and bus stop A (39 m; OSM's incline tags on its two pieces contradict each other and terrain, redrawn as one), and stairs from the forecourt's east side; the south underpass, a foot and cycle tunnel open at both ends, where terrain reads its floor (453.3 and 453.8 m; the 25 steps up to the island make 4.25 m), with a path up to the west side's street (49 m: 7 %), an open path out east and 20 steps up to Hegifeld; the island platform 3/4, the station building, the bus stops and the streets (0), which lie 0.5–1.5 m below the island and are drawn level with it; OSM maps no lift: step-free to the island by the middle underpass's ramps; left out: the north underpass (its west mouth covered, no step count on the stairs from the island's north tip, so its depth there is not measured) and ATLAS's edge 2 on a strip 1.9 m wide between two tracks with no path onto it, where SBB's data has no kerb | December 2026 |
| Bonstetten-Wettswil (`bonstetten`) | 8502222 trains, 8573726 buses (Bahnhof, A–D) | the underpass at the north end of the platform roof (−1), under track 2 only, 4.5 m below the island by its step counts (26 steps from the island: 524.3 m; 24 from the path east of the tracks: 524.1 m; it lies under the platform roofs, where terrain does not see it), with a ramp down inside the island from the south (41 m: 11 %, in three parts, its levels shared out by length) and stairs down inside it from the north, and on the east side the 24 steps and a switchback ramp up to the bus station (27 m at 8 %, then 23 m at 10 %; its landing 10 steps below bus stop A); the island platform 2/3, the station building, the bus station and Stationsstrasse (0), the east side 0.5–0.8 m lower; OSM tags no level and maps no lift: step-free to the island by the two ramps | December 2026 |
| Dielsdorf (`dielsdorf`) | 8503315 trains, 8573277 buses (Bahnhof) | the north underpass (−1), a foot and cycle path under the tracks, 4.3 m below the island platform at its east mouth, where terrain reads its floor (424.8 m) and the path climbs out of its cutting to Niederhaslistrasse (27 m at 9 %, the street 1.7-2.0 m below the platform), rising 1.2 m westward to its west mouth (426.0 m, terrain), from which a path climbs to the bus station's side (11 and 8 %) with stairs up to the bus station; from it a ramp up to the island through a slot in the platform (39 m: 10 %; its slope follows from the floor between the measured mouths) and stairs up to the station building's side; the island platform 2/3, the station building, the bus station and the streets (0); OSM tags no level here and maps no lift: step-free everywhere by the ramps; left out: the short south underpass (stairs only; closed, no step counts, and terrain's readings in its two stairwells 1.3 m apart) | December 2026 |
| Fehraltorf (`fehraltorf`) | 8503302 trains, 8573507 buses (Bahnhof) | the underpass in the middle (−1), 3.0 m below the platforms where terrain reads the forecourt at its open south-west mouth (528.7-529.0 m; OSM counts no steps here), reached from the bus stops by a covered ramp that turns back on itself beside platform 1 (49 m: 6 %), with stairs from the station building's side down to its turn, and on the south-west side a ramp up to platform 2 along the tracks (41 m: 7 %), stairs up to it and the path out to Am Talbach; the two side platforms, the station building, the bus stops and Bahnhofstrasse (0), platform 1 at grade with the street; OSM maps no lift: step-free everywhere by the two ramps | December 2026 |
| Rüschlikon (`rueschlikon`) | 8503201 trains, 8590771 buses (Bahnhof) | the north underpass (−1), open at three points where terrain reads its floor: 429.8 m at its west mouth (3.9 m below the platforms), with 21 steps up to platform 2's side and a path down from Weingartenstrasse (16 %); 429.5 m at the foot of the open ramp beside the tracks up to Bahnhofstrasse (25 m: 13 %), with 6 and 18 steps up to the path beside platform 1; and 428.9 m at its east mouth on Pilgerweg (4.8 m down), after it has passed under Bahnhofstrasse, whose 20 steps lead down into it (the step counts would make it 0.3-1.0 m deeper); the two side platforms, the path beside platform 1 (0.85 m lower, 6 steps or a ramp up), the station building, Bahnhofstrasse and Weingartenstrasse (0); Nidelbadstrasse with the bus stops up the hill in the west (1, +6.4 m, terrain); OSM maps no lift: step-free between the platforms through the underpass by the ramp to Bahnhofstrasse (13 %) and the path down from Weingartenstrasse (12 % as drawn); OSM's pavement of Pilgerweg joined to the underpass under the street corner, rejoined to Bahnhofstrasse's; left out: the south underpass (closed, its stairs under the platform roofs with no step count, so nothing measures it) | December 2026 |
| Andelfingen (`andelfingen`) | 8506047 trains, 8573196 buses (Bahnhof) | the west underpass (−1), 4.45 m below the platforms, open at both ends, where terrain reads its floor (398.8-398.9 m; the 27 steps from the north side make 398.6 m, the 37 from Ob der Gass 398.7 m), with a ramp from the north mouth up to Humlikonerstrasse (34 m: 12 %), a switchback ramp from Ob der Gass (+1.6 m) down to the south mouth (7 and 9 %) and 37 steps from Ob der Gass by a landing that a short bridge joins to platform 2's west end; the east underpass (−0.9, 4.0 m down: terrain 399.3 m at both ends, its 19 steps from the south side make 399.4 m), stairs only; the two side platforms (drawn as lines in OSM), the station building, Bahnhofplatz with the bus stops and Humlikonerstrasse (0); Landstrasse crosses the tracks at grade east of the station (level crossings with barriers); OSM maps no lift: step-free between the platforms by the west underpass's ramps or the level crossing | December 2026 |
| Buchs-Dällikon (`buchs-daellikon`) | 8503527 trains, 8576260 buses (Bahnhof) | the short underpass at the platform's east end (−1), 4.4 m below it, open at both ends, where terrain reads its floor (420.3-420.5 m; OSM counts no steps here), with ramps in open cuts along the tracks, where terrain reads them falling evenly: from the platform's east end on the north side (41 m: 11 %) and up to the bus stop on the south side (49 m: 8 %), stairs beside each, and paths down to it from the north (52 m: 9 %) and the south (47 m: 9 %); the platform, Bahnhofplatz, the bus stops and the streets (0); OSM maps no lift: step-free everywhere by the ramps | December 2026 |
| Winterthur Seen (`winterthur-seen`) | 8506002 trains, 8590997 buses (Winterthur, Seen) | the underpass under both tracks (−1), 4.25 m below the platforms at its east end, where terrain reads its floor at the foot of the open ramp along platform 2 and in the open stairwell of the 28 steps up to it (464.0-464.1 m; the 28 steps make 463.7 m, the 33 steps up to the east side 464.1 m), rising westward to the foot of the 22 steps up from the station building's basement (by them: 3.85 m below) and to the open switchback ramp up to the west side, which terrain reads falling at 8-10 % to 3.15 m below; OSM's incline on the indoor ramp between them contradicts these and is turned; the platforms, the station building's forecourt, the bus stop and the streets (0), the east side 1-3 m higher; OSM maps no lift: step-free by the ramps (west: 36 m, 9 %; east: 43 m, 10 %) | December 2026 |
| Horgen Oberdorf (`horgen-oberdorf`) | 8502208 trains, 8573554 buses (Bahnhof) | the underpass from the station building under track 1 to the island platform (−1), 3.95 m below the platforms by OSM's step counts (22 steps from the station building, 24 from the island; all of it under roofs), with a ramp up onto the island in its middle (47 m: 8 %); the platforms, Oberdorfstrasse, Dammstrasse and the bus stops (0), Oberdorfstrasse falling 1-5 m north-west of the station, from terrain spots; the footbridge north-west of the station building (1), 7.4 m above the platforms by the step counts (46 steps from Oberdorfstrasse, 43 from the island) and terrain at its west end, with a lift at each end, on through a building to Fabrikgasse and 43 steps down inside it to Dammstrasse; step-free to the island by the lifts; platform 1 (ATLAS quay 2, beside a siding) only by the steps at its south end | December 2026 |
| Hedingen (`hedingen`) | 8502223 trains | the middle underpass (−1), 4.0 m below the platforms where terrain reads its open west mouth on the lower Unterdorfstrasse side (492.9–493.4 m; OSM counts no steps here), with stairs and ramps up to both platforms (43 m at 9 % to platform 2, 50 m switchback at 8 % to platform 1 and Bahnhofplatz; the path from the east ramp onto platform 1 stops 2.4 m short in OSM, linked along the station building wall); the south-east underpass (−0.9, 3.6 m down at its open east mouth, 493.8 m) with stairs to both platforms and a ramp to Bahnhofplatz (29 m: 12 %) beside the level crossing of Zwillikerstrasse; the north-west Breitenweg underpass (−0.7, 2.8 m down, open at both ends, 494.6–494.7 m); the two side platforms, the station building and Bahnhofplatz (0); OSM maps no lift: step-free to both platforms by the middle underpass's ramps | December 2026 |
| Urdorf (`urdorf`) | 8502220 trains | the underpass in the middle (−1), 4.8 m below the platforms by OSM's step counts (27 steps down from platform 1 at 442.8 m and 30 up to platform 2 at 443.3 m both put its floor at 438.2 m; its stairs and ramps lie under the platform roofs where terrain does not see them; OSM splits the north stairs 2 m from the top with 30 steps on both parts, merged into one flight), with ramps up to both platforms (46 m switchback at 10 % on the south side, 47 m at 10 % on platform 2); the two side platforms, the station building, Stationsstrasse and the Bahnhofstrasse level crossing at the west end (0; OSM's middle entrance path stops 1.75 m short of platform 1, linked past the station building corner); OSM maps no lift: step-free everywhere by the two ramps and the west level crossing | December 2026 |
| Illnau (`illnau`) | 8503303 trains, 8575927 buses (Illnau, Bahnhof) | the underpass in the middle (−1), 4.6 m below the platforms where terrain reads both open mouths (513.0 m west, 513.0–513.2 m east outside the roof; OSM's step counts agree to 0.1–0.2 m: 28 steps from platform 2 and 22 from platform 1's side), with stairs and long ramps up to both platforms (42 m at 5 % plus approach to platform 2; 18 m at 9 % and 35 m at 9 % to platform 1's side and Stationsstrasse); the two side platforms, the station building, the bus turnaround and Stationsstrasse (0; linked across the open bus forecourt from the bus platform to platform 1 and Stationsstrasse, and 5.9 m across 30 km/h Stationsstrasse from the 5-step path to the east sidewalk); Effretikerstrasse level crossing at the north end and 38 steps at platform 1's south end down to Stationsstrasse (6.4 m by terrain, 6.5 m by the steps); OSM maps no lift: step-free everywhere by the ramps and the north level crossing | December 2026 |
| Opfikon (`opfikon`) | 8503340 trains, 8590742 buses (Opfikon, Bahnhof) | the cut-and-cover underground island platform 1/2 (−1), 6.7 m below the street cover above it from swisstopo terrain at both open ends of the tunnel (the uncovered south extension reads 429.8–428.9 m down to the south portal and the open tracks at the north portal read 425.6–425.8 m, +0.55 m = 426.2 m, falling ~1.1 % northwards parallel to the street from 434.9 m at Giebeleichstrasse to 432.6 m at Schaffhauserstrasse; OSM tags 47 steps on the south stairs, which would make 8.0 m at 17 cm/step), reached from street level (0) by two lifts and two flights of stairs (south on Giebeleichstrasse with its two bus stops, north on Schaffhauserstrasse with its two bus stops); step-free everywhere by the two lifts | December 2026 |
| Eglisau (`eglisau`) | 8503402 trains, 8510939 buses (Eglisau, Bahnhof) | the underpass at the east end (−1), 4.4 m below the platforms (386.4 m) by OSM's step counts (22 steps from 390.2 m on the north side → 386.5 m; 28 steps from 390.8 m on island 2/3 → 386.0 m) and the open north switchback ramp (terrain reads 390.5 m at its top, 388.9 m at its turn and 387.3 m at its portal, continuing down the 7.6 m tunnel mouth at 12 % to 386.4 m), with a ramp up inside the island (35 m: 12.7 %) and the switchback ramp on the north side (43 m at 8–9 % plus the 8 m portal); side platform 1, island platform 2/3, the station building, the open asphalt forecourt (ways 97597438 and 97597436 made walkable to connect Bahnhofstrasse) and the bus stop north on Bahnhofstrasse (0, falling 2.7 m to the bus stop); OSM maps no lift: step-free everywhere by the two ramps | December 2026 |
| Niederhasli (`niederhasli`) | 8503314 trains, 8590723 buses (Niederhasli, Bahnhof) | the middle foot and cycle underpass (−1), 4.2 m below platform 1 where terrain reads both open mouths (419.8 m north and south; tagged `highway=cycleway, foot=yes` in OSM), with ramps (41 m at 10 % north to platform 1, 39 m at 8–10 % south to Seebruggstrasse) and stairs on both sides; single side platform 1 (untagged `ref` in OSM; `railway=halt` node 984028481 carried the bus stop's UIC 8590723 instead of 8503314), the station building, bus turnaround and Stationsstrasse forecourt (0; ways 653526209, 27373266, 1434441268 and bus-bay pavement made walkable); at the west end Seestrasse and its foot/cycle path under the railway bridge (open at 418.6–418.8 m, 5.2–5.4 m down), a footbridge from platform 1's west tip over Seestrasse with 30 steps down (5.1 m, matching terrain 418.7 m to 423.6 m), and a stepped path (4 + 4 + 8 steps) to Stationsstrasse; OSM maps no lift: step-free everywhere by the forecourt, Stationsstrasse and the middle underpass ramps | December 2026 |
| Uerikon (`uerikon`) | 8503108 trains, 8576057 buses (Uerikon, Bahnhof) | the underpass (−1), 4.1 m below island platform 2/3 where swisstopo terrain reads its open south mouth clear of the platform roof (422.4 m; OSM counts no steps here and the north and island approaches lie under canopies), with stairs and a ramp up into the island (38 m: 11 %), stairs and a switchback ramp up to the north side (36 m: 11.5 %, split at its mid-landing where the covered east steps meet it), and Schoorensteig climbing out south-west to Rietlirain (9 %); island platform 2/3 (flat at 426.5 m), the station and Max Vogt service building, the bus loop (way 397468564 made walkable) and Stationsstrasse (0); OSM maps no lift: step-free everywhere by the ramps | December 2026 |
| Urdorf Weihermatt (`urdorf-weihermatt`) | 8502229 trains, 8590834 buses (Urdorf Weihermatt, Bahnhof) | the middle underpass (−1), 4.3 m below the platforms (457.7 m) where swisstopo terrain reads both open mouths (453.7 m east, 453.1 m west), with an open 37 m east ramp up to platform 1 (11 %), three flights of east stairs (8 + 8 + 7 = 23 steps: 3.7 m terrain vs 3.9 m at 17 cm/step) to Uetlibergweg and platform 1, and In der Breiti descending west (8–9 %) past the 38 steps up to platform 2 (way 83019634: 5.9 m terrain vs 6.5 m at 17 cm/step; OSM tags `incline=down` backwards) to Uitikonerstrasse and bus stop Urdorf Weihermatt, Bahnhof (−2, −8.0 m, 449.7 m; bus platform way 85985744 linked 7.5 m across the pavement); two side platforms 1 and 2 (0; rising ~3.5 m southwards, drawn flat), with south steps on platform 1 (way 45020877, 10 steps; `incline=up` flipped to match terrain) and south step-free access to platform 2 via Uitikonerstrasse (way 38914004, 6 %) and the 30 m south ramp (way 83019624, 6 % in model, 9 % in terrain); OSM maps no lift: step-free to both platforms via the east and south ramps | December 2026 |
| Elgg (`elgg`) | 8506014 trains, 8581613 buses (Elgg, Bahnhof) | the middle underpass (−1), 3.9 m below island platform 2/3 (507.4 m, flat) where swisstopo terrain reads both open ends: a flat 503.5 m at its open north mouth clear of the platform roof and a linear descent along the open 26 m south-east cutting ramp (507.1 m down to 504.3 m at the portal, 11–12 %, continuing 10.5 m at 8 % to 503.5 m; OSM counts no steps here), with stairs and a ramp up into the island (36 m: 11 %), stairs through the Max Vogt station building, and on the north side Äntenschnabel's cutting path (9 %), hairpin switchback ramp (4–5 %) and 22 m stairs up to Stutzstrasse (1, +4.1 m, 511.5 m); island platform 2/3, side platform 1 (drawn as a line in OSM with no path; footway added along it and linked 3.1 m across the forecourt to the south-east ramp top; SBB BehiG has no kerb on track 1), Bahnhofstrasse and the two west-facing bus bays of Elgg, Bahnhof (0); Bergstrasse road bridge east of the station left out (unmeasured, serves no platform); OSM maps no lift: step-free everywhere by the ramps | December 2026 |
| Marthalen (`marthalen`) | 8506048 trains, 8506875 buses (Marthalen, Bahnhof, A–C) | the underpass and bus station forecourt (−1), 4.6 m below the elevated platforms (414.6 m) where swisstopo terrain reads both open mouths (410.1 m east, 409.8 m west) and both 27-step staircases agree (410.0 m at 17 cm/step), with long open ramps up to each platform (east 55 m at 8.3 % to platform 1, west 60 m at 7.7 % to platform 2) and the bus bays A–C along the lower north-east forecourt (409.0–409.9 m, level with the underpass); the two side platforms 1 and 2 on the embankment (0; OSM's platform footways ways 313881363 and 313881368 carry `access=no` with `foot=yes`, cleared); Ruedelfingerstrasse under the railway bridge at the north end drawn at level −1; agricultural tracks west of platform 2 left out; OSM maps no lift: step-free everywhere by the two ramps | December 2026 |
| Rafz (`rafz`) | 8503404 trains, 8573709 buses (Rafz, Bahnhof) | the underpass under track 3 (−1), 3.8 m below island platform 3/4 (424.1 m, flat) where OSM's 20 steps from the station building forecourt (way 916940754, 423.6 m → 420.2 m) and swisstopo terrain along the north ramp's straight leg (422.7 → 420.8 m over 16.2 m = 11.7 %, projecting to 420.5 m at the portal under the bus-station canopy) agree within 0.3 m (taken at 420.3 m), with the north ramp (29 m, 9.7 % real / 13.1 % drawn with the street snapped to level 0) and a covered ramp inside the island (31.4 m, 12.1 %); island platform 3/4, the station building, Bahnhofstrasse and the two north-east-facing bus bays of Rafz, Bahnhof (0; forecourt service roads ways 443909109 and 687379310 made walkable and a 6.9 m crossing added across the bus-lane entry onto the bus walkway); OSM maps no lift: step-free everywhere by the two ramps | December 2026 |
| Zollikon (`zollikon`) | 8503100 trains, 8576184 buses (Zollikon, Bahnhof) | the south Annastrasse foot underpass (−1), 4.1 m below island platform 2/3 (415.8 m, flat) where swisstopo terrain reads both open mouths (411.9 m east, 411.5 m west), with a 33 m ramp up onto the island (12.4 %), a 52 m ramp up to the station forecourt (6.7 %) and the steep 47 m path down from Bahnhofstrasse south (17.4 %, not step-free); the middle underpass (−0.83, 3.4 m down, 412.4 m), stairs only, measured by all four counted flights (two 20-step flights from the island → 412.4 m; two 16-step flights from the forecourt at 415.2 m → 412.5 m, way 70521999's backwards `incline=up` flipped) and open east stairwell terrain (412.7–412.8 m), all agreeing within 0.3–0.4 m; island platform 2/3 and the three Bahnhofstrasse bus bays (0), the sett-paved station forecourt (ways 946785306, 70659711, 803279758 and 803279759 made walkable at −0.15 = 415.2 m, reached from Bahnhofstrasse by 9, 12 and 30 steps or step-free by the north ramp at 5 %), and Bahnhofstrasse south (+1, +4.1 m, 419.9 m); Bahnsteig's 60 hillside steps and the far-north uncounted underpass left out; OSM maps no lift: step-free everywhere via the north forecourt ramp, Annastrasse underpass and the 33 m island ramp | December 2026 |
| Hüntwangen-Wil (`huentwangen-wil`) | 8503403 trains, 8576290 buses (Hüntwangen-Wil, Bahnhof, A–C) | the south underpass (−1), 4.2 m below island platform 3/4 (393.8 m at the ramp top) where three independent open swisstopo terrain readings agree within 0.1–0.2 m (flat 389.6 m floor at the open east mouth; open 33.4 m island ramp falling linearly at 9.9 % from 393.8 to 390.9 m at d = 29.2 m and continuing 11.7 m under cover to 389.6 m, 9.3 % overall; open upper half of the 41.8 m west ramp clear of canopy way 548105126 falling at 8.3 % from 393.2 to 391.9 m, projecting to 389.7 m; OSM counts no steps here), with an open 21.3 m east ramp (11.2 %) up to Signalstrasse and the bus station (bays A–C and east Signalstrasse edge, all at 391.8–392.2 m = level −0.43), a 41.8 m west ramp (9.1 %) and 17.7 m west stairs up to Bahnhofstrasse (392.8–393.2 m, snapped to −0.09); island platform 3/4 (0; climbs ~1.5 m northwards, drawn flat); unrelated 80 km/h Eglisauerstrasse underpass north of the station left out; OSM maps no lift: step-free everywhere by the three ramps | December 2026 |
| Küsnacht Goldbach (`kuesnacht-goldbach`) | 8503141 trains | the middle pedestrian underpass (−1), 4.0 m below side platforms 1 and 2 (417.5 m at the underpass) where swisstopo terrain reads both open mouths directly in open troughs clear of any canopy (413.7 m east, 413.4 m west; OSM counts no steps on its two platform staircases), with an open 41 m east ramp (9.7 %) up to Zürichstrasse and platform 1 and a 38 m west path gently down to Kusenstrasse (411.9–412.5 m = level −1.20); Goldbacherstrasse under the north railway bridges (−1, 412.7–413.7 m in terrain) with a 66 m east ramp up to platform 1 (6.9 % real / 6.0 % drawn) and 50 steps up to platform 2 (way 639307497: 5.9 m in terrain vs 8.5 m at 17 cm/step, 2.6 m disagreement; terrain taken; parallel 0.36 m-wide 18.8 % bicycle/stroller channel way 639307499 dropped); Boglerenstrasse under the south railway bridges (−1.20, 412.6–412.7 m in terrain) with ramps up to platform 2 (48 m, 9.3 % real / 10.0 % drawn) and platform 1 (31 m, 12.5 % real / 15.4 % drawn), plus Schiffliweg west ramp up to platform 2 (39 m, 11.9 % real / 12.4 % drawn) and east access onto platform 1 (service stub way 50655990 made walkable); platforms 1 and 2 (0; climb ~2 m northwards, drawn flat); dead-end walkway into Goldbach Center (way 1327215785) and steep hillside/lakeside streets left out; OSM maps no lift: step-free to both platforms via the ramps | December 2026 |
| Henggart (`henggart`) | 8506046 trains, 8573701 buses (Henggart, Bahnhof) | the south pedestrian underpass (−1), 4.6 m below side platforms 1 and 2 (434.2 m at the south end) where OSM's step counts on all six flights and swisstopo terrain along the open east switchback ramp agree to 0.1–0.2 m (south flights 19 + 8 = 27 steps = 4.6 m → 429.6 m, fixing OSM's swapped 8/19 step counts on east ways 620327154 and 639096846 confirmed by AV stair lengths 6.6 m vs 2.7 m; north 17-step flights = 2.9 m → mid-landings at 431.3 m = level −0.63, matching open terrain 431.3–431.6 m along the east outer ramp and a 431.4–431.5 m peek in the west turn; east inner ramp passes through a 430.5 m terrain peek halfway down to 429.6 m); cross-tunnel way 620327156 re-anchored 4.6 m north to the true bottom nodes (6022536671 and 6022536666) matching AV `Tunnel_Unterfuehrung_Galerie` so both switchback ramps (west 31 m at 9.2 % + 17 m at 9.9 %; east 32 m at 9.0 % + 18 m at 9.5 %) enter step-free; ground-level west path way 511291719 (434.0 m) detached from the sunken west ramp turn and linked 6.3 m flat to platform 1 entry 6022536674; side platforms 1 and 2 (0; fall ~0.8 m northwards, drawn flat), level crossings at Oberwilerstrasse south and Alte Andelfingerstrasse north, and bus station Henggart, Bahnhof (island platform way 502363045 linked 5.7 m across the `foot=yes` bus-loop entry to Oberwilerstrasse crossing, plus westbound Oberwilerstrasse stop 1 m off the sidewalk); OSM maps no lift: step-free everywhere via the switchback ramps and level crossings | December 2026 |
| Niederglatt ZH (`niederglatt`) | 8503313 trains, 8510952 buses (Niederglatt ZH, Bahnhof) | the covered middle underpass (−1), 3.8 m below island platform 5/6 (424.7 m, flat) by OSM's `step_count=21` on west stairs way 639324684 (424.5 m down 3.57 m → 420.9 m; both ends sit under canopies where terrain reads flat ground), with step-free ramps up onto the island (35 m, 10.9 %) and up to the west forecourt (32 m, 10.6 % real / 11.8 % drawn; west ramp top node 6024428241 linked 10.3 m across the open forecourt onto service lane way 639324680 made walkable past bus stop 8510952); the north foot and cycle underpass (−1, 421.0 m), independently measured in open swisstopo terrain at both mouths (agreeing within 0.1 m: east mouth 421.0 m climbing 22 m at 12.3 % real / 12.8 % drawn to Südstrasse at 423.7 m = −0.26; west cutting falling 20 m at 10.7 % real / 11.5 % drawn from Bahnhofstrasse at 423.1 m, snapped to −0.39), with uncounted stairs up to the island's north end; island platform 5/6, station forecourt and bus stop (0); OSM maps no lift: step-free everywhere by the middle underpass's ramps | December 2026 |
| Otelfingen (`otelfingen`) | 8503528 trains, 8576235 buses (Otelfingen, Bahnhof) | the pedestrian and cycle underpass (−1), 4.2 m below side platforms 1 and 2 (427.7 m, flat) where swisstopo terrain at both open mouths (423.5 m north and south) and all three OSM step counts agree within 0.05–0.21 m (26 steps from platform 1: 4.42 m vs 4.30 m terrain; 25 steps from platform 2: 4.25 m vs 4.20 m terrain; 17 steps from the north ramp at 424.0 m = −0.88 up to Bahnhofstrasse at 427.1 m: 2.89 m vs 3.10 m terrain), with step-free ramps throughout (north ramp 46 m at 7.2–7.4 %; south ramp 17 m at 8.3 % to −0.67 and 21 m at 6.9 % to Neue Riedstrasse at 426.3 m = −0.33; platform 2 ramp 35 m at 7.9–8.1 % from −0.67 past the Neue Riedstrasse link up to platform 2); side platforms 1 and 2 (0), Neue Riedstrasse south (−0.33, with 7-step and 6-step platform 2 accesses), Riedstrasse behind platform 1 (service road way 96332856 made walkable), and bus stop 8576235 on the north edge of platform 1 under the shared canopy (bus-loop service ways 91650293 and 113728757 made walkable and linked 8.6 m directly to bus stop node 7074720029 on platform 1); OSM maps no lift: step-free everywhere by the ramps | December 2026 |
| Seuzach (`seuzach`) | 8506020 trains, 8576297 buses (Seuzach, Bahnhof) | the pedestrian underpass network at the north-west end (−1), 3.9 m below side platforms 1 and 2 (455.5 m) where three open swisstopo terrain mouths (north-east mouth 451.8 m; platform 1 west ramp projecting to 451.8 m; south-west ramp reading 451.3 m outside its portal) and two OSM step counts (24 steps from platform 1: 451.32 m; 23 steps on the south-west side: 451.49 m) agree within 0.1–0.3 m, with three open step-free ramps (north-east cutting ramp 42 m at 8.6 % real / 9.3 % drawn; platform 1 west ramp 18 m at 10.8 % real / 12.6 % drawn up to Stationsstrasse north-east sidewalk at −0.43; south-west ramp 22 m at 8.2 % real / 5.7 % drawn up to Stationsstrasse south-west sidewalk at −0.68); north-east stairs way 116582451 carry `step_count=38` (6.46 m at 17 cm/step) against 5.80 m in terrain (451.8 → 455.6 → 457.6 m, 0.66 m disagreement; terrain taken and split at platform 2 junction 1313973617 so platform 2 meets level 0 and Bahnstrasse above sits at +0.54, with service alley way 913470726 made walkable at 3.3 %); side platforms 1 and 2 (0), south-east bus bay platform way 315997018 linked directly to platform 1 (6.4 m) and bus-loop service ways 116582467 and 1127561086 (made walkable), and north-west bus stop on Stationsstrasse; hillside streets north-east of Bahnstrasse and lower streets south-west of Stationsstrasse left out; OSM maps no lift: step-free everywhere by the three ramps | December 2026 |
| Knonau (`knonau`) | 8502226 trains, 8583364 buses (Knonau, Bahnhof) | the central foot and cycle underpass (−1), 4.0 m below side platforms 1 and 2 (436.8 m, dead flat) where swisstopo terrain measures all four open portals directly with no canopy overhead (west mouth 432.8 m, platform 2 ramp portal 433.0 m, platform 2 stairs foot 433.1 m, east open cutting mouth 432.4 m; OSM counts no steps and tags `level=-1` on its three staircases and open platform 2 ramp, corrected to `level=-1;0`), with step-free ramps to both platforms and both streets (platform 2 open ramp 39 m at 10.3 %; west ramp 28 m at 6.4 % to the platform 1 branch at 434.6 m = −0.55 then 18 m at 6.8 % to Chamstrasse at −0.24, branching via 24 m platform 1 ramp way 513237638 at 6.3 % real / 9.3 % drawn up to the station forecourt; east cutting ramp 33 m at 11.8 % real / 12.2 % drawn up to Zürichstrasse); side platforms 1 and 2 (0), station forecourt service access ways 25118288 and 582690168 made walkable onto Chamstrasse, and bus stops 8583364 on both Chamstrasse sidewalks (carriageway dropped where separate sidewalks carry the stops); steep hillside streets south-west and downhill Bahnhofweg north-west left out; OSM maps no lift: step-free everywhere by the ramps | December 2026 |
| Steinmaur (`steinmaur`) | 8503316 trains, 8573275 buses (Steinmaur, Bahnhof) | the pedestrian and cycle underpass east of the Burgweg railway bridge (−1), 4.7 m below platform 1 (451.0 m at the centre) at its open south mouth (446.3–446.4 m, confirmed within 0.07–0.42 m by OSM's 11 + 13 = 24 steps up to platform 1 at 450.9 m and 6 steps down from the mid-landing to 447.1 m) and falling northwards at 8.8 % to its open north mouth (445.1 m = level −1.25); platform 1 on the embankment and Burgweg bridge (0; tagged `layer=1` in OSM; slopes down eastwards to 448.8 m, drawn flat), with Burgweg footbridge (way 858613343) and forecourt service driveways (ways 432737169 and 1190356778 made walkable, plus two 3-step kerb stairs on level 0); south bus bays on Burgweg (east bay way 708437245 at 446.8–447.5 m = level −0.80, linked 1.5 m across the kerb to footway 56004331; south-west bay way 708437250 at 448.8 m = level −0.50; west stop on Bahnhofstrasse at 450.3 m) and 16 m south Burgweg link to Bahnhofstrasse; west stairs down to the bus bay (way 438118540: 2.8 m terrain drop matching two AV stair flights vs 9 steps = 1.53 m in OSM, 1.27 m disagreement; terrain taken); OSM maps no lift: step-free everywhere via Lägernstrasse, Bahnhofstrasse and platform 1's ramp (way 1190356782) | December 2026 |
| Winkel am Zürichsee (`winkel-am-zuerichsee`) | 8503111 trains, 8507708 buses (Winkel am Zürichsee, Bahnhof) | the central Islersteig pedestrian underpass (−1), 3.8 m below side platforms 1 and 2 (425.6 m at the stairheads) at its open west mouth (421.8 m, confirmed within 0.14–0.23 m by OSM's three counted staircases: 22 steps up to platform 1 north, 22 steps up to platform 1 south, and 21 steps up from Islersteig west at 418.0 m = level −1.62), rising eastwards at 9.3 % to its open east mouth (423.1 m = level −0.66) with two shorter staircases (6.4 and 6.1 m) up to platform 2 and east Islersteig (19.7 %, inside AV `wichtige_Treppe`, marked as steps); side platforms 1 and 2 (0; fall ~2 m northwards and rise ~0.5–0.9 m southwards, drawn flat); below on the lakeside Seestrasse (−2, −9.9 m, 415.7 m) with both bus stops of 8507708 (sidewalks added along `highway=primary` way 95160707, tagged `sidewalk=both` in OSM, without crossing the primary road), linked by the Seestrasse pedestrian underpass (−3, −12.1 m, 413.5 m: open at both mouths, 413.8 m east and 413.3 m west; 18.2 m east loop ramp at 12.1 % and 14.8 m west ramp at 13.5 % real / 14.9 % drawn); steep residential hillside and lakeside streets left out; OSM maps no lift (`wheelchair=no`): bus stops are step-free between each other via the Seestrasse underpass, both train platforms are stairs-only from Seestrasse and from each other | December 2026 |
| Winterthur Wallrüti (`winterthur-wallrueti`) | 8506038 trains | the Stofflerenweg pedestrian and cycle underpass (−1), 3.8 m below single side platform 1 (458.2 m at the centre and underpass) where swisstopo terrain reads both open cuttings directly outside AV `Tunnel_Unterfuehrung_Galerie` (454.5 m west, 454.3–454.4 m east, matching `maxheight:physical=2.5`; OSM counts no steps on the platform stairs), climbing linearly west at 7.8–8.0 % past the stairs up to platform 1 (way 116236423, 3.0 m drop from 0 to −0.79 = 455.2 m) up to Guggenbühlstrasse (+0.29, 459.3 m) and east at 3.8 % to Arvenweg (−0.45, 456.5 m); single side platform 1 (0; rises gently to 459.4 m north and falls to 457.0 m south, drawn flat), reached step-free from Guggenbühlstrasse by two flat footpaths (way 700158703 south-west at 1.7 % and way 4264047 north-west) and from the east side via the underpass, west cutting sidewalk and Guggenbühlstrasse zebra crossings; Arvenweg and Eibenweg cross above the east half of the tunnel at 457.6 m (level 0); no bus stop within 250 m; OSM maps no lift: step-free everywhere via the underpass and Guggenbühlstrasse footpaths | December 2026 |
| Glattfelden (`glattfelden`) | 8503401 trains, 8575955 buses (Glattfelden, Bahnhof) | the pedestrian underpass (−1), 3.9 m below island platform 1/2 (410.1 m at the middle) where swisstopo terrain measures both open ends clear of cover (west open mouth 406.0 m onto Stationsweg, climbing smoothly north at 2.1 %; east open portal 406.5 m rising along 7.5 m open passage way 26561022 to the open east landing at 407.0 m = −0.79, from which open 30 m ramp way 743320107 climbs linearly at 9.1 % real / 10.4 % drawn and uncounted east stairs way 26561021 — OSM `level=-1` fixed to `-0.79;0` — climb to Stationsstrasse; OSM counts no steps here), with a 36 m ramp (11.0 %) and uncounted stairs up into island platform 1/2; island platform 1/2 (0; BehiG P 20 low kerbs, ends dip 0.6–0.9 m, drawn flat), Stationsstrasse and bus platform way 718934225 (linked onto sidewalk way 896535033); the 116-step Glatt gorge trail descending 22 m west of the station left out; OSM maps no lift: step-free everywhere by the ramps (boardings still have a step onto trains at the P 20 kerb) | December 2026 |
| Winterthur Hegi (`winterthur-hegi`) | 8516218 trains, 8510965 buses (Winterthur Hegi, St. Gallerstr) | the Ohrbühlstrasse pedestrian and cycle underpass (−1, way 51723194 converted from `highway=cycleway`), 4.4 m below side platforms 1 and 2 (461.4 m at the underpass) where swisstopo terrain reads a dead-flat 457.0 m along its entire 48 m length beneath the railway bridges, rising north to 458.0 m (−0.77) at Ohrbühlstrasse/Hofackerstrasse, with long step-free ramps up to both platforms (platform 1: 47 m at 7.0 % to St. Gallerstrasse at −0.25 then 17 m at 6.4 % to platform 1; platform 2: 54 m north ramp way 261777482 at 5.1 % real / 6.2 % drawn up to the Neuhegi cycleway level and passage onto platform 2), three-flight stairs up to platform 1 (mid-landing linked at −0.18 onto St. Gallerstrasse), two-flight stairs up to platform 2 (open mid-landing at 458.15 m = −0.75), and 23-step south stairs way 835336369 up to St. Gallerstrasse south sidewalk (3.91 m at 17 cm/step vs 3.10 m between stair endpoints in terrain, 0.81 m disagreement; terrain taken at −1 to −0.20 = 3.5 m); side platforms 1 and 2 (0; rising ~1.2 m eastwards, drawn flat, BehiG P 55), the cycle/foot bridge over Ohrbühlstrasse (way 112317463), and both St. Gallerstrasse sidewalks carrying bus stops 8510965 (OSM's `oneway=yes` cleared on south sidewalk path way 695869589); OSM maps no lift: step-free everywhere by the ramps | December 2026 |
| Samstagern (`samstagern`) | 8503286 trains (SOB), 8576126 buses (Samstagern, Bahnhof) | the covered pedestrian underpass (−1), 3.5 m below island platform 2/3 (629.0 m) by OSM's `step_count=19` on north stairs way 153854450 (628.7 m down 3.23 m → 625.5 m, corroborated by AV `wichtige_Treppe` and a 626.9 m terrain peek near the turn of north ramp way 434579863, 28 m at 11.4 % real / 12.5 % drawn; AV `Mauer` walls trace 35 m → ~9.2 % real), with island ramp way 153854447 extended from OSM's truncated 11.1 m stub along AV Kanton Zürich's two parallel concrete retaining walls (`Mauer`, 32.5 m slot / 34.1 m from tunnel axis to `(10.3, -8.4)`, 10.3 % step-free) and linked onto both halves of island 2/3; side platform 1 (drawn as a line in OSM, way 122024152, P 25 kerb: footway added along it and linked 3.4 m onto the forecourt), island platform 2/3 (ways 122024122 and 168289132, P 55 kerbs), Stationsstrasse (made walkable, carrying the two north-west bus bays linked directly onto it at level 0) and the south-east bus turnaround loop (way 30119094, made walkable at 626.1 m); south depot stairs way 153854446 carry `access=no` and are left out; OSM maps no lift: step-free everywhere by the two ramps | December 2026 |
| Feldbach (`feldbach`) | 8503109 trains, 8575971 buses (Feldbach, Bahnhof) | the east pedestrian underpass (−1), 4.0 m below side platforms 2 and 3 (426.6 m, flat, BehiG P 55) where three independent swisstopo terrain profiles converge within 0.1–0.2 m on 422.6 m (direct 422.4–422.5 m ground return at the foot of platform 2 stairwell way 639073953 right outside the AV tunnel portal; linear 11.2 % descent along open platform 2 ramp way 120187964 down to 423.1 m 0.8 m outside the portal, projecting to 422.7 m; linear 12.5 % descent along open platform 3 ramp way 120187971 projecting to 422.7 m; OSM counts no steps and tags `level=-1` on both staircases and platform 3 ramp, fixed to `-1;0`), with step-free ramps up to both platforms (35 m at 11.6 % to platform 2; 30 m at 13.3 % to platform 3); the Rütigass bridge over the tracks (1, +6.0 m = 432.6 m, measured directly at both open abutments 432.5–432.7 m), with open stairs down to platform 3 (way 114315577) and to platform 2 (way 1033948133, 5.8 % path way 1033948128 and 4-step stairs way 493513478) plus Alte Rütigass (4.8 %) / Rütigass (4.3 %) linking Bahnhofstrasse step-free up to the bridge; side platforms 2 (bare line way 114315574: footway added along it and linked 2.8 m onto east stairs top) and 3, bus bay way 760134371 (bus lane way 760134369 cleared of `access=no`/`oneway` and linked 3.6 m across Bahnhofstrasse onto sidewalk way 1186318382 carrying the north-east bus stop) and Bahnhofstrasse (0); OSM maps no lift: step-free everywhere by the ramps | December 2026 |
| Au ZH (`au-zh`) | 8503205 trains, 8590493 buses (Au ZH, Bahnhof) | the 67.5 m pedestrian underpass (−1), 3.6 m below island platform 3/4 (410.5 m, flat, BehiG P 55) where swisstopo terrain measures the open lake-side portal directly at 406.9 m (flat 2.0 × 3.7 m slab right outside AV `Tunnel_Unterfuehrung_Galerie`, 1.0 m above mean Lake Zürich water level, climbing linearly along the 14.5 m open AV ramp slot at 14.5 % real / 11.9 % drawn to Seeweg at 409.0 m = −0.42; covered island stairs way 49991781 carry `step_count=26` → 406.13 m at 17 cm/step, 0.77 m deeper than the open lake portal; terrain 406.9 m taken), with the island lift (node 12157691817: OSM's comma-separated `layer=-1,0` and `fee=yes` fixed to `level=-1;0`, and a 4.6 m level −1 corridor added from underpass junction 635034160 into the lift shaft) and covered Bahnhofplatz ramp way 49991789 dropping 2.8 m from Bahnhofplatz (409.7 m = −0.22) to −1 (16.0 % real along the 17.5 m AV `Mauer` slot, matching OSM `wheelchair:description` "sehr steil", 12.5 % along OSM's 22.5 m way); under Seestrasse, the tunnel climbs gently (4.0 % over 40 m) to 408.5 m (−0.56) at the open south portal, climbing via open south ramp way 290448187 (16.1 % real over the 19.9 m AV slot vs OSM `incline=10%`, 12.1 % drawn) and uncounted south stairs way 290448192 (OSM `layer=-1` fixed to `-0.56;0.33`) to Seestrasse south (411.7 m = +0.33, carrying southbound bus platform way 149140224 linked 1.1 m onto sidewalk way 702437694) and via a 6.2 % path to Riedhofstrasse (+0.69); northbound bus platform way 149140222 on Bahnhofplatz (−0.22) connects eastwards via Seestrasse north sidewalk (4.8 %) and pedestrian crossing way 702437693; step-free everywhere via the island lift and ramps | December 2026 |
| Sennhof-Kyburg (`sennhof-kyburg`) | 8506003 trains, 8508011 buses (Sennhof-Kyburg, Bahnhof) | the central pedestrian underpass (−1), 4.4 m below side platforms 1 and 2 (484.1 m, flat) where swisstopo terrain reads both open mouths directly clear of roofs (479.6 m west, 479.7 m east; OSM counts no steps on either platform staircase), with an open 48.0 m east ramp (9.2 %, linear in terrain 479.7 → 484.1 m) and 8.9 m stairs up to platform 2, an open west cutting path climbing 4.9 % then 7.9 % to the station forecourt (−0.25, 483.0 m), 6.5 m west stairs up to the forecourt (0), and Oberzelgweg stairs (way 947204736: 2.5 m terrain rise vs 10 steps = 1.7 m in OSM, 0.8 m disagreement; terrain taken); side platforms 1 and 2 (0), station forecourt service alley (way 587159034) and parking aisle (way 28529073) made walkable onto platform 1, and Tösstalstrasse alley falling gently (4.7–6.4 %) to bus stop 8508011 on Tösstalstrasse's sidewalks (−1, 479.6–480.1 m) with its zebra crossing; OSM maps no lift: step-free everywhere by the ramps and station forecourt | December 2026 |
| Wiesendangen (`wiesendangen`) | 8506017 trains, 8576227 buses (Wiesendangen, Bahnhof) | the pedestrian and cycle underpass (−1), 4.3 m below island platform 2/3 (470.5 m at its ramp and stairs; gently rises 469.8 → 471.0 m north-east along 232 m, drawn flat) at the midpoint of its two open mouths clear of roofs (466.0 m north-west at grade with Alte Frauenfelderstrasse and bus stop 8576227; 466.5 m south-east outside AV `Tunnel_Unterfuehrung_Galerie`, falling gently to 464.2 m on Stationsstrasse; OSM counts no steps on either staircase); combined the split island ramp (ways 638256327 + 757798150, 33.2 m, 13.0 %) and island stairs (ways 81043648 + 757798151, 10.0 m) omitting the intermediate nodes shared with the inner platform holes so neither is pulled to level 0, plus 9.2 m north-west stairs up to the P+R car park (469.9 m, aisle way 81043674 made walkable to Alte Frauenfelderstrasse); OSM maps no lift: step-free everywhere via the 33.2 m island ramp and underpass | December 2026 |
| Niederweningen Dorf (`niederweningen-dorf`) | 8503318 trains | the west pedestrian and cycle underpass (−1), 3.4 m below single side platform 1 (452.9 m, flat; `ref=1` added to untagged OSM way 118040024 and edge 1190185359) where swisstopo terrain reads both 3.8 m wide open concrete cuttings directly outside AV `Tunnel_Unterfuehrung_Galerie` (449.50 m south, 449.60 m north; 0.10 m agreement); OSM tags `step_count=28` (4.76 m) on both stair ways 23218924 (14.8 m) and 449131150 (12.1 m) against 3.05 m south / 2.75 m north in terrain (1.71–2.01 m disagreement, likely 14 + 14 steps copied onto both halves when split in 2016; terrain floor taken) and `ramp:wheelchair=yes` on those 21–23 % stairs (runnels, kept as stairs); single side platform 1 (0), reached step-free from Alte Stationsstrasse and Surbsteig on the north side, stairs-only from Alte Dorfstrasse in the south; no bus stop within 250 m; OSM maps no lift | December 2026 |
| Rikon (`rikon`) | 8506005 trains, 8580793 buses (Rikon im Tösstal, Bahnhof) | the covered central pedestrian underpass (−1), 4.6 m below side platforms 1 and 2 (513.2 m at the stairheads; gently rise SE along 170 m, drawn flat), measured independently by both counted 27-step staircases in OSM (ways 639112536 south and 639112540 north: 27 × 0.17 m = 4.59 m, agreeing to 0.10 m); detached forecourt footpath way 639112534 from underpass node 6022652322 and re-anchored it to platform 1 corner node 6204993005 (1.4 m away; terrain 513.0 → 512.1 m, 5.4 %, clear of AV tunnel/stairs); made the barrier-controlled NW level crossing (`highway=cycleway, foot=yes` way 230516308) and SE Neschwilerstrasse crossing (way 921628282) walkable; extended Tösstalstrasse's north sidewalk from way 715189614 to northbound bus edge (−1.9, 45.3) and added a 4 m south bus-bay stub so both edges of 8580793 tie on their own sides of the primary road via the existing zebra crossing; OSM maps no lift: step-free everywhere via the forecourt and level crossings | December 2026 |
| Dachsen (`dachsen`) | 8506049 trains, 8573455 buses (Dachsen, Bahnhof) | the Hindergartenstrasse road-and-sidewalk underpass (way 86300409, `sidewalk=right`, marked walkable; −1), 6.2 m below side platforms 1 and 2 (394.6 m, flat) at its open west mouth (388.4 m), climbing eastwards at 7.0 % to its east portal (−0.60, 390.9 m, projected along the linear 9.1 % open east cutting up to Bahnhofstrasse at −0.19 = 393.4 m), confirmed within 0.08–0.15 m by both counted staircases in OSM (east 16-step way 639052281: 2.80 m terrain vs 2.72 m; west 15-step way 481381339, flipped `incline=down → up`: 2.40 m terrain vs 2.55 m); west step-free ramp along Püntenweg (42.2 m, 9.0 %) and path way 386068479 (38.9 m, 6.2 %) onto platform 2; fixed `level=1 → 0` on platform 1's 0.3 m kerb steps (ways 642485731–732) and dropped dangling stub way 642485734; made station forecourt turnaround service roads (ways 944545926–927, 952007234) and Dorfstrasse (way 40122803) walkable so all three bus edges of 8573455 connect cleanly; OSM maps no lift: step-free everywhere via Hindergartenstrasse and Püntenweg | December 2026 |
| Burghalden (`burghalden`) | 8503287 trains | the pedestrian underpass (−1), 4.9 m below side platforms 1 and 2 (529.8 m; OSM draws both as lines so the outlines come from AV Kanton Zürich `Bahnsteig`, 525 and 379 m², named from SBB BehiG kerbs via `station3d_av.py --platforms`) at the lift and platform 1 junctions (524.9 m; OSM counts no steps on any staircase): four independent open swisstopo terrain profiles agree to 0.1–0.2 m (SE mouth 524.6 m and Haberächerliweg 524.4 m, west branch rising 12.9 % to Burghaldenstrasse; NW mouth 526.1 m = −0.76 below the 3-flight Feldstrasse stairs; tunnel rising 5.0 % NW through −0.78 = 526.0 m at the platform 2 junction; open ramp troughs linear in cross-section: platform 1 combined 31.9 m ramp at 15.4 %, beside lift node 12233585108 serving −1/0, and platform 2 combined 45.4 m ramp at 8.4 %); no bus stop within 200 m; step-free between platforms 1, 2, Burghaldenstrasse and Haberächerliweg via the lift and ramps, stairs-only from Feldstrasse | December 2026 |
| Kemptthal (`kemptthal`) | 8503304 trains, 8575944 buses (Kemptthal, Bahnhof) | the rebuilt 2023–2024 pedestrian underpass (−1), 4.7 m below island platform 2/3 (469.9 m, BehiG P 55; far ends ±1.0 m, drawn flat) where both independent OSM step counts agree within 0.36 m (27 steps on island stairs way 75919622 — OSM single-level `level=-1` fixed to `-1;0` — put its floor at 465.31 m; 25 steps on west stairs way 1366696485 from the 469.2 m bus forecourt put it at 464.95 m; midpoint 465.2 m taken; swissALTI3D and AV Kanton Zürich both predate the rebuild), with the 48.8 m island ramp (way 1366696488 south leg split at 9.6 % up to −0.59 + open cutting way 1366696489 at 9.6 %), the 45.0 m west ramp (way 1366696486, 8.2 % real / 10.4 % drawn) and the 28.4 m east cutting (way 746716675, 7.4 %) up to Chämtweg (467.3 m = −0.55); stale pre-rebuild `wheelchair=no` on platform relation 9082750 cleared; west bus forecourt and bus stops 8575944 snapped to level 0 (468.9–469.3 m); Winterthurerstrasse pedestrian underpass (way 878117143, open at both portals at 468.2 m = −0.36) with east and west stairs to Winterthurerstrasse west (+0.09–+0.15) and 12-step south stairs way 910348093 (2.04 m at 17 cm/step vs 1.50 m from terrain wall base 469.6 m, 0.54 m difference; 1.90 m from the 469.2 m forecourt) to the south sidewalk (+0.26–+0.34); OSM maps no lift: step-free between the bus stops, Chämtweg and island platform 2/3 via the ramps | December 2026 |
| Aathal (`aathal`) | 8503124 trains | the pedestrian underpass (−1), 4.7 m below island platform 1/2 (506.4 m at the underpass, BehiG P 55; climbs ~1.7 m SE along the platform, drawn flat) where both independent OSM step counts agree to 0.00 m (28 steps on island stairs way 638252428 → 501.69 m; 23 steps on east stairs way 638252429 from the 505.6 m forecourt → 501.69 m), with the 36.3 m island ramp (way 638252427, 13.0 %) and 34.8 m covered east ramp (way 638252431, 11.8 % real / 13.5 % drawn) up to the east station forecourt and parking loop (ways 127578785, 127578787, 28144285, 28954440 made walkable, clearing `oneway=yes`, and access ways 1188079337 and 252581189 up to Gstalderstrasse at +0.16); Gstalderstrasse road bridge (1, +8.2 m = 514.6 m at stairhead 658248390, interpolated between open swisstopo terrain abutments at 512.0 m NE and 518.2 m SW and corroborated within 0.2 m by the three-flight AV `wichtige_Treppe` footprint), linked to the platform's SE end by stairs way 641885746 (OSM single-level `level=1` fixed to `0;1`) and down Gstalderstrasse NE's `sidewalk=right` (ways 127456460 NE half 14.0 %, 24306277 11.0 %, 748937122 9.4 %); bus stop 8595395 (`Aathal, Bahnhof`) omitted because ATLAS places its edges 200–229 m east on Zürichstrasse whereas OSM places node 6552800087 on the station forecourt; OSM maps no lift: step-free everywhere via the two underpass ramps and Gstalderstrasse | December 2026 |
| Otelfingen Golfpark (`otelfingen-golfpark`) | 8503525 trains | two open-portal underpasses beneath the elevated industrial freight spur and track 1, every height measured directly in open swisstopo terrain: the main underpass (way 383749621, 32.1 m, −0.63 → −1 = 5.0 %) descends from its open north portal (419.7 m = −0.63) beneath both the freight spur and track 1 to its dead-flat south portal at 418.1 m (−1, 4.3 m below platform 1 at 422.4 m) onto the south Golfpark footpath (way 96332838); the platform access underpass climbs continuously from the flat 419.9 m (−0.58) Golfpark parking edge along north approach way 96332853 (7.2 % to 420.7 m = −0.40), freight-spur underpass way 96332836 (6.6 % to 421.4 m = −0.23, read cleanly in the open DTM) and south ramp way 96332854 (5.6 %) up to platform 1's back landing (421.9 m = −0.12), then via 16.0 m kerb ramp way 1446855396 (3.2 %) or 2.1 m kerb steps way 1446855394 onto platform 1 (0, ~320 m, BehiG P 55; slopes gently west-to-east 423.1–421.0 m, drawn flat); the two north underpass entries are linked 11.9 m across the flat parking-lot edge (nodes 9308315228–9308315229); bus stop 8510954 (`Otelfingen, Industrie/Golfpark`) lies 167 m north across the parking lot on Industriestrasse and is left out; step-free everywhere via the gentle ramps | December 2026 |
| Winterthur Töss (`winterthur-toess`) | 8506044 trains, 8590920 buses (Winterthur Töss, Bahnhof) | the cross-track stairs-only pedestrian underpass (−1), 3.8 m below platforms 2, 3 and 4 (435.1 m, dead flat, low BehiG P 20–P 35 kerbs) where OSM's two south staircases and open mid-landing terrain corroborate each other to 0.02 m (south exit 871001399 at 436.9 m; upper 6 steps way 1126773540 → 435.88 m vs 435.90 m open mid-landing way 1126773541 = +0.24; lower 27 steps way 73502083 → 431.31 m = −3.8 m; uncounted north stairs way 73502107 climb 4.0 m up to Stationsstrasse at 435.3 m); platforms 2, 3 and 4 are reached at grade from Stationsstrasse (north; service alleys ways 1227971841 and 4249676 made walkable on level 0, carrying north bus stop 8590920 on way 750218837) via two unbarriered pedestrian track crossings (ways 135081948, 135081949 and 652916624–652916627); ATLAS edge 1 (−37.6, 0.0) on unelectrified yard siding way 79581998 is skipped; Freiestrasse south (+0.60–+0.64, 437.1–437.3 m) climbs at 1.4 % real / 2.1 % drawn along way 218868054 to Freiestrasse east (1, +3.4 m = 438.5 m), carrying the south and east bus edges of 8590920; OSM maps no lift (`wheelchair=no`): platforms 2–4 and the north bus stop are step-free at grade from Stationsstrasse (boardings still have a step at the P 20–P 35 kerbs), while the south underpass to Freiestrasse and its bus stops is stairs-only | December 2026 |
| Räterschen (`raeterschen`) | 8506015 trains, 8595913 buses (Räterschen, Bahnhof) | the central pedestrian underpass (−1), 3.1 m below side platforms 1 and 2 (476.0 m, flat, BehiG P 55; OSM counts no steps on any staircase) where three independent open swisstopo terrain readings clear of roofs agree within 0.2–0.3 m (dead-flat 472.90 m on a 0.5 m grid across the wide north mouth outside AV `Tunnel_Unterfuehrung_Galerie`; open 6.5 m south stairwell reading 473.20 m at its foot; open east ramp way 706624500 falling linearly from 476.0 to 473.10 m over 20 m = 14.5 % before entering cover 7 m east of the AV tunnel end, 10.4 % over the full 29.9 m way; 472.9 m sits 2.65 m below track level 475.55 m), with the open 32.1 m north ramp up to platform 2 (11.1 % to the Im Heidenloch branch at −0.32 = 475.0 m, then 7.6 % to platform 2) and two-flight north stairs via the Stationsstrasse mid-landing (−0.32); side platforms 1 and 2, walkable station forecourt road (way 37960661), four short kerb steps pinned to level 0, and St. Gallerstrasse sidewalks with its zebra crossing carrying bus stop 8595913 (0; operational yard stop 8505283 Bhf. Abstellplatz left out); Im Heidenloch (cycleway made walkable) and Stationsstrasse on the north side (−0.32, rising to −0.16 at platform 2's east access); OSM maps no lift: step-free everywhere by the ramps | December 2026 |
| Rämismühle-Zell (`raemismuehle-zell`) | 8506006 trains, 8580531 buses (Rämismühle-Zell, Bahnhof) | the 48.6 m pedestrian underpass beneath both the railway and primary road Tösstalstrasse (−1), 3.8 m below single side platform 1 (530.4 m, flat, BehiG P 55; OSM counts no steps on the NE stairs) where both open ends clear of roofs agree to 0.10 m in swisstopo terrain (dead-flat 526.50–526.60 m on a 1 m grid across the NE mouth outside AV `Tunnel_Unterfuehrung_Galerie`; open 42.7 m SW switchback cutting ramp way 34964324 emerging from the tunnel roof at 527.10 m and climbing dead linearly at 11.7 % around the hairpin turn — projecting to 526.6–526.7 m at the tunnel axis — up to 530.10 m beside platform 1, 8.9 % overall), with open 12.5 m NE stairs (526.6 → 529.8 m = −0.16) and a 28.8 m open NE ramp (6.9 %, 526.6 → 528.6 m = −0.47) up to Tösstalstrasse's north sidewalk; single side platform 1, station building, Bahnhofplatz (529.5–529.8 m, carrying bus stop 8580531) and three gentle open footpaths onto platform 1 (0); OSM maps no lift: step-free everywhere by the two ramps | December 2026 |
| Stammheim (`stammheim`) | 8506024 trains, 8573203 buses (Stammheim, Bahnhof) | the pedestrian underpass (−1), 4.2 m below side platforms 1 and 2 (433.9 m, dead flat, BehiG P 55) at its open west mouth (429.7 m), where swisstopo terrain and OSM's counted staircases agree within 0.06–0.12 m (west 24-step stairs way 639068573: 4.20 m terrain vs 4.08 m; east 12-step stairs way 639068578: 2.10 m terrain vs 2.04 m), with the 50.2 m open west ramp up to platform 2 (8.4 %, dead linear in terrain 429.7 → 433.8 m); the 23.7 m tunnel (way 639068568) and 4.1 m east stub climb continuously eastwards at 5.4–5.5 % to 431.0 m (−0.69) at the east portal and 431.2 m (−0.64) at the east stair foot, from which the 34.0 m switchback ramp under the canopy (way 639068581, split at the stair foot) climbs at 6.1 % to the east station forecourt (−0.15, 433.3 m); side platforms 1 and 2 (0), gentle forecourt approaches onto platform 1 (4.5 % and 3.2 %), and bus platform way 709818627 and Bahnhofstrasse (−0.15); OSM maps no lift: step-free everywhere by the ramps | December 2026 |
| Schottikon (`schottikon`) | 8506035 trains, 8595914 buses (Schottikon, Bahnhof) | the east stairs-only pedestrian underpass (−1), 3.5 m below side platforms 1 and 2 (486.0 m at the east crossing and stairheads; platforms fall ~1.5 m westwards over ~220 m, drawn flat, BehiG P 55) where both open lower landings clear of AV `Tunnel_Unterfuehrung_Galerie` agree to 0.10 m in swisstopo terrain (north way 1436798963 at 482.95 m, south way 1436798960 at 483.05 m = −0.86) minus the 3 covered portal steps on each side (ways 1436798962 and 1436798961 → 482.5 m; pure OSM step counts of 24 north and 22 south steps at 17 cm/step would make 481.9 m, 0.52–0.63 m deeper, implying ~14.0–14.5 cm risers on the four open flights of 11, 10, 12 and 7 steps; open terrain floor taken), with open mid-landings at 484.4 m (−0.46) north and 484.7 m (−0.37) south; side platforms 1 and 2, the barrier-controlled Stegackerstrasse pedestrian level crossing (way 824986075), flat Stegackerstrasse stream bridge (way 37386288, cleared `layer=1`), Schottikerstrasse and Haldenstrasse (0); bus stop 8595914 on St. Gallerstrasse (cleared `oneway=yes` on north path ways 1011489476 and 1011489468, and added an 8.8 m south bus-bay sidewalk stub east from marked refuge-island zebra crossing way 51682531 landing node 2089430350 along AV `Mauer` to the eastbound edge); OSM maps no lift: step-free everywhere at grade via the barrier-controlled Stegackerstrasse level crossing | December 2026 |
| Tann-Dürnten (`tann-duernten`) | 8503139 trains | Hauptstrasse passing beneath the two railway bridges (−1), 5.2 m below elevated side platforms 1 and 2 (516.7 m at the bridges; both ~160 m BehiG P 55 platforms climb ~3.5–4.0 m W → E from 514.8–515.3 m to 518.7–518.9 m, drawn flat, OSM `layer=1` cleared), where swisstopo terrain strips the bridges and reads dead-flat 511.40–511.50 m beneath both tracks, with AV-confirmed dedicated 2.4 m east and west sidewalk tunnels added beneath the bridges (`x=4.0..6.4` and `x=−4.4..−2.0`, connecting OSM's north sidewalks/zebra crossing to Abernstrasse and platform 2's stairs), three multi-flight concrete staircases climbing from Hauptstrasse up to platforms 1 and 2 (ways 1020597472, 1020597477 and 1020634757), and Eichholzstrasse stairs (way 1020597479, 512.0 → 516.8 m in terrain; OSM's `step_count=15` covers two short AV flights separated by a sloping path); at the west end, pedestrian underpass way 118337012 measured at both open mouths (512.8 m = −0.75 north with stairs way 1187869480 up to Alte Tannerstrasse at −0.31; 512.1 m = −0.88 south with open 16.2 m AV `Mauer` ramp way 31367766 at 10.9 % up to −0.54) plus west step-free ramp branch ways 1020318781 and 1020318780 (32.0 m, 3.4 % from 512.5 m = −0.81 out to open service lane way 34430859 at 513.6 m = −0.60, made walkable alongside north lane way 31367779 at 2.2 % onto platform 1) and platform 2 west approach way 603756875 (12.4 % drawn vs 4.3 % real); nearest bus stop 8503171 (`Tann, Sonnenberg`) lies 209 m south and is left out; OSM maps no lift: step-free everywhere via the west underpass, west ramp branch, Abernstrasse and paved platform access lanes | December 2026 |
| Reutlingen (`reutlingen`) | 8506036 trains | the Randbühlstrasse road-and-sidewalk underpass (way 37135030, `sidewalk=left`, marked walkable; −1), 6.0 m below single side platform 1 (454.7 m at the middle, ~300 m, BehiG P 55; slopes gently ~1.1 m NW → SE, drawn flat) where both open portals agree to 0.10 m in swisstopo terrain (448.80 m SW, 448.70 m NE), climbing directly onto platform 1 on the NE side via a dead-linear 58.5 m open asphalt ramp (way 96321318, 10.2 %, step-free) and via Randbühlstrasse NE (way 37135029, 7.4 % up to level 0 and flat NW platform approach way 96321343), and on the village (SW) side via 23.0 m concrete stairs (way 56305102) and the gentle Randbühlstrasse SW sidewalk (way 96413109, 6.1 % up to −0.37 and 1.5 % to −0.30) plus SW footway way 50336308 (4.2 %) up to the flat Etzwilerstrasse SW sidewalk (way 1246005561, level 0) and 7-step metal stairs down to Reutlingerstrasse (way 96413434, 1.30 m terrain vs 1.19 m at 17 cm/step, 0.11 m agreement); nearest bus stop 8590987 (`Winterthur, Reutlingen`) lies 194 m SW in the village and is left out; OSM maps no lift: step-free everywhere from Randbühlstrasse (SW, NW and NE) via the underpass and 10.2 % NE ramp | December 2026 |
| Langwiesen (`langwiesen`) | 8503426 trains, 8510037 buses (Langwiesen, Hauptstrasse/Bhf) | the pedestrian and cycle underpass beneath railway bridge way 1190202861 (−1), 3.7 m below elevated single side platform 1 (409.0 m, flat, BehiG P 55; OSM maps no stairs here), measured directly on a 1.5 m swisstopo terrain profile through the open underpass (405.4 m at AV south portal, 405.3 m under the bridge, 405.1–405.2 m at north portal/mouth), with the open 30.8 m embankment ramp up to the platform-side footpath (first leg of way 79388175: 11.4 % real / 12.0 % drawn, linear in terrain 405.2 → 408.7 m) and the 7.1 m direct south approach from Bahnstrasse (406.3 m = −0.83 down to −1, 12.7 % real / 8.9 % drawn, omitting intermediate node 276062987 so `snap()` does not bunch the drop onto 4.4 m); single side platform 1 (0; `area=yes` added to closed way 236831893); Hauptstrasse sidewalks and both unnumbered bus edges of 8510037 on the south sidewalk (−1.13/−1.17, dead-flat 404.2–404.4 m, kept untagged with terrain spots so `open_air=True` ties both edges 1 m and 5 m from ATLAS), reached gently via 50.2 m footpath way 79388177 (6.6 % real) and 51.7 m footpath way 25336073 (1.7 % real); OSM maps no lift: step-free everywhere via the footpaths and embankment ramp | December 2026 |
| Saland (`saland`) | 8506009 trains, 8583693 buses (Saland, Bahnhof) | the central stairs-only pedestrian underpass (−1), 4.4 m below side platforms 1 and 2 (601.2 m at the underpass, BehiG P 55; both ~169 m platforms fall ~0.9 m northwards, drawn flat) where four independent measurements agree within 0.12 m on 596.8 m (east 24-step stairs way 662914818 from 600.8 m → 596.72 m vs 596.60 m open stairwell foot terrain; west 26-step stairs way 662914820 from 601.3 m → 596.88 m vs 596.90 m open stairwell foot terrain); side platforms 1 and 2 (0), station forecourt service ways (ways 1408243703, 1408243694, 927530698 and 919725005 forecourt leg made walkable onto Tösstalstrasse's west sidewalk and zebra crossing), Tösstalstrasse east sidewalk extended 13.4 m south from way 1408243699 to northbound bus stop (56.9, −73.0) and west sidewalk extended south along `sidewalk=left` past southbound bus stop (51.6, −105.0) and across the barrier-controlled south level crossing (nodes 305987181 / 2909983040) onto platform 2's paved access road (ways 659910570 and 1408243696 made walkable); OSM maps no lift (`wheelchair=limited`): step-free between platforms 1, 2 and both bus stops via Tösstalstrasse's zebra crossing and south level crossing (~157 m between platforms) | December 2026 |
| Grüenfeld (`grueenfeld`) | 8503293 trains (SOB) | the stairs-only pedestrian underpass beneath SOB track 670 (−1, way 25767965, 5.5 m), 4.3 m below single side platform 1 (592.0 m at the underpass stairhead, BehiG P 55; slopes ~3.8 m NE along the ~2.2 % SOB hill grade from 592.8 m SW to 589.0 m NE, drawn flat) where both open mouths clear of roofs read dead flat in a 1 m swisstopo terrain grid and agree within 0.20 m on 587.7 m (NW open mouth 587.60 m with 13.4 m open stairs way 816252287 and 1.9 m stair-foot stub way 25767963; SE open mouth 587.80 m with 18.1 m open L-shaped stairs way 25767962 climbing through its mid-bend at 589.70 m to Reesstrasse at 591.70 m; track bed over the tunnel reads 590.80 m; OSM counts no steps and omits `level`/`incline` on both staircases); single side platform 1 (0), reached step-free at grade from Frohbergstrasse / Eselweidweg (way 816252288, 5.7 m, 591.5 → 592.0 m; Eselweidweg first leg made walkable) and stairs-only from Reesstrasse / Reesweg (way 25767904 made walkable); bus stop 8576118 (`Samstagern, Frohberg`) lies 113–123 m north on Bergstrasse across a residential quarter under a different stop/locality name and is omitted; OSM maps no lift | December 2026 |
| Adliswil (`adliswil`) | 8503096 trains (SZU), 8590464 buses (Adliswil, Bahnhof, A–D) | the pedestrian underpass (−1), 4.3 m below island platform 2/3 (452.0 m, dead flat) beneath tracks 2–3 where three independent OSM step counts agree within 0.26 m (26 steps on each island staircase ways 120714029 and 120714030 → 447.63 m; 33 steps on west staircase way 849735835 from Zipfelweg at 453.5 m → 447.89 m), with the island lift (node 1265111143, tagged `level=-1;0`); east of the lift the underpass and covered corridor (way 950312600) rise 1.7 m over 23.3 m (7.4–7.5 %) to the open east courtyard at 449.4 m (−0.60, swisstopo terrain, corroborated to 0.03 m by adjacent 11-step stair way 1216837710), then via the 14.0 m open ramp (way 1216837705, 12.6 %) up to Bahnhofplatz, Florastrasse and the covered bus platform (way 1037072909, uniform −0.19 = 451.2 m, within 0.3 m of terrain; two distant unlettered ATLAS edges 266–290 m SE skipped); closed construction-zone east lift stubs and building routes (`access=no` inside `landuse=construction` way 1499016823) left out; west of the tracks 33 steps climb to Zipfelweg (+0.30, 453.3 m) and Sonnenbergfussweg (way 104129127, 41.0 m, 13.6 %) climbs out of the cutting; step-free everywhere via the island lift and east ramps | December 2026 |
| Langnau-Gattikon (`langnau-gattikon`) | 8503097 trains (SZU), 8573161 buses (Langnau-Gattikon, Bahnhof) | two pedestrian underpasses (−1, 3.8 m below side platform 1 and island platform 2/3 at 468.6 m, flat) measured independently by swisstopo terrain at their open mouths and OSM step counts: south underpass way 38376426 at 464.8–464.9 m (23-step west stairs way 111425558: 3.90 m terrain vs 3.91 m; open east mouth 464.9 m, 18-step east stairs way 1156533981: 2.7 m terrain vs 3.06 m, open 22.5 m east ramp way 1156533983 at 12.5 %, plus uncounted island stairs way 111425529); north underpass way 38376430 rising gently westward from its open east mouth (464.9 m = −1, with 20.5 m open east ramp way 1382772078 at 12.6 % and east stairs way 26526218) through −0.91 (465.15 m) at the island ramp foot to its open west mouth (465.45 m = −0.83) and junction 290739136 (466.2 m = −0.63), with OSM's truncated 14.5 m island ramp way 110980719 extended along AV Kanton Zürich's parallel `Mauer` walls to `(+0.65, +39.20)` (26.2 m, 13.2 %, step-free) and island platform 2/3 reshaped to AV's `Bahnsteig` U-outline notched around the ramp slot, a 24.0 m open ramp up to platform 1 (10.0 %), stairs to Sihltalstrasse (+0.45), and the Sihltalstrasse road underpass (way 38376431) emerging west at 467.4 m (−0.32) to 25-step stairs (4.40 m terrain vs 4.25 m) and a 62.2 m switchback ramp (9.5 %); footways added along bare-line platform 1 (way 110980711) and bus platform (way 157114276), and the flat bus-forecourt lane made walkable (0); OSM maps no lift: step-free everywhere via the north underpass ramps | December 2026 |
| Sood-Oberleimbach (`sood-oberleimbach`) | 8503095 trains (SZU), 8511412 buses (Adliswil, Sood) | the pedestrian footbridge over the SZU track and primary road Sihltalstrasse (1, +6.7 m = 450.4 m over the railway), measured by OSM's counted east two-turn spiral staircase (ways 1159705254 and 1159705250, 20 + 20 = 40 steps at 17 cm/step = 6.8 m above its 443.6 m foot) and corroborated by the west tower's four 5.0 m stair flights (dead-end `layer=3` office ways dropped), with two lifts (nodes 7904829542 east and 10784750701 west, tagged `level=0;1`); the west span over Sihltalstrasse (way 1217525665, 46.4 m) slopes down at 4.3 % from 450.4 m (1) to meet Bürgliweg (way 10589817) at 448.4 m (+0.70, swisstopo terrain; 2.0 m lower than the 40-step east deck); single side platform 1 (bare line way 110929789: footway added along it at level 0, dead-flat 443.7 m), building passage way 860839682, Soodstrasse east sidewalk, the barrier-controlled north level crossing (node 8004095802) to rail-replacement bus stop 8511412, and the flat west forecourt lane (way 1064288720 made walkable) linking the west tower to bus stop 8511412 (0); step-free everywhere via the two lifts and north level crossing | December 2026 |
| Wildpark-Höfli (`wildpark-hoefli`) | 8503089 trains (SZU) | the pedestrian and cycle underpass beneath both primary road Sihltalstrasse and the SZU railway (−1, way 35781842 converted from `highway=service, motorcar=no`), 4.0 m below single side platform 1 (461.1 m at its access) where swisstopo terrain measures both open mouths identically to 0.00 m (457.10 m west and east), with the open 44.2 m east ramp up to platform 1 (ways 35781843 + 110954722, 8.6–9.3 %, linear in terrain), the open 27.9 m west Zelgweg ramp (way 1194690819, 11.1 %, linear in terrain up to −0.23 = 460.2 m), west stairs (ways 1218243854 + 1218243857 merged into one flight, −1 → −0.20 = 460.3 m) up to the Sihltalstrasse west sidewalk, and NE path way 688563190 + 5-step stairs way 826292405 (0.80 m terrain vs 0.85 m) up to Sihluferweg (−0.13); single side platform 1 (bare line way 110954716: footway added along it at level 0; slopes gently 461.6 → 460.9 m NW, drawn flat); rail-replacement bus stop 8511414 (`Langnau am Albis, Zelg`) lies 135 m SW along Zelgweg and is left out; OSM maps no lift: step-free from Zelgweg via the underpass and east ramp | December 2026 |
| Sihlau (`sihlau`) | 8503099 trains (SZU), 8511413 buses (Adliswil, Sihlau) | the cross-track pedestrian underpass (−1, way 33523689, 21.0 m), 3.6 m below single side platform 1 (457.0 m, flat) at its open NE mouth (453.40 m, swisstopo terrain), rising gently SW at 3.3 % to its open SW mouth (454.10 m = −0.81), with four-flight open NE stairs (four AV `wichtige_Treppe`) and a 33.6 m open NE ramp (ways 878964185 + 28729546, 8.0 % real / 10.4 % drawn, step-free) up to Sihlstrasse's sidewalk (0, 456.1–456.5 m, carrying rail-replacement bus stop 8511413 via added sidewalk node `(18.1, 5.0)` 4 m from ATLAS) plus the Sihl riverbank path (−0.86), and three-flight open SW stairs with stroller runnels only (three AV `wichtige_Treppe`, `ramp:stroller=yes`) up to Sihlaustrasse (−0.14, 456.5 m); single side platform 1 (bare line way 110954721: footway added along it at level 0), reached step-free from Sihlaustrasse via flat NW and SE approaches (ways 110954709 at 2.7 % and 110954715 at 3.1 %) and via 3-step central stairs (way 1217130445, 0.50 m terrain vs 0.51 m); OSM maps no lift: platform 1 is step-free from Sihlaustrasse and bus stop 8511413 is step-free from the NE underpass ramp, while crossing between them is stairs-only on the SW side | December 2026 |
| Biel/Bienne (`biel`) | 8504300 trains (SBB 1–7, 9–10 and ASm 11), 8576391 buses (Bahnhof/Gare, A–O, S), 8510672 buses (Carterminal) | the main underpass, the west underpass (Bahnhof-Passage), the station hall, Bahnhofplatz, the Carterminal and ASm narrow-gauge platform 11 at street level (0, ~433.0 m in swisstopo terrain: open track-11 east portal 433.0 m, south mouth 432.6 m, Bahnhofplatz 433.4–434.0 m) and the elevated SBB platforms 1–7 and 9–10 on the embankment (1, +4.4 m = ~437.4 m, BehiG P 55; OSM counts 24–27 steps on the platform stairs, median 26 = 4.4 m, matching the 4.4 m terrain difference); ramps up to every SBB island platform from the main underpass (11.2–11.8 %; platform 1 ramp 11.4 %), lifts on platforms 1, 2/3, 4/5, 6/7 and 9/10, and escalators in the west underpass (missing `level` tags and stair/escalator directions repaired in `osm_edits`); AV Kanton Bern supplies 7 platform and forecourt canopies (no underground walls because the underpasses sit at street level 0); step-free everywhere via the ramps and lifts | December 2026 |
| Renens VD (`renens`) | 8501118 trains (SBB 1–5, 7), 8530749 light rail & buses (Renens-Gare m1 and bays A, B, F, G, K, L), 8511875 buses (gare/Epenex, C, D) | the east underpass (−1, −5.9 m: OSM counts 34 steps to Place de la Gare and 35 to platforms 2/3 and 4/5, vs 30 to platform 7 — 0.8 m disagreement; median 34.5 steps = −5.9 m, giving 11.6–12.8 % on the three underpass ramps and a south lift to Place de la Gare), SBB platforms 1–5 and 7 (BehiG P 55), the m1 terminus Renens-Gare and south Place de la Gare (0, ~416.0 m in swisstopo terrain; Rue de Crissier rises to +2.4–+3.6 m north of the tracks and east Place de la Gare dips to −1.7 m), and the Passerelle Rayon Vert footbridge (1, +6.8 m: all four platform staircases from 2/3, 4/5, 7 and m1 count 40 steps = 6.80 m; south mid-landing sits 13 steps = +2.2 m above Place de la Gare, while upper south flight way 913886515 carries `step_count=39`, treated as whole-flight count; north ramp way 913886514 meets Rue de Crissier at +2.4 m / snapped level 0.39, 8.6 % drawn / 9.1 % real); cleared `access=customers` on the four public SBB Rayon Vert lifts, flipped platform 7 Rayon Vert stairs/escalator directions, skipped two duplicate ATLAS `8530749` edges `A` north of track 7, and left out the hillside Migros mall and municipal east tunnel / Passerelle du 1er Août (uncounted stairs, no platform access); built without AV (Canton Vaud does not publish AV openly on geodienste.ch); step-free everywhere | December 2026 |
| St. Gallen (`st-gallen`) | 8506302 trains (SBB 1–7 and AB Gaiserbahnhof 11–12), 8574095 buses (Bahnhof, A–L, X) | the Rathausunterführung (NE underpass, way 378097947) and the West underpass (SW underpass, way 1225619553) (−1, −3.6 m = 666.1 m: Rathausunterführung north stairs way 621984884 count 30 steps = 5.10 m below Kornhausstrasse at 671.2 m, corroborated by platform 6/7's open ramp cut way 161619898 dropping at 11.3 % from 670.2 to 667.2 m in swisstopo terrain, with all four Rathausunterführung ramps at 7.8–12.8 % including the −0.5 landing to platform 1; West underpass open SW cutting ramp ways 25749580 / 1122127557 drops linearly from Lagerstrasse 669.6 m to 666.6 m at its portal, 0.5 m shallower, giving 11.9 % at −3.6 m and matching the 8.0 m West SE escalator, while West NW stairs way 350826602 carry `step_count=18` = 3.06 m below the 671.5 m OST deck, impossible under tracks at 669.7 m), and SBB platforms 1–7 (BehiG P 55), AB platforms 11–12, Bahnhofplatz, bus bays A–L and X, Kornhausstrasse (+1.0–+1.5 m) and OST Campusplatz (+1.7 m) (0, ~669.7 m); repaired the dead-end top of Rathaus SE stairs way 1225613051 onto platform 1, fixed ground-floor station hall corridors mistagged `layer=-1` and plaza way 1123077421 sharing the West ramp bottom node, dropped duplicate lift polygons and left out the OST university tower, Hauptpost/Neumarkt mall (`fixme=imprecise`) and Rosenberg hillside stairs; built without AV (Canton St. Gallen AV on geodienste.ch has no open-data licence and AGB §18 forbids redistribution); step-free everywhere via the 7 lifts and 5 ramps | December 2026 |

Heights in the new models come from OpenStreetMap's step counts (17 cm a step) and, where noted in the builder's
station table, from swisstopo terrain; the comments there say which and how sure they are.

Platforms OpenStreetMap has no outline for can come from the cadastral survey: `tools/station3d_av.py <key>
--platforms` writes its platforms (Art "Bahnsteig") as `platform_outlines.geojson`, each named by the SBB kerb lines
along it (`platform_edges.geojson`, written by `tools/station3d_sbb_layers.py` for a station whose `layers` list it),
and the builder adds them where OSM has no platform with those numbers. At Altstetten they lie 0.07–0.11 m (median)
from SBB's kerbs.

Left out for now, its layout still in use: Zürich Flughafen. A trial build (December 2026) showed what is missing:

- **Step-free way up.** Every lift from the station hall (−1) to the Airport Plaza and the bus station (0) carries
  `access=delivery` in OSM, so the model would say the platforms have no step-free way out. That includes the two
  platform lifts, mapped twice (once −2;−1, once −2;−1;0 with `delivery`), and the parking lift batteries beside the
  hall, drawn as one lift node per floor joined by footways. Which of these are public cannot be told from OSM.
- **The hall's height.** The platforms lie at 413.0 m (ATLAS; "18 m unter der Erdoberfläche", *Schweizer Ingenieur
  und Architekt* 98, 1980, Heft 22) and the bus station at 430.5 m (ATLAS, terrain). The hall in between is known only
  from that article's section drawing, about 11.5 m above the platforms, give or take 1.5 m.
- **Floors 1–3 and the coach stops.** OSM's upper floors have no heights. The coach stands (424.6 m) and the bus station
  (430.5 m) are both tagged level 0, and the bus stops of ATLAS 8573205 have no mapped platform: they would land
  28–36 m from their ATLAS positions.

Once someone checks the lifts on site and OSM tags them, the floors above can be placed by the heights given here.

Also left out (December 2026), its layout still in use: **Schlieren** (12,800 passengers a day, SBB Passagierfrequenz
2025). Its bus station (Schlieren, Bahnhof) is on the Engstringerstrasse bridge over the tracks, with lifts down to
platform 3/4. OSM ends the bridge and the footways on it 5 m south of platform 1, where they meet the street, while
the stairs at its north end climb 39 and 40 steps (about 6.7 m). swisstopo's terrain model leaves bridges out
(it reads 392.0–396.7 m along the road south of the bridge, against 392.4 m on the track bed), so no open source gives
the height of the bridge's south end and its footways. Island 5/6 has no outline in OSM and no SBB kerb line; the
survey has it (2,741 m², ATLAS's edges 5 and 6 lie 0.7 and 1.5 m from its edge), so it could be added by hand.

Also left out (December 2026), its layout still in use: **Glattbrugg** (7,400 passengers a day, SBB
Passagierfrequenz 2025). The island platform 2/3 is reached through two underpasses, and OSM counts no steps on any of
their stairs. Only the south one is measured: swisstopo terrain falls evenly along the open ramp from the west side
into it, from 431.4 m at its top to 428.2 m where it goes under cover (3.4 m below the platform, 431.6 m). The north
underpass is covered at both ends, so nothing measures it; a model would have to assume it lies as deep. The nine
lifts OSM has here belong to a building 130 m north-west (access=customers), not to the station. Step counts on the
north underpass's stairs would settle it.

Also left out (December 2026), its layout still in use: **Regensdorf-Watt** (7,300 passengers a day, SBB
Passagierfrequenz 2025). The island platform 3/4 is reached from the underpass at its south-east end only by a path
drawn 25 m long inside the tunnel (way 354067293: no step count, no incline, no level) up to the platform, about 0.8 m
above the track bed (441.9 m, swisstopo terrain). How deep the underpass is cannot be told: OSM gives it layer=-2 and
nothing else, swisstopo's terrain model does not see under the tracks, and what it reads at the open ends disagrees
by up to 2 m: 435.8-436.7 m where the underpass comes out among the bus bays in the cutting of Ostring (its road tunnel
under the railway), 437.6 m in the well of the south stairs, while the 10 and 18 steps counted from the landings of the
two side ramps up to the streets (441.3 m) put those landings at 439.6 and 438.2 m, 8-17 m along the ramps from the
underpass. Depending on the depth, the path up to the island would be a 16-24 % slope or stairs nobody mapped, so the
model could not say whether the platform has a step-free way. The west foot and cycle tunnel (way 37567169, layer=-1)
has stairs up to the island (way 114306808) without a step count either. Step counts on the way from the underpass up
to the platform, or its level, would settle it.

Also left out (December 2026), its layout still in use: **Küsnacht ZH** (5,800 passengers a day, SBB Passagierfrequenz
2025). Its island platform 3/4 is reached only through the underpass at its south end (a ramp and stairs down from the
platform, stairs and a lift at each end, a lift up to the platform), and nothing gives that underpass's depth: OSM
counts no steps on any of its four stairs, gives no level (the paths are `layer=-1` only), and the underpass is closed,
so swisstopo's terrain model does not reach its floor. The terrain reads 415.0-415.3 m on the platform and the
streets beside it; in the open stairwell at the east end it reads at most 412.7 m (2.4 m down), only the upper part of
the flight. The Oberwachtstrasse road tunnel that passes under the station (portals at 413.3 and 410.2-411.6 m) is a
separate structure and does not fix it either. A depth from the stairs' lengths in plan (7.8-14.2 m) would be a guess
of ±1 m, enough to make the ramp from the platform (32.6 m) step-free or not.

Also left out (December 2026), its layout still in use: **Bubikon** (5,600 passengers a day, SBB Passagierfrequenz
2025). The island platform 2/3 (relation 9303778) has two underpasses. The south-east one is measured: swisstopo
terrain reads 505.6 and 505.4 m at its open mouths, 3.8 m below the platform (509.3 m), and a 30.5 m ramp climbs from
it through a hole in the island. The north-west one, beside Stationsstrasse, the station building and the buses, is the
main way in, with a 25 m ramp up to the island's north-west tip (way 97380210) and a 26 m ramp down from the station
side (way 1185548314), whose middle the 10 steps up to Stationsstrasse (way 642214943) put at about 508.3 m. Nothing
measures its floor: OSM counts no steps on the ramps and gives no level, the underpass is covered, and terrain reads its
north mouth path at 507.6-507.7 m (way 1084055254), only 1.6 m below the track bed over it (509.3-509.4 m), so the
floor must dip where nothing maps it. At the south-east underpass's depth the two ramps would be 15-16 % and not
step-free; shallower they would be. Step counts or a level on the north-west underpass would settle it.

Also left out (December 2026), its layout still in use: **Glanzenberg** (3,600 passengers a day, SBB Passagierfrequenz
2025). Platform 1 lies at grade with the streets on the south side, but the island platform 2/3 (way 176552157) has two
ways in. The west underpass, beside the bus stop (Glanzenberg, Bahnhof), is its only step-free one: a 32 m ramp down
inside the island's west end (way 637079455), the passage under track 1 and along under platform 1 (way 324329212), and
on the south side a ramp (ways 639078275 and 639078276) and stairs (way 637079454, tagged `level=-12`) down from the
street. Nothing measures its floor: OSM counts no steps and gives no level but -1, and every opening lies under the
platform roofs (ways 106084327 and 116630057), so swisstopo's terrain model reads the ground beside them, 390.1-390.5 m
over the south ramp and stairs and 388.9-389.0 m over the island's ramp, against 389.5-389.8 m on the platforms. The
footbridge at the other end is measured: terrain reads 395.6-396.0 m at its south landing, where the stairs from
platform 1 come up, and 393.4 m where it lands on the north bank (the deck falls 2.6 m over 68 m). But it is stairs
only (two flights from the platforms, ways 106075024 and 106075033, no step count), so a model without the underpass
would say the island has no step-free way. Step counts on the underpass's stairs (way 637079454) or a height on its
ramps would settle it.

Also left out (December 2026), its layout still in use: **Hinwil** (2,700 passengers a day, SBB Passagierfrequenz 2025).
The island platform 2/3 (relation 9231290) is reached mainly through the underpass from the station building and the bus
station: a ramp (way 639096870) and stairs (way 639096865) down from the island, a ramp (way 639096867) and stairs (way
639096866) on the east side. Nothing measures its floor: OSM counts no steps and gives no level, and all of it lies
under roofs (ways 1269040916, 664374782 and 664387062), where swisstopo's terrain model reads the ground beside them,
565.4-566.2 m everywhere. The other ways onto the island are a footway at grade from its south-east tip to
Dürntnerstrasse at its level crossing (way 618039315) and 27 steps down from its north-west tip to a path (way
1155339623); a model without the underpass would send everyone round by the level crossing. Step counts on the
underpass's stairs would settle it.

Also left out (December 2026), its layout still in use: **Winterthur Grüze** (1,900 passengers a day, SBB
Passagierfrequenz 2025). The new Leonie-Moser-Brücke (*Querung Grüze*, opening 13 December 2026) crosses both island
platforms 4/5 (relation 9202353) and 6/7 (relation 9202354) with four lifts (nodes 14115219468, 14115219470, 14115219472
and 14115219473), four staircases (ways 1551733120, 1551733123, 1551733126 and 1551733127) and the four bus platforms
A–D (ways 1580202128–1580202131; ATLAS 8595912 already places two of its four bus edges on the bridge). Nothing measures
the bridge's deck height: OSM counts no steps on any of the four staircases and gives no height on the deck (way
1580202127), swisstopo's terrain model leaves bridges out (451.0–452.5 m on the ground and tracks underneath), and
swissBUILDINGS3D does not yet include the new bridge. (The old underpass, way 53051663, has 21 steps on its south
stairs — 448.5 m, 4.1 m below the platforms — while terrain at its narrow north mouth, way 53051653, reads 449.6 m
rising to 451.2 m in 4.5 m.) Step counts on Leonie-Moser-Brücke's stairs or a measured deck height, once open, will
settle it. **Mettmenstetten** (1,900) and **Embrach-Rorbas** (1,800) were also left out: each is a single side platform
at street level with its bus stop beside it and no underpass or footbridge (nothing to cross).

Also left out (December 2026), its layout still in use: **Pfungen** (1,700 passengers a day, SBB Passagierfrequenz
2025). Its two side platforms 1 and 2 (ways 118287032 and 118287034, 412.0–412.3 m) are linked only by a single
underpass (ways 1365576688 and 1443930015) with ramps (ways 1365576684 and 1443930013) and stairs (ways 1365576687,
1365576693, and 1365576691 tagged `fixme=verlauf`). Nothing measures its floor: OSM counts no steps and gives no
`level=*` (only `layer=-1`), and swisstopo's terrain model (swissALTI3D) reads pre-rebuild flat ground, 411.7–412.4 m
everywhere across the underpass, both ramps, both stairwells and the entire 12 m × 12 m box around the south mouth (the
new underpass and ramps were installed during the July–August 2023 BehiG rebuild, with ramp roof way 1443930016 and the
forecourt completed in summer 2024, post-dating the terrain flight). Step counts on its stairs or a measured floor depth
will settle it. **Kempten** (1,700) was also left out: a single side platform 1 (way 108775499, ~220 m, 552.9–553.1 m)
at street level beside Stationsstrasse (552.4 m) and bus stop `Kempten, Bahnhof` (8507908, 552.9 m, 90 m north-east),
with no underpass or footbridge (nothing to cross; only a 3-step kerb stair way 639113537 beside four flat footpaths
onto the platform).

Also left out (December 2026), their layouts still in use: **Oberrieden Dorf** (1,600 passengers a day, SBB
Passagierfrequenz 2025) and **Oberrieden** (1,500). At **Oberrieden Dorf**, the main north underpass (ways 111825741
and 639321810, the primary access between platform 1 / bus station `8590734` and platform 2) has no measured depth:
OSM counts no steps on any of its five staircases (ways 111825756, 111825764, 207753286, 639321811 and 1292857531),
its west stairs lie under roof way 841767825 (swissALTI3D reads flat 460.2 m everywhere), its platform 2 stairs lie
under the Max Vogt station building (way 93950575 / roof way 1292857534), and its east stairs climb indoors through
way 1292857531 with no open floor-level mouth; moreover, the station is actively under BehiG reconstruction (May
2026–2029, with a provisional scaffolding ramp on Haldenstrasse, new lift/stair towers and ramps under construction,
and `fixme=resurvey` on all four south/east stairs and paths). At **Oberrieden**, the sole cross-track underpass (way
96837180) has no OSM step counts on either platform staircase (ways 639321895 and 639321896), and both staircases plus
the west spiral ramp (way 96837179) lie completely under platform roofs (ways 119779868 and 119779865; terrain flat
424.2–424.7 m); its open east cutting (way 687727762, 22.5 m east of platform 2's stairs) reads 421.7 m at portal
(17.7, 29.7) while still sloping down at 5.7 % — only 2.3 m below the tracks (424.0 m; 2.9 m below the 424.6 m
platforms) — so the floor must dip deeper inside the covered east tunnel beneath Bahnhofstrasse (AV's 7.3 m platform 2
stair polygon implies ~4 m depth, ~420.4 m), and guessing 421.7 m vs ~420.4 m would flip the ~28 m west spiral ramp
between 9 % (step-free) and ~13.7 % (not step-free). **Kollbrunn** (1,700) and **Niederweningen** (1,500) were also
left out: each is a single side platform at street level directly beside its bus stop (`8573538` and `8572586`) with
no underpass or footbridge (nothing to cross; Niederweningen's `tunnel=yes` way 893618593 is a flat 9.2 m ground-level
passage at 444.3–444.4 m through the station building).

Also left out (December 2026), their layouts still in use: **Turbenthal** (1,400 passengers a day, SBB Passagierfrequenz
2025) and **Kloten Balsberg** (1,300). **Turbenthal** is a single side platform (platform 1, way 236582757, ~168 m,
550.0–551.0 m) directly beside the station building (way 236582752), Bahnhofplatz (549.7–550.6 m) and bus bays
Turbenthal, Bahnhof (`8573519`, 550.2–550.7 m, 15–25 m away at grade), with no underpass or footbridge (nothing to
cross; only a 3.5 m kerb stair way 639056029 rising 0.3 m from the north parking lot). **Kloten Balsberg** is left out
for three independent reasons: (1) active major double-track construction (`Doppelspurausbau Opfikon–Kloten`, ways
1444660189–1444660194 `landuse=construction`, track 2 ways 1444660197–1444660204 tagged `start_date=2026`, platform 1's
underpass stairs way 346967076 and footways 1531385159 and 104530943 tagged `access=no`); (2) an unmeasured
post-swissALTI3D underpass extension and platform 2 stairs (way 639113564 has no `step_count`, and swissALTI3D still
reads the pre-rebuild 440.3–440.9 m embankment at node 1206072704 where platform 2's stairs and 61 m ramp way
1531385157 meet the extended underpass); and (3) the unmeasured Glattalbahn viaduct (`8587799` Kloten Balsberg,
Bahnhof, *Balsberg-Viadukt*, `layer=2`), linked directly to platform 1's south-west bridge extension and to
Flughofstrasse below by two lifts (159656397 and 159656399) and six staircases (ways 28960148, 670783923, 670783926,
670783928, 159656388 and 346969521) with zero `step_count`, omitted from swissALTI3D (which reads flat 430.9–431.7 m
ground) and swissBUILDINGS3D (which omits the viaduct, tram shelters and lift towers), with OSM tram stops copying
ground `ele=431`.

Also left out (December 2026), its layout still in use: **Rickenbach-Attikon** (1,300 passengers a day, SBB
Passagierfrequenz 2025). Its island platform 2/3 (relation 9200206: outer way 167271727, inner ramp slot way 661782731)
is reached only through one covered underpass (way 143860217, `tunnel=yes, layer=-1`; AV `Tunnel_Unterfuehrung_Galerie`
x = −38.1..−21.5, y = −11.5..+8.9) with two covered ramps — way 143860214 (35.3 m up into the island, under canopy way
1154717591) and way 852656167 (25.4 m up to the north side, under canopy way 143860797 and building way 1154717592).
Nothing measures its floor: the underpass has no stairs, no `step_count` and no `level=*`, and across the entire
50 m × 38 m grid covering both ramps and the tunnel swissALTI3D reads completely flat ground (471.7–472.2 m, against
472.0–472.2 m on the island). Guessing a depth of 3.0 m vs 4.2 m would flip the 25.4 m north ramp between 11.8 %
(step-free) and 16.5 % (not step-free; relation 9200206 tags `wheelchair=no`). A measured depth or ramp slope will
settle it. **Schöfflisdorf-Oberweningen** (1,300) and **Wald ZH** (1,300) were also left out: each is a single side
platform at street level directly beside its bus stop (`8587321` at 461.3 m against platform 461.2–462.0 m; `8573586` at
616.3–617.0 m against platform 617.2–618.0 m with two 3-step kerb stairs and flat footpaths) with no underpass or
footbridge (nothing to cross; Wald ZH's railway bridge way 38481327 over Laupenstrasse lies 100 m south-west past the
platform end and serves no platform access).

Also left out (December 2026), its layout still in use: **Hettlingen** (1,100 passengers a day, SBB Passagierfrequenz
2025). Its two side platforms 1 and 2 (ways 136927545 and 136927546, 425.6–425.8 m) are linked only by a single covered
pedestrian underpass (way 642561724) with two ramps (ways 642561721, 39.9 m, and 642561722, 34.4 m) and three
staircases (ways 639096861, 639096855 and 639096856, all mistagged `level=1`). Nothing measures the underpass floor:
OSM counts no steps on any of the three staircases and gives no depth, and both ramps and all three staircases lie
completely inside the two platform roofs (ways 116965821 and 116965822, confirmed by AV Kanton Zürich `Unterstand`),
where swisstopo's terrain model (swissALTI3D) reads flat 425.6–425.8 m at every sample along both ramp centerlines with
no open mouth. Step counts on the underpass stairs or a measured floor depth will settle it.

Also left out (December 2026), their layouts still in use: **Winterthur Wülflingen** (830 passengers a day, SBB
Passagierfrequenz 2025) and **Bauma** (770). **Winterthur Wülflingen** is a single side platform 1 (way 118298200,
~170 m, BehiG P 55, 421.9–422.2 m) at street level directly beside the station building (way 28249706) and bus stop
`Winterthur Wülflingen, Bahnhof` (`8590921`, way 195384273, 421.8–422.1 m), with no underpass or footbridge (nothing to
cross; only short kerb stairs ways 1444472581/1444472596 and two 9 m access ramps ways 1444472593/1444472598, while the
Wieshofstrasse bridge lies 230 m south-east past the platform). **Bauma** is completely single-level at street grade
(639.3–639.9 m): side platform 1 (way 236295755, ~170 m, 639.9 m) along the station building (way 236295750) and the
bay-track platform (way 236295756, ~124 m, 639.6–639.7 m, under *Historische Bahnhofshalle* way 369086087) both meet at
grade behind the west buffer stops (ways 642113482 and 1531375758, plus 3-step kerb stair way 638976932) directly beside
bus stop `Bauma, Bahnhof` (`8573278`, way 667259371, 639.3–639.4 m), with no underpass, footbridge or tracks to cross.

Also left out (December 2026), their layouts still in use: **Schloss Laufen am Rheinfall** (730 passengers a day, SBB
Passagierfrequenz 2025), **Wila** (720) and **Ossingen** (540). **Schloss Laufen am Rheinfall** is a single side
platform 1 (way 116949112, 388.9–389.7 m) on a single track clinging to the Rhine cliff with nothing to cross (no second
platform, underpass or cross-track footbridge); the nearest bus stop (`8582052` Schloss Laufen, Rheinfall, 161 m away
and +20 m up at 409.1 m) is tagged `disused:highway=bus_stop` in OSM, both panoramic cliff lifts (nodes 6939234993 and
7058287989) carry `access=customers` with no `level=*` (cannot tell from OSM whether public without a Rheinfall entrance
ticket, as at Zürich Flughafen), the cliffside viewing-platform bridges (way 291443956, `layer=1`) and trail stairs
(ways 291442593, 291442595, 4714692 and 755665538) carry `note=Zutritt nur nach Kauf eines Tickets` with zero step
counts or levels, way 943606651 tags `incline=up` against descending terrain (388.7 → 387.5 m), and exit stub way
755665507 is disconnected from platform polygon 116949112. At **Wila**, the central covered pedestrian underpass (way
638256000, 16.1 m) linking side platforms 1 and 2 (ways 236583914 and 236583915, 569.6 m) has zero OSM `step_count` and
zero `level=*` on both covered staircases (ways 638256001 and 638256002, 16.3 m and 12.6 m), which lie completely inside
platform roofs 662907775 and 662907776 (confirmed by AV Kanton Zürich `Unterstand`); across the entire 28 m × 24 m box
over the underpass and both stairwells, swissALTI3D reads flat 568.9–569.9 m with no open floor-level mouth (omitting
the central underpass would detour every transfer around Tablatstrasse's barrier-controlled level crossing 25 m south;
footpath underpass way 662908199 lies 60 m north past the platforms). Step counts on ways 638256001 and 638256002 or a
measured floor depth will settle it. **Ossingen** has two low side platforms (ways 237716062 and 237716063, untagged
`ref`, `wheelchair=no`, 427.4–427.7 m) directly at street level beside `Zur Station` (427.4 m) and bus stop `8573199`
(Ossingen, Bahnhof, 427.2 m, 18 m away), with no underpass, footbridge or lift — all transfers between platforms and the
bus stop run flat at level 0 across two unbarriered pedestrian level crossings (ways 1433078543 and 1433078545); village
hillside steps (ways 749824206 and 22233672, both tagging `incline=up` backwards against descending terrain 427.5 →
422.8 m) begin 26 m south heading down to `Underem Berg`, and the Truttikerstrasse railway bridge (ways 100078139 and
237716068) lies 54 m east past platform 3 serving no platform access.

Also left out (December 2026), their layouts still in use: **Gibswil** (450 passengers a day, SBB Passagierfrequenz
2025), **Feuerthalen** (340) and **Steg** (300). **Gibswil** is a single side platform 1 (way 236127250, ~170 m,
`wheelchair=yes`, 756.6–757.4 m) on a single track directly at street level beside station building way 236127248
(757.9 m), Tösstalstrasse and bus stop `Gibswil, Bahnhof` (`8587936`, 757.1–757.3 m, 54 m away via flat footpath way
1148460565), with no underpass, cross-track footbridge or stairs (AV Kanton Zürich confirms zero tunnels; footway bridge
way 163593288 crosses a stream 45 m north-west of the track). **Feuerthalen** has two side platforms 1 and 2 (ways
239725626 and 239725624, ~130 m, dead-flat 408.5–409.0 m) directly at street level beside station building way
151294214, Diessenhoferstrasse (408.6 m) and bus stops `Feuerthalen, Bahnhofplatz` (`8510035`, 408.4–408.7 m, 20 m
away) and `Feuerthalen, Bahnhof` (`8580596`, 408.4–408.5 m, 77 m away), linked solely by two flat unbarriered pedestrian
level crossings (ways 1480668430 and 1480668431, 408.7–408.8 m), with no underpass, cross-track footbridge or lift (AV
Kanton Zürich confirms zero tunnels or bridges; footbridge way 311240254 lies 130 m south at Rhymarkt and the Rhine
railway bridge way 291474406 begins 110 m north-west past the platforms). **Steg** is a single side platform 1 (way
236019421, ~170 m, untagged `ref`, 694.7–695.4 m) on a single track directly at street level beside station building way
236019303, Bahnhofstrasse (694.7–695.1 m) and bus stop `Steg im Tösstal, Bahnhof` (`8587950`, 694.7 m, 20 m away), with
only a 4-step kerb stair (way 765839167, 694.8 → 695.4 m) and flat footpaths, and no underpass or footbridge (AV Kanton
Zürich confirms zero tunnels or bridges; the Töss railway bridges ways 27368521 and 1215037862 lie 170–250 m south past
the platform).

Also left out (December 2026), their layouts still in use: **Dinhard** (240 passengers a day, SBB Passagierfrequenz
2025), **Fischenthal** (230), **Thalheim-Altikon** (210) and **Zweidlen** (120). **Dinhard** is a single ~158 m side
platform (way 131591910, untagged `ref`, BehiG P 55, 462.8–463.3 m) on single track 821, directly at street level
beside `Sagiweg` (462.2–463.2 m, reached by flat footpaths ways 131591907, 1515699355 and 238999200 plus two 4-step
kerb stairs ways 639060232 and 639060235), with no underpass, footbridge or lift (nothing to cross; `Sagiweg` crosses
track 821 at grade via barrier-controlled level crossing node 431292787 to `Seuzacherstrasse` and bus stop
`Dinhard, Bahnhof/Welsikon`, `8576298`, 116–132 m north at 461.0–461.9 m). **Fischenthal** has two side platforms 1
(way 236298358, 185 m, BehiG P 55, 734.8–735.4 m, south end 733.5–733.8 m) and 2 (way 236298357, 171 m, BehiG P 55,
734.6–735.6 m) at street level with no underpass, cross-track footbridge or lift — all transfers between platforms run
flat at level 0 across the south barrier-controlled level crossing on `Schönaustrasse`/`Grundbach` (nodes 1274390061
and 6208670241, 735.4–735.5 m; footpaths ways 935016527 and 1247240128), with only short kerb/door steps (ways
639073958 and 935016524; AV `wichtige_Treppe` along platform 1's back edge is a 0.9 m-wide kerb step strip at
735.0–735.4 m) and `Stationsstrasse` (way 112004839 bridge over the Töss stream) sloping 2.2 m down to
`Tösstalstrasse` and bus stop `Fischenthal, Bahnhof` (`8587933`, 732.9–733.0 m). **Thalheim-Altikon** has two low side
platforms 2 and 3 (ways 237408892 and 237408894, BehiG P 25, 151 m, dead-flat 445.7–446.4 m) directly at street level
beside station building way 237408887, `Stationsstrasse` (446.0 m) and bus stop `Thalheim-Altikon, Bahnhof` (`8576301`,
445.8–446.2 m, 25–46 m away), with no underpass, footbridge, steps or lift — all transfers run flat at level 0 across
two unbarriered pedestrian level crossings (ways 1487221175 and 1487221290, nodes 13633881980/81 and 13633983556/57;
residential street `Im Obmann`, way 40012092, 46 m north past platform 2, carries a stray `layer=-1` tag in OSM but
reads dead-flat 445.7–445.9 m in swisstopo terrain and crosses track 821 at grade at node 2453133395). **Zweidlen**
has two low side platforms 2 and 3 (ways 234333359 and 234333360, BehiG ≤P 20 / P 20, 122–128 m, dead-flat
367.9–368.2 m) directly at street level beside `Bahnhofstrasse` and bus stop `Zweidlen, Bahnhof` (`8575950`, way
718934220, 368.0–368.1 m, 20–39 m away), with no underpass, footbridge, steps or lift — all transfers run flat at
level 0 across two unbarriered pedestrian level crossings (ways 1484953124 and 1484953125, linked by way 1484953126,
nodes 13614498250/51 and 13614498254/55).

Also left out (December 2026), their layouts still in use: the SZU's **Sihlwald** (`8503098`), **Uitikon Waldegg**
(`8503055`), **Uetliberg** (`8503057`) and **Ringlikon** (`8503056`) (none in SBB's passenger counts). **Sihlwald**
has two side platforms (platform 1 way 33926821, 90.6 m; platform 2 polygon way 110980709) lying dead flat at street
level (484.3–484.6 m in swisstopo terrain) directly beside station building way 93498528, Alte Sihltalstrasse
(484.4–484.5 m) and bus stop `8590807` (`Sihlwald, Bahnhof`, 484.5–484.6 m, 34 m away), with no underpass, footbridge,
stairs or lift — transfers cross flat at grade via two unbarriered pedestrian level crossings (ways 110980712 and
110980713, nodes 1265471989 and 1265472025, as at Ossingen). **Uitikon Waldegg** is a single 101 m side platform 1
(way 80572599, 620.5–621.1 m) on a single track directly beside station building way 155444457, Neuhausstrasse
(620.0–620.1 m) and bus stop `8575014` (`Uitikon Waldegg, Bahnhof`, way 85484739, 619.4–619.8 m, 67 m north-west),
with no underpass, footbridge or lift (only 5-step stair way 80572598 to private `Bahnweg`, tiny 2.5 m stair way
1162047455 on the south-east footpath, and unbarriered level crossing node 474380813). **Uetliberg** is a two-track
terminal station (buffer stops nodes 258315471 and 258315502) wrapped at grade by one continuous U-shaped paved
platform polygon (way 694650959, 810.8–813.3 m) beside station building way 149483944, Gratstrasse and rail-replacement
bus stop `8511418` (`Uetliberg, Bahnhof`, 30 m north-east, 813.0 m), with no underpass, cross-track footbridge or lift
(only woodland hiking-trail stairs leaving the plaza, ways 543646685, 26673541 and 26673537; as at Bauma). **Ringlikon**
has two side platforms 1 and 2 (ways 54374708 and 54374707, 683.2–684.9 m) on a passing loop linked only at grade by
an unbarriered level crossing at the south-east end (nodes 81971638 and 685205897, Schwendenholzweg way 680771977 at
684.1–684.7 m; rail-replacement bus stop `8511417` lies 56 m south-west at 678.9 m), with no stairs, underpass,
footbridge or lift (as at Ossingen).

### Lessons from the stations of canton Zürich (December 2026)

- **Look for platform relations first.** OSM often maps island platforms as multipolygon relations (Wetzikon,
  Wädenswil, Bülach, Wallisellen), and the builder reads them. `station3d_av.py --platforms` does not check OSM, so
  its outlines for those islands are never used; run it only where no way or relation carries the numbers.
- **The extent cuts.** A model ends at its `extent`: at Wallisellen the east underpass and its ramps (x 147–161 m) were
  left out until the extent reached them. Compare the islands' ends and every underpass with the extent.
- **Layer without level.** Paths in tunnels tagged `layer=-1` only are free for the height solver: a long underpass
  rises along its length to whatever stairs end it, and uncounted stairs pull its nodes down. Tag the tunnel ways
  `level=-1` (osm_edits) and let ramps and stairs carry the height.
- **Ramps inside an island's outline** take the platform's level unless tagged: give them `level=-1;0` (Wallisellen),
  and tag an incline-tagged ramp `-1;0` where the inferred 12 % limit would wrongly make it a step (Schwerzenbach).
- **A second, shallower underpass** in the same model gets a fractional level (Dietikon −0.8), not −2: stairs that span
  two whole levels fail the route test's snap check.
- **Spots claim one node each.** Two spots on the same short way give its nodes two claims and neither holds
  (Rüti); one spot per way, near its end. Ground within 0.15 of a level is snapped onto it.
- **Exits that do not end at the platforms' height** (Bülach's upper east exit, 4.1 m above them): drop the exit
  stairs' `level=-1;0` and let the step count and a terrain spot place their top.
- **Paths joined to a tunnel by mistake** (Rüti's foot and cycle tunnel starting on platform 1's arcade, 1.4 m from
  its next node): redraw the way without the joining node, with the evidence in the station table.
- **`highway=service` is not walked**: a foot and cycle tunnel mapped as a service road with `foot=designated`
  needs `highway=footway` in osm_edits (Rüti).
- **Spirals drawn short.** OSM draws spiral ramps as one turn (Bülach: 13 and 16 m for 4.6 m), so the model takes
  them as too steep; their true length is not mapped, and they stay not step-free. A switchback ramp drawn as one
  leg is the same (Kloten's forecourt ramp: 16 m for 4.4 m).
- **A second underpass nothing measures.** Where the platforms keep a measured way, drop only the unmeasured
  underpass (Stäfa's west underpass, closed, stairs without a step count; Affoltern am Albis); where it is the main
  way in, leave the station out (Bubikon, Glattbrugg).
- **Levels beat spots at tunnel mouths.** A spot claims the nearest untagged ground node, often the wrong one where
  a road dips under the railway beside the path (Stäfa's Goethestrasse); split the path at the mouth and tag its
  pieces' levels from terrain instead (Stäfa, Männedorf's Brunngasse).
- **A level range rises in drawing direction.** `level=-1.23;-1.53` is read as low to high whatever the order, and
  rises the way the way is drawn; a tunnel drawn downhill needs `incline=down` as well (Männedorf's north-west foot
  tunnel).
- **Hillside villages.** Where the town climbs away from the track (Männedorf's north-east side), its streets end up
  a level above the platforms; `extent_cut` boxes keep them out of the model.
- **A footbridge measured at both ends.** Where it lands on a hillside street, terrain reads its deck at that end, and
  the steps counted from the same street or up from the platform check it (Kilchberg: 432.3 m and 47 steps, 8 m;
  Herrliberg-Feldmeilen: 42 steps and 430.8 m, 7.1-7.3 m).
- **Lifts drawn as bare nodes.** OSM may give a lift `highway=elevator` with `layer=0;1` and no path to it, metres off
  the footbridge it serves (Kilchberg: 9 and 5 m). osm_edits give it `level=0;1` and a short path to the deck; its
  stop below stands on the platform, whose floor reaches it.
- **A stop with no path is linked across the tracks.** A bus platform OSM draws with no path to it is linked to the
  nearest path on its level, which can be the train platform on the other side of a track (Herrliberg-Feldmeilen's
  Bahnhof Ost: "walk 20 m" from the island). Give it its street's height and a path to the pavement beside it; the
  route samples show it.
- **The measured floor over the steps.** Where an underpass is open and its steps would make it deeper, terrain's
  floor is taken (Uetikon, Kilchberg's south underpass: 0.4-0.5 m); where its stairs lie in narrow cuts, terrain reads
  the ground above them and only the step counts measure it (Kilchberg's north underpass).
- **A ramp's slope from the floor it reaches.** Where a ramp runs down into an underpass whose floor terrain measures
  at another mouth, its slope follows; terrain read in the ramp's open cut checks it (Herrliberg-Feldmeilen: 422.3 m
  16 m from the top, 422.0 m from 11 %).
- **Ground snaps to whole levels.** Ground within 0.15 of a level is put on it, and between the builder steepens the
  slope (`snap`): with an underpass 4.6 m down, a street 0.7 m below the platforms is drawn level with them. A level
  given to an exit or an entrance must be the snapped one, not the terrain's.
- **Lifts serve whole levels.** A lift node tagged `-0.16;1` is cut to `0;1` in the model's connectors and the route
  test fails. Where a lift's door is below the platforms (Horgen's footbridge lift, 1.2 m lower), keep the level whole
  and pin the path at its door with `ground`, so the street slopes away from it.
- **The open end of an underpass measures it.** Where OSM counts no steps, terrain at an underpass's open mouth or a
  cutting reads its floor (Oberglatt, Pfäffikon ZH, Dietlikon's north underpass). A closed underpass has no such
  reading (Küsnacht, Glattbrugg's north underpass): leave the station out.
- **Step counts that disagree with terrain.** Oberglatt's 33 steps would make its underpass 5.6 m deep where terrain
  reads 4.4 m at both open ends; Dübendorf's 50 steps against 7.3 m. The measured floor wins, and the comment says so.
- **Ramps drawn in two parts** (in the open, then under cover) take the whole rise in the covered part unless they
  are joined into one way or given a level at the joint (Oberglatt, Affoltern am Albis, Bassersdorf).
- **Platforms drawn as lines** (Pfäffikon ZH) need a path along each, or the builder ties a platform to the nearest
  path, across the tracks.
- **Roofs hide cuts from terrain.** swissALTI3D interpolates under a roof, so a ramp or stairwell under a platform
  roof or a canopy reads as level ground (Bonstetten-Wettswil: 528.7 m all the way down the island's ramp; Glanzenberg:
  every opening covered, left out). Check `building=roof` and `covered=yes` before reading a mouth, read 1-5 m
  beyond the roof's edge (Fehraltorf's forecourt), and where everything is covered only step counts measure it.
- **Under a railway bridge terrain reads the road.** The terrain model leaves bridges out, so a road or path under the
  tracks is measured all along (Erlenbach's Drusbergstrasse: 414.3 m, and the 29 steps from the island make 414.7 m);
  a road bridge over them is not, and the stairs up to it are left out (Erlenbach's Lerchenbergstrasse).
- **Stairs drawn steeper than any stair.** OSM may draw a flight a few metres long for a whole storey (Erlenbach: 3.3 m
  for 3.8 m). The fixes of the indoor position then hang at its foot ("snap is monotonic" fails: 12 of 122 fixes on the
  wrong floor). Redraw it along its own line at the least length its steps need (29 cm a step), taking that from the
  way it leads into, and say so; the heights stay the measured ones.
- **Incline tags can be wrong.** Two ramp pieces both tagged `incline=down` the way they are drawn contradicted each
  other and the terrain (Oberwinterthur's sunken forecourt); follow the terrain and redraw them as one way with a level
  range.
- **A strip with no way onto it.** An ATLAS edge on a platform OSM draws as a narrow strip between two tracks, with no
  path onto it and no SBB kerb, is left out with `skip_edges` (Oberwinterthur's platform 2).
- **Platform numbers that differ.** ATLAS can number an edge differently from OSM and SBB's stop-edge points (Horgen
  Oberdorf: ATLAS 2, OSM and BehiG 1, beside a siding). The stop is then put on the nearest path, 23 m off; give the
  outline both numbers (`ref=1;2`), as at Wädenswil's bay platform 9.
- **An underpass whose floor slopes.** Measure each open end on its own (Winterthur Seen: 4.25 m below the platforms at
  the east end, 3.15 m at the west end, the 22 steps from the station building in between at 3.85 m); give the joints
  fractional levels and turn an indoor `incline` that contradicts both ends.
- **Service ways and uncounted steps.** The builder leaves out `highway=service`; where OSM's footways end on one
  (Horgen Oberdorf's ways to the footbridge lift and to platform 1), walk it as a footway. Steps with no count get a
  default rise: where terrain reads both ends level, tag them with the one level and pin the ground at their foot.
- **Duplicate `step_count` on split stairs.** Where OSM splits a flight near its top and tags both pieces with the full
  step count (Urdorf: ways 86039477 and 934977443 both carry `step_count=30`), merge them into one way so the rise is
  not doubled.
- **Cut-and-cover tunnels measured at both open portals.** At Opfikon, terrain reads the uncovered south platform
  extension (428.9 m at the south portal) and the open tracks at the north portal (425.6–425.8 m, +0.55 m = 426.2 m),
  confirming the tunnel and street fall in parallel (~1.1 % grade) at a steady 6.4–6.8 m depth.
- **A bus stop's UIC on a railway halt.** At Niederhasli, OSM's `railway=halt` node (984028481) carried the bus stop's
  `uic_ref` (8590723 instead of 8503314), turning the bus stop into a train stop on platform 1; fix `uic_ref` in
  `osm_edits`.
- **Footways stopping short at forecourts and streets.** Paths ending a couple of metres short of a platform (Hedingen,
  Urdorf, Elgg's platform 1), `highway=service` station forecourts (Illnau, Eglisau, Niederhasli, Uerikon's bus loop,
  Urdorf Weihermatt's south Uitikonerstrasse) or `sidewalk=separate` village streets without a mapped crossing (Illnau)
  break step-free routes or force long detours; check sample route lengths and bridge the gap in `osm_edits`.
- **Stairs with inverted `incline` tags.** OSM can tag `incline=down` or `incline=up` opposite to the way's node order
  and the terrain (Urdorf Weihermatt: ways 83019634 and 45020877; Zollikon: way 70521999); check stair endpoints against
  terrain and flip `incline` in `osm_edits` where it contradicts the slope.
- **New bridges not yet in terrain or swissBUILDINGS3D.** A newly built footbridge and bus overpass (Winterthur Grüze's
  Leonie-Moser-Brücke, opening December 2026) is absent from swissALTI3D (which strips bridges) and swissBUILDINGS3D;
  without OSM step counts or a measured deck elevation, leave the station out rather than guess.
- **`access=no` overrides `foot=yes`.** The builder drops any way tagged `access=no` even when it also carries
  `foot=yes` (Marthalen's platform footways, ways 313881363 and 313881368); clear `access` in `osm_edits` where
  pedestrians walk it.
- **Explicit non-zero `level` hides outdoor streets from `tie_stops`.** Tagging an open street with a fractional `level`
  marks it non-outdoor (`open_air` excludes it), so unnumbered bus stops skip it and jump to an indoor path across the
  tracks (Hüntwangen-Wil: tagging Signalstrasse `-0.43` sent the east bus edge 45 m onto the island ramp). Keep open
  streets untagged with terrain `spots`, and reserve explicit fractional levels for the bus platforms and immediate
  paved walkways.
- **New underpasses post-dating swissALTI3D read flat ground.** A newly rebuilt underpass installed after the terrain
  flight (Pfungen, 2023–2024 BehiG rebuild) reads as flat pre-rebuild ground across both ramps and mouths; without OSM
  step counts or another measured depth, leave the station out rather than guess.
- **AV catches mis-anchored cross-tunnels and swapped step counts.** At Henggart, OSM anchored the cross-tunnel (way
  620327156) 4.6 m south at the mid-landing nodes between the 19-step and 8-step south flights (blocking step-free ramp
  entry) and swapped `step_count=8` and `19` on east ways 620327154 and 639096846; AV Kanton Zürich's
  `Tunnel_Unterfuehrung_Galerie` and `wichtige_Treppe` polygons pinpoint the true tunnel bottom and stair lengths.
- **Narrow concrete runnels alongside steps.** At Küsnacht Goldbach, way 639307499 is a 0.36 m-wide concrete
  bicycle/stroller channel at 18.8 % real grade alongside 50-step stairs way 639307497; drop it rather than tagging
  `wheelchair=no`, because `edge()` filters out falsy attribute values and would otherwise keep it step-free.
- **An open portal far from the tracks still leaves the track crossing unmeasured.** At Oberrieden, terrain reads
  421.7 m at the open east mouth 22.5 m east of platform 2's stairs — only 2.3 m below the rails while still descending
  at 5.7 % — so the covered floor depth under the tracks and west spiral ramp remains unmeasured; leave the station out.
- **Stations mid-rebuild under BehiG.** Where major BehiG construction is actively replacing accesses and provisional
  ramps are in place while OSM carries `fixme=resurvey` and uncounted covered stairs (Oberrieden Dorf, May 2026–2029),
  or double-track construction has closed existing accesses while an extended underpass and adjacent light-rail viaduct
  remain unmeasured in OSM, swissALTI3D and swissBUILDINGS3D (Kloten Balsberg), leave the station out until rebuilt and
  surveyed.
- **Avoid double-snapping `level` onto untagged streets.** `snap()` is not idempotent: pinning a ramp end at a snapped
  fractional level (such as `-0.16`) where it meets an untagged street lets `snap()` shift that street node a second
  time (to `-0.01`, distorting the ramp slope). Keep gently sloping streets untagged with their raw terrain `spots`, or
  give a flat street its exact measured fractional level (`-0.26` on Niederglatt's Südstrasse, `-0.33` on Otelfingen's
  Neue Riedstrasse) so it stays a `walk` rather than a built ramp.
- **Single-level tags on stairs and open ramps.** OSM sometimes tags `level=-1` on staircases and open ramps leading up
  to level 0 (Knonau: ways 132039562, 132039563, 414784000 and 414784001), which flattens them onto the underpass;
  change them to `level=-1;0` in `osm_edits`.
- **Isolated bus bays alongside platform 1.** Bus bays drawn as `highway=service` loops or bare `highway=platform` lines
  right beside platform 1 under a shared canopy (Niederglatt's forecourt lane way 639324680, Otelfingen's bus bay
  node 7074720029, Seuzach's bus bay platform way 315997018) need walkable links across the open bay so routes between
  bus and platform 1 do not detour around the parking loop.
- **AV `wichtige_Treppe` reveals unmapped hillside stairs and partial step counts.** At Winkel am Zürichsee, OSM tags
  east and west Islersteig (ways 38978999 and 115548955) as `highway=footway` at 20–26 % grade where AV maps
  `wichtige_Treppe`; at Steinmaur, OSM tags `step_count=9` (1.53 m) on way 438118540 where terrain drops 2.80 m and AV
  shows two separate stair flights (terrain taken).
- **Sidewalks on `highway=primary` roads at bus stops.** Where bus stops sit on opposite sides of a `highway=primary`
  road tagged `sidewalk=both` without separate sidewalk ways (Winkel am Zürichsee's Seestrasse, way 95160707), add short
  level-matched sidewalk links to each stop so transfers route through the pedestrian underpass rather than across the
  primary road.
- **AV `Mauer` retaining walls recover truncated OSM ramp lengths.** At Samstagern, OSM drew island ramp way 153854447
  truncated at 11.1 m (31.5 %, breaking step-free access onto island 2/3), while AV Kanton Zürich's two parallel
  concrete retaining walls (`Mauer`) trace the full 32.5 m concrete slot (34.1 m from the tunnel axis, 10.3 %
  step-free); extending the ramp along that centerline and linking both halves of island 2/3 restores step-free routing
  without guessing.
- **Split sloping streets cleanly between level-tagged stretches and bus-stop stretches.** At Winterthur Hegi, leaving
  St. Gallerstrasse sidewalks untagged while stairs and ramps pinned `-0.18`/`-0.20`/`-0.25` let `snap()` shift
  adjacent untagged nodes toward level 0 and introduce steep 14–26 % stubs; splitting the sloping western stretches
  with explicit fractional ranges (`-0.25;-0.18`, `-0.18;0`) while keeping the flat eastern bus-stop stretches untagged
  on level 0 eliminates every double-snap warning.
- **Comma-separated `layer` tags and bare lift nodes.** At Au ZH, island lift node 12157691817 carried `layer=-1,0`
  (comma instead of semicolon), `fee=yes` and no `level`, standing 4.6 m east of underpass junction 635034160 with no
  mapped level −1 path; fixing it to `level=-1;0` (clearing `layer`/`fee`) and adding the 4.6 m level −1 corridor into
  the lift shaft connects the lift cleanly.
- **Unnamed sidewalks at level −1 inherit `"the underpass"` in step text.** Where an outdoor street and its bus stop lie
  at the same height as an underpass (Sennhof-Kyburg's Tösstalstrasse at −4.4 m; Wiesendangen's Alte
  Frauenfelderstrasse at −4.3 m), unnamed `footway=sidewalk` ways fall back to `levelPlace`; give them their street's
  `name` in `osm_edits`.
- **Nodes shared between split ramps/stairs and inner platform holes.** When a ramp or stair way enters an island
  platform through an inner multipolygon hole and shares a node with the hole's outline (Wiesendangen: nodes 7077115807
  and 7077115809 on holes 661793441 and 661793442), the builder pulls that midpoint to level 0 and turns the tunnel leg
  into steps; omit the shared hole node when combining the way.
- **`ROAD_HIGHWAYS` in tunnels are skipped.** The builder drops `highway=residential` ways tagged `tunnel=yes` even when
  they carry `sidewalk=right` (Dachsen's Hindergartenstrasse underpass, way 86300409); change them to `highway=footway`
  in `osm_edits` so the cross-track link is kept rather than replaced by an inferred jump across the tracks.
- **Duplicated `step_count` across split underpass halves.** When an older single underpass way carrying a total
  `step_count=28` is later split into south stairs, tunnel and north stairs (Niederweningen Dorf: ways 23218924 and
  449131150), both staircases can keep the old total (4.76 m each vs 3.05 m / 2.75 m in terrain); check both open
  cuttings against terrain.
- **Survey platform polygons paired with OSM platform lines.** Where OSM draws platforms only as lines (Burghalden:
  ways 121900468 and 121900465), converting them to level-0 `footway`s lets `station3d_av.py --platforms` supply the
  surveyed `Bahnsteig` polygons while keeping every platform access connected along the platform.
- **Post-rebuild step counts override stale terrain and AV.** At Kemptthal, both swissALTI3D and AV Kanton Zürich
  predate SBB's 2023–2024 BehiG underpass rebuild (terrain still reads flat ground across the new ramp cuts and AV maps
  the demolished old tunnel 12 m north), while OSM's two rebuilt staircases carry `step_count=27` and `25` agreeing
  within 0.36 m on −4.7 m (465.2 m) — and platform relation 9082750 still carried stale pre-rebuild `wheelchair=no`,
  cleared in `osm_edits`.
- **Sloping road bridges measured from both open abutments.** At Aathal, Gstalderstrasse climbs steadily across the
  valley wall (512.0 m at NE abutment 1410625365 to 518.2 m at SW abutment 259788948 in swissALTI3D); linear
  interpolation at SE stairhead 658248390 gives 514.6 m (+8.2 m), corroborated within 0.2 m by the three-flight AV
  `wichtige_Treppe` footprint.
- **Separating sloping bus-stop streets into untagged islands.** Where two unnumbered ATLAS bus edges sit at different
  elevations along the same residential street (Winterthur Töss's Freiestrasse: south edge at +0.60, east edge at +1 =
  +3.4 m), giving the non-stop middle segment (way 218868054) its own explicit slope (`0.60;1`) keeps each bus-stop
  stretch untagged in its own `ground` component so `tie_stops` binds both edges at their true heights.
- **Untagged gentle forecourts avoid edge bumps on sloping plazas.** At Rämismühle-Zell, pinning short approach
  footways onto Bahnhofplatz to `level=0` while leaving the plaza untagged with terrain `spots` created 2 m 14–25 %
  bumps where they met; leaving gentle open-air approach paths untagged lets terrain slope them smoothly (3–4 %).
- **Flat grade-level halts and ticketed tourist cliff lifts.** A station whose platforms sit directly at street level
  with only flat pedestrian level crossings (Ossingen, Feuerthalen, Thalheim-Altikon, Zweidlen, Fischenthal, Sihlwald,
  Ringlikon), a single-level U-shaped terminal platform (Bauma, Uetliberg), a single side platform at street level with
  nothing to cross (Gibswil, Steg, Dinhard, Uitikon Waldegg), or a single cliffside platform whose only vertical links
  are tourist cliff lifts tagged `access=customers` alongside uncounted ticketed trail stairs (Schloss Laufen am
  Rheinfall), is left out rather than guessed.
- **Dedicated sidewalk portals beneath railway bridges carrying `highway=secondary` roads.** At Tann-Dürnten, OSM maps
  only the `highway=secondary` carriageway (way 34570434) underneath the two railway bridges, omitting the separate
  sidewalks that resume immediately north of the bridges; AV Kanton Zürich's `Tunnel_Unterfuehrung_Galerie` polygons
  (`x=4.0..6.4` east, `x=−4.4..−2.0` west) confirm dedicated 2.4 m sidewalk tunnels on both sides, which `osm_edits`
  adds at level −1 without routing pedestrians onto the secondary carriageway.
- **Flat stream bridges tagged `layer=1` and `oneway=yes` on foot/cycle paths.** A ground-level road bridge over a brook
  tagged `layer=1` (Schottikon's Stegackerstrasse, way 37386288, 485.6 m at both ends) is lifted to level +1 unless
  `layer` is cleared and `level=0` set; likewise `oneway=yes` on a segregated cycle/foot path along a primary road
  (ways 1011489476 and 1011489468) restricts pedestrians to one direction unless cleared.
- **Outdoor footpaths named on level −1 can rename the adjacent underpass floor.** Where a named outdoor footpath sits
  at the same level as a short underpass (Langwiesen: 23 m of `way 25336073` snapping onto level −1 next to the 9 m
  underpass), the builder merges them into one derived level −1 plaza named after the footpath, making tunnel steps read
  `"across the footpath"`. Clearing the derived area's name via `area_names` keeps `"through the underpass"` inside the
  tunnel and `"along the footpath"` outside.
- **Notching solid OSM platform polygons around AV-recovered ramp slots.** When extending a truncated OSM island ramp
  along AV Kanton Zürich's `Mauer` retaining walls (Langnau-Gattikon: way 110980719 extended from 14.5 m to 26.2 m at
  13.2 %) inside a solid OSM platform rectangle (way 110980715), `station3d_clear.py` cannot bend level-0 cross-platform
  edges around the ramp well if the rectangle covers the open pit; replacing the rectangle with AV's surveyed
  `Bahnsteig` U-outline notched around the `Mauer` walls eliminates every crossing cleanly.
- **Fractional street levels near a single-track platform pull unnumbered bus stops across the track.** At Sihlau,
  tagging Sihlstrasse's sidewalk `-0.19` (only 0.5–0.7 m below platform 1) hid it from `tie_stops`, which snapped
  rail-replacement bus stop `8511413` 9 m across the single track onto platform 1 (`level 0`); keeping Sihlstrasse on
  `level 0` and inserting a sidewalk node opposite the stop `(18.1, 5.0)` pins `8511413` on its own side (4 m from
  ATLAS) and preserves the true stairs-only cross-track transfer.
- **Keep gentle 1–2 % forecourt sidewalks on one level.** Tagging near-flat forecourt walkways with fractional level
  ranges and `incline=up` (Adliswil's Florastrasse sidewalk at 0.5–2.3 %) turns them into `"Take the ramp"` steps;
  grouping walkways within ±0.3 m onto one level (`-0.19`) keeps them as plain `walk` steps.

| File | Made by | From |
| --- | --- | --- |
| `stations3d/<key>.js` | `tools/build_station3d.py` | OpenStreetMap, ATLAS, SBB open data (see `stations3d/SCHEMA.md`) |
| `stations3d/<key>.solid.js` | `tools/station3d_solid.py <key>` | the model above + OpenStreetMap from the builder's cache (`tools/cache/<key>.osm.json`) |
| `tools/station3d_data/<key>/{boards,sectors,furniture}.json` | `tools/station3d_sbb_layers.py <key>` | data.sbb.ch (sector signs, clocks, ticket machines) |
| `tools/station3d_data/<key>/av_objects.geojson`, the `av` layer of `stations3d/<key>.solid.js` | `tools/station3d_av.py <key>` | the cantons' cadastral survey (Amtliche Vermessung, Einzelobjekte) via geodienste.ch: ZH, BE, BS, GE |
| the walking graph of `stations3d/<key>.js`, repaired | `tools/station3d_clear.py <key>` | the companion: wells, lift shafts, railings, walls |

```bash
python tools/station3d_sbb_layers.py zurich   # SBB layers (cached in tools/cache/)
python tools/station3d_av.py altstetten --platforms   # only where OSM lacks platforms: the survey's (needs the kerbs above)
python tools/build_station3d.py zurich         # the model (downloads OSM once, cached)
python tools/station3d_solid.py zurich         # the 3D companion
python tools/station3d_av.py zurich            # the cadastral survey's layer (also merged into an existing companion)
python tools/station3d_clear.py zurich         # the walking graph kept out of wells, lift shafts and walls (last)
```

**Walls and the way.** OpenStreetMap's paths and the builder's links across open floors are straight lines, and some
ran across the well of a stair or an escalator, through its railing or through a lift's glass shaft (a third of the
routes at Zürich HB, a tenth at Bern): the way went through them, and in first person so did you.
`tools/station3d_clear.py` repairs the model's graph with the companion's geometry: a node standing in a well or a
shaft is moved out onto the floor; a link through an obstacle is dropped where the graph already has a way round no
longer than 1.6 times it (+25 m) in each direction it goes and as usable (not closed, step-free where it is), else
bent round it inside a corridor along it (never to another platform); the step onto a stair, an escalator or into a
lift's own door is allowed. It writes nothing if any node of a stop or an entrance would reach less than before
(walking or step-free, with or without the edges that have closures) and lists what it left (a few short links at stair heads where the platform is
nearly all well). In first person the smoothed line and the eye keep off railings and the shafts of lifts you do not
ride as off walls, a smoothed corner that would cut through any of them keeps the way's own line, and the eye looks
less far ahead where the way turns round a wall. A link the builder made up (`inferred`) no longer opens a doorway in
a wall.

The companion file is separate on purpose: the model format stays as it is, and the router and the indoor position
read only the model.

On the development page, `&simulate=4` walks a made-up position along the way at four times walking pace (a fix a
second, 3 m of noise), as the indoor position would feed it, and `&follow=1` has the camera follow it.

## In the app

This is the app's only 3D view of a station. The page reaches it through `Station3D`, a small stand-in
(`src/station3d.ts`) that loads the view (`src/station-view.ts`, with `import()`) the first time a station is
opened: the view in an overlay over the map, with the walk step by step and the indoor position. The map's
platform cards and the journey's walks and changes open it. `station3d-solid.html` above is the same renderer on a
page of its own, for development. (An earlier viewer with floors pulled apart and a first-person walk,
`station3d.js`, was removed in November 2026.)

What an opening waits for, and how it is kept short:

- **The code.** At a tap the stand-in fetches the view, the renderer (`src/station3d-solid.ts`) and three.js (its
  file and the two addons from the import map, with `fetch()` into the browser's cache: a failed modulepreload would
  be remembered until a reload) all at once, not one after the other as each asks for the next. They start already
  when a finger goes down on a "3D view" button (`pointerdown`, about a tenth of a second before the click). A
  journey through a modelled station gets them, and the station's model, 2.5 s after it shows (`Station3D.preload`);
  zooming the map in to a station loads its model for the x-ray anyway.
- **The shaders.** The first frame needs a shader program for each kind of material. They are compiled before it,
  in parallel where the browser can (KHR_parallel_shader_compile), while the loading card stays up: compiled inside
  the first frame they held the page for most of the opening. The view waits for them 2 s at most, and not on a
  lost WebGL context; the first frame makes what is left.
- **A later opening.** A closed view's renderer, its WebGL context and its shader programs are kept for the next
  opening (one at most; a lost context is not reused). The closed view's geometry and textures are freed when it
  closes, and its drawing buffer shrunk to a pixel; its materials are kept, emptied, until the next view has made
  its own, first person's too (made while the view is idle), so the programs they share are not made again. Whether
  WebGL works is asked once, and the context made to ask is let go at once (iOS Safari keeps only a few contexts
  alive); when three.js cannot make a context later, the view says WebGL is missing and asks again next time.
- **A lost WebGL context.** When the browser gives a lost context back (`webglcontextrestored`), the view draws
  again at once; three makes its buffers, textures and programs again for that frame. Before, it stayed empty until
  the next drag.

`node tools/perf/station3d-bench.mjs <url of a built dist/>` measures it: from the tap on "3D view" in a platform's
card to the first frame of the model, for Bern, Zürich HB, Wankdorf and a generated layout (Gümligen), each in a
fresh browser, and once more for the same station (`again`). `--throttle` slows the network to 9 Mbit/s with 60 ms
and the processor 4×; `--press` taps as a finger does (the click 100 ms after the pointerdown); `--journey` taps
"3D view" in a planned trip; `--reopen` opens Bern, closes it, opens it again, then Zürich HB, in one page. It
needs a perf harness outside the repo: playwright-core (`PW`), Chrome for Testing (`CHROME`) and recordings of the
external requests (three.js, the base map) to replay (`REPLAY_DIR`).

## What the data does not have yet (Zürich HB)

- **Walls below ground**: OpenStreetMap has none (its 35 indoor walls are on level 0), and the shops of ShopVille and
  the passages are points, not outlines. So underground the view shows floors, kerbs and pins, not walls; edges of
  floors the builder made from paths (their outline is a guess) get no kerb at all. Nothing is invented.
- **Real heights of each floor** come from step counts and track heights in OpenStreetMap (see the level table in
  `tools/build_station3d.py`); room heights are schematic (2.6 m).
- **SZU (tracks 21/22)** is left out while it is closed for its rebuild (until 13 December 2026); OSM has no platform.

SBB's own indoor plans (the Journey Maps tiles behind the SBB app) are for SBB applications only. More detail has to
come from better OpenStreetMap mapping; SBB's official station plan can be linked. See
[sbb-journey-maps.md](../archive/docs/sbb-journey-maps.md).
