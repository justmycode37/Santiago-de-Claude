# Walks in Liechtenstein, abroad and across the border

The timetable reaches well past Switzerland: Liechtenstein's buses, Vorarlberg's, the French side of Geneva and
Basel, Baden, Lake Constance, Como and Varese, and stations as far as Paris, Milan and Stuttgart. A walk at one of
those stops needs ways to walk on. Switzerland's extract alone gave none: in December 2026 8 % of the timetable's
departures (11 104 boarding points) were at stops off the walk network, nearly all abroad or in Liechtenstein, and a
walk there came back from the engine with no path (`approximate`), for the app to ask OSRM.

## What the build reads

`kante build` reads every OpenStreetMap extract there is (`server/src/build.rs` `extracts`); all but
Switzerland's are optional:

| File | What |
|---|---|
| `raw/osm/switzerland-latest.osm.pbf` | Switzerland, whole |
| `raw/osm/liechtenstein-latest.osm.pbf` | Liechtenstein, whole (3 MB) |
| `raw/osm/border/*.osm.pbf` | the countries around, cut to the parts round the timetable's stops |

The walk network, its attributes, doors and buildings, and the vehicles' rails and roads (`shapes`) read them all.
The search reads Switzerland's and Liechtenstein's only: it finds places in the two countries the app searches.
Extracts overlap (Geofabrik's polygons reach past each border, and the cuts reach into Switzerland), so the readers
keep each node, way and relation once, by its OSM id (`kante_osm::read`, `kante_shapes::net`). A file that is not
there is "absent" to the build manifest; adding or refreshing one rebuilds what reads it.

## The cut

`kante clip` (`kante/engine/crates/osm/src/lib.rs`, `kante_osm::clip`) reads one Geofabrik region and writes the part a walk can
use: round each stop of the timetable a disc, and in it:

- every way a walk, a platform, a door or a vehicle's line uses (highways, railways, platforms, indoor ways,
  buildings, areas with hours, route relations), whole, with every node it uses;
- the relations with a member in reach, and the multipolygons of the kinds the engine reads complete;
- the tagged nodes in the disc (entrances, barriers, lifts, stops).

Discs are **3 km** round a stop inside the app's map (`CH_BOUNDS`, where a pin or a position can start or end a
walk; the default longest walk, 20 minutes, and the twice as long one for a far better journey stay inside it) and
**600 m** beyond it, where a walk is only ever a change between two stops of a station (footpaths are at most 12
minutes). Swiss stops count too: their discs reach over the border and keep the land a walk crosses it on.

In a box round Bregenz and Dornbirn the walk graph built from the cut of Austria is byte for byte the one built from
the whole of Austria.

The regions (`BORDER_REGIONS` in `scripts/fetch-data.sh`) are the finest Geofabrik regions holding the stops abroad
at which a journey can walk (in the app's map, or with a change to another stop), as measured in December 2026:
Austria; Freiburg, Tübingen, Karlsruhe and Stuttgart (Regierungsbezirke), Bavarian Swabia, Saarland; Rhône-Alpes,
Alsace, Franche-Comté, Lorraine, Champagne-Ardenne, Bourgogne, Auvergne, Île-de-France, Centre; Italy's Nord-Ovest
and Nord-Est; Luxembourg. A timetable that starts serving a new region abroad needs it added there.

## Fetching

`scripts/fetch-data.sh` fetches Liechtenstein with Switzerland, and each region about once a month (a cut younger
than 30 days is kept): download (4.7 GB for all, one at a time), cut by the `kante` binary (`$KANTE_BIN`, else on the
`PATH`, else `engine/target/release/kante`), keep only the cut (375 MB for all, the largest Rhône-Alpes at 88 MB).
`--border` does only that. A region that cannot be fetched or cut keeps the cut there is. On the host, `deploy.sh`
runs it before each build with the release's own binary (so a new host or a release from before these inputs
fetches them), and `deploy.sh --refresh-data` with the running one. There, with `KANTE_REQUIRE_BORDER=1`, a cut that cannot be
made at all (no binary, no timetable) is an error that stops the build, not the warning it is on a development
machine; and `deploy.sh` does not switch to a release that would not list `walks-abroad` while the running engine
does ([deploy/README.md](../../deploy/README.md#features)).

## Measured (December 2026, 2 502 550 departures a day)

| | Switzerland only | With Liechtenstein and the cuts |
|---|---|---|
| boarding points on the walk network | 58 398 of 69 502 | 69 291 of 69 502 |
| departures a day at stops off it | 202 478 (8.09 %) | 1 389 (0.06 %) |
| … at stops abroad a journey can walk at | 174 945 | 8 (Vaux-et-Chantegrue: no way within the linker's 200 m) |
| walk graph | 2.99 M nodes, 3.99 M edges, 402 MB | 5.21 M nodes, 7.11 M edges, 684 MB |
| `kante build`: time, peak memory | 406 s, 3.0 GB | 402 s, 4.9 GB |
| `kante serve` after 850 plans: working set, private | 3.5 GB, 4.2 GB | 4.2 GB, 5.4 GB |

The other stops off the network: four Swiss mountain stations (Gandegg, Hockenhorngrat, Belalp Schönbiel, Corvatsch;
135 departures a day) that OpenStreetMap maps no way to, and 206 stops abroad beyond the regions where no walk is
ever asked (no pin, no change to another stop: Avignon, Marseille, the Palatinate, …).

Walks with no path (`approximate`) in a fixed sample of plans (seed 20261209, 20 min longest walk):

| Sample | Switzerland only | With them |
|---|---|---|
| 400 plans between addresses in Switzerland (10 396 walks) | 1 (a change at Évian) | 0 |
| 300 plans from or to a pin near a stop abroad (8 138 and 8 119 walks) | 2 305 (28 %) | 12: two pins farther than the snap's 250 m from any way (now 0, see below) |
| 150 plans to stations abroad (4 144 and 4 145 walks) | 350 (8.4 %) | 0 |

100 of the new walks with an end outside Switzerland (29 across the border) against OSRM's foot profile: median
length engine/OSRM 1.013 (10th–90th percentile 0.955–1.145), median time 0.993; 77 within 10 % of OSRM's length
(27 of the 29 across the border). In four OSRM's walk is 3.2 to 4.4 times the engine's (1.9 km against 7.2 km
from a pin near Saint-Louis), in one the engine's is 2.6 times OSRM's (219 m against 85 m, a change at Feldkirch).

The 12 walks left without a path were at two pins 261 m and 675 m from any way (a field near Dornbirn, Lake Constance
off Lochau), past the snap's 250 m. An end like that now walks to the nearest way within 1 km by a guessed line, and
one on a piece of the network no stop is on also to the rest (`kante/docs/WALK-ENDS.md`, "Off an island"): in the
same samples no walk is left without a path, and the app no longer asks OSRM for one once GetMeta lists `walks-abroad`, which the engine does when its walking
network was built with the maps in `raw/osm/border` (`docs/walking-routes.md`).
