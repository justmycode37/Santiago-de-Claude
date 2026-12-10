#!/usr/bin/env python3
"""Build stations3d/<key>.js: a 3D model of a multi-level station with its walking graph (format: stations3d/SCHEMA.md).

Sources:
  - OpenStreetMap, from the Geofabrik extract of Switzerland (tools/osm_pbf.py, with the regions around the border
    where a box reaches beyond it): everything in the station's bounding box (indoor mapping with level=*, paths,
    stairs, lifts, platforms, tracks, buildings), as Overpass answered it before (`out body geom`: the same elements,
    measured in December 2026). Cached in tools/cache/<key>.osm.json.
  - platforms.js (ATLAS, built by tools/build_platforms.py): the platforms / stop edges of the complex's stops.

Usage:
  python tools/build_station3d.py            # build every station in STATIONS
  python tools/build_station3d.py bern       # build one
  python tools/build_station3d.py --refresh  # read OpenStreetMap from the extract again instead of using the cache
  python tools/build_station3d.py --pbf FILE # this extract of Switzerland (default: as tools/osm_pbf.py finds it)
  python tools/build_station3d.py bern --osm FILE.json   # use an Overpass-format JSON file ("out body geom") instead
  python tools/build_station3d.py --data DIR  # open-data layers from DIR/<key>/ instead of tools/station3d_data/

Requires Python 3.9+ with shapely 2 (which brings numpy) and pyosmium: pip install shapely osmium
  Shapely does the polygon work (cleaning, unions, "can I walk straight from here to there inside this square").

To add a station, add an entry to STATIONS (bounding box, stop ids, level table). Heights and names of the levels are
plain numbers / texts in that table.

What the tool does, in order (Builder.run; each step is one method):
  1. read OSM, drop everything that is not open today (construction, proposed, razed, disused, private, opening later)
  2. collect walkable polygons (platforms, squares, indoor floors), rooms, paths, stairs, lifts
  3. find the OSM platform of every ATLAS stop edge
  4. give every path node a level: from level=*, from the ends of stairs and ramps, and for paths without a level by
     interpolating heights between the places where they meet levelled ones (see solve_levels). Where OSM has no
     level=* at all: a train platform is on the level of its track, the steps counted on the stairs give the rises,
     and a path on a bridge or in a tunnel that came out at the height of the tracks it crosses is put on the level
     that clears them (repair_crossings)
  5. build the walking graph: paths, lifts, a spine along each platform, straight links across open areas
  6. tie the stop edges, entrances and points of interest to it
  7. keep the part of the graph that connects all stops, simplify it, add tracks and building massing
  8. one stop per platform number with all its nodes, closures, floors where OSM only has paths, and the open-data
     layers (enrich)
  9. check the result and print a report (--verbose for every finding)

Open-data layers of a station (measured heights, sectors, station furniture, real roofs) are read from
tools/station3d_data/<key>/ when they are there (--data DIR for another folder; see the README.md in it). Without them
the model is built from OpenStreetMap and ATLAS alone.
"""
import argparse
import datetime
import heapq
import json
import math
import os
import re
import sys
import time
from collections import defaultdict

try:
    import numpy as np
    import shapely
    from shapely.geometry import LineString, MultiPoint, MultiPolygon, Point, Polygon, box
    from shapely.ops import nearest_points, substring, unary_union
    from shapely.prepared import prep
    from shapely.strtree import STRtree
except ImportError:  # pragma: no cover
    raise SystemExit('build_station3d.py needs shapely 2 (pip install shapely)')

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT_DIR = os.path.join(ROOT, 'stations3d')
CACHE_DIR = os.path.join(ROOT, 'tools', 'cache')
DATA_DIR = os.path.join(ROOT, 'tools', 'station3d_data')   # open-data layers per station, see its README.md
PLATFORMS_JS = os.path.join(ROOT, 'platforms.js')

# ---------------------------------------------------------------------------------------------------------------------
# Stations. Everything that is a judgement about one place lives here.
#   bbox      south, west, north, east of the OpenStreetMap download
#   extent    the part that goes into the model, in local metres around origin: minX, minY, maxX, maxY;
#             extent_cut lists boxes to leave out of it
#   uics      stop ids of the complex (platforms.js / transport.opendata.ch)
#   levels    OSM level -> (height in metres relative to level 0, English name). Levels that turn out to carry no
#             public walkable space are left out of the model; levels missing here get "Level N" and a height
#             extrapolated with level_height.
#   entrances named ways in: [name, x, y, level] in local metres; tied to the nearest graph node on that level within
#             25 m. The first is the main entrance (validation starts its step-free search there). Doors that carry
#             a name in OSM are added when no entry here is within 20 m of them.
#   pois      extra points of interest OSM does not have: [kind, name, x, y, level]
#   closed    platforms that are shut today: {uic, refs, note, until}. Their stops and areas stay in the model and
#             get closed: true and the note, so the app can say so. Ignored from the "until" date on.
#   area_names  names for walkable areas OSM leaves unnamed: [x, y, level, name] (a point inside the area)
#   ground    places where the level of the street is known: [x, y, level]. The nearest ground path within 40 m is
#             put on that level; the heights of paths without level=* are interpolated between such fixed points.
#   spot_heights  measured heights of the street from the station's heights.json: [id, 'ground' | 'bridge'];
#   spots     the same given here: [x, y, metres relative to level 0, 'ground' | 'bridge']. The nearest path of that
#             kind without level=* (within 40 m, on a bridge 20 m) is put on that height.
#   closed    see above; 'whole': True closes the platform area and every stair, escalator, ramp and lift on it too,
#             'from' / 'until' are dates, 'remark' is a note on the stop that does not close it
#   opens     {'date': ...}: paths OSM has as highway=construction with a start date in the future are in the model,
#             closed until this date (the official one, where OSM's differs)
#   exit_names  [x, y, name]: the stairs, escalators and lifts that end within 8 m of the point get this name
#   notices   texts for the app: [{'text', 'from'?, 'until'?}]
#   extend_platforms  island platforms (one of their numbers each) to extend along the SBB kerb lines of
#             platform_edges.geojson where the OSM outline stops short
#   layers    files in tools/station3d_data/<key>/ the model is meant to have (a message is printed when one is
#             missing; the model is then built without it)
#   credits   attribution for sources used in this table
#   decks     bridges nobody walks on that belong to the picture (a motorway viaduct over the stop): [x, y, top, name],
#             a point inside the man_made=bridge outline, the height of its top in metres, a name
#   structures  the same for a bridge or a tunnel OSM gives no level: [x, y, level]. The nearest path on a bridge or
#             in a tunnel (within 15 m) is put on that level, whole. Only needed where neither level=* nor the
#             steps counted on its stairs nor the tracks it crosses say how high it is.
#   squares   [x, y]: a point on a square that is open to walk across, where OSM has only its outline as
#             place=square (and the pavements along its edges as highway=pedestrian areas, with a bus or tram loop
#             between them). The outline becomes one square to walk on, together with the pedestrian areas in it.
#   links     walks OSM has no path for, each with the evidence for it: [x1, y1, x2, y2, level]. Each end is put on
#             the nearest path on that level (within 8 m); the link is flagged inferred in the model.
#   osm_edits  corrections to the OpenStreetMap download, each with its evidence next to it, applied before
#             anything is read from it (local metres):
#               ['move', node id, x, y]            a node to where the thing really is
#               ['node', name, x, y]               a new node, for the ways below
#               ['way', [node id | name | [x, y], ...], {tags}]   a new way (a ring ends on its first point)
#               ['drop', way id]                   a way that is wrong, or that the ways above replace
#               ['tags', 'node' | 'way', id, {tags}]  tags of a node or way set (a value None removes the tag)
#   skip_edges  [uic, x, y, why]: an ATLAS stop edge that is wrong (the edge of that stop id within 10 m of the
#             point is left out), with the evidence in `why`
#   stop_areas  [uic, ref or name, x, y, why]: the platform area at the point belongs to that stop too (its nodes
#             are added to the stop's), where ATLAS has one edge for two platforms, e.g. a metro's two side platforms
#   stop_names  [x, y, name, mode]: the stop without a platform number within 10 m of the point gets this name and
#             mode ('tram' | 'bus'), where ATLAS has one name and one mode for the tram and the bus edges of a stop.
#   modes_from_osm  True: the same for the edges with a letter, from OSM: an edge whose letter OSM has on a bus or
#             tram stop position or platform near it is a tram stop when one of them is tram=yes, else a bus stop.
#             (Always done for a stop id that OSM has as a railway station, where ATLAS calls it bus or tram.)
#   modes     {uic: 'tram' | 'bus' | 'train'}: the mode of a stop id where ATLAS's is wrong for its edges, with the
#             evidence (Zürich: the Forchbahn's stops in the city are tram stops, which ATLAS calls train stops for the
#             Forchbahn). Edges without a letter take it; with modes_from_osm the lettered ones still take OSM's.
#   level_shift  boxes in which OSM counts the floors differently from the rest of the station (a shopping centre
#             that calls its ground floor level 1): [minX, minY, maxX, maxY, shift]. The shift is added to every
#             level=* of the things that lie in the box entirely.
#   level_map  {OSM level: level}: level values renamed everywhere (after osm_edits, before level_shift), where
#             OSM numbers a station's floors in a way the model cannot take, e.g. a landing as level 0.5 that a lift
#             stops at (the model's floors and lift stops are whole levels).
# ---------------------------------------------------------------------------------------------------------------------
STATIONS = {
    'bern': {
        'name': 'Bern',
        'origin': (7.4391, 46.9488),
        'bbox': (46.9448, 7.4300, 46.9530, 7.4445),
        'extent': (-620, -350, 285, 390),
        'extent_cut': [(-520, -350, -290, -130),    # Kocherpark and Laupenstrasse west: not part of the complex
                       # west of -520 only the strip with platform 49/50, whose SBB kerb runs to -602 (sector N)
                       (-620, -350, -520, -80), (-620, -40, -520, 390)],
        'uics': ['8507000', '8507785', '8576646', '8588990', '8579896', '8581351', '8579748', '8571357'],
        # Heights relative to the surface of the SBB platforms, 540.74 m above sea level (measured: swissSURFACE3D
        # along the SBB platform edges; tools/station3d_data/bern/heights.json and its README).
        #   -2  today's RBS platforms: estimate, not measurable. Two readings say about one storey below the
        #       underpass ("one floor below the hall", "about 530 m above sea level"), which would be -9.5 or lower;
        #       but the one ramp OSM has between the hall and these platforms is 27 m long and would then be steeper
        #       than 16 %, which no public ramp is. -8.5 keeps it at 13 %. (517 m in ATLAS is the new station.)
        #   -1  underpasses and lower hall: -5 from the project cross-section; not measurable (the open stairwells
        #       only give upper bounds: -4.0 Neuengass-Unterführung, -2.9 Christoffel-Unterführung)
        #    1  Welle: estimate +6.3 to +6.8 (not measurable). OSM also has the gallery of the main hall (about
        #       +4.5) and the Bollwerk footbridge on level 1; one level has one height.
        #    2  deck over the platforms with the PostAuto station: measured +8.2 to +8.3
        #    3  parking deck: estimate. OSM counts 44 steps from level 2 (7.5 to 8.8 m), and its level-3 paths come
        #       out on the street at the Obergericht, measured +17.5. The streets of the Länggasse that OSM has no
        #       level for lie between 3 and 4 (measured +17.5 to +21).
        #    4  Grosse Schanze park: measured +19.75;  5  university terrace: measured +21.6
        # A level number holds unrelated places here (Welle, gallery and footbridges on 1; PostAuto deck and the
        # north arm of the Welle on 2), so the names of levels 1 to 3 claim nothing; the areas carry the names.
        # Level 0 is the platforms, the ground floor of the station and the streets around it: "Street level" is
        # what a step reads that arrives on it anywhere but on a platform or a named floor.
        'levels': {
            -2: (-8.5, 'RBS station'),
            -1: (-5.0, 'Lower level'),
            0: (0.0, 'Street level'),
            1: (6.5, 'Level 1'),
            2: (8.2, 'Level 2'),
            3: (17.0, 'Level 3'),
            4: (19.8, 'Grosse Schanze'),
            5: (21.6, 'University terrace'),
        },
        'level_height': 4.0,
        'entrances': [
            ['Bahnhofplatz (main hall)', 72, -26, 0],
            ['Neuengasse', 131, 41, 0],
            ['Baldachin (Christoffel-Unterführung)', 98, -104, 0],
            ['Bahnhofplatz lift', 97, -82, 0],
            ['Loeb-Egge', 107, -154, 0],
            ['Generationenhaus (edge F)', 50, -36, 0],
            ['Bollwerk (edges G and H)', 98, -5, 0],
            ['Hirschengraben', -98, -240, 0],
            ['Bollwerk 10 (gallery footbridge)', 101, 161, 1],
            ['Welle (Schanzenbrücke)', -168, -60, 1],
            ['PostAuto station', -15, 28, 2],
            ['Grosse Schanze (lifts)', -68, 85, 4],
        ],
        'pois': [
            # OSM has no meeting point; a defibrillator there is described as "beim Treffpunkt"
            ['meeting-point', 'Treffpunkt', 74, 17, -1],
        ],
        'closed': [
            # zukunftbahnhofbern.ch, 20.07.2026: platform 3/4 is being raised and reopens at the timetable change.
            # OSM shows that state: no ramp or stairs from 3/4 to the underpass, only the Welle.
            {'uic': '8507000', 'refs': ['3', '4'], 'until': '2026-12-13', 'whole': True,
             'note': 'Platform 3/4 is closed for works until 13 December 2026'},
            {'uic': '8507000', 'refs': ['1'], 'from': '2026-12-13', 'until': '2029-03-01',
             'note': 'Track 1 is closed for works until early 2029'},
            {'uic': '8507000', 'refs': ['2'],
             'remark': 'Track 2 is partly closed for works from 13 December 2026 until early 2029'},
        ],
        # the new stairs and ramp from platform 3/4 to the main underpass (OSM: start_date 21.12.2026)
        'opens': {'date': '2026-12-13',
                  'note': 'The new stairs and ramp between platform 3/4 and the main underpass open on '
                          '13 December 2026'},
        'notices': [
            {'text': 'Construction in the main underpass: follow the signs on site'},
            {'text': 'Platform 3/4 is closed for works until 13 December 2026', 'until': '2026-12-13'},
            {'text': 'Track 1 is closed for works until early 2029', 'from': '2026-12-13', 'until': '2029-03-01'},
        ],
        'area_names': [
            [57, 24, -1, 'Bahnhofshalle'],
            [110, 36, -1, 'Neuengass-Unterführung'],
            [-20, 30, -1, 'Main underpass'],
            [75, 60, -2, 'RBS station'],
            [-30, 20, 2, 'PostAuto station'],
            # floors the builder makes from paths (OSM has no area there)
            [72, -10, 0, 'Main hall'],
            [-290, -40, 1, 'Footbridge to platforms 49/50'],
            [94, 107, 1, 'Gallery footbridge'],
            [-69, 90, 3, 'Parking deck'],
        ],
        # SBB's description for blind travellers: from the Christoffel-Unterführung stairs lead up under the
        # Baldachin (edges A to E) on the left and to the exit Loeb-Egge (edges I to L) on the right. OSM has stairs
        # and escalators at both and calls them "Bubenbergplatz".
        'exit_names': [[96, -100, 'Baldachin'], [112, -145, 'Loeb-Egge'], [104, -152, 'Loeb-Egge']],
        'layers': ['heights.json', 'sectors.json', 'spans.json', 'boards.json', 'furniture.json', 'shell_mesh.json',
                   'shell.geojson', 'platform_edges.geojson'],
        # OSM draws these two islands 50 to 80 m shorter at the west end than the SBB kerb lines run
        'extend_platforms': ['12', '49'],
        # Survey fixed points and LiDAR medians of heights.json (ids as in that file) ...
        'spot_heights': [
            ['bahnhofplatz_1', 'ground'], ['bahnhofplatz_2', 'ground'],
            ['bubenbergplatz_1', 'ground'], ['bubenbergplatz_2', 'ground'], ['bubenbergplatz_3', 'ground'],
            ['bollwerk_south', 'ground'], ['bollwerk_mid', 'ground'], ['bollwerk_north', 'ground'],
            ['schanzenstrasse_north', 'ground'], ['grosse_schanze', 'ground'], ['grosse_schanze_uni', 'ground'],
            ['schanzenbruecke_0', 'bridge'], ['schanzenbruecke_1', 'bridge'], ['schanzenbruecke_2', 'bridge'],
            ['schanzenbruecke_3', 'bridge'],
        ],
        # ... and swisstopo terrain (height service of api3.geo.admin.ch, 21.11.2026) where that file has none:
        # Hirschengraben edges A, E, F and D, Neuengasse, Obergericht, Universität, Länggasse, Schanzenstrasse stop
        'spots': [
            [-120, -262, -1.1, 'ground'], [-144, -181, 0.6, 'ground'], [-226, -162, -0.4, 'ground'],
            [-73, -308, -1.7, 'ground'], [150, 40, -0.5, 'ground'],
            [-219, 138, 18.6, 'ground'], [-213, 122, 17.5, 'ground'], [-263, 213, 20.9, 'ground'],
            [-287, 266, 20.5, 'ground'], [-317, 275, 20.2, 'ground'], [-152, -95, 5.0, 'ground'],
        ],
    },
    'europaplatz': {
        'name': 'Bern Europaplatz',
        'origin': (7.4066, 46.9437),
        'bbox': (46.9420, 7.4040, 46.9456, 7.4095),
        'extent': (-170, -130, 180, 170),
        'uics': ['8504108', '8507082', '8580939'],
        # Three levels on top of each other. OSM has level=* on all platforms (BLS 1/2: -1, SBB 3/4: 1).
        # Heights: ATLAS has the BLS platform at 546.4 and the SBB platforms at 557.5 m above sea level, 11.1 m
        # apart; swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch, 21.11.2026) gives 546.5-547.1 in
        # the trench and 556.2-557.5 on the embankment. Level 0 is the street, and the street slopes: tram stop 555.5,
        # Europaplatz square 553.0, Freiburgstrasse bridge over the BLS line about 552.7 (the stairs from it count
        # 37 and 35 steps = 6.0-6.3 m down to 546.5), pedestrian underpass below the SBB line 551.5. The model draws
        # level 0 flat at 552.5, so that both platforms are as far from it as their stairs and ramps climb:
        # BLS -6.1 (546.4), SBB +5.0 (557.5). The tram stop is really 3 m above that, the SBB underpass 1 m below.
        'levels': {
            -1: (-6.1, 'Platforms 1/2'),
            0: (0.0, 'Street level'),
            1: (5.0, 'Platforms 3/4'),
        },
        'level_height': 5.0,
        'entrances': [
            ['Europaplatz', 5, 0, 0],
            ['Freiburgstrasse (east)', 112, -13, 0],
            ['Freiburgstrasse (west)', -70, -92, 0],
            ['Bahnstrasse', 157, 52, 0],
        ],
        # The A12 motorway viaduct above the tram stop and the SBB line. No measured height: it has to clear the
        # overhead line of the SBB tracks on level 1 (about 6 m) and is about 2 m thick: top at 13.5 m (estimate).
        'decks': [[-4, -100, 13.5, 'A12 viaduct']],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'wankdorf': {
        'name': 'Bern Wankdorf',
        'origin': (7.4655, 46.9672),
        'bbox': (46.9650, 7.4610, 46.9695, 7.4695),
        'extent': (-240, -120, 190, 150),
        'extent_cut': [(-240, 85, -140, 150)],      # WankdorfCity office blocks
        'uics': ['8516161', '8590129', '8595543'],
        # OSM has no level=* on the platforms and layer=1 / bridge=yes on the footbridge. Level 0 is the platforms
        # (ATLAS: 550.0 m above sea level; swisstopo terrain 549.9-550.9) together with the squares on both sides:
        # Rosalia-Wenger-Platz in the north is level with platform 7 (550.0-550.2), the tram stop in the south lies
        # 1.5 m higher (551.8-552.2; ten steps or a ramp down to platform 1).
        # Level 1 is the footbridge: OSM counts 45, 50 and 51 steps up from platforms 2/3, 5/6 and 7 (7.7-8.7 m at
        # 17 cm a step) and 37 steps from the tram stop (6.3 m): deck at 558.2-558.5 m, 8.3 m above the platforms.
        # The Stauffacherstrasse bridge at the east end of the platforms is level 1 too (47 steps = 8.0 m from
        # platform 1); its other stairs have no step count in OSM.
        'levels': {
            0: (0.0, 'Street level'),
            1: (8.3, 'Footbridge'),
        },
        'level_height': 4.0,
        'entrances': [
            ['Max-Dätwyler-Platz', -75, -50, 0],
            ['Rosalia-Wenger-Platz', -73, 72, 0],
            ['Stauffacherstrasse (bridge)', 130, -82, 1],
        ],
        'structures': [[135, -71, 1]],              # Stauffacherstrasse bridge, south half
        # swisstopo terrain: 549.9 at the foot of the small footbridge east of platform 2/3, 552.1-553.0 on its path
        # to Stauffacherstrasse: street level
        'ground': [[72, -37, 0], [152, -63, 0], [100, -45, 0]],
        'layers': ['sectors.json', 'spans.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'bruennen': {
        'name': 'Bern Brünnen Westside',
        'origin': (7.3752, 46.9440),
        'bbox': (46.9422, 7.3715, 46.9460, 7.3790),
        'extent': (-140, -60, 140, 85),
        'extent_cut': [(-140, 8, -70, 85)],         # the Westside centre itself
        'uics': ['8516154', '8582262'],
        # Two levels. The square with the tram loop and the bus stop (Gilberte-de-Courgenay-Platz) is level 0; the
        # railway runs along its south side on a terrace one storey higher, level 1, with a platform on each side
        # of the two tracks. Three stairs and a lift lead from the square up to platform 1. Platform 2 is reached
        # through a passage under the tracks, level with the square (OSM: tunnel=yes, layer=-1), with stairs and a
        # lift up at its far end, and by a footpath from Winterholzstrasse on the hillside behind it.
        # Heights: ATLAS has the tram and bus edges at 553.5 and 553.6 m above sea level and the two platform edges
        # at 558.0 and 558.7; swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch, 21.11.2026)
        # gives 553.3-553.4 on the square and 557.8-558.7 along platform 1; OSM counts 30, 32 and 33 steps from the
        # square to platform 1 and 31 from the passage to platform 2 (5.1-5.6 m at 17 cm a step). Level 1 is drawn
        # 5.0 m above the square (558.4 m), in the middle of these figures.
        # OSM has level=1 on platform 1 only (nothing on platform 2, the stairs, the lifts and the passage), and
        # the Westside centre next door counts its own floors from the basement: its ground floor, on the square,
        # is level=1 there (level:ref=0). level_shift puts the centre on the count of the station.
        'levels': {
            0: (0.0, 'Street level'),
            1: (5.0, 'Platform level'),
        },
        'level_height': 5.0,
        'level_shift': [(-400, 5, -45, 300, -1)],
        # The square is one open paved surface (swisstopo aerial image): OSM has its outline as place=square, the
        # pavements along its edge as two pedestrian areas and nothing across the tram loop and the bus bays.
        'squares': [[-10, 40]],
        'entrances': [
            ['Gilberte-de-Courgenay-Platz', 24, 18, 0],     # the square, at the mouth of the underpass
            ['Westside centre', -63, 45, 0],
            ['Riedbachstrasse', 38, 61, 0],
            ['Ramuzstrasse', 18, 76, 0],
            ['Winterholzstrasse', 94, 19, 1],
        ],
        'area_names': [[27, 10, 0, 'Underpass']],
        # The islands of the tram and the bus on the square are raised: the ATLAS accessibility data (PRM) has
        # their boarding edges at 27 cm (tram) and 16 cm (bus). Links across their long sides are for walkers only
        # (wheelchair: false, made by the builder for every square); a wheelchair goes round by the ends. OSM also
        # has the kerb between the pavements and the loop (way 654589097, barrier=kerb, no height, no lowered
        # points): it is not in the model. Both islands are wheelchair=yes in OSM and step-free in ATLAS, so there
        # are lowered kerbs; where they are is not in any source used here.
        # ATLAS has one name and the mode "bus" for the tram and the bus edges. The island under the roof next to
        # platform 1 is the tram's (OSM railway=platform with the tram stop position, 27 cm edge), the one north
        # of it the bus's (OSM highway=platform, bus stop position, 16 cm edge).
        'stop_names': [
            [13, 19, 'Bern Brünnen Westside, Bahnhof (tram)', 'tram'],
            [-2, 27, 'Bern Brünnen Westside, Bahnhof (bus)', 'bus'],
        ],
        # The footpath from the east end of platform 2 to Winterholzstrasse (way 67834886, no level in OSM) climbs
        # the slope behind the platform: swisstopo terrain (as above) gives 558.6 m where it leaves the platform,
        # 559.0 at its barrier 5 m on, 562.0 at its top and 561.7 on the street, 3.4 m in 37 m (9 %): its top is
        # 8.4 m above the square in this model, the street 8.1 m. The terrain model reads 0.6 m high at the
        # platform edge (ATLAS: 558.0), so the slope is good to about half a metre. The builder puts ground
        # within 0.15 of a level on that level and steepens the rest to make up for it (snap): the two heights
        # below are given 0.25 m lower so that the model comes out at 8.4 and 8.1 m, and the barrier, 0.4 m up,
        # stays on the level of the platform. The path then climbs 3.4 m in its last 31 m (11 %).
        # The path has a double cycle barrier (OSM: openable); whether a wheelchair passes it is not known.
        'spots': [[89.13, 19.17, 8.13, 'ground'], [93.53, 19.36, 7.9, 'ground']],
        'layers': ['furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'buempliz-nord': {
        'name': 'Bern Bümpliz Nord',
        'origin': (7.3900, 46.9459),
        'bbox': (46.9443, 7.3870, 46.9477, 7.3930),
        'extent': (-125, -70, 125, 60),
        'extent_cut': [(27, -70, 125, -45)],        # the paths around the Fellergut centre, south-east of the exit
        'uics': ['8504489', '8579523'],
        # Two levels. Level 0: the tracks with platform 2 at the station building and the island platform 4/5, the
        # forecourt and Mühledorfstrasse with the bus stop. Level -1: the pedestrian underpass, about 100 m long,
        # from the low ground on the Fellerstrasse side under the tracks, the station building and Mühledorfstrasse
        # to the Fellergut centre. It comes out level at both ends; stairs and a lift join it to the forecourt, stairs
        # to the island platform, and a side passage leads to the lift of the island platform.
        # OSM has no level=* here except on that lift ("0;-2"); the underpass is tunnel=yes with layer=-2, the side
        # passage layer=-1. Both are the one lower level of this model (-1): the builder puts the underpass there
        # because it passes under the tracks. The "-2" of the lift is in no table and no path arrives on it.
        # Heights: ATLAS has the platform edges at 555.3-555.4 m above sea level; swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 21.11.2026) gives 555.5-555.8 on the platforms and the forecourt,
        # 555.0-556.3 on Mühledorfstrasse, 551.7 at the north mouth of the underpass, 552.1-552.3 along the side
        # passage and 552.4-552.7 at its south end. OSM counts 25 steps from the underpass to the forecourt (4.3 m at
        # 17 cm a step) and 18 from the side passage to the island platform (3.1 m). The underpass is drawn 3.7 m
        # below the platforms (551.7 m): the measured mouth, and the middle of the two stairs. An estimate to
        # within about half a metre: the floor itself cannot be measured from the air.
        'levels': {
            -1: (-3.7, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 3.7,
        # Corrections to OpenStreetMap from the cadastral survey of the City of Bern (Amtliche Vermessung, open data
        # of Geoinformation Stadt Bern; the outlines used are in Santiago-de-Claude-research/bern-transit-3d/
        # bern-research/stations/data/focus/8504489-bern-buempliz-nord.geojson), checked against the swisstopo
        # aerial image on 21.11.2026.
        'osm_edits': [
            # The stairs between the main underpass and the island platform. The survey has two ("Wichtige
            # Treppe"), one each side of the underpass, 9.4 m long: the west one from its foot at (-5.8, 18.5) up
            # to (-15.1, 16.8), the east one from (3.8, 20.2) up to (13.0, 21.9). OSM has only the west one (way
            # 1355631683), drawn from the middle of the underpass to the foot of the real stairs, so its top
            # came out 8.6 m too far east, in the small building that stands over the underpass there.
            ['move', 14166031860, -5.84, 18.47],
            ['move', 12546099519, -15.06, 16.82],
            ['drop', 1355631683],
            ['way', [12546099518, 14166031860], {'highway': 'footway', 'tunnel': 'yes', 'layer': '-2'}],
            ['way', [14166031860, 12546099519], {'highway': 'steps', 'incline': 'up'}],
            ['node', 'east foot', 3.75, 20.21],
            ['way', [12546099518, 'east foot'], {'highway': 'footway', 'tunnel': 'yes', 'layer': '-2'}],
            ['way', ['east foot', [13.0, 21.86]], {'highway': 'steps', 'incline': 'up'}],
            # The stairs between the side passage and the island platform (OSM way 1372264312, 18 steps): in the
            # survey from the foot at (-29.6, 14.8), on the west wall of the passage, up to (-37.2, 12.5); OSM
            # has them 7 m further east, across the passage. The path on the platform from their top to the lift
            # (way 1372264311) goes with them, past the north side of the stairwell.
            ['node', 'side foot', -29.64, 14.84],
            ['move', 12706575454, -37.19, 12.5],
            ['move', 12706575455, -30.5, 16.2],
            ['drop', 1372264312],
            ['way', [12706575453, 'side foot'], {'highway': 'footway', 'tunnel': 'yes', 'layer': '-1'}],
            ['way', ['side foot', 12706575454], {'highway': 'steps', 'incline': 'up', 'step_count': '18'}],
            # The station building. OSM has one outline for the building, the open forecourt under its roof and
            # the pavilion with the lift (way 96140022, 4 storeys): in the model the forecourt, its stairs and the
            # lift then stand inside a block. The survey has the building itself (x -57 to -13) and the pavilion
            # (x -5 to 12) as two buildings with the forecourt between them. Storeys of the building as in OSM;
            # the pavilion has one (aerial image). The roof over the forecourt is in neither source and is left out.
            ['drop', 96140022],
            ['way', [[-21.25, -5.84], [-22.43, -6.15], [-21.99, -8.58], [-37.49, -11.37], [-57.13, -15.04],
                     [-55.71, -22.89], [-36.04, -19.32], [-35.41, -22.74], [-12.75, -18.65], [-14.82, -7.3],
                     [-15.55, -4.75], [-21.25, -5.84]],
             {'building': 'train_station', 'building:levels': '4', 'roof:levels': '1'}],
            ['way', [[-5.01, -5.54], [-3.71, -5.66], [-2.56, -11.95], [-3.72, -12.5], [11.58, -9.75], [10.31, -2.76],
                     [-5.01, -5.54]], {'building': 'yes', 'building:levels': '1'}],
            # The roof over the island platform (survey: "Unterstand", 65 m long). Its height is not in any
            # source: 4 m is an estimate.
            ['way', [[-13.41, 20.14], [-23.24, 18.37], [-45.49, 14.37], [-44.52, 8.79], [19.36, 20.12],
                     [18.39, 25.71], [-13.41, 20.14]], {'building': 'roof', 'height': '4'}],
        ],
        # ATLAS has one name for the two bus edges. They are on opposite sides of Mühledorfstrasse.
        'stop_names': [
            [-26, -39, 'Bern Bümpliz Nord, Bahnhof (station side)', 'bus'],
            [52, -36, 'Bern Bümpliz Nord, Bahnhof (across the road)', 'bus'],
        ],
        'entrances': [
            ['Mühledorfstrasse', -9, -28, 0],
            ['Fellerstrasse (underpass)', -4, 27, -1],      # its north exit
            ['Fellergut (underpass)', 24, -67, -1],         # its south exit
        ],
        # Mühledorfstrasse in front of the station: OSM has the two pavements and no crossing between them for
        # 100 m either way. The swisstopo aerial image shows a raised crossing table there (chequered ramps at
        # x = 0 and x = 12): people cross on it to the bus stop on the far side.
        'links': [[6, -33, 6, -44, 0]],
        # The side passage to the lift of the island platform, and the two short pieces between the underpass, the
        # stairs and the lift at the station building: floors of the underpass, flat. (The steps counted on their
        # stairs put them 0.6 m above and below the level, which would make ramps of them.)
        # The same for the three pieces of floor between the underpass and the feet of the stairs to the island
        # platform (osm_edits above; the two main stairs have no steps counted), and for the underpass itself,
        # which the steps counted on the stairs at its two ends would otherwise tilt by 0.4 m.
        'structures': [[-23.4, 20, -1], [-12, 26, -1], [11.7, -10.9, -1], [9.4, -10.4, -1],
                       [-2.8, 18.8, -1], [2.0, 19.7, -1], [-26.2, 15.9, -1], [12.5, -30, -1]],
        'layers': ['furniture.json'],
        'credits': ['© swisstopo', 'Geodaten Stadt Bern'],   # terrain heights, aerial image; cadastral survey
    },
    'zurich': {
        'name': 'Zürich HB',
        'origin': (8.5375, 47.3780),
        'bbox': (47.3748, 8.5322, 47.3808, 8.5430),
        # The station building with the main hall in the east, the platforms 3-18 to the west, Löwenstrasse (31-34)
        # under the tracks, Museumstrasse (41-44) under the north side, the SZU station and ShopVille under
        # Bahnhofplatz, and the tram and bus stops around it. Central (across the Limmat), the long-distance bus
        # station at Sihlquai and Löwenplatz are left out.
        'extent': (-340, -280, 380, 240),
        # The SZU station (8503088, tracks 21/22 on level -2) is left out for now: it is being rebuilt and closed
        # until the timetable change of 13 December 2026 (szu.ch), and OSM has it as disused with its platform gone.
        # Add it back once OSM has the new platform.
        'uics': ['8503000', '8587348', '8587349', '8591067', '8591368', '8591367'],
        'notices': [
            {'text': 'The SZU station (tracks 21/22, Uetliberg and Sihltal lines) is closed for its rebuild until '
                     '13 December 2026', 'until': '2026-12-13'},
        ],
        # OSM numbers the floors of the whole complex in one scheme: 0 = the platforms 3-18 and the main hall, -1 =
        # ShopVille, -2 = the passages (Löwenstrasse, Gessnerallee, Sihlquai, Bahnhofstrasse) and the SZU station,
        # -3 = Museumstrasse, -4 = Löwenstrasse. Heights relative to the surface of platforms 3-18 (track 408 m above
        # sea level by OSM ele):
        #   -1  -5.8   31 stairs from level 0, median 34 steps (17 cm a step)
        #   -2  -8.3   48 steps from level 0 (8 stairs), 14-16 steps from -1: -8.2 / -8.4
        #   -3  -14.5  39-40 steps from -2: -15.0; tracks of 41-44 at 394 m (OSM ele): -14
        #   -4  -16.3  50 steps from -2 (-16.8), 62 from -1 (-16.3); tracks of 31-34 at 392 m (OSM ele): -16
        # One level has one height: the SZU tracks (OSM ele 396, -12) are on -2 like the passages above them.
        # Levels 1 and up are the upper floors of the station building and its neighbours (offices, a canteen,
        # stairwells): no measured heights, extrapolated with level_height; the builder leaves out those that
        # carry no public walkable space.
        'levels': {
            -4: (-16.3, 'Löwenstrasse'),
            -3: (-14.5, 'Museumstrasse'),
            -2: (-8.3, 'Passages'),
            -1: (-5.8, 'ShopVille'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'entrances': [
            ['Bahnhofplatz', 194, -75, 0],
        ],
        # SBB open data (tools/station3d_sbb_layers.py zurich): sector signs of tracks 3-18 (the signs carry their
        # own sector's letter on both faces), sector centres from them, clocks and ticket machines. data.sbb.ch has
        # no sector signs for Löwenstrasse and Museumstrasse.
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        # SBB lists clocks and ticket machines by section ("bps_name"): these sections are underground
        'sbb_sections': {'Zurich HB Lowenstrasse': -4, 'Zurich HB Museumstrasse': -3},
    },
    'basel': {
        'name': 'Basel SBB',
        'origin': (7.5895, 47.5475),
        'bbox': (47.5440, 7.5830, 47.5500, 7.5940),
        # The station building on Centralbahnplatz with the tram and bus stops in front of it, the platforms 1-20
        # (OSM draws them up to 650 m long; the extent keeps 390 m east and 420 m west of the hall), the French
        # platforms 30-35 in the west wing, the Passerelle over the tracks to Gundeldingen (Güterstrasse, tram stop
        # Bahnhofeingang Gundeldingen), the Postpasserelle in the east, the provisional footbridge in the west
        # (open since December 2025), and the Elisabethen-Passage under Centralbahnplatz.
        'extent': (-420, -260, 390, 200),
        # Left out: the tram stops Markthalle (north-west) and IWB with the Margarethenbrücke (south-west), which are
        # stops of their own; the houses of Gundeldingen west of the tram stop (a café door there is a named
        # entrance in OSM, not one of the station).
        'extent_cut': [(-420, 95, -140, 200), (-420, -260, -250, -45), (-420, -260, -175, -190)],
        # Basel SBB (tracks 1-20 and the SNCF tracks 30-35, all one stop in ATLAS), Basel, Bahnhof SBB (tram and
        # bus on Centralbahnplatz), Basel, Bahnhofeingang Gundeldingen (tram on Güterstrasse)
        'uics': ['8500010', '8578143', '8500146'],
        # ATLAS files every edge of "Basel, Bahnhof SBB" (8578143) as tram, but bays A, B, C and K on Centralbahnplatz
        # serve buses only (OSM: bus=yes on their stop positions and platforms, no tram=yes): modes from OSM
        'modes_from_osm': True,
        # Level 0 is the surface of the platforms, about 277 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 21.11.2026) reads 276.0-278.4 along the platforms (median 276.9 of
        # 28 points; under the roofs it is the track bed, interpolated), ATLAS has the platform edges at 275.4-278.4.
        # The streets are drawn on level 0 too, where OSM puts them: Centralbahnplatz and the hall are really 1.0 to
        # 1.7 m higher (terrain 278.0-278.7, ATLAS tram and bus edges 278.2-278.7), Güterstrasse and Meret
        # Oppenheim-Platz on the Gundeldingen side 2.5 to 3 m higher (terrain 279.3-280.1, ATLAS tram edges 279.5).
        #   -1  -3.5   the hall basement and the Elisabethen-Passage under Centralbahnplatz: 23 steps down from the
        #              hall (3.9 m at 17 cm a step), 20 up to the Elisabethenanlage (3.4 m), 21 up to Baloise Park
        #              (3.6 m); from the terrain at the top of those stairs the floor is at 272.9-274.1 m, -2.9 to
        #              -4.1. The model takes what the stairs climb from the streets as drawn.
        #    1  +6.6   the Passerelle (RailCity), the Postpasserelle and the provisional footbridge: OSM counts 38-45
        #              steps from the platforms up to the Passerelle (median 42: 6.5 m at 15.5 cm, 7.1 m at 17 cm), 42
        #              to the Postpasserelle; from Güterstrasse (+2.5 to +3) 19 steps up to the Passerelle (+5.5 to
        #              +6.2). The provisional footbridge stands higher: 48 steps from the platforms (7.4-8.2 m) and
        #              27 from Güterstrasse (+6.8 to +7.2). One level has one height: +6.6 is the middle of these.
        # OSM also has levels 0.25 and 0.5 in the hall (the ramps from the Passerelle down into it), drawn at
        # heights in between, and level 2 on the Postpasserelle (see osm_edits) and on upper floors of shops.
        # Because Güterstrasse is drawn on level 0 (OSM tags the ground floor of Bahnhof Süd level=0), the ramp from
        # it up to the Passerelle (way 376386225, 26 m) comes out at 26 % instead of the 12-15 % its 3.2-4 m really
        # climb: it is marked not for wheelchairs; the lift beside it is the step-free way, as in reality.
        'levels': {
            -1: (-3.5, 'Lower level'),
            0: (0.0, 'Street level'),
            1: (6.6, 'Passerelle'),
        },
        'level_height': 4.0,
        'entrances': [
            ['Centralbahnplatz (main hall)', 5, 34, 0],      # OSM: railway=train_station_entrance, entrance=main
            ['Gundeldingen (Güterstrasse)', -126, -210, 0],  # the foot of the Passerelle at Bahnhof Süd
            ['Meret Oppenheim-Platz (Postpasserelle)', 133, -192, 0],
            ['Centralbahnstrasse (west wing, tracks 30-35)', -128, 44, 0],
            ['Güterstrasse (provisional footbridge)', -238, -90, 0],
        ],
        'osm_edits': [
            # The Postpasserelle (way 23585585) is tagged level=2, but each of its seven stairs down to the
            # platforms is tagged level=0;1 with 42 steps, like the stairs of the Passerelle, and the path at its
            # south end is level=1. SBB's station plan (Innenplan, 02/2026) shows it as an access to tracks 1-12.
            # Same way, same nodes, level=1.
            ['drop', 23585585],
            ['way', [255404727, 1385073077, 1383459828, 1385073064, 1385073071, 1385073054, 1385073057, 1651902725,
                     1180586380],
             {'bridge': 'yes', 'description': 'Postpasserelle', 'highway': 'footway', 'indoor': 'yes', 'layer': '2',
              'level': '1', 'name': 'Postpasserelle'}],
            # The 8 m from the Passerelle to the door of the lift at the Flying Tiger shop (way 1273058936) is tagged
            # level=0;1, which makes it a ramp of 7 m in 8 m; the lift (way 1306147450, level 0;1) does the climbing,
            # and the door node 12097008874 is level=1. Same nodes, level=1.
            ['drop', 1273058936],
            ['way', [11821830258, 13718663696, 12097008874],
             {'highway': 'footway', 'indoor': 'yes', 'layer': '1', 'level': '1', 'wheelchair': 'yes'}],
            # The stairs between Güterstrasse and the Passerelle at Bahnhof Süd are drawn twice, 4 m apart and both
            # 26 m long: way 1227358519 with level=1;0, way 1518317194 with step_count=19 and no level, whose top ends
            # on the level-0 corridor at the lift. The second is dropped; its 19 steps are in the level table above.
            ['drop', 1518317194],
            # The ramp of the Centralbahn-Passage up to Centralbahnstrasse is two ways, 25 m and 5 m, each tagged
            # level=-1;0 (ways 557976342 and 1063805094), so the short one came out as a 70 % slope. One way, one
            # climb.
            ['drop', 557976342],
            ['drop', 1063805094],
            ['way', [5380623519, 8828194235, 8828194234],
             {'highway': 'footway', 'level': '-1;0', 'lit': 'yes', 'ramp': 'yes', 'surface': 'asphalt'}],
            # Platform 1/2 begins where tracks 1 and 2 end (buffer stops at x 100-106), at the head platform along
            # the east wing (relation 17880866, level 0, from the hall to x 102). OSM draws the two outlines touching
            # over 8 m with no path between them, so platform 1/2 was reached only by the Postpasserelle stairs. SBB's
            # plan (02/2026) shows tracks 1-4 reached at street level from the hall. A walk across the border:
            ['way', [[90, -47], [99, -55]], {'highway': 'footway', 'level': '0', 'covered': 'yes'}],
        ],
        # SBB open data (tools/station3d_sbb_layers.py basel): sector signs, sector centres, clocks, ticket machines.
        # SBB has one section ("Basel SBB") for all of them: no sbb_sections.
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        # Closures (checked 21.11.2026): none found. OSM has nothing under construction on the ways of the station.
        # The provisional footbridge at the west end opened at the timetable change of December 2025 (OSM start_date
        # 2025-12-06; SRF), and stays until the permanent access from the Margarethenbrücke of the 2030s (canton of
        # Basel-Stadt, project Basel SBB West); SBB's plan of 02/2026 shows it. The old underpass under tracks 5-12 is open only as an exit at rush hour (SRF,
        # 12.08.2020) and is access=private in OSM: not in the model. No closure of a platform, a stair or a lift at
        # Basel SBB appears in SBB's, the canton's or SRF's news for 2026.
        # ATLAS has three edges of Bahnhofeingang Gundeldingen without a letter: two beside edges L and M on
        # Güterstrasse, and one in the middle of the platforms, on platform 19/20 (277.6 m; no tram stop, track or
        # OSM stop position there, 100 m from the tram line): that one is left out, else a route "to the tram at
        # Gundeldingen" ends on a train platform.
        'skip_edges': [['8500146', -98, -127, 'an ATLAS edge of the Güterstrasse tram stop on platform 19/20']],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'luzern': {
        'name': 'Luzern',
        'origin': (8.3105, 47.0500),
        'bbox': (47.0460, 8.3050, 47.0530, 8.3145),
        # The terminus: the hall behind the Torbogen, the platforms 2-15 to the south (SBB 2-11, Zentralbahn 12-15,
        # all at street level; OSM draws them up to 440 m long), the shopping level under the hall and Bahnhofplatz,
        # the underpass across the platforms in the south (Zentralstrasse to Frohburgstrasse), the buses on
        # Bahnhofplatz and Frohburgstrasse (edges X, N) and the boat landings 1-6 on Bahnhofquai.
        # The Zentralbahn does not stop underground here: its trains use tracks 12-15 at street level (OSM, ATLAS;
        # the underground through station is a project, OSM: proposed).
        'extent': (-140, -440, 190, 180),
        # Left out: the university building, its car park (levels 1-3) and the Frohburgsteg over the tracks east of
        # the platforms (not ways to the trains), except the east mouth of the underpass.
        'extent_cut': [(100, -440, 190, -20), (63, -115, 100, -20), (63, -440, 100, -180), (82, -180, 100, -155)],
        'osm_edits': [
            # Also left out: the walkway from the south end of platform 14/15 up two flights of stairs to the car
            # park bridge, which goes on north to Frohburgstrasse (ways 1460976218, 1460976217, 115823563, layer 1,
            # no step counts). OSM gives the bridge level=1 and no height, and joins its north end (way 592182340)
            # straight onto the street pavement without any climb, so neither end can be placed; the builder
            # disconnects that end as a slip, which left the stairs as a dead end. These three ways sit inside the
            # extent next to platform 14/15, so they are dropped here rather than cut out with a box.
            ['drop', 1460976218],
            ['drop', 1460976217],
            ['drop', 115823563],
        ],
        # Luzern (trains), Luzern, Bahnhof (buses), Luzern Bahnhofquai (boats, landings 1-4). Luzern, Inseliquai/Bahnhof
        # (8502058) is a stop of its own 70 m beyond the extent.
        'uics': ['8505000', '8508450', '8508492'],
        # Level 0 is the surface of the platforms and the streets around, all about 436 m above sea level: ATLAS has
        # the platform edges at 435.5-437.0 (median 436.6) and the bus edges on Bahnhofplatz at 435.1-436.0;
        # swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch, 21.11.2026) 435.7-436.4 on the
        # platforms, 435.2-436.1 on Bahnhofplatz, 436.0-436.4 at both mouths of the south underpass. Only the quay
        # of the boat landings is lower (ATLAS 434.0-435.0); it is drawn on level 0.
        #   -1  -5.0   the shopping level under the hall and Bahnhofplatz, and the south underpass: OSM counts 33
        #              steps from the hall (5.6 m at 17 cm a step), 21, 27, 27 and 29 from Bahnhofplatz and
        #              Pilatusstrasse (3.6-4.9 m), 29-31 from the platforms to the underpass (4.9-5.3 m) and 26 from
        #              its west mouth (4.4 m); the middle of these
        #    1  +5.6   the gallery of the hall: estimate. OSM counts no steps up to it; its escalators are drawn 13 m
        #              long, like the escalators down to level -1 beside them, whose stairs count 33 steps.
        # The levels 2-7 of OSM are the university, its car park and offices, outside the extent or not public.
        'levels': {
            -1: (-5.0, 'Lower level'),
            0: (0.0, 'Street level'),
            1: (5.6, 'Gallery'),
        },
        'level_height': 4.0,
        'entrances': [
            ['Bahnhofplatz (main hall)', -17, 37, 0],       # OSM: entrance=main
            ['Pilatusstrasse', -145, 10, 0],                # OSM: entrance=main
            ['Zentralstrasse (south underpass)', -74, -255, 0],
            ['Frohburgstrasse (south underpass)', 94, -126, 0],
            ['Bahnhofquai (boats)', 40, 140, 0],
        ],
        # Bus edges on Bahnhofplatz: the city of Luzern has been building more bus edges on Bahnhofplatz and
        # Pilatusstrasse since 18 May 2026 for the new bus network of the timetable change of 13 December 2026
        # (media release of the city, 15.07.2026; vbl.ch/dmp). ATLAS already lists the new edges C-H at the Torbogen;
        # OSM has D, E and F there as disused, access=no, start_date=2026-12-13 ("Gültig ab FPW27"), and the bus
        # lane to G and H with the same start date. They are closed in the model until then. OSM notes that from that
        # day today's edge A becomes B and today's B becomes C, and a new A opens on Pilatusstrasse.
        'closed': [
            {'uic': '8508450', 'refs': ['C', 'D', 'E', 'F', 'G', 'H'], 'until': '2026-12-13',
             'note': 'New bus stop, in use from 13 December 2026'},
            # today's A and B keep their place but change letters on 13 December (OSM notes, as above): a note on
            # each, until a rebuild with the ATLAS data of the new timetable moves A to Pilatusstrasse
            {'uic': '8508450', 'refs': ['A'],
             'remark': 'From 13 December 2026 this bus edge is B; the new edge A is on Pilatusstrasse'},
            {'uic': '8508450', 'refs': ['B'], 'remark': 'From 13 December 2026 this bus edge is C'},
        ],
        'notices': [
            {'text': 'Building works on Bahnhofplatz: several bus lines leave from other stops than usual until '
                     '13 December 2026; lines 11 and 18 end at Pilatusplatz', 'until': '2026-12-13'},
            {'text': 'New bus network from 13 December 2026: on Bahnhofplatz edge A becomes B and edge B becomes C, '
                     'new edges C to H at the Torbogen and A on Pilatusstrasse', 'from': '2026-12-13',
             'until': '2027-03-01'},
        ],
        # Frohburgstrasse and its pavements are at street level (swisstopo terrain 435.6-436.1, ATLAS bus edges X and
        # N 435.4-435.6). OSM joins the walkway up to the car park bridge (way 592182340, level=1) straight onto
        # the pavement, which pulled the pavement up to level 1 and bus edge X with it; the builder makes the last
        # piece of that walkway the slope.
        'ground': [[75, -25, 0], [130, -19, 0]],
        # the underpass across the platforms (OSM: a level -1 corridor area, unnamed)
        'area_names': [[0, -205, -1, 'South underpass']],
        # SBB open data (tools/station3d_sbb_layers.py luzern): sector signs, sector centres, clocks, ticket machines.
        # SBB's sections here are "Luzern" and "Luzern Cargo" (11 clocks, 1 ticket machine), none underground: no
        # sbb_sections.
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        # Closures of the railway station (checked 21.11.2026): none found; OSM has nothing under construction on
        # the ways of the station. The works on Bahnhofplatz are above (closed, notices).
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'lausanne': {
        'name': 'Lausanne',
        'origin': (6.6291, 46.5168),
        'bbox': (46.5138, 6.6235, 46.5198, 6.6345),
        # The station on its terrace in the slope: tracks 1 and 3-8 (there is no track 2) and 70, the short track at
        # the east end of the platform of track 1, with the station building, Place de la Gare above it in the north with the bus stops and the m2 station
        # Lausanne-Gare under it, the two underpasses under the tracks (west, and east from the hall) and Rue du
        # Simplon below the tracks in the south, where they come out. Left out: the m2 stop Grancy, the buses of
        # Rasude, Closelet and Montbenon, and the hillside of Petit-Chêne above Place de la Gare.
        'extent': (-335, -110, 330, 240),
        # Lausanne (train) and Lausanne, gare (m2 and the buses on Place de la Gare: ATLAS has both under 8592050)
        'uics': ['8501120', '8592050'],
        # OSM counts the floors from the platforms: 0 = the platforms, the hall and Place de la Gare; -1 = the
        # underpasses and the m2 station; -2 = the south end of the east underpass, at the level of Rue du Simplon.
        # Heights relative to the surface of the platforms, 447.3 m above sea level (swisstopo terrain, swissALTI3D,
        # height service of api3.geo.admin.ch, 21.11.2026: 447.0-447.7 on platforms 1 to 7/8):
        #   -1  -4.8   28 steps on each of the six stairs between the platforms and the east underpass (17 cm a
        #              step). One level has one height: the west underpass rises towards its north mouth (20 steps
        #              up to Place de la Gare there, which lies at 449.2: the floor is about -1.3 at that end; the
        #              ramp beside those stairs, way 344135870, 22 m and wheelchair=yes in OSM, comes out at 22 % in
        #              the model and does not count as step-free), and the m2 platform slopes at 12 % (OSM incline);
        #              its upper end is about -2.6 (26 steps down from the street at 449.1). The m2 stop's ele=455
        #              in OSM is the value of the bus stops above it, not a measurement.
        #   -2  -8.6   26 steps from -1 at the south end of the east underpass (-9.2 by the steps); swisstopo
        #              terrain gives 439.3 at its south mouth and 438.1-439.3 along Rue du Simplon (-8.0 to -9.2)
        #    1, 2, 3   not in the table: extrapolated with level_height (4 m a level). OSM has level=1 and 3 only on
        #              a few shops and a café on upper floors along Rue du Petit-Chêne, with no source for a height;
        #              the model's Level 1 and Level 2 are a few points of the street that climbs west of Place de la
        #              Gare (spots below), where it passes those heights
        # One level has one height for the street too: OSM ends the stairs and ramps from the underpasses and the
        # m2 on Place de la Gare on level 0, and the model draws the square in front of the station at the height of
        # the platforms, while swisstopo terrain has it 1.7 m higher (449.0-449.2 in front of the m2 and at the
        # mouth of the west underpass; 447.4-448.5 at the east end).
        'levels': {
            -2: (-8.6, 'Rue du Simplon'),
            -1: (-4.8, 'Underpasses'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        # Petit-Chêne, the steep street up to the town from the east end of the square: not part of the complex
        'extent_cut': [(-40, 92, 330, 240)],
        'entrances': [
            ['Place de la Gare (main entrance)', 10, 38, 0],
            ['Place de la Gare (west underpass)', -40, 88, 0],
            ['Rue du Simplon (east underpass)', 70, -70, -2],
            ['Rue du Simplon (west underpass)', -55, -60, -2],
        ],
        # The west underpass comes out on Rue du Simplon over a landing that OSM has as a bridge without a level
        # (ways 1425301684 and 1425301685, layer=1), with stairs and a lift down to the street: the landing is the
        # floor of the underpass, which it continues.
        'structures': [[-67.8, -52, -1], [-69.4, -55.3, -1]],
        # Place de la Gare climbs 14 m to the west, past the bus stops C, D, E and I. swisstopo terrain (as above) at
        # the corners of its two pavements (OSM ways 862084481 north side, 995959770 south side), given relative to
        # the part of the square in front of the station (449.0 m, which the model draws on level 0, see above), so
        # that the climb comes out right: 451.2 m at x = -112, 454.9 at -187, 459.6 at -253, 463.5 at -311.
        'spots': [
            [-52.3, 91.5, 0.2, 'ground'], [-70.1, 101.8, 0.8, 'ground'], [-111.5, 127.0, 2.2, 'ground'],
            [-124.4, 134.8, 2.8, 'ground'], [-143.5, 146.4, 3.6, 'ground'], [-186.9, 172.7, 5.9, 'ground'],
            [-205.1, 183.7, 7.2, 'ground'], [-221.7, 193.9, 8.2, 'ground'], [-235.0, 201.9, 9.3, 'ground'],
            [-252.8, 213.0, 10.6, 'ground'], [-310.7, 247.5, 14.5, 'ground'],
            [-120.5, 114.0, 2.2, 'ground'], [-182.7, 151.4, 5.1, 'ground'], [-231.4, 180.7, 8.3, 'ground'],
            [-243.5, 188.0, 9.1, 'ground'], [-257.5, 196.5, 10.0, 'ground'], [-320.0, 234.0, 14.5, 'ground'],
        ],
        # Rue du Simplon falls to the west: 439.3 at the south mouth of the east underpass, 437.3-437.4 at the stairs
        # and the lift that bring the west underpass down to it (OSM ways 1425301684-1425301687, lift node
        # 13100595957, no levels). The street there is put on level -2, like the other end (1.3 m too high).
        'ground': [[-69.8, -56.6, -2], [-54.9, -59.7, -2]],
        # The bus stops C, D, E and I on the climbing part of the square: OSM has their waiting areas as platforms
        # without a level (ways 1041897644-1041897647), 17-47 m long along the pavement. The builder draws a platform
        # flat on one level, which here leaves one end of C 1.6 m above or below the pavement it lies on, and puts I on
        # the wrong level. Without them the stops stand on the pavement at its measured height; nothing else uses them.
        # ATLAS has the edge of I without its letter, and two edges of Lausanne, gare without a letter: the m2
        # (OSM: Lausanne-Gare, railway=halt, level -1) and I. stop_names tells them apart. The m2 stop stands on one of
        # the two side platforms of the m2 (OSM ways 315754586/315754587); ATLAS has one edge for both.
        # ATLAS has edge F at (208, 46), where OSM has a platform G (way 1218037926); OSM's platform F is 90 m further
        # east and drawn without a way to it. The stop stays at the ATLAS position.
        'stop_names': [
            [-270, 207, 'Lausanne, gare I', 'bus'],
            [38, 88, 'Lausanne-Gare (m2)', 'train'],
        ],
        # ATLAS has one edge of the m2 for its two side platforms (OSM ways 315754586 and 315754587); the stop is
        # matched to the west one. The passage from the east underpass (closed until 18 Dec, above) reaches the east
        # one (node 3473841559 is on its outline): both belong to the stop, so a route to the m2 can use it.
        'stop_areas': [['8592050', 'Lausanne-Gare (m2)', 47.3, 93.8, 'the east side platform of the m2, where the passage arrives']],
        # Works (Léman 2030, the rebuild of the station and of Place de la Gare):
        # - lausanne.ch, "Fermeture du passage" (Pôle Gare, files of 22-23 Sep 2026): the part of the east underpass
        #   under Place de la Gare between the station and the m2 is closed from 25 Sep 2026, 21:00, until 18 Dec
        #   2026 (works on the new underground level of the square). The m2 is reached on the surface; the east side
        #   of the station step-free by the lift of platform 1. OSM (21.11.2026) has the passage as foot=no, without
        #   a date: the east underpass north of the station building (way 1561897395), its way west to the m2 (way
        #   313989605) and a branch (way 345760467). That would leave them out; osm_edits below keep them in the
        #   model, closed until that date (opens). The short tunnel at the north end, with its stairs and lift up to
        #   Place de la Gare, is open in OSM. Where the temporary stairs the CFF set up for the m2 are, the page does
        #   not say; they are not in the model.
        # - OSM: the new platform ("quai 5") south of 7/8 is being built where track 9 was (landuse=construction
        #   "Chantier Gare de Lausanne", construction=quai_5, opening_date 2030-12-31; track 9 railway=disused);
        #   ATLAS has no stop there today. The new underpasses are not open (CFF: works from the end of
        #   2026, platforms in stages 2030-2036) and are not in OSM.
        'opens': {'date': '2026-12-18',
                  'note': 'The passage between the east underpass and the m2 under Place de la Gare is closed for '
                          'works until 18 December 2026'},
        'notices': [
            {'text': 'The underground passage between the station and the m2 is closed until 18 December 2026: '
                     'follow the signs to the m2 on the surface. Step-free to the east underpass: lift of platform 1',
             'from': '2026-09-25', 'until': '2026-12-18'},
        ],
        'osm_edits': [
            # the waiting areas of the bus stops C, D, E and I (see above)
            ['drop', 1041897644], ['drop', 1041897645], ['drop', 1041897646], ['drop', 1041897647],
            # the closed passage to the m2 (see above), as under construction until the date the city gives
            ['drop', 1561897395], ['drop', 313989605], ['drop', 345760467],
            ['way', [3524096453, 3200281824], {'highway': 'construction', 'construction': 'footway', 'level': '-1',
                                               'layer': '-1', 'tunnel': 'yes', 'wheelchair': 'yes',
                                               'opening_date': '2026-12-18'}],
            ['way', [3200281824, 3473841559], {'highway': 'construction', 'construction': 'footway', 'level': '-1',
                                               'layer': '-1', 'tunnel': 'yes', 'wheelchair': 'yes',
                                               'opening_date': '2026-12-18'}],
            ['way', [3524096463, 3524096455, 3524096453], {'highway': 'construction', 'construction': 'footway',
                                                           'layer': '-1', 'tunnel': 'yes',
                                                           'opening_date': '2026-12-18'}],
        ],
        # SBB open data (tools/station3d_sbb_layers.py lausanne): sector signs of tracks 1, 3-8 and 70 (at the borders
        # between two sectors, "B|C"), sector centres from them, clocks and ticket machines. SBB lists all of them in
        # one section ("Lausanne"), none underground: no sbb_sections.
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'geneve': {
        'name': 'Genève',
        'origin': (6.1423, 46.2102),
        'bbox': (46.2075, 6.1375, 46.2140, 6.1470),
        # Genève-Cornavin: the station building on Place de Cornavin with its hall, the platforms 1-7 (and 10, the
        # short track at the south-west end of platform 4/5) on the embankment above it, the passages under the tracks
        # to the Montbrillant side, the Metro Shopping mall under Place de Cornavin, and the tram and bus stops around
        # it (Gare Cornavin A-L). Left out: the stops Coutance, Chantepoulet, Lyon and Poste, and the parking floors
        # under the square (levels -2 and -3 of its lifts).
        'extent': (-230, -175, 210, 350),
        'extent_cut': [(-230, 240, 90, 350)],      # passages through the blocks of Rue de Lausanne, north of the station
        'uics': ['8501008', '8587057'],
        # OSM counts the floors from the street: 0 = the hall and Place de Cornavin, 1 = the north part of the passages
        # and the Montbrillant side, 2 = the platforms, -1 = Metro Shopping. Level 0 stays the street (the shell of
        # the buildings stands on it); heights relative to level 0 and, in brackets, to the platforms:
        #    2  +7.9 (0)    swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch, 21.11.2026) gives
        #                   391.6-392.9 on the platforms and 383.2-384.9 on Place de Cornavin in front of the hall
        #                   (+7.0 to +9.7); the step counts add up to +6.6 to +8.7 (20 steps from 0 to 1, 19, 27 and
        #                   31 from 1 to 2; 17 cm a step). OSM's ele of the tram and bus stops (327) is not a height.
        #    1  +3.4 (-4.5) the passages under the tracks and the Montbrillant side: 20 steps up from 0, and the three
        #                   escalators beside them, 5 m long in plan, climb at most 3.5 m at 35 degrees; from 2 down:
        #                   27 steps (+3.3), the escalators of about 8 m in plan (+3.3 to +3.5 at 30 degrees), 19 and
        #                   31 steps (+4.7, +2.6). swisstopo terrain has the streets of the Montbrillant side higher,
        #                   388.5-389.3 at Place de Montbrillant and Place du Reculet (+4.1 to +4.9): the passages rise
        #                   to them. One level has one height: the three ramps between this level and the platforms
        #                   (24-27 m) come out at 17-19 % here, too steep to count as step-free; the lifts are.
        #   -1  -3.6 (-11.5) 20, 21 and 21 steps from 0 (29 on one stair: -4.9)
        #   -2, -3          the parking under the square (only its lifts are in OSM): left out by the builder
        'levels': {
            -1: (-3.6, 'Metro Shopping'),
            0: (0.0, 'Street level'),
            1: (3.4, 'Montbrillant level'),
            2: (7.9, 'Platforms'),
        },
        'level_height': 3.5,
        'entrances': [
            ['Place de Cornavin (main hall)', 31, -13, 0],
            ['Aile Ouest (Rue de Montbrillant)', -66, 11, 0],
            ['Montbrillant (passages under the tracks)', -3, 92, 1],
            ['Rue du Mont-Blanc (Metro Shopping)', 87, -105, 0],
        ],
        # The stairs from the west end of Metro Shopping (corridor "Place de Cornavin", level -1) up to the pavement
        # in front of the Hôtel Cornavin (way 82683746, 14 steps) are incline=down in OSM, drawn from the corridor:
        # they go up (the corridor is underground, the pavement on the street, swisstopo 385.3). Fixed below, and the
        # top of the stairs is on the street.
        'ground': [[-33.4, -75.7, 0]],
        # ATLAS has Genève, gare Cornavin as a tram stop; OSM has which of its letters are trams (H, I, D/E with the
        # buses) and which buses (A-C, F, G, J-L). P has no stop in OSM and stays a tram stop, as ATLAS says.
        # The Léman Express has no platforms of its own here: its trains use tracks 1-7 (ATLAS and OSM have no other).
        'modes_from_osm': True,
        'osm_edits': [
            # The outline of the tram platform H (way 1264828952, covered, under the south-west end of the train
            # platforms) shares its corner node 11750585098 with the outline of train platform 1 (relation 10174235,
            # level 2), 7.9 m above it: the tram platform would be put on the level of the trains. The same outline
            # with a corner of its own:
            ['node', 'H corner', -35.0, -58.1],
            ['drop', 1264828952],
            ['way', ['H corner', 11750585099, 11750585100, 11750585101, 11750585102, 11750585113, 11750585112,
                     5910919373, 5910919222, 5910919218, 11750585103, 5910919219, 11750585104, 5910919220, 11750585105,
                     5910919221, 11750585106, 11750585107, 5910919343, 5910919341, 11750585108, 11750585109,
                     11750585110, 11750585111, 'H corner'],
             {'area': 'yes', 'bench': 'no', 'bin': 'yes', 'covered': 'yes', 'highway': 'platform', 'lit': 'yes',
              'local_ref': 'H', 'name': 'Gare Cornavin', 'public_transport': 'platform', 'railway': 'platform',
              'ref': 'H', 'route_ref': '14;18', 'tactile_paving': 'yes', 'tram': 'yes'}],
            # the stairs at the west end of Metro Shopping (see above), going up from the corridor
            ['drop', 82683746],
            ['way', [769087109, 769087110, 5910919363],
             {'handrail': 'yes', 'highway': 'steps', 'incline': 'up', 'lit': 'yes', 'ramp': 'no', 'step_count': '14',
              'surface': 'concrete', 'tactile_paving': 'yes'}],
        ],
        # Works: none that closes anything for passengers today. The underground station (Léman 2030) has not
        # started: CFF, "Genève-Meyrin-La Praille: travaux préalables" (company.sbb.ch) has the advance works ending at
        # the end of 2026 and the main works from 2027 at the earliest; track 5 was renewed from 27 June to 17 August
        # 2026 (news.sbb.ch, "Renouvellement de la voie 5 à Genève"; track 6 follows in summer 2027, no dates yet).
        # OSM has the underground station only as proposed (not in the model).
        # SBB open data (tools/station3d_sbb_layers.py geneve): sector signs of tracks 1-7 and 10 (at the borders
        # between two sectors, "B|C"), sector centres from them, clocks and ticket machines, all in one SBB section
        # ("Geneve"): no sbb_sections.
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'winterthur': {
        'name': 'Winterthur',
        'origin': (8.7238, 47.5008),
        'bbox': (47.4970, 8.7175, 47.5045, 8.7305),
        'extent': (-180, -250, 190, 230),
        # The station on the east side of the town centre: the platforms 1-9 (OSM draws them up to 400 m long, from
        # south-west to north-east), the station building and Bahnhofplatz on the east side with the buses of
        # Museumstrasse/HB (edges M-Q), the bus station (Bushof, Hauptbahnhof B-J) at the south end, the two
        # underpasses under the tracks (north, and south with its ramps and escalators up to Rudolfstrasse and the
        # buildings at the south end) and the car park over the middle of platforms 3-9. Left out: Archstrasse/HB
        # (8594298, 260 m south of the platforms), a stop of its own.
        'uics': ['8506000', '8506899', '8588552'],
        # OSM counts the floors from the platforms: 0 = the platforms, the station building and the streets round it;
        # -1 = the underpasses; 1, 2, 3 = the stair towers and lifts from platforms 3-9 up to the car park over them.
        # Heights relative to the surface of the platforms (no measured heights; OSM step counts, 17 cm a step):
        #   -1  -5.0  the south underpass: 27, 29, 30 and 30 steps on its stairs to the platforms (4.6-5.1 m); the
        #             north underpass is deeper: 37 and 38 steps (6.3-6.5 m). One level has one height. The three ramps
        #             of the south underpass (27 m in OSM) come out at 19 % here and do not count as step-free; the
        #             lifts are the step-free way, as at the north underpass.
        #    1  +3.1  the first landing of the stair towers on the platforms: 18 steps from 0
        #    2  +6.1  the lower deck of the car park: 18 more steps
        #    3  +12.2 the upper deck: two more flights of 18 steps (OSM level 2.5 between them)
        'levels': {
            -1: (-5.0, 'Underpasses'),
            0: (0.0, 'Street level'),
            1: (3.1, 'Level 1'),
            2: (6.1, 'Car park'),
            3: (12.2, 'Car park, upper deck'),
        },
        'level_height': 3.1,
        'entrances': [
            ['Bahnhofplatz (station building)', 47, -11, 0],
            ['Rudolfstrasse (south underpass)', -114, -118, 0],
            ['Rudolfstrasse (north underpass)', -34, 30, 0],
            ['Bushof (Hauptbahnhof)', 5, -175, 0],
        ],
        'area_names': [[5, 25, -1, 'North underpass'], [-50, -100, -1, 'South underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
    },
    'oerlikon': {
        'name': 'Zürich Oerlikon',
        'origin': (8.5445, 47.4118),
        'bbox': (47.4085, 8.5385, 47.4155, 8.5505),
        'extent': (-230, -150, 210, 175),
        'extent_cut': [(90, 150, 210, 175)],        # the tram and bus platforms of Bahnhof Ost on Schaffhauserstrasse
        # The platforms 1-8 on a low embankment (OSM draws them up to 390 m long, west-south-west to east-north-east),
        # the station building and the tram and bus stops on the south side (Zürich Oerlikon, Bahnhof), the buses of
        # Bahnhof Nord on the north side, the west underpass (lifts to every platform) and the east passage (ramps to
        # every platform), which comes out at the dip where Schaffhauserstrasse passes under the railway. Left out:
        # Bahnhof Ost (8591063), a stop of its own 160-300 m north-east, and the edges of Zürich Oerlikon, Bahnhof that
        # ATLAS has 230 m south (outside the extent).
        'uics': ['8503006', '8580449', '8591062'],
        # Level 0 is the surface of the platforms and the streets on both sides, about 442.0 m above sea level:
        # swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch, 9.12.2026) reads 441.5-441.8 on the
        # track bed between the platforms and 441.4-442.3 on the streets and squares round the station.
        #   -1  -5.3  the two underpasses: 30-33 steps on their stairs from the platforms and the streets (5.1-5.6 m
        #             at 17 cm a step). The ramps of the east passage (26 m in OSM) come out at 20 % here and do not
        #             count as step-free; the lifts of the west underpass are the step-free way.
        # Schaffhauserstrasse and Ohmstrasse dip under the railway north-east of the platforms: terrain 435.2-437.4 m,
        # 4.6-6.8 m below the platforms; the east passage comes out there at grade.
        'levels': {
            -1: (-5.3, 'Underpasses'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # The mouths of the east passage on Schaffhauserstrasse: OSM has the last few metres as level=-1;0 ("two
            # level values used to enable routing", note:level) where the floor of the passage simply goes on to the
            # pavement of the street in the dip (terrain 435-437 m, see above). They made 90 % slopes. Level -1:
            ['drop', 993021041],
            ['way', [9174159581, 5708814619], {'highway': 'path', 'foot': 'designated', 'level': '-1'}],
            ['drop', 1244283053],
            ['way', [4512555711, 7484880581], {'highway': 'footway', 'level': '-1'}],
            # The exit to Ohmstrasse at the east end of platform 1: 9 steps up from the passage to a landing, which
            # opens onto Ohmstrasse (terrain 439.0, 3.0 m below the platforms), and 18 steps on up to the platform.
            # OSM has the 9 steps on level -1 and the path from the landing to the street as level=0;-1 (the same
            # note), which put the landing on the passage floor or the street on the platforms. Without levels, the
            # landing comes from the step counts (-3.1 from the platform, -3.8 from the passage).
            ['drop', 102831827],
            ['way', [1187483633, 6483754066], {'highway': 'footway'}],
            ['drop', 102831829],
            ['way', [1187483550, 1187483633], {'highway': 'steps', 'incline': 'up', 'step_count': '9'}],
            ['drop', 454724162],
            ['way', [1187483633, 6483754074, 4512555694], {'highway': 'steps', 'incline': 'up', 'step_count': '18'}],
        ],
        # swisstopo terrain (as above) on the streets east of the platforms, relative to the platforms (442.0 m): level
        # with them up to Ohmstrasse and the tram stops on Affolternstrasse, then down into the dip
        'spots': [[117, 36, -4.6, 'ground'], [95, 29, -3.0, 'ground'], [150, 84, -6.7, 'ground'],
                  [117, 133, -5.1, 'ground'], [113, 141, -5.4, 'ground'], [140, 120, -6.6, 'ground'],
                  [180, 60, -6.3, 'ground'], [171, 36, -6.0, 'ground'], [150, 16, -5.3, 'ground'],
                  [130, 0, -4.7, 'ground'], [130, -60, -1.6, 'ground'], [160, -100, -2.0, 'ground'],
                  [100, -60, 0.8, 'ground'], [113, -128, 1.1, 'ground'], [87, -12, 0.4, 'ground'],
                  [89, -20, 0.4, 'ground'], [85, 0, -0.1, 'ground'], [77, 9, -1.0, 'ground'],
                  [61, 140, -0.6, 'ground'], [65, 116, -0.2, 'ground'], [62, 154, -0.9, 'ground']],
        'entrances': [
            ['Station building (south side)', -20, -50, 0],
            ['Max-Frisch-Platz (north side)', -101, 43, 0],
            ['Schaffhauserstrasse (east passage)', 134, 80, -1],
            ['Wattstrasse (east passage)', 78, 117, -1],
        ],
        'area_names': [[-88, -6, -1, 'West underpass'], [-109, 1, -1, 'West underpass'], [70, 60, -1, 'East underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'olten': {
        'name': 'Olten',
        'origin': (7.9078, 47.3522),
        'bbox': (47.3485, 7.9010, 47.3560, 7.9145),
        'extent': (-170, -240, 140, 280),
        # The station between the Aare and the town east of it: the platforms 1-12 (no 5 and 6; OSM draws them up to
        # 450 m long, north to south), the station building with the bus station (Olten, Bahnhof A-F) on the west
        # side, on Bahnhofquai above the river, and the two underpasses under the tracks to Tannwaldstrasse in the
        # east (the south one with ramps to every platform and lifts at both ends and on platform 4/7). Left out:
        # Postplatz and Amthausquai (stops of their own across the river).
        'uics': ['8500218', '8572352'],
        # Level 0 is the surface of the platforms, about 397.2 m above sea level (swisstopo terrain, swissALTI3D,
        # height service of api3.geo.admin.ch, 9.12.2026: 396.3-397.0 on the track bed, 396.4-397.9 on the streets on
        # both sides). Below the bus station the bank falls to the Aare (388.5-392 m); the Ländiweg along the river is
        # at the level of the underpasses.
        #   -1  -4.2  the underpasses: 24-30 steps on their stairs (median 25: 4.2 m at 17 cm a step). The three long
        #             ramps of the south underpass (33-35 m in OSM) climb 12.5 % with this, as SBB builds them; the
        #             short one to platform 1 (26 m) 16 %.
        'levels': {
            -1: (-4.2, 'Underpasses'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'entrances': [
            ['Bahnhofplatz (bus station)', -75, 20, 0],
            ['Tannwaldstrasse (east side)', 68, 23, 0],
            ['Tannwaldstrasse (south underpass, lift)', 47, -78, 0],
        ],
        'area_names': [[0, 27, -1, 'North underpass'], [0, -70, -1, 'South underpass']],
        # The pavement of Bahnhofquai in front of the bus station (way 1545533467, no level) runs at street level
        # (swisstopo terrain 396.4-396.6 m all along it), but one of its nodes is a corner of the outline of the
        # underpass below (way 382216204, level -1): the builder took it down to -1 and back, a 29 % dip, and the
        # lift of the bus station could not be reached step-free. Same way, level 0:
        'osm_edits': [
            ['drop', 1545533467],
            ['way', [4351597415, 7238642096, 3854087345, 3854077180, 7238642097, 3854076454, 7238642098, 7238642099],
             {'highway': 'footway', 'level': '0', 'bicycle': 'yes'}],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
    },
    'aarau': {
        'name': 'Aarau',
        'origin': (8.0517, 47.3911),
        'bbox': (47.3875, 8.0450, 47.3950, 8.0590),
        'extent': (-230, -120, 270, 170),
        # The station with its hall on Bahnhofplatz: the SBB platforms 0/1-6 (OSM draws them up to 450 m long,
        # west-south-west to east-north-east), the Wynental- und Suhrentalbahn on 12/13 (and 15) at the south side
        # with the buses of Bahnhof Süd, the shopping level under the hall and Bahnhofplatz with the Einstein-Passage
        # to the north, and the two underpasses under the tracks (west, and Bahnhofunterführung Ost), with ramps to
        # the platforms. The buses of Aarau, Bahnhof (A-E, P) stand on Bahnhofplatz.
        'uics': ['8502113', '8502996', '8511309'],
        # Level 0 is the surface of the platforms and the streets round the station, all about 383.5 m above sea
        # level: swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch, 9.12.2026) reads 382.6-384.3 on
        # the track bed, Bahnhofplatz, Bahnhof Süd and the mouths of the underpasses.
        #   -1  -4.3  the underpasses and the shopping level: 20-28 steps on their stairs (median 25: 4.3 m at 17 cm a
        #             step). The long ramps to the platforms (32-38 m in OSM) climb 11-14 % with this; the short ones
        #             from the streets (16-23 m) more than 18 % and do not count as step-free.
        'levels': {
            -1: (-4.3, 'Lower level'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        # The main hall (OSM: indoor footways without a level) and the escalators and stairs from it down to the
        # shopping level (ways 382677790, 382677794, 382677798, level=-1 only): the hall's footways share nodes with
        # the lower level, which tilted the hall. The hall is level 0; the escalators and stairs climb from -1 to 0.
        # Of the two escalators side by side, way 382677790 is drawn from the hall down to the lower level with
        # conveying=forward and incline=up: it runs down (its pair, way 382677794, runs up).
        'osm_edits': [
            ['drop', 251896878],
            ['way', [2580539552, 3859092856, 3859092848, 2580539539, 2580539537],
             {'highway': 'footway', 'indoor': 'yes', 'level': '0'}],
            ['drop', 382652603],
            ['way', [3859094167, 2580539552], {'highway': 'footway', 'indoor': 'yes', 'level': '0'}],
            ['drop', 382687280],
            ['way', [3858998679, 3859094157, 3858998682], {'highway': 'footway', 'indoor': 'yes', 'level': '0'}],
            ['drop', 382687281],
            ['way', [2580539552, 3859094163, 3859094157, 3858998684], {'highway': 'footway', 'indoor': 'yes', 'level': '0'}],
            ['drop', 382687282],
            ['way', [3858998703, 3859094171, 3859094170, 3859094163, 3859092853, 3859094160, 3858998687],
             {'highway': 'footway', 'indoor': 'yes', 'level': '0'}],
            ['drop', 1224437248],
            ['way', [11355558702, 3859094163], {'highway': 'footway', 'indoor': 'yes', 'level': '0'}],
            ['drop', 382677790],
            ['way', [3858998684, 3858998678], {'highway': 'steps', 'conveying': 'forward', 'incline': 'down',
                                               'indoor': 'yes', 'level': '0;-1'}],
            ['drop', 382677794],
            ['way', [3858998675, 3858998682], {'highway': 'steps', 'conveying': 'forward', 'incline': 'up',
                                               'indoor': 'yes', 'level': '-1;0'}],
            ['drop', 382677798],
            ['way', [3858998672, 3858998679], {'highway': 'steps', 'incline': 'up', 'indoor': 'yes', 'level': '-1;0'}],
            # Platform 6 is also the platform of the AVA's track 11 on its other side: OSM has the AVA stop position of
            # track 11 (node 3333711417, local_ref 11) beside it and no platform of its own for 11. ATLAS has the edge
            # of 11 there. Same outline, both numbers:
            ['drop', 33789949],
            ['way', [5209809457, 3858801186, 3858801188, 3858801189, 3858801184, 5209800877, 3858801183, 3858801199, 3876305754, 3858714584, 3858714586, 3858714587, 3858714582, 3858714581, 3858714580, 3858714576, 3858714578, 3858714574, 3858714573, 3858714572, 3876305753, 12626237952, 12626237951, 386898693, 386898696, 12626237954, 12626237953, 5209800872, 12626237986, 386898705, 12626237985, 386898659, 12626237978, 12626237979, 386898663, 386898665, 12626237981, 12626237980, 386898667, 12626237983, 12626237982, 386898668, 386898669, 8099242568, 8099242569, 8099242575, 8099242570, 8099242571, 8099242572, 8099242574, 8099242573, 5209800876, 3858801202, 5209800875, 3858801196, 3858801194, 5209809457],
             {'area': 'yes', 'level': '0', 'public_transport': 'platform', 'railway': 'platform', 'ref': '6;11',
              'shelter': 'yes', 'train': 'yes', 'wheelchair': 'yes'}],
        ],
        # ATLAS has an edge 15 of Aarau 37 m south of the tracks, where OSM has no track, stop position or platform
        # of the AVA (its stop positions are 11, 12 and 13): left out, else a route to "track 15" ends on a pavement.
        'skip_edges': [['8502113', -26, -95, 'an AVA edge 15 where OSM has no track or platform']],
        'entrances': [
            ['Bahnhofplatz (main hall)', -20, 70, 0],
            ['Bahnhof Süd (east underpass)', 60, -14, 0],
            ['Einstein-Passage (Bahnhofstrasse)', -38, 134, -1],
            ['Hintere Bahnhofstrasse (west underpass)', -87, -59, 0],
        ],
        'area_names': [[-75, -5, -1, 'West underpass'], [40, 20, -1, 'East underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
    },
    'chur': {
        'name': 'Chur',
        'origin': (9.5293, 46.8538),
        'bbox': (46.8505, 9.5235, 46.8570, 9.5355),
        'extent': (-230, -200, 180, 120),
        # The station of the SBB and the Rhätische Bahn: platforms 1 and 2 (with the Arosabahn) on the station
        # building's side, 4/5 to 13/14 beyond, the underpass under all of them with ramps up to every platform, the
        # buses of Bahnhofplatz (A-F) in front of the building and the Postautostation on its deck over the west end
        # of the tracks (stands K-X), reached by lifts, stairs and escalators from the platforms and by the bridge of
        # Gürtelstrasse.
        'uics': ['8509000', '8581044', '8575112'],
        # Level 0 is the surface of the platforms, Bahnhofplatz and the streets north of the tracks, all about 585 m
        # above sea level: swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch, 9.12.2026) reads
        # 584.3-585.9 there. Gürtelstrasse west of the station climbs to about 590 m towards its bridge (spots below).
        #   -2  -8.4  the car park under the north side, reached by its lifts and stairs only: no step count in OSM,
        #             one storey (3.3 m) below the underpass.
        #   -1  -5.1  the underpass: 30 steps on the stairs to platforms 1 and 2 (5.1 m at 17 cm a step). Its ramps
        #             are drawn in two parts (a level -1 part with incline=up and a -1;0 part), 42-44 m together.
        #   1   +4.6  the landing on the south stairs of the Postautostation (OSM level 0.5, which its lift stops at):
        #             27 steps up from Bahnhofplatz. Gürtelstrasse and the Post south-west of the deck lie about as
        #             high (589.1-590.2 m, spots below).
        #   2   +8.2  the deck of the Postautostation: 48 steps on the stairs up from platform 9/10. OSM draws the
        #             deck's footways, shelters and Gürtelstrasse's bridge on level 1 and its stands, its outline and the
        #             corridor to the north lift on level 2, joined at the same nodes: one deck, level 2 (as in ATLAS).
        'level_map': {'1': '2', '0.5': '1'},
        'levels': {
            -2: (-8.4, 'Car park'),
            -1: (-5.1, 'Underpass'),
            0: (0.0, 'Street level'),
            1: (4.6, 'Upper level'),
            2: (8.2, 'Postautostation'),
        },
        'level_height': 3.3,
        'spots': [[-150, -160, 5.2, 'ground'], [-190, -90, 5.0, 'ground'], [-196, -97, 5.0, 'ground'],
                  [-145, -168, 4.9, 'ground'], [-120, -170, 4.4, 'ground'], [-100, -160, 4.0, 'ground'],
                  [-196, -53, 3.0, 'ground'], [-189, -54, 3.0, 'ground'], [-175, -60, 4.6, 'ground'],
                  [-160, -62, 4.6, 'ground'], [-191, -66, 4.4, 'ground'], [-230, -80, 2.8, 'ground'],
                  [-215, -29, 1.9, 'ground'], [-144, -4, 1.7, 'ground'], [-60, -140, 0.3, 'ground'],
                  [-99, -146, 4.2, 'ground'], [-146, -60, 4.3, 'ground'], [-230, -94, 2.6, 'ground'],
                  [150, -27, 1.0, 'ground'], [160, -49, 1.6, 'ground'], [162, 35, 0.2, 'ground'],
                  [174, -18, 0.4, 'ground'], [141, -4, 0.3, 'ground'], [114, -53, 0.8, 'ground'],
                  [169, 120, -1.3, 'ground'], [-186, -56, 4.3, 'ground'], [-133, -162, 4.3, 'ground'],
                  [-128, -167, 4.5, 'ground']],
        # The ramps from the underpass up to the platforms are drawn in two parts: 13-15 m with level=-1 and
        # incline=up (two side by side at each ramp, meeting where the long part starts), then 27-31 m with
        # level=-1;0. That put the whole climb on the long part (16-19 %). One of the two short parts and the long
        # part become one way with level=-1;0 (same nodes): the climb runs over the whole ramp (42-45 m, about 12 %).
        # The other short part, 3 m beside it from the same corridor of the underpass, is left out. Where the parts
        # meet, OSM uses one node for the ramp and for the edge of the opening in the platform above it (the inner
        # ring of the platform), which tied the ramp to the platform's level there: the new way has its own node.
        # The bridge of Gürtelstrasse with its footway (ways 24628872, 485085781: level=1) starts on the street at
        # about +5 m on both sides and crosses the RhB tracks at the height of the deck; without the level it climbs
        # from the street to the deck's stairs instead of starting at +8.2 m. The stairs from Gürtelstrasse up to the
        # deck (way 1412157969, level=0;2) and from the street south of the deck up to the bridge's footway (way
        # 1158517318, level=0;1) start on the street at +4-5 m, not at level 0: no level either.
        # The stairs in the tower at the north end of the deck (ways 853333138, 853333139: level=0;1 and 1;2, 2-3 m
        # long, from the platform 8 m up) are a sketch beside its lift (node 7959937129, level 0;2): left out, the lift
        # stays.
        'osm_edits': [
            *[op for short, other, long, nodes in (
                (853814450, 853814448, 244966418, [7963558424, 7963558420, [-40.62, 22.79], 2522336718]),
                (853814429, 853814428, 244966427, [7963555281, 7963555280, [-31.4, 11.08], 2522336711]),
                (853814421, 853814420, 244966425, [7963555266, 7963555265, [-21.48, -1.2], 2522336701]),
                (853814413, 853814412, 244966407, [7963555251, 7963555250, [-11.55, -14.07], 2522336698]),
                (853814405, 853814404, 244966431, [7963555235, 7963555234, 11886989212, 2522336692]))
              for op in (['drop', short], ['drop', long],
                         ['way', nodes, {'highway': 'footway', 'incline': 'up', 'indoor': 'yes', 'layer': '-1',
                                         'level': '-1;0', 'wheelchair': 'yes'}],
                         ['drop', other])],
            *[['tags', 'way', w, {'level': None}] for w in (24628872, 485085781, 1412157969, 1158517318)],
            ['drop', 853333138],
            ['drop', 853333139],
            # The stands of the Postautostation (K-Q and R-X, nodes with public_transport=platform on the deck) stand
            # in two rows that OSM joins to no path; the deck's two walkways cross both rows, 1-4 m from stands R, K
            # and O. Those three go into the walkways, and a path along each row joins its stands, so every stand is
            # where OSM and ATLAS have it (else they were put on the nearest path, up to 30 m away, some on the bus
            # ramp from Gürtelstrasse).
            ['drop', 853333136],
            ['way', [7962456268, 7962456269, 12977273941, 7959937100, 12977273928, 7962456261, 7959937102, 7962477005,
                     9524542473, 7962477004, 7962477003, 7959937121, 7959937128],
             {'covered': 'yes', 'highway': 'footway', 'layer': '2', 'level': '1', 'surface': 'concrete',
              'wheelchair': 'yes'}],
            ['drop', 1033853777],
            ['way', [6051245155, 12977273932, 9524542473],
             {'covered': 'yes', 'highway': 'footway', 'layer': '2', 'level': '1', 'surface': 'concrete',
              'wheelchair': 'yes'}],
            ['way', [12977273928, 12977273929, 12977273930, 12977273931, 12977273932, 12977273933, 12977273934],
             {'highway': 'footway', 'layer': '2', 'level': '1'}],
            ['way', [12977273941, 12977273940, 12977273939, 12977273938, 12977273937, 6051245155, 12977273936,
                     12977273935],
             {'highway': 'footway', 'layer': '2', 'level': '1'}],
            # The covered ramp from the east end of the underpass up to Ottostrasse (way 1225923198, level=-1;0) is
            # drawn from the underpass end with incline=down, so its top came out at the underpass; the street at
            # its east end is at 585.9 m (swisstopo). It climbs eastwards. Its foot is 6 m from the end of the
            # underpass's corridor (way 854138916) with no path between them, only a pavement (way 1418231663) that
            # tied it to the street; that pavement's piece to the ramp is the corridor's last 6 m.
            ['tags', 'way', 1225923198, {'incline': 'up'}],
            ['drop', 1418231663],
            ['way', [13033188017, 13033188018], {'footway': 'sidewalk', 'highway': 'footway'}],
            ['way', [6167219578, 2338164228], {'highway': 'footway', 'indoor': 'yes', 'layer': '-1', 'level': '-1',
                                               'tunnel': 'yes', 'wheelchair': 'yes'}],
            # The footway along the west side of the deck (way 1187687463, on the ground at about +4.3 m) ends on a
            # corner of the outline of the Postautostation (way 422657319, level=2, on the deck 4 m above): that
            # node tied the ground to the deck. Its last point is the same place, not the outline's node.
            ['drop', 1187687463],
            ['way', [11028421183, 13033941342, 11028421184, 11028421185, 11028421186, 11028421187, 11028421188,
                     [-146.3, -60.4]], {'highway': 'footway', 'surface': 'asphalt'}],
            # The corridor into the house west of Gürtelstrasse (way 1238154940, level=0) is that house's ground
            # floor, on the street 2.8 m above the station's level 0: no level.
            ['tags', 'way', 1238154940, {'level': None}],
            # The door of the café Fresh Side (node 6191620546) is tagged entrance=yes: not a way into the station.
            ['tags', 'node', 6191620546, {'entrance': None}],
        ],
        'entrances': [
            ['Bahnhofplatz (station building)', -24, -51, 0],
            ['Gürtelstrasse (north underpass)', -47, 67, 0],
            ['Ottostrasse (east underpass)', 137, -33, 0],
            ['Gürtelstrasse (Postautostation)', -191, -91, 1],
        ],
        'area_names': [[0, 0, -1, 'Underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
    },
    'zollikofen': {
        'name': 'Zollikofen',
        'origin': (7.46278, 47.00145),
        'bbox': (46.9990, 7.4580, 47.0040, 7.4680),
        'extent': (-110, -160, 90, 110),
        # The street underpass under Bernstrasse north of the platforms (way 147873585, with stairs up to its
        # pavements) is not part of the station.
        'extent_cut': [(-40, 48, 12, 110)],
        # The SBB platforms 1 and 2/3 and the RBS platforms 21 (the other side of 1) and 22, the bus stop
        # Zollikofen, Bahnhof on Bernstrasse along the west side, and the covered footbridge over all of them at the
        # south end, with stairs, escalators and lifts down to each platform and level ends on the rising ground
        # west and east of the station.
        'uics': ['8504410', '8571392'],
        # Level 0 is the platforms and Bernstrasse, about 560 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 9.12.2026) reads 559.8-560.7 there.
        #   2   +7.2  the footbridge (OSM: stairs and escalators level=0;2, the bridge itself layer=1 without a level):
        #             42-43 steps on each of its four stairs (7.2 m at 17 cm a step). Its west end comes out level on
        #             the ground at 567.1 m (+7.1); its east end goes up 9 steps to the ground at 565.2 m (+5.2).
        'levels': {
            0: (0.0, 'Street level'),
            2: (7.2, 'Footbridge'),
        },
        'level_height': 3.6,
        'spots': [[-80, -44, 7.1, 'ground'], [11, -72, 5.2, 'ground'], [20, -80, 5.2, 'ground'],
                  [-21, 48, 0.0, 'ground']],
        # The bus island south of the station (way 776667472, highway=platform, local_ref=A) is 55 m long; ATLAS has
        # the edges A, C and D along it (C and D 15-35 m south of A), OSM only the one outline with A: it is A, C
        # and D (else C and D were put on the nearest path, 60 m away).
        'osm_edits': [['tags', 'way', 776667472, {'local_ref': 'A;C;D'}]],
        'entrances': [
            ['Bernstrasse (bus stop)', -26, -13, 0],
            ['West side (footbridge)', -80, -44, 2],
            ['East side (footbridge)', 11, -72, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
    },
    'stadelhofen': {
        'name': 'Zürich Stadelhofen',
        'origin': (8.5487, 47.36672),
        'bbox': (47.3632, 8.5425, 47.3702, 8.5550),
        'extent': (-140, -120, 120, 82),
        # The station in its cutting below the Hohe Promenade: the side platform 1 on the station building's side,
        # the island platform 2/3 under the Promenade (Calatrava's deck over it and track 3), the Stadelhofen Passage
        # under the tracks with its shops, and the tram stops on Stadelhoferplatz (Zürich Stadelhofen, Bahnhof A-D).
        # Left out: the streets climbing the hill north-east of the Promenade (up to 30 m above the platforms) and
        # Opernhaus (8576195), a stop of its own south of the square.
        'extent_cut': [(-20, 45, 120, 82), (22, -15, 120, 45), (65, -45, 120, -15)],
        'uics': ['8503003', '8503059'],
        # Level 0 is the surface of the platforms, about 409.5 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 9.12.2026) reads 409.5 at the stop positions of tracks 1 and 2 and
        # 408.5-410.7 on Stadelhoferplatz and the streets south of the station.
        #   -1  -5.9  the Stadelhofen Passage: 34-36 steps on its stairs from both platforms and Stadelhoferplatz
        #             (5.8-6.1 m at 17 cm a step)
        #    1  +8.2  the Promenade over platform 2/3 and track 3: 45-48 steps on its stairs up from the platform
        #             (7.7-8.2 m); the terrain on it reads 417.6-417.9 from end to end
        'levels': {
            -1: (-5.9, 'Stadelhofen Passage'),
            0: (0.0, 'Street level'),
            1: (8.2, 'Promenade'),
        },
        'level_height': 4.0,
        # ATLAS calls Zürich Stadelhofen, Bahnhof a train stop (the Forchbahn starts there); it is the tram stop on the
        # square: OSM has its four platforms A-D with tram=yes, and its three edges without a letter stand 1-4 m from
        # the tram tracks of Stadelhoferstrasse and Kreuzbühlstrasse.
        'modes': {'8503059': 'tram'},
        'modes_from_osm': True,
        'stop_names': [
            [5, -54, 'Zürich Stadelhofen, Bahnhof (Kreuzbühlstrasse)', 'tram'],
            [-52, -25, 'Zürich Stadelhofen, Bahnhof (Stadelhoferstrasse, west)', 'tram'],
            [-27, -37, 'Zürich Stadelhofen, Bahnhof (Stadelhoferstrasse)', 'tram'],
        ],
        # swisstopo terrain (as above) relative to the platforms (409.5 m): Schanzengasse climbs from Stadelhoferplatz
        # to its bridge over the tracks (+4.5 at its west end, the Promenade at its east end); the streets and paths
        # on the hill above the Promenade (Olgastrasse, Schanzengasse, the Falkenweg)
        'spots': [[-87, -4, 0.1, 'ground'], [-70, 10, 2.1, 'ground'], [-59, 21, 3.8, 'ground'],
                  [-51, 18, 4.5, 'bridge'],
                  [-18, 37, 8.5, 'ground'], [6, 18, 10.0, 'ground'], [37, -5, 12.3, 'ground'],
                  [39, -1, 12.4, 'ground'], [61, -14, 14.2, 'ground'], [100, 15, 19.1, 'ground'],
                  [127, 46, 21.1, 'ground'], [82, 112, 24.8, 'ground'], [-48, 99, 13.6, 'ground'],
                  [-62, 114, 14.8, 'ground'], [-7, 118, 30.3, 'ground'], [49, 64, 28.2, 'ground'],
                  [148, -97, 8.6, 'ground'], [45, -90, 2.8, 'ground'], [9, -39, 1.2, 'ground'],
                  [0, -50, 1.1, 'ground'], [-10, -60, 0.9, 'ground']],
        'osm_edits': [
            # The Falkenweg's footbridge (way 4394264) crosses tracks 1 and 2 at the south end of the station from
            # its landing (way 39239532) up to the Promenade. The 16 steps from the path above the landing (way
            # 4394263) are drawn with incline=down, which put the landing 0.5 m above the platforms and the bridge
            # over the tracks at 2 m; they go up to it: the landing is 5.9 m up, the bridge climbs 2.3 m in 24 m.
            ['tags', 'way', 4394263, {'incline': 'up'}],
            # The south exit of the Passage (way 88693700, 16 steps, 15 m long) climbs from the Passage (-5.9) to
            # the street at 410.6 m (+1.1): 7 m, about 40 steps. Without the count its rise comes from its ends.
            ['tags', 'way', 88693700, {'step_count': None}],
            # Schanzengasse comes off its bridge onto the Promenade's north end, which is a deck over platform 2/3:
            # its pavements there (ways 1413032532, 1420176751, the first 9 m of 1157465032) and the street (way
            # 1157465023) lie over the platform in plan and were put on it. They are on the Promenade (terrain
            # 417.7-418.2 m, +8.2 to +8.7).
            ['tags', 'way', 1413032532, {'level': '1'}],
            ['tags', 'way', 1420176751, {'level': '1'}],
            ['tags', 'way', 1157465023, {'level': '1'}],
            ['drop', 1157465032],
            ['way', [10764088692, 10764109015, 10764109014, 10764109017, 10764109013],
             {'footway': 'sidewalk', 'highway': 'footway', 'level': '1', 'surface': 'asphalt'}],
            ['way', [10764109013, 10764109012, 10764109016, 9706251692, 10764109011, 10764109009, 10764109010,
                     10764109008, 10764109033, 10764109032, 10764109029, 10764109030, 10764109028, 10764109027,
                     10764109031, 10764109026, 10764109023, 10764109025, 10764109022, 10764109024, 10764109021,
                     11063155753, 11063155750, 11063155751, 10764109020, 10764109019],
             {'footway': 'sidewalk', 'highway': 'footway', 'surface': 'asphalt'}],
        ],
        'entrances': [
            ['Stadelhoferplatz (station building)', -27, -22, 0],
            ['Stadelhoferpassage (Stadelhoferstrasse)', -90, 45, 0],
            ['Schanzengasse (Promenade)', -31, 36, 1],
            ['Falkenweg (footbridge)', 9, -39, 0],
        ],
        'area_names': [[-20, 10, -1, 'Stadelhofen Passage']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
    },
    'hardbruecke': {
        'name': 'Zürich Hardbrücke',
        'origin': (8.51727, 47.38518),
        'bbox': (47.3815, 8.5110, 47.3890, 8.5235),
        'extent': (-175, -80, 180, 100),
        # The station under the Hardbrücke, the road bridge that crosses the tracks south-south-west to north-north-
        # east: platform 1, the island platform 2/3 and platform 4 (OSM draws them up to 320 m long, west-north-west
        # to east-south-east), the stairs and lifts from each of them up to the bridge, where the trams and buses stop
        # (Zürich Hardbrücke, Bahnhof), the underpass below the bridge, the west underpass and the Gleisbogen path on
        # the north side. Left out: the bridge beyond the tracks (the Geroldrampe, Hardplatz).
        'uics': ['8503020', '8591060'],
        # Level 0 is the surface of platforms 1 and 4 and the Gleisbogen north of the tracks, about 404.9 m above sea
        # level: swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch, 9.12.2026) reads 404.7-405.0
        # there and 403.9-404.8 on tracks 1 and 4. The island 2/3 lies 0.3-1.5 m higher (tracks 2 and 3: 404.7-404.9
        # west of the bridge, 405.5-406.6 east of it), not a storey: one level with the other platforms here.
        #   -1  -4.9  the underpasses: 29 steps on the stairs down from platform 1 (4.9 m at 17 cm a step), 22 + 5
        #             on its west stairs, 24 from the Gleisbogen (404.4 m) to the west underpass
        #    1 +11.0  the Hardbrücke: 31 steps from platforms 1 and 4 to the landings of their stairs, 33-34 more to
        #             the bridge (10.9-11.1 m); the island's stairs climb it in one flight of 18-20 m
        'levels': {
            -1: (-4.9, 'Underpasses'),
            0: (0.0, 'Street level'),
            1: (11.0, 'Hardbrücke'),
        },
        'level_height': 4.0,
        # OSM counts the bridge as level 2 and the landings halfway up the stairs of platforms 1 and 4 as level 1
        # (no lift stops there): the bridge is level 1 here and the landings 0.5, between the platforms and the bridge.
        'level_map': {'1': '0.5', '2': '1'},
        'osm_edits': [
            # The island platform 2/3 (way 47122091) and its tracks 2 and 3 are level=1 in OSM, the platforms 1 and
            # 4 level=0, and level 1 is also the landings of the stairs of platforms 1 and 4, 5.3 m up. The island is
            # not on them (terrain above): its stairs to the bridge (ways 107104805, 107104787) and its lifts were
            # drawn from level 1 as well. The island, its tracks, stop positions, paths, stairs and lifts on level 0:
            ['tags', 'way', 47122091, {'level': '0'}],
            ['tags', 'way', 15460894, {'level': '0'}],
            ['tags', 'way', 47122090, {'level': '0'}],
            ['tags', 'way', 1372093264, {'level': '0'}],
            ['tags', 'way', 1372093265, {'level': '0'}],
            ['tags', 'node', 29542844, {'level': '0'}],
            ['tags', 'node', 1231420433, {'level': '0'}],
            ['tags', 'node', 1231420529, {'level': '0'}],
            ['tags', 'node', 1231420440, {'level': '0'}],
            ['tags', 'way', 107104786, {'level': '0'}],
            ['tags', 'way', 107104796, {'level': '0'}],
            ['tags', 'way', 107104798, {'level': '0'}],
            ['tags', 'way', 107104804, {'level': '0'}],
            ['tags', 'way', 292828495, {'level': '0'}],
            ['tags', 'way', 292828496, {'level': '0'}],
            ['tags', 'way', 715720642, {'level': '0'}],
            ['tags', 'way', 292675095, {'level': '0'}],
            ['tags', 'way', 292675096, {'level': '0'}],
            ['tags', 'way', 107104805, {'level': '0;2'}],
            ['tags', 'way', 107104787, {'level': '0;2'}],
            ['tags', 'node', 2963891029, {'level': '-1;0;2'}],
            ['tags', 'node', 2963891540, {'level': '0;2'}],
            # The landings of the stairs of platforms 1 and 4 (ways 1245020611, 1245020616, 1245020621, 1245020624)
            # are level=0;1 in OSM, which made them ramps between their two flights: they are on level 1 (0.5 here).
            ['tags', 'way', 1245020611, {'level': '1'}],
            ['tags', 'way', 1245020616, {'level': '1'}],
            ['tags', 'way', 1245020621, {'level': '1'}],
            ['tags', 'way', 1245020624, {'level': '1'}],
            # The ticket machines of the tram and bus stop (ZVV 3029-1 and -2, the stop number of Bahnhof
            # Hardbrücke) stand on the bridge at the tops of the lifts of platforms 1 and 4, not on a landing.
            ['tags', 'node', 7732431358, {'level': '2'}],
            ['tags', 'node', 7732431388, {'level': '2'}],
            # The passage under the bridge between platform 4 and the island (ways 107104808, 1273810883,
            # 1273810884) is level=-1 in OSM like the underpass, but its nodes carry level=-0.5: 10 steps come down
            # from platform 4 to a landing (1.7 m) and 7 more to it (2.9 m in all), and 6 m of stairs (way
            # 1273810881, level=-1) go on down to the underpass, 29 steps below platform 1 (4.9 m). The passage is
            # at -2.9 m (level -0.6) and the landing at -1.7 m (level -0.35), with the island's two stairs down to it
            # (1;-1 in OSM) and the stairs from platform 4 and their landing (0;-1) between them:
            ['tags', 'way', 107104808, {'level': '-0.6'}],
            ['tags', 'way', 1273810883, {'level': '-0.6'}],
            ['tags', 'way', 1273810884, {'level': '-0.6'}],
            ['tags', 'way', 1273810881, {'level': '-1;-0.6'}],
            ['tags', 'way', 107104794, {'level': '-0.6;0'}],
            ['tags', 'way', 107104801, {'level': '-0.6;0'}],
            ['tags', 'way', 1273810890, {'level': '-0.6;-0.35'}],
            ['tags', 'way', 1273810885, {'level': '-0.35'}],
            ['tags', 'way', 1273810886, {'level': '-0.35'}],
            ['tags', 'way', 30582600, {'level': '-0.35;0'}],
            ['tags', 'way', 107104807, {'level': '-0.35;0'}],
            # The west stairs of platform 1 come down 22 steps (way 1273810874) to a landing in the underpass and 5
            # more (way 1273810880) to its floor; those of platform 4, across the underpass, the same way (ways
            # 1273810873 and 1273810875, no count). OSM has the landings on level -1 with the floor, which made the
            # 5 steps flat: they are 0.85 m up, at -4.0 m (level -0.8).
            ['tags', 'way', 1273810874, {'level': '-0.8;0'}],
            ['tags', 'way', 1273810879, {'level': '-0.8'}],
            ['tags', 'way', 1273810880, {'level': '-1;-0.8'}],
            ['tags', 'way', 1273810877, {'level': '-0.8'}],
            ['tags', 'way', 1273810875, {'level': '-1;-0.8'}],
            ['tags', 'way', 1273810873, {'level': '-0.8;0'}],
            # The west end of the island: a lift (node 2963882031, -1;0;1 in OSM) and two flights of stairs (12 m
            # and 7 m, ways 292827791 and 493863144) go down from the island to the west underpass, with a landing
            # between them on level 0 in OSM. OSM runs that landing on as a path on level 0 across tracks 1-4 to
            # platforms 1 and 4 (ways 493863146, 292675125, 292675118): with platforms 1 and 4 on level 0 that
            # crosses the tracks at their height (terrain 404.7-404.8 m all across the west end), and SBB has every
            # platform here reached without crossing tracks; the west underpass on level -1 runs under them. The
            # crossing is left out; the landing lies halfway between the island and the underpass (level -0.5), and
            # the lift stops at the two of them.
            ['drop', 493863146],
            ['drop', 292675125],
            ['drop', 292675118],
            ['drop', 292827936],
            ['way', [4857319781, 12598615895, 2962159356], {'highway': 'footway', 'level': '-0.5', 'lit': 'yes',
                                                             'surface': 'asphalt', 'tunnel': 'yes'}],
            ['tags', 'way', 292827791, {'level': '-0.5;0'}],
            ['tags', 'way', 493863144, {'level': '-1;-0.5'}],
            ['tags', 'node', 2963882031, {'level': '-1;0'}],
        ],
        'entrances': [
            ['Hardbrücke (tram and bus stops)', -8, 5, 1],
            ['Gleisbogen (north side)', -2, 44, 0],
            ['Gleisbogen (west underpass)', -71, 68, 0],
        ],
        'area_names': [[-10, 15, -1, 'Underpass'], [-84, 50, -1, 'West underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'enge': {
        'name': 'Zürich Enge',
        'origin': (8.5307, 47.36402),
        'bbox': (47.3605, 8.5245, 47.3675, 8.5370),
        'extent': (-95, -160, 115, 155),
        # the hillside south-west of the platforms (the Kantonsschule's grounds, up to 12 m above them)
        'extent_cut': [(-95, -160, -28, 12), (-28, -160, -14, -40), (-14, -160, 0, -100)],
        # The station below the slope of the Enge hill: the side platforms 1 and 2 (OSM draws them up to 300 m long,
        # north-north-west to south-south-east), the station building and Tessinerplatz with its tram stops (Zürich
        # Enge, Bahnhof) on the east side, at the level of the platforms, the two underpasses, the Grütlistrasse on
        # the hillside west of the tracks and the Bederstrasse bridge over the north end with its tram and bus stops
        # (Zürich Enge, Bahnhof/Bederstrasse). Left out: the third edge of that stop, 190 m west, and the hillside
        # south-west of the platforms.
        'uics': ['8503010', '8591058', '8591059'],
        # Level 0 is the surface of the platforms and Tessinerplatz, about 409.3 m above sea level: swisstopo terrain
        # (swissALTI3D, height service of api3.geo.admin.ch, 9.12.2026) reads 409.4-409.5 on the platforms and
        # 409.0-409.5 on Tessinerplatz and the streets east of the station.
        #   -1  -4.4  the underpasses: 26 steps on their stairs from both platforms (4.4 m at 17 cm a step), 24 from
        #             the station building
        #    1  +5.0  Bederstrasse and its bridge over the tracks: 26 steps up from the north end of platform 2 to
        #             its west end and 29 from platform 1 to its east end (4.4-4.9 m; terrain 413.7-414.1 at the ends
        #             of the bridge), 32 from platform 2 to Grütlistrasse (5.4 m; terrain 413.9-415.4 there)
        'levels': {
            -1: (-4.4, 'Underpasses'),
            0: (0.0, 'Street level'),
            1: (5.0, 'Bederstrasse'),
        },
        'level_height': 4.0,
        # swisstopo terrain (as above) relative to the platforms (409.3 m): Grütlistrasse and the streets on the
        # hillside west of the tracks climb from +5 at the Bederstrasse to +8; Bederstrasse east of the bridge falls
        # to Tessinerplatz
        'spots': [[-40, 40, 6.1, 'ground'], [-45, 60, 5.9, 'ground'], [-60, 0, 8.0, 'ground'],
                  [-54, -22, 7.8, 'ground'], [-53, -27, 7.1, 'ground'], [-69, 27, 6.1, 'ground'],
                  [-67, 21, 7.2, 'ground'], [-20, -60, 7.0, 'ground'], [-52, 87, 4.4, 'ground'],
                  [0, 80, 4.8, 'ground'], [-4, 92, 4.8, 'ground'], [20, 78, 4.0, 'ground'], [10, 110, 3.4, 'ground']],
        'entrances': [
            ['Tessinerplatz (station building)', 45, 20, 0],
            ['Bederstrasse (bridge)', -15, 65, 1],
            ['Grütlistrasse (west side)', -36, 40, 1],
        ],
        'area_names': [[-10, 45, -1, 'North underpass'], [12, -38, -1, 'South underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'wiedikon': {
        'name': 'Zürich Wiedikon',
        'origin': (8.52199, 47.37247),
        'bbox': (47.3690, 8.5160, 47.3760, 8.5285),
        'extent': (-140, -150, 195, 130),
        # The station in its cutting between Seebahnstrasse and the tracks to the freight yard: platform 1 and the
        # island platform 2/3 (OSM draws them 320 m long, north-west to south-east), the station building over
        # their south-east ends with a lift down to each, the stairs at their north-west ends, and the tram and bus
        # stops round the station building (Zürich Wiedikon, Bahnhof). Left out: Kalkbreite/Bahnhof Wiedikon
        # (8591218), a stop of its own 140-260 m north-west.
        'uics': ['8503011', '8573710'],
        # Level 0 is the street round the station, about 413.0 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 9.12.2026) reads 412.7-413.2 on Seebahnstrasse, Birmensdorferstrasse
        # and at the station building, 412.3-412.8 at the north-west end.
        #   -1  -7.1  the platforms: 31 + 11 and 35 steps on the stairs down from the station building, 41 and 42 at
        #             the north-west end (7.0-7.1 m at 17 cm a step); the terrain reads 405.3-406.2 on the track bed
        'levels': {
            -1: (-7.1, 'Platforms'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # The stairs in the station building: 31 steps up from platform 2/3 (way 111021516) and 35 from
            # platform 1 (way 46153023) to one landing, and 11 more from there to the street (way 922906896), each
            # level=-1;0 in OSM. That put the landing on the street and the top of the 11 steps back down on the
            # platforms, and the street round the station building with it. The landing is 11 steps (1.9 m) below
            # the street, level -0.26:
            ['tags', 'way', 111021516, {'level': '-1;-0.26'}],
            ['tags', 'way', 46153023, {'level': '-1;-0.26'}],
            ['tags', 'way', 922906896, {'level': '-0.26;0'}],
            # The lifts from platform 1 and platform 2/3 (nodes 8567360661, 8567360662, indoor=yes) come up in the
            # station building (way 505594242) next to the top of those stairs, which a footway (way 603349774)
            # joins to the street; OSM draws no path from the lifts to it (10 m and 9 m):
            ['way', [8567360661, 8567360663], {'highway': 'footway', 'indoor': 'yes', 'level': '0'}],
            ['way', [8567360662, 8567360663], {'highway': 'footway', 'indoor': 'yes', 'level': '0'}],
        ],
        'entrances': [
            ['Station building', 128, -103, 0],
            ['North-west stairs', -112, 110, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'wipkingen': {
        'name': 'Zürich Wipkingen',
        'origin': (8.529, 47.39193),
        'bbox': (47.3885, 8.5230, 47.3955, 8.5350),
        'extent': (-90, -160, 120, 185),
        # Dammstrasse down towards the Letten (12 m below the platforms) and Röschibachplatz west of Nordbrücke
        'extent_cut': [(-90, -160, -63, -100), (-90, 118, 30, 185)],
        # The station on the embankment between the Letten and the Wipkingen tunnel: the side platforms 1 and 2 (OSM
        # draws them 300 m long, south-south-west to north-north-east), the underpass through the embankment at
        # their south ends from Dammstrasse, with a lift to platform 1 and a ramp to platform 2, and the lifts and
        # stairs at their north ends up to Nordbrücke and Röschibachplatz over the tunnel portal, where the buses
        # stop (Zürich Wipkingen, Bahnhof). Left out: Dammstrasse south of the platforms and Röschibachplatz.
        'uics': ['8503015', '8591066'],
        # Level 0 is the surface of the platforms at the stops, about 423.0 m above sea level: swisstopo terrain
        # (swissALTI3D, height service of api3.geo.admin.ch, 9.12.2026) reads 422.8-423.4 there. The platforms climb
        # with the tracks, from 421.3-421.5 at their south ends to 424.4-424.5 at their north ends; the model draws
        # them flat at the height of the stops.
        #   -1  -5.0  Dammstrasse at the underpass and the underpass itself: terrain 417.9-418.0 m on Dammstrasse
        #             (3.3-3.5 m below the south ends of the platforms; no steps counted in OSM)
        #    1  +8.3  Nordbrücke and Röschibachplatz over the tunnel portal: terrain 430.8-431.3 (6.8 m above the
        #             north ends of the platforms)
        'levels': {
            -1: (-5.0, 'Underpass'),
            0: (0.0, 'Platforms'),
            1: (8.3, 'Nordbrücke'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # OSM gives platform 2 level=0, platform 1 none, and the lift at the south end of platform 1 (node
            # 13226489691) level=0;1, from the path to Dammstrasse up to the platform; the underpass, its stairs and
            # its ramp have no level. Dammstrasse lies 3.3-3.5 m below the platforms there (terrain above) and the
            # underpass opens onto it: platform 1 on level 0, the lift -1;0, the path from Dammstrasse (way
            # 1441498653), the underpass (ways 1441498654, 1441498662, 1449997676, 1441498659) on level -1, and
            # the stairs to platforms 1 and 2 (ways 1441498656, 1441498660) and the 58 m ramp to platform 2 (way
            # 1441498655) between them.
            ['tags', 'way', 1441498663, {'level': '0'}],
            ['tags', 'node', 13226489691, {'level': '-1;0'}],
            ['tags', 'way', 1441498653, {'level': '-1'}],
            ['tags', 'way', 1441498654, {'level': '-1'}],
            ['tags', 'way', 1441498662, {'level': '-1'}],
            ['tags', 'way', 1449997676, {'level': '-1'}],
            ['tags', 'way', 1441498659, {'level': '-1'}],
            ['tags', 'way', 1441498656, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 1441498660, {'level': '-1;0'}],
            ['tags', 'way', 1441498655, {'level': '-1;0'}],
            ['tags', 'way', 1441498657, {'level': '0'}],
            # The lifts at the north ends of the platforms (nodes 13299292386, 12120602754) have no level in OSM:
            # each joins its platform (ways 1449998912, 1449998913) to the pavement of Nordbrücke (ways 1449998911,
            # 1308851333); so do the stairs beside them (ways 361496054, 1308851332).
            ['tags', 'node', 13299292386, {'level': '0;1'}],
            ['tags', 'node', 12120602754, {'level': '0;1'}],
            ['tags', 'way', 1449998912, {'level': '0'}],
            ['tags', 'way', 1449998913, {'level': '0'}],
            ['tags', 'way', 1449998911, {'level': '1'}],
            ['tags', 'way', 1308851333, {'level': '1'}],
            ['tags', 'way', 361496054, {'level': '0;1'}],
            ['tags', 'way', 1308851332, {'level': '0;1'}],
        ],
        # swisstopo terrain (as above) relative to the platforms (423.0 m): Dammstrasse climbs along the embankment
        # from the Letten to the level of the platforms at the stops; Röschibachplatz and the streets round the
        # tunnel portal
        'spots': [[-83, -157, -11.9, 'ground'], [-71, -133, -9.9, 'ground'], [-42, -71, -5.1, 'ground'],
                  [-37, -62, -4.3, 'ground'], [-9, 6, -0.1, 'ground'], [5, 45, 1.0, 'ground'],
                  [19, 87, 2.4, 'ground'], [12, 126, 5.2, 'ground'], [7, 125, 5.1, 'ground'],
                  [-44, 147, 4.0, 'ground'], [12, 173, 7.3, 'ground'], [37, 161, 8.0, 'ground'],
                  [44, 176, 7.8, 'ground'], [82, 140, 7.4, 'ground'], [76, 109, 6.3, 'ground'],
                  [15, 114, 4.4, 'ground'], [23, 112, 2.2, 'ground'], [30, 109, 1.7, 'ground'],
                  [60, -60, 4.1, 'ground'], [30, -80, 3.4, 'ground'], [80, 0, 5.3, 'ground'],
                  [100, 60, 5.9, 'ground'], [-60, -20, -1.9, 'ground'], [-80, -50, -2.8, 'ground']],
        'entrances': [
            ['Dammstrasse (underpass)', -42, -71, -1],
            ['Nordbrücke (north end)', 46, 157, 1],
        ],
        'area_names': [[-28, -77, -1, 'Underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'tiefenbrunnen': {
        'name': 'Zürich Tiefenbrunnen',
        'origin': (8.56195, 47.34982),
        'bbox': (47.3460, 8.5560, 47.3530, 8.5685),
        'extent': (-180, -175, 115, 155),
        # the hillside east of Seefeldstrasse (up to 9 m above the platforms), keeping the street's pavement
        'extent_cut': [(94, -100, 115, -40), (60, -40, 115, 10), (31, 10, 115, 60), (2, 60, 115, 100),
                       (-20, 100, 115, 155)],
        # The station between the lake shore and the hillside of Riesbach: platform 1 on the side of the station
        # building and the lake and the island platform 2/3 (OSM draws them 320 m long, north-west to south-east),
        # the underpass from the lake side to Seefeldstrasse on the hillside with a ramp down from each platform,
        # and the tram loop and the bus stops on the lake side (Zürich Tiefenbrunnen, Bahnhof). Left out: the boat
        # landing (Zürich Tiefenbrunnen (See), 8505332), a stop of its own on the lake.
        'uics': ['8503004', '8576182'],
        # Level 0 is the surface of the platforms and the streets on the lake side, about 408.2 m above sea level:
        # swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch, 9.12.2026) reads 407.8-408.7 there and
        # 408.3 on Seefeldstrasse at the east end of the underpass.
        #   -1  -4.2  the underpass: 24 and 26 steps on its stairs from the lake side, 24 from the island and up to
        #             Seefeldstrasse (4.1-4.4 m at 17 cm a step)
        'levels': {
            -1: (-4.2, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        # ATLAS edges that OSM and SBB contradict: a fourth train edge, 39, on platform 1 70 m south-east of edge 1
        # (OSM has no track or stop position 39, SBB's list of platforms, data.sbb.ch "perron", only 1 and 2/3), and
        # two edges of the tram and bus stop away from its stops, one on train platform 1 and one between track 3
        # and Seefeldstrasse above the east end of the underpass: no bus or tram stop, platform or tram track within
        # 10 m of either; the stop's six stop positions in OSM are all on the lake side. Left in, a route "to the tram"
        # would end on a train platform.
        'skip_edges': [['8503004', 17, -52, 'no track, stop position or platform 39 in OSM or in SBB\'s list'],
                       ['8576182', -48, 63, 'a tram and bus edge on train platform 1'],
                       ['8576182', -14, 61, 'a tram and bus edge with no stop, platform or tram track near it']],
        'osm_edits': [
            # The platforms are multipolygons with the stairwells as holes; the underpass (way 79298847, layer=-1)
            # and the ramps down to it from the platforms (ways 79227445, 78605536, incline=down) have no level.
            ['tags', 'way', 79298847, {'level': '-1'}],
            ['tags', 'way', 79227445, {'level': '0;-1'}],
            ['tags', 'way', 78605536, {'level': '0;-1'}],
            # The lift at the east end of the underpass (node 11933833486, no level, on no way) opens 2 m from the
            # pavement of Seefeldstrasse (way 563070379, whose nearest node is 10 m away): a path from its door
            # onto the pavement
            ['tags', 'node', 11933833486, {'level': '-1;0'}],
            ['node', 'lift_top', -9.6, 69.0],
            ['way', [11933833486, 'lift_top'], {'highway': 'footway', 'level': '0'}],
            ['way', [5426983679, 'lift_top', 8764755184], {'highway': 'footway', 'footway': 'sidewalk', 'level': '0'}],
        ],
        'entrances': [
            ['Lake side (tram and bus stops)', -60, 20, 0],
            ['Seefeldstrasse (east end of the underpass)', -1, 60, 0],
        ],
        'area_names': [[-50, 48, -1, 'Underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'altstetten': {
        'name': 'Zürich Altstetten',
        'origin': (8.4893, 47.3917),
        'bbox': (47.3875, 8.4810, 47.3955, 8.4975),
        'extent': (-230, -210, 210, 135),
        # The station west of the city: the side platform 2 on the south side with the station building, the island
        # platforms 3/4 and 6/7 (all about 320-375 m long, west-north-west to east-south-east), the underpass under the
        # tracks from the station building and Altstetterplatz to Altstetten Nord (stairs and a lift to each platform),
        # the buses of Altstetten, Bahnhof round the station building and on Altstetterstrasse and of Bahnhof N on the
        # north side (Hohlstrasse), and the foot and cycle tunnel at the west end (Vulkanstrasse).
        'uics': ['8503001', '8591056', '8591057'],
        # OSM has no outline nor any edge for the island platforms 3/4 and 6/7 (its only train platform is 2). Their
        # outlines come from the cadastral survey (Amtliche Vermessung Kanton Zürich, Einzelobjekte, Art Bahnsteig:
        # 2,803 and 3,132 m2; SBB's platform data gives 2,683 and 3,014 m2), each named by the SBB kerb lines (BehiG
        # stop-edge points, data.sbb.ch) that run along it: tracks 3 and 4, 6 and 7 (tools/station3d_av.py
        # --platforms, platform_outlines.geojson).
        # Level 0 is the surface of the platforms and the streets round the station, about 398.9 m above sea level:
        # the height ATLAS gives the station (398.9), and swisstopo terrain (swissALTI3D, height service of
        # api3.geo.admin.ch, 10.12.2026) reads 398.5-399.5 on the track bed and the streets round it: flat.
        #   -1  -5.4  the underpass: 31 and 32 steps on its stairs from the platforms and from platform 2 (5.3-5.4 m at
        #             17 cm a step); 34 to Altstetten Nord (5.8 m)
        # The foot and cycle tunnel at the west end (Vulkanstrasse) is not as deep, though OSM gives it level=-1 too:
        # its stairs to the north side have 23 steps (3.9 m), and terrain reads 395.5 m (-3.4 m) at both its portals,
        # where its open ramps reach it. Its paths lose their level (osm_edits) and slope with their heights (spots):
        # -3.9 in the tunnel and its side passages. Its ramps up to the west ends of the island platforms are 26 m
        # long in OSM: 15 %, not step-free (the lifts of the underpass are).
        'levels': {
            -1: (-5.4, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        # ATLAS calls both bus stop ids trams; OSM has the edges F and G (Bahnhof) and K and L (Bahnhof N) as tram
        # platforms (tram=yes) and A-D and M as bus stops
        'modes_from_osm': True,
        'entrances': [
            ['Station building (Altstetterplatz)', 0, -45, 0],
            ['Altstetten Nord (Hohlstrasse)', 0, 60, 0],
        ],
        'area_names': [[-15, 5, -1, 'Underpass']],
        # The streets and squares south of the station (Altstetterplatz, Altstetterstrasse, the bus stops round the
        # station building) are level with the platforms (terrain 398.7-399.0, see above); without these the builder
        # put them on the underpass's level from the ramps of its south exit
        'ground': [[0, -100, 0], [-60, -130, 0], [-150, -120, 0], [-200, -160, 0], [60, -120, 0], [150, -150, 0],
                   [-40, -190, 0], [100, -60, 0]],
        'osm_edits': [
            # The way from the west end of platform 2 to the forecourt beside the stairs of the south exit (way
            # 387355820) is tagged level=0;-1: it put its south end on the underpass's level, and the forecourt path
            # it meets there (way 387355701) became a 5.4 m ramp over 4 m. One end is on the outline of platform 2,
            # the other meets the top of the 32-step stairs from the underpass (level 0) and the street; 17 m could
            # not climb 5.4 m (32 %): it runs at street level.
            ['tags', 'way', 387355820, {'level': '0', 'layer': None}],
            # The lift EQ8646 between the forecourt and the underpass is tagged level=0;1, but it stands on the outline
            # of the underpass (way 387355688, level -1) at the foot of the south exit, a path of the forecourt reaches
            # it on level 0, and the station's other lifts, EQ8643-8645, all run -1;0: the step-free way in from the
            # south. (Without it the model had none: only the 32 steps.)
            ['tags', 'node', 8085496706, {'level': '-1;0'}],
            # The west tunnel, its side passages, the stairs and the ramps from it up to the island platforms, and its
            # open ramps to the streets (terrain at the south ramp: 395.5, 396.3 and 399.0 m from the portal to its
            # top; at the north ramp 395.5, 396.1 and 397.5 m), all tagged level=-1: without it (see the levels)
            ['tags', 'way', 14845254, {'level': None}], ['tags', 'way', 387352402, {'level': None}],
            ['tags', 'way', 387352408, {'level': None}], ['tags', 'way', 387352409, {'level': None}],
            ['tags', 'way', 387352404, {'level': None}], ['tags', 'way', 387352406, {'level': None}],
            ['tags', 'way', 387352407, {'level': None}], ['tags', 'way', 14845236, {'level': None}],
            ['tags', 'way', 1327951868, {'level': None}], ['tags', 'way', 387352410, {'level': None}],
        ],
        # The west tunnel (see the levels): the 23 steps in the tunnel and its side passages, up to its portals (terrain
        # 0.5 m higher there: the mouth of the ramp), and swisstopo terrain (as above) on its open ramps, relative to
        # the platforms (398.9 m)
        'spots': [[-123.4, 14.4, -3.9, 'bridge'], [-99.5, 73.4, -3.9, 'bridge'],
                  [-115.6, 34.1, -3.9, 'bridge'], [-107.8, 53.0, -3.9, 'bridge'], [-103.8, 62.8, -3.9, 'bridge'],
                  [-102.8, 29.0, -3.9, 'bridge'], [-97.1, 49.0, -3.9, 'bridge'], [-107.4, 64.1, -3.9, 'bridge'],
                  [-122.1, 6.7, -2.6, 'ground'], [-97.0, 79.0, -2.8, 'ground'], [-88.0, 92.0, -1.4, 'ground']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson', 'platform_outlines.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'stettbach': {
        'name': 'Stettbach',
        'origin': (8.59608, 47.39706),
        'bbox': (47.3935, 8.5900, 47.4005, 8.6025),
        'extent': (-125, -175, 115, 205),
        # The S-Bahn station at the east end of the Zürichberg tunnel: the island platform 1/2 below ground (OSM
        # draws it 350 m long, south-south-west to north-north-east; its north end lies in the open cutting past the
        # tunnel portal), the escalators, stairs and lift up into the triangle of the Glattalbahn's tram loop with
        # the tram and bus stops round it (Stettbach, Bahnhof), the covered stairs at the south end (Stettbach Süd),
        # and the stairs and lift at the north end up to the footbridge over the cutting (open since 15.9.2026).
        'uics': ['8503147', '8591065'],
        # Level 0 is the streets and the tram and bus stops round the station, about 439.8 m above sea level:
        # swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch, 9.12.2026) reads 438.8-440.7 there and
        # 440.0 at the top of the escalators.
        #   -1  -8.2  the platform: terrain in the open cutting at its north end reads 431.3-432.1 (19 m escalators
        #             and 17 m stairs from the street, 8 m between their landings)
        'levels': {
            -1: (-8.2, 'Platform'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        # ATLAS calls all of Stettbach, Bahnhof a tram stop: its edges A-E are the bus stops south-west of the tram
        # loop (OSM: bus stop positions and platforms A-E, bus=yes); its edges without a letter are the tram stops.
        # Two of these lie on the Auenweg 100 m west (a farm track and a path, no road, tram track or stop of any
        # kind near them in OSM): left out, else a route "to the tram" ends in the fields.
        'modes_from_osm': True,
        'skip_edges': [['8591065', -102, -25, 'an edge on the Auenweg, a farm track with no road or stop near it'],
                       ['8591065', -115, -23, 'an edge on the Auenweg, a farm track with no road or stop near it']],
        'osm_edits': [
            # The north end counts the floors from the platform: its part of the platform (way 1529727122) is
            # level 0 there, the stairs and lift up from it 0;1 and the footbridge with its paths 1 (1:0 on the
            # two paths down to Sagentobelbachweg). Terrain says the footbridge is at street level: its east end
            # 440.9, Chästrägerweg beyond it 437.9, Sagentobelbachweg 438.4, while the cutting below reads 431.5.
            ['tags', 'way', 1529727122, {'level': '-1'}],
            ['tags', 'way', 1529727123, {'level': '-1;0'}],
            ['tags', 'node', 13982269962, {'level': '-1;0'}],
            ['tags', 'way', 1539354178, {'level': '0'}],
            ['tags', 'way', 1529727127, {'level': '0'}],
            ['tags', 'way', 1529727128, {'level': '0'}],
            ['tags', 'way', 1529727125, {'level': '0'}],
            ['tags', 'way', 1534489222, {'level': '0'}],
            ['tags', 'way', 1534489223, {'level': '0'}],
            ['tags', 'way', 1529727124, {'level': '0'}],
            ['tags', 'way', 1539383119, {'level': '0'}],
            # the path along the middle of the platform from the foot of the stairs at (13, 43) to its north end
            # (way 1534489221, no level) shares three nodes with the tram loop and two footways on the street above
            # the tunnel (ways 74441352, 390815823, 955226944): drawn again on the platform's level without them
            ['drop', 1534489221],
            ['way', [13943045482, [28.4, 84.7], [24.1, 72.6], [19.6, 60.2], 3906444468],
             {'highway': 'footway', 'level': '-1'}],
        ],
        'entrances': [
            ['Bahnhof Stettbach (tram and bus stops)', 2, 10, 0],
            ['Stettbach Süd (south stairs)', -27, -92, 0],
            ['Chästrägerweg (north footbridge)', 97, 162, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'wollishofen': {
        'name': 'Zürich Wollishofen',
        'origin': (8.53371, 47.34823),
        'bbox': (47.3462, 8.5314, 47.3496, 8.5358),
        'extent': (-130, -175, 110, 100),
        # The station on the left shore of the lake: the island platform 3/4 (OSM draws it 320 m long, north to south)
        # between the side platforms 2 and 6, the underpass under the tracks at its south end from the Seestrasse side
        # to Mythenquai, with stairs and a ramp down from each side and from the island, the buses on both sides
        # (Bahnhof on the Seestrasse side, Bhf/Werft on Mythenquai) and the tram terminus Bhf/Staubstrasse 100 m
        # south-west on Seestrasse.
        'uics': ['8503009', '8502495', '8591080', '8591081'],
        # Level 0 is the surface of the platforms and the streets round them: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 409.8 m on the island, 409.0-409.5 on the Seestrasse side
        # and 408.3-409.0 on the Mythenquai side, within 1.5 m of it.
        #   -1  -4.2  the underpass: 25 steps down from the island (4.25 m at 17 cm a step); 18 from Mythenquai, which
        #             lies 0.8-1.5 m below the platforms (4.1-4.6 m), and 19 from the Seestrasse side, 0.3-0.4 m below
        #             them (3.6-3.7 m): sure to half a metre
        'levels': {
            -1: (-4.2, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # The 4 m footway (way 1172017970, level=0;-1, no incline) from the east end of the underpass (node
            # 103102339) to the foot of the switchback ramp up to Mythenquai (way 426519640, 0;-1, 35 m): it took the
            # whole climb (4.2 m over 4 m) and left the ramp flat. The ramp's top joins the pavement (way
            # 1172017969, terrain 408.2-409.0 m); the footway is the floor of the underpass.
            ['tags', 'way', 1172017970, {'level': '-1'}],
            # The pavement of Mythenquai at the stairs (18 steps, way 11563182) and at the tops of the two ramps
            # (ways 741279506 and 426519640) lies 0.8-1.0 m below the platforms (terrain 408.8-409.0 m), where OSM has
            # level 0: level -0.2 (0.84 m), and so does the pavement along it (way 1172017968, terrain 408.8-409.0 m from
            # 120 m south to 70 m north of the stairs), the path from the U-shaped ramp to it (way 1172017969) and the
            # path from it to platform 6 (way 111594614), which climbs the 0.84 m at the platform's edge.
            ['tags', 'way', 11563182, {'level': '-1;-0.2'}],
            ['tags', 'way', 741279506, {'level': '-1;-0.2'}],
            ['tags', 'way', 426519640, {'level': '-1;-0.2'}],
            ['tags', 'way', 1172017971, {'level': '-0.2'}],
            ['tags', 'way', 1172017968, {'level': '-0.2'}],
            ['tags', 'way', 1172017969, {'level': '-0.2'}],
            ['tags', 'way', 111594614, {'level': '-0.2;0'}],
            # On the Seestrasse side the stairs of 15 steps (way 1172017977, 2.6 m) from the street (409.4 m) end on a
            # landing in the open, where the ramp (way 1447718263, 22 m) starts and a short path (way 1172017975)
            # goes down to the mouth of the underpass; all three are tagged level -1 (the ramp 0;-1), so the 15 steps
            # and the ramp each climbed the full 4.2 m (the ramp at 19 %, not step-free). Terrain (as above) reads
            # 406.3-406.5 m at the mouth, 407.4 halfway up the ramp and 408.9 at its top; the stairs of 19 steps
            # (way 146504897, 3.2 m) from the street come down to the mouth too. The landing is 2.6 m under the
            # street, level -0.7 (about 406.9 m; the ramp climbs 2.9 m over 22 m in the model, 13 %).
            ['tags', 'way', 1172017977, {'level': '0;-0.7'}],
            ['tags', 'way', 1172017976, {'level': '-0.7'}],
            ['tags', 'way', 1172017975, {'level': '-1;-0.7'}],
            ['tags', 'way', 1447718263, {'level': '0;-0.7'}],
        ],
        # ATLAS calls every edge of Bhf/Staubstrasse a tram stop; the one on Staubstrasse lies 24 m from the nearest
        # tram track (the trams turn on Seestrasse) and 5 m from the road: the buses' edge
        'stop_names': [
            [-92, -97, 'Zürich Wollishofen, Bhf/Staubstrasse (bus, Staubstrasse)', 'bus'],
        ],
        'entrances': [
            ['Seestrasse side (bus stops Bahnhof)', -20, -60, 0],
            ['Mythenquai (bus stops Bhf/Werft)', 45, -40, 0],
        ],
        'area_names': [[20, -50, -1, 'Underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'selnau': {
        'name': 'Zürich Selnau',
        'origin': (8.53173, 47.37224),
        'bbox': (47.3698, 8.5297, 47.3741, 8.5335),
        'extent': (-140, -190, 120, 175),
        # The SZU's station under the bed of the Sihl: the island platform 1/2 (OSM draws it 160 m long, south-south-west
        # to north-north-east) about 15 m below the streets, at its south end an escalator up to a short passage and
        # the two stairs from it to Selnaustrasse, at its north end an escalator, stairs and a lift straight up to
        # the deck of the Sihl bridge at Sihlbrücke; and the trams on Selnaustrasse (Selnau, Bahnhof) and on
        # Kasernenstrasse north of the river.
        'uics': ['8503090', '8591064'],
        # Level 0 is the streets, 413.0 m above sea level: the height ATLAS gives Selnau, Bahnhof (413.0), and
        # swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 413.1-413.4 at the
        # south stairs and the tram stops on Selnaustrasse. The north end on the bridge deck is lower: the banks
        # beside it read 410.9-412.1 (the deck is not in the terrain), drawn at street level.
        #   -2 -14.7  the platform: ATLAS gives the station 398.3 m (sure to a few decimetres). Its escalators agree:
        #             the south one, 16 m in plan, rises 9.5 m to the passage at 30°, the north one, 24 m in plan,
        #             14 m to the bridge at 30°
        #   -1  -5.4  the south passage: 31 and 33 steps on its stairs from Selnaustrasse (5.3-5.6 m at 17 cm a step)
        'levels': {
            -2: (-14.7, 'Platform'),
            -1: (-5.4, 'Passage'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # The platform (way 110466510) has level -2; nothing else of the station has a level. The south passage
            # (ways 110466508, 124668403, layer -1) between the stairs from Selnaustrasse (ways 110466504, 124668398:
            # 33 and 31 steps) and the escalator down to the platform (way 110466502, layer -1)
            ['tags', 'way', 110466508, {'level': '-1'}],
            ['tags', 'way', 124668403, {'level': '-1'}],
            ['tags', 'way', 110466504, {'level': '0;-1'}],
            ['tags', 'way', 124668398, {'level': '0;-1'}],
            ['tags', 'way', 110466502, {'level': '-2;-1'}],
            # the north escalator (way 110466507) from the platform up to the lift's landing on the bridge deck (way
            # 1287656602, which the lift E3353, level 0;-2, opens onto), and the path from there to the street
            # (ways 1287656603, 110466511, 110466505)
            ['tags', 'way', 110466507, {'level': '-2;0'}],
            ['tags', 'way', 1287656602, {'level': '0'}],
            ['tags', 'way', 1287656603, {'level': '0'}],
            ['tags', 'way', 110466511, {'level': '0'}],
            ['tags', 'way', 110466505, {'level': '0'}],
            # The north stairs: from the bridge deck a short flight (way 1287656604, 6 m in plan) down to a landing
            # (the ring of ways round it, 1287656601, 1287656598, 1287656595, 1287656596) and a long one (way
            # 1287656597, 17 m) down to the platform; no step counts, no levels. The landing is put where the two
            # flights are equally steep (14.7 m over 23 m in plan): 3.8 m under the deck, level -0.7 (unsure by a metre
            # or two; without it the builder put it on the south passage's level, 5.4 m down, the short flight at 90 %)
            ['tags', 'way', 1287656601, {'level': '-0.7'}],
            ['tags', 'way', 1287656598, {'level': '-0.7'}],
            ['tags', 'way', 1287656595, {'level': '-0.7'}],
            ['tags', 'way', 1287656596, {'level': '-0.7'}],
            ['tags', 'way', 1287656604, {'level': '0;-0.7'}],
            ['tags', 'way', 1287656597, {'level': '-2;-0.7'}],
        ],
        # ATLAS's edge of the tram stop at level -2, 14 m from the nearest track, over the SZU platform (no tram stop,
        # platform or tram track near it; the tram edges lie on Selnaustrasse and Kasernenstrasse)
        'skip_edges': [['8591064', 9, -36, 'a tram edge at level -2 over the SZU platform, 14 m from any tram track']],
        'entrances': [
            ['Selnaustrasse (south stairs)', -27, -112, 0],
            ['Sihl bridge (north end, lift)', 39, 96, 0],
        ],
        'area_names': [[-25, -88, -1, 'Passage']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'affoltern': {
        'name': 'Zürich Affoltern',
        'origin': (8.50926, 47.42074),
        'bbox': (47.4194, 8.5068, 47.4224, 8.5112),
        'extent': (-175, -140, 140, 175),
        # The station in the north-west of the city: the side platforms 1 (south) and 2 (north), both level with the
        # streets beside them (OSM draws them 220 m long, west-north-west to east-south-east), the pedestrian
        # underpass at their west end (stairs only) and the Kunzweg, a footpath and cycle path under the tracks
        # 100 m east of it, with the buses round the station (Affoltern, Bahnhof) on Riedenhaldenstrasse and
        # Zehntenhausstrasse. Left out: Fronwald (8591153), a stop of its own 150 m north-east.
        'uics': ['8503008', '8591054'],
        # Level 0 is the surface of the platforms: swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch,
        # 10.12.2026) reads 456.3 m there (ATLAS gives the station 455.7) and 455.7-456.9 on the streets on both sides.
        #   -1  -4.8  the west underpass: its stairs from the streets come down to open landings at 452.9 m (terrain;
        #             22 and 19 steps, 3.2-3.7 m at 17 cm a step), and 7 more steps go down into the tunnel from each
        #             (1.2 m): 451.5 m, sure to half a metre
        # The Kunzweg is no floor of its own: a sloping path, from 457.6 m on Riedenhaldenstrasse down to 452 m
        # under the tracks and up to 455.4 m in the north (terrain at its open parts and portals; spots below).
        'levels': {
            -1: (-4.8, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # Nothing of the west underpass has a level. Its stairs from the streets (ways 107067362, 405316298,
            # 107067364, 1105736986) end on the landings (ways 638225842, 41474203), from which the flights of 7
            # steps (ways 638225841, 638225844) go down into the tunnel (way 638225843).
            ['tags', 'way', 107067362, {'level': '0;-0.7'}],
            ['tags', 'way', 405316298, {'level': '0;-0.7'}],
            ['tags', 'way', 107067364, {'level': '0;-0.7'}],
            ['tags', 'way', 1105736986, {'level': '0;-0.7'}],
            ['tags', 'way', 638225842, {'level': '-0.7'}],
            ['tags', 'way', 41474203, {'level': '-0.7'}],
            ['tags', 'way', 638225841, {'level': '-1;-0.7'}],
            ['tags', 'way', 638225844, {'level': '-1;-0.7'}],
            ['tags', 'way', 638225843, {'level': '-1'}],
            # A footway at the level of the platforms (way 186354841, terrain 456.4 m at its west end) shares a node
            # with the Kunzweg in its tunnel under the tracks, 4 m below (node 513430650): a crossing over it, drawn
            # as a junction
            ['drop', 186354841],
        ],
        # The Kunzweg, relative to the platforms (456.3 m), at the nodes of its ways: swisstopo terrain (as above) on its
        # open ramps, 453.5 m at the south portal and 453.0 just outside the north one (the terrain in the portals
        # themselves reads the structure); under the tracks its floor is put at 452.2, as at the north portal (a path
        # needs 2.5 m and the deck about 1 m under the rails, 455.8); the foot of the 17 steps from the bus stops at
        # (-40, -19) between the two (they give 454.0 from the forecourt, 456.9)
        'spots': [[-12.4, 23.4, -4.1, 'bridge'], [-26.0, 3.8, -4.1, 'bridge'], [-32.6, -7.6, -3.4, 'bridge'],
                  [-40.4, -18.8, -2.6, 'bridge'], [-35.4, -20.5, -2.8, 'bridge'],
                  [-21.2, -32.8, -0.5, 'ground'], [-22.6, -46.3, 1.3, 'ground'],
                  [-1.5, 40.7, -3.3, 'ground'], [4.5, 53.7, -2.3, 'ground'], [10.8, 79.4, -0.8, 'ground'],
                  [20.4, 95.2, -0.9, 'ground']],
        'entrances': [
            ['Riedenhaldenstrasse (bus stops)', -100, 22, 0],
            ['Zehntenhausstrasse (north side)', -110, 70, 0],
        ],
        'area_names': [[-119, 52, -1, 'Underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'seebach': {
        'name': 'Zürich Seebach',
        'origin': (8.54392, 47.41859),
        'bbox': (47.4172, 8.5419, 47.4200, 8.5460),
        'extent': (-140, -120, 140, 130),
        # The station between Felsenrainweg and Bahnhaldenstrasse: the island platform 2/3 (OSM draws it 220 m long,
        # west to east) between the through tracks, and the underpass under the tracks at its east end, with a ramp
        # up to the island in a slot in the platform, stairs and a ramp up to Felsenrainweg in the south and a
        # winding ramp up to Bahnhaldenstrasse in the north.
        'uics': ['8503007'],
        # Level 0 is the surface of the island and the streets: swisstopo terrain (swissALTI3D, height service of
        # api3.geo.admin.ch, 10.12.2026) reads 442.1-442.5 m on the island (ATLAS gives the station 441.9) and
        # 441.9-442.1 on both streets.
        #   -1  -3.6  the underpass: 21 steps down from Felsenrainweg (3.6 m at 17 cm a step); terrain reads 438.6 at
        #             the foot of the stairs, in the open: sure to a few decimetres
        'levels': {
            -1: (-3.6, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # Nothing at the station has a level. The underpass (way 114118765, tunnel) goes on past its north
            # end as the winding ramp up to Bahnhaldenstrasse, which way 31856773 finishes: the underpass on -1,
            # the ramp as a new way from its north mouth (node 110284079) to the street (node 356652132), 35 m for
            # 3.6 m (terrain round it 440.0-441.8 m)
            ['drop', 114118765],
            ['drop', 31856773],
            ['way', [1293202665, 110284078, 110284079], {'highway': 'footway', 'tunnel': 'yes', 'level': '-1'}],
            ['way', [110284079, 1293202690, 12087321183, 1293202705, 356652120, 12087321184, 1293202671, 356652121,
                     1293202694, 356652122, 356652123, 356652124, 356652125, 12087321182, 356652126, 356652132],
             {'highway': 'footway', 'incline': 'up', 'level': '-1;0'}],
            # the passage from the underpass (way 114113608, tunnel) to the ramp up to the island in the slot in the
            # platform (way 923206062, 30 m; terrain 439.2 m at its foot, 440.1, 441.2 and 441.9 on it, 442.5 at its top)
            ['tags', 'way', 114113608, {'level': '-1'}],
            ['tags', 'way', 923206062, {'level': '0;-1'}],
            # the south mouth (way 12163750), the stairs (way 568227895) and the ramp from Felsenrainweg (way
            # 12163765, 32 m; terrain 441.3, 439.8 and 438.6 m along it)
            ['tags', 'way', 12163750, {'level': '-1'}],
            ['tags', 'way', 568227895, {'level': '-1;0'}],
            ['tags', 'way', 12163765, {'level': '0;-1'}],
        ],
        'entrances': [
            ['Felsenrainweg (south)', 93, -11, 0],
            ['Bahnhaldenstrasse (north)', 78, 30, 0],
        ],
        'area_names': [[81, 0, -1, 'Underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'leimbach': {
        'name': 'Zürich Leimbach',
        'origin': (8.51861, 47.33306),
        'bbox': (47.3319, 8.5170, 47.3342, 8.5206),
        'extent': (-60, -70, 80, 70),
        # The station between Leimbachstrasse and the Sihl: the side platforms 1 (west) and 2 (east) of the SZU line
        # and the underpass under both tracks at their north end. It has stairs down from platform 1, stairs and a
        # ramp down from Leimbachstrasse in the west, and opens at its east end onto the bank of the Sihl, from where
        # stairs and a ramp climb to platform 2 and the covered footbridge Leimbachsteg crosses the river.
        'uics': ['8503094', '8591061'],
        # Level 0 is the surface of the platforms: swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch,
        # 10.12.2026) reads 436.3-436.4 m on both platforms (ATLAS gives the station 435.9) and 435.8-436.1 on
        # Leimbachstrasse beside them.
        #   -1  -3.5  the underpass and the bank of the Sihl at its east end: 20 steps down from platform 1 (3.4 m at
        #             17 cm a step), 22 up to platform 2 (3.7 m) and 18 down from Leimbachstrasse, which lies 0.5 m
        #             below the platforms (3.1 + 0.5 m). Terrain reads 433.3-433.6 m at the open mouths, 0.5-0.8 m
        #             higher than the steps say (the model is coarse in the cutting). The steps win: sure to half a metre
        'levels': {
            -1: (-3.5, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 3.5,
        'osm_edits': [
            # Nothing at the station has a level (levels below are in units of the table above: -0.49 is 1.7 m
            # down). The stairs from platform 1 (ways 80951510 and 540682551, ten steps each, the landing between
            # them 1.7 m down), the underpass (ways 540682555 and 69836850, tunnel)
            ['tags', 'way', 80951510, {'level': '0;-0.49'}],
            ['tags', 'way', 540682551, {'level': '-0.49;-1'}],
            ['tags', 'way', 540682555, {'level': '-1'}],
            ['tags', 'way', 69836850, {'level': '-1'}],
            # the west mouth: 18 steps down from Leimbachstrasse (way 80951509; terrain 435.8 m at the top) and the
            # ramp beside the street (way 540275852, 22 m; terrain 436.1 m at its top, 435.3 and 433.7 along it)
            ['tags', 'way', 80951509, {'level': '-0.14;-1'}],
            ['tags', 'way', 540275852, {'level': '0;-1'}],
            # the ramp at the north end of platform 1: the sidewalk of Leimbachstrasse (way 80951503) runs on into the
            # underpass as its last piece, 17 m from node 1265011505 down to node 5230296842 beside the stairs
            # (terrain 435.9 m at its top, 434.7 and 433.5 along it): split off as its own way. At about 20 % it is
            # not step-free; OSM draws no turn in it
            ['drop', 80951503],
            ['way', [5725291269, 7401119099, 7401119100, 7401119101, 7401119119, 7401119118, 7401119117, 7401119116,
                     7401119115, 7401119114, 7401119113, 7401119112, 7401119111, 7401119110, 7401119109, 7401119108,
                     7401119107, 7401119106, 7401119105, 7401119104, 7401119103, 1265011505],
             {'highway': 'footway', 'footway': 'sidewalk'}],
            ['way', [1265011505, 5230296842], {'highway': 'footway', 'incline': 'down', 'level': '0;-1'}],
            # the east mouth on the bank of the Sihl (ways 608962776 and 26208016) and the footbridge Leimbachsteg
            # (way 26208024; terrain 433.1 m at its far end), the stairs (way 1155972701, 22 steps) and the ramp (way
            # 110929785, 33 m; terrain 434.7 and 435.3 m along it) up to platform 2
            ['tags', 'way', 608962776, {'level': '-1'}],
            ['tags', 'way', 26208016, {'level': '-1'}],
            ['tags', 'way', 26208024, {'level': '-1'}],
            ['tags', 'way', 1155972701, {'level': '-1;0'}],
            ['tags', 'way', 110929785, {'level': '-1;0'}],
        ],
        # the paths round the station without a level, at their terrain heights (swisstopo, 10.12.2026): the path
        # along the Sihl below the underpass's east mouth (430.2-430.9 m), the far bank (434.0 m) and the street
        # west of the station, which climbs the slope (438.3 m)
        'spots': [[32, 6, -5.6, 'ground'], [45, 24, -5.7, 'ground'], [13, -23, -5.6, 'ground'],
                  [-5, -46, -5.4, 'ground'], [25, -9, -6.1, 'ground'], [71, -34, -2.3, 'ground'],
                  [-58, 1, 2.0, 'ground']],
        'entrances': [
            ['Leimbachstrasse (west)', -5, 31, 0],
            ['Leimbachsteg (Sihl)', 55, -25, -1],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'saalsporthalle': {
        'name': 'Zürich Saalsporthalle',
        'origin': (8.52207, 47.35782),
        'bbox': (47.3566, 8.5198, 47.3590, 8.5242),
        'extent': (-132, -97, 55, 113),     # east of x 55 Sihlcity, whose own floors OSM numbers
        'extent_cut': [[28, 34, 55, 113]],  # Kalanderplatz in front of it, reached only through Sihlcity's paths
        # The SZU station between Allmendstrasse and Sihlcity: the side platforms 1 (east) and 2 (west) on the
        # embankment and, at their north part, on the bridge over the road; the underpass under the tracks at their
        # south end, level with Allmendstrasse in the west; the path to Sihlcity along the east side, half way up.
        'uics': ['8503087', '8591329'],
        # Level 0 is the surface of the platforms where the stairs and ramps reach them: swisstopo terrain
        # (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 421.2-421.6 m on platform 1 there
        # (ATLAS gives the station 421.0). The platforms are not level: they fall with the line from 422.2 m at
        # their south end to about 420.3 at their north end; the model keeps them flat at 421.5 (up to 0.7 m too low
        # at the south end, 1.2 too high at the north end).
        #   -1  -4.6  the underpass, level with the pavement of Allmendstrasse at its west mouth: 27 steps down from
        #             platform 1 (4.6 m at 17 cm a step); terrain 416.6-416.8 m there (4.7-4.9 m down): sure to half
        #             a metre
        # Most streets round the station lie between the two, at -0.54 (2.5 m down): the path to Sihlcity east of
        # the tracks, half way down the 27 steps (OSM tags them 0;1;2) and 14 steps (2.4 m) below platform 1 at its
        # north stairs, terrain 418.8-419.1 m (sure to a few decimetres); Allmendstrasse at the tram stop,
        # 418.7-419.4 m. They are not a level of their own: a level 2.5 m from the next makes the short stairs from
        # Allmendstrasse to platform 2 (4.6 m in 8 m) climb two levels, faster than a position on them can follow.
        'levels': {
            -1: (-4.6, 'Street level'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 4.6,                # below -1 only the streets west of the station (spots)
        'osm_edits': [
            # Only the stairs at the south end of platform 1 have a level (0;1;2, counted from the underpass). The
            # underpass (way 80651703, tunnel) and its west mouth on the pavement of Allmendstrasse (ways 80651701,
            # 80651704)
            ['tags', 'way', 80651703, {'level': '-1'}],
            ['tags', 'way', 80651701, {'level': '-1'}],
            ['tags', 'way', 80651704, {'level': '-1'}],
            ['tags', 'node', 940723084, {'level': None, 'layer': None}],
            ['tags', 'node', 9038928556, {'level': None, 'layer': None}],
            # platform 1: the stairs at its south end (way 976778066, 27 steps, its middle node on the path to
            # Sihlcity, way 976778064) and the way to them (976778065)
            ['tags', 'way', 976778066, {'level': '0;-1'}],
            ['tags', 'way', 976778065, {'level': '0'}],
            ['tags', 'way', 976778064, {'level': '-0.54'}],
            # the 14 steps at its north stairs (way 30612337) and the ramp beside them, a hairpin (ways 1573749958
            # and 110895887; terrain 418.9-419.1 m at its foot, 419.7 at the turn, where the path north (way
            # 976355907) leaves it): 25 m for 0.7 m to the turn, 28 m for 1.8 m from there; split at the turn
            ['tags', 'way', 1003502196, {'level': '0'}],
            ['tags', 'way', 30612337, {'level': '0;-0.52'}],
            ['tags', 'way', 1003502195, {'level': '-0.52'}],
            ['tags', 'way', 1573749958, {'level': '-0.52'}],
            ['drop', 110895887],
            ['way', [1264808489, 1264808482, 1264808481], {'highway': 'footway', 'incline': 'up', 'level': '-0.52;-0.39'}],
            ['way', [1264808481, 338491911], {'highway': 'footway', 'incline': 'up', 'level': '-0.39;0'}],
            # the path to Sihlcity: two of its nodes and a way at its end carry Sihlcity's own floor numbers
            ['tags', 'node', 11073677518, {'level': None}],
            ['tags', 'node', 11073677519, {'level': None}],
            ['tags', 'node', 9050382392, {'level': None}],
            ['tags', 'way', 1155346046, {'level': None}],
            # the ramp from there down to the east mouth of the underpass (way 80651702, 38 m)
            ['tags', 'way', 80651702, {'level': '-0.52;-1'}],
            # way 976778063 runs beside it at the height of the path (terrain 418.8-419.1 m) and ends on the mouth
            # 2 m lower, its last 3 m impossible: it ends at node 9038928550
            ['drop', 976778063],
            ['way', [9038928551, 9038928550], {'highway': 'footway'}],
            # platform 2: the two flights from Allmendstrasse at its south end (ways 110895885 and 1003502192, no step
            # counts; terrain 416.8, 419.2 and 421.9 m at their ends), the landing between them (1003502193) and the
            # way on to the platform (1003502194)
            ['tags', 'way', 110895885, {'level': '-1;-0.5'}],
            ['tags', 'way', 1003502193, {'level': '-0.5'}],
            ['tags', 'way', 1003502192, {'level': '-0.5;0'}],
            ['tags', 'way', 1003502194, {'level': '0'}],
            # the stairs from Bubenbergstrasse down to Giesshübelstrasse west of the station (three flights of nine
            # steps, ways 214071235, 1003503595 and 1003503593, and two short pieces between them drawn as steps
            # without a count, 1003503596 and 1003503594, the landings): terrain 419.4 m at the top and 415.8 at the
            # foot, 3.6 m, 13 cm a step (17 cm would put the foot 1 m lower than the street it reaches)
            ['tags', 'way', 214071235, {'level': '-0.46;-0.72'}],
            ['tags', 'way', 1003503596, {'highway': 'footway', 'level': '-0.72'}],
            ['tags', 'way', 1003503595, {'level': '-0.72;-0.98'}],
            ['tags', 'way', 1003503594, {'highway': 'footway', 'level': '-0.98'}],
            ['tags', 'way', 1003503593, {'level': '-0.98;-1.24'}],
            # the tram stop on Allmendstrasse south of the station (way 755835759, towards the south; terrain 418.7-419.1 m)
            ['tags', 'way', 755835759, {'level': '-0.57'}],
            # and the one on Giesshübelstrasse west of it (way 496914397, towards the south-east; 418.9-419.9 m)
            ['tags', 'way', 496914397, {'level': '-0.43'}],
            # and the one towards the north-west (way 496914396, 418.9-419.9 m), at the height of the path at its
            # east end, where the way to it starts
            ['tags', 'way', 496914396, {'level': '-0.55'}],
        ],
        # the paths round the station without a level, at their terrain heights (swisstopo, 10.12.2026), in metres
        # from level 0: east of the tracks; the pavement of Allmendstrasse climbing south from the underpass to the
        # tram stop (419.2 m); Allmendstrasse and Giesshübelstrasse west of the station, from 414.7 m under the
        # bridge to 422.6 at the west edge; Bubenbergstrasse; the paths north of the platforms
        'spots': [[31, 26, -2.6, 'ground'], [61, 31, -2.5, 'ground'], [25, -62, -2.0, 'ground'],
                  [5, -76, -2.2, 'ground'], [-19.1, -90.6, -2.4, 'ground'], [-29.0, -66.8, -2.8, 'ground'],
                  [-35, -56, -3.5, 'ground'], [-45, -32, -4.3, 'ground'], [-53, -53, -3.1, 'ground'],
                  [-60, -85, -2.1, 'ground'], [-66, -67, -1.7, 'ground'], [-87, -63, -1.6, 'ground'],
                  [-90, -41, -2.3, 'ground'], [-112, -73, 0.4, 'ground'], [-128, -80, 1.1, 'ground'],
                  [-131, -68, 0.9, 'ground'], [-47, -8, -5.0, 'ground'], [-54, -13, -4.6, 'ground'],
                  [-83, 14, -2.0, 'ground'], [-130, 25, -1.6, 'ground'], [-135, 16, -1.6, 'ground'],
                  [-123, 9, -1.8, 'ground'], [-115, 3, -1.9, 'ground'], [-120, -4, -2.0, 'ground'],
                  [-106, -14, -2.2, 'ground'], [-98, -9, -2.4, 'ground'], [-92, -13, -2.6, 'ground'],
                  [-98, -18, -2.6, 'ground'], [-85, -17, -2.8, 'ground'], [-80, -20, -3.0, 'ground'],
                  [-75, -22, -3.3, 'ground'], [-68, -34, -3.2, 'ground'], [-79, -31, -3.0, 'ground'],
                  [-66, -24, -3.5, 'ground'], [-129, 40, -1.8, 'ground'], [-123, 44, -1.9, 'ground'],
                  [-119, 60, -2.1, 'ground'], [-82, 69, -2.2, 'ground'], [-75, 85, -2.3, 'ground'],
                  [-88, 79, -2.3, 'ground'], [-67, 78, -2.1, 'ground'], [12, 58, -1.8, 'ground'],
                  [-60, -14, -4.2, 'ground'], [-72, -14, -3.7, 'ground'], [-62, 5, -1.8, 'ground'],
                  [-39, 2, -5.7, 'ground'], [-32, 34, -6.8, 'ground'], [-36, 19, -2.1, 'ground'],
                  [-43, 64, -2.2, 'ground'], [-52, 88, -5.2, 'ground'], [-4, 103, -1.9, 'ground'],
                  [-6, 75, -1.9, 'ground']],
        'entrances': [
            ['Allmendstrasse (underpass)', -11, -28, -1],
            ['Sihlcity', 31, 26, -1],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'brunau': {
        'name': 'Zürich Brunau',
        'origin': (8.52616, 47.35167),
        'bbox': (47.3503, 8.5241, 47.3528, 8.5282),
        'extent': (-70, -80, 55, 80),
        'extent_cut': [[20, -80, 55, -25]],  # Muggenbühlstrasse climbing south, 11-14 m above the platforms
        # The SZU station between Allmendstrasse (west) and the slope up to Muggenbühlstrasse (east): the side
        # platforms 1 (west, at the level of Allmendstrasse) and 2 (east) on a curve, and the footbridge over the
        # tracks at their north end, with stairs from Allmendstrasse, from platform 2 and from Muggenbühlstrasse.
        'uics': ['8503086', '8511410'],
        # Level 0 is the surface of the platforms: swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch,
        # 10.12.2026) reads 422.7 m on platform 1 and 423.0 on platform 2 (ATLAS gives the station 422.4).
        # Allmendstrasse beside platform 1 lies 0.3-1.3 m lower, Muggenbühlstrasse east of the station about 8 m
        # higher (430.8-431.1 m at the top of its stairs).
        #    1  +5.8  the footbridge: 45 steps up from Allmendstrasse (from 421.9 m: 429.6 at 17 cm a step), 28 up
        #             from platform 2 (from 423.0 m: 427.8) and 14 down from Muggenbühlstrasse (from about 431.0 m:
        #             428.6). The counts do not agree; 428.6 m is between them and leaves the clearance the overhead
        #             line needs. Sure to about a metre
        'levels': {
            0: (0.0, 'Street level'),
            1: (5.8, 'Footbridge'),
        },
        'level_height': 5.8,
        'osm_edits': [
            # Nothing at the station has a level (levels below are in units of the table above). The footbridge (way
            # 17052047, layer 1) and the way from its east end to the landing of the stairs (86528958)
            ['tags', 'way', 17052047, {'level': '1'}],
            ['tags', 'way', 86528958, {'level': '1'}],
            # the 45 steps from Allmendstrasse (way 61587937; 0.9 m below the platforms at their foot) and the way
            # from their foot to platform 1 (86528956)
            ['tags', 'way', 61587937, {'level': '-0.16;1'}],
            ['tags', 'way', 86528956, {'level': '-0.16;0'}],
            ['tags', 'way', 609261201, {'level': '-0.16'}],     # the pavement of Allmendstrasse there (terrain 421.9 m)
            # the 28 steps from platform 2 (way 335370799) and the 14 up to Muggenbühlstrasse (way 86529311, 8.2 m
            # above the platforms at their top)
            ['tags', 'way', 335370799, {'level': '0;1'}],
            ['tags', 'way', 86529311, {'level': '1;1.41'}],
        ],
        # the paths round the station without a level, at their terrain heights (swisstopo, 10.12.2026), in metres
        # from level 0: Allmendstrasse and Kopfweidenweg, which goes down 20 steps and under the motorway ramp
        # (418.3-419.6 m), west of the station; Muggenbühlstrasse east of it
        'spots': [[-11, 8, -0.9, 'ground'], [-22, 7, -1.3, 'ground'], [-23, 18, -4.4, 'ground'],
                  [-43, 17, -3.8, 'ground'], [-61, 16, -3.2, 'ground'], [-9, -15, -0.8, 'ground'],
                  [-15, -30, -1.0, 'ground'], [-13, -45, -0.8, 'ground'], [-17, 33, -1.1, 'ground'],
                  [33, 3, 8.3, 'ground'], [36, 6, 8.0, 'ground'], [34.5, -9.3, 9.0, 'ground'],
                  [42.5, -0.8, 7.7, 'ground'], [49.4, 4.7, 6.8, 'ground'], [50, 21, 7.2, 'ground']],
        'entrances': [
            ['Allmendstrasse', -6, 7, -0.16],
            ['Muggenbühlstrasse', 33, 3, 1.41],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'wetzikon': {
        'name': 'Wetzikon ZH',
        'origin': (8.79229, 47.31803),
        'bbox': (47.314, 8.7858, 47.322, 8.7988),
        'extent': (-170, -120, 120, 150),
        # The junction of the Zürcher Oberland: the side platform 1 on the north-east side with the station building
        # and the bus station (Wetzikon ZH, Bahnhof) along it, the island platforms 2/3 and 4/5 (all 215-330 m long,
        # north-west to south-east), the underpass under the tracks from Guyer-Zeller-Strasse (Bahnhof Süd, buses) to
        # the station building (stairs to every platform, a ramp to each island platform), and the second underpass
        # at the north-west end (Morgenstrasse).
        'uics': ['8503123', '8576105', '8594731'],
        # OSM has the island platforms 2/3 and 4/5 as multipolygons (relations 9232231 and 9232230), platform 1 as a
        # way.
        # Level 0 is the surface of the platforms and the streets round the station, about 531.8 m above sea level:
        # swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 531.4-532.3 on the
        # track bed, at the station building and on Guyer-Zeller-Strasse: flat.
        #   -1  -4.9  the underpasses: 29 steps on each of the stairs from platforms 1, 2/3 and 4/5 (4.9 m at 17 cm a
        #             step). OSM gives no level anywhere here (the underpasses are tunnel=yes, layer=-1).
        'levels': {
            -1: (-4.9, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # The main underpass (way 34797649) is level -1 all along. Without it its south-west end, which opens
            # onto a sunken forecourt (below), was put on the street and the underpass became an 85 m slope.
            ['tags', 'way', 34797649, {'level': '-1'}],
            # The ramps from the underpass up to the island platforms (incline=up in OSM, 40 and 41 m from the foot
            # of the stairs to the platforms; 12 % for the 4.9 m)
            ['tags', 'way', 128476017, {'level': '-1;0'}],
            ['tags', 'way', 128476027, {'level': '-1;0'}],
            # The north-west underpass (tunnel=yes, layer=-1 under the tracks) and its two ramps (incline=up, 33 and
            # 35 m) up on the south-west side towards Morgenstrasse: no steps are counted there, so it is put on the level of the main
            # underpass, the first level of the table that clears the tracks (as the builder does for any
            # underpass without a level)
            ['tags', 'way', 97239172, {'level': '-1'}],
            ['tags', 'way', 97239151, {'level': '-1'}],
            ['tags', 'way', 97239170, {'level': '-1'}],
            ['tags', 'way', 368714815, {'level': '-1'}],
            ['tags', 'way', 97239164, {'level': '-1;0'}],
            ['tags', 'way', 97239169, {'level': '-1;0'}],
        ],
        # The south-west mouth of the main underpass opens onto a sunken forecourt: terrain 528.2-529.2 m there (2.8-
        # 3.8 m below the platforms), with 15 steps (2.6 m) up to Guyer-Zeller-Strasse from it and a path up to the
        # bus stops of Bahnhof Süd. OSM's paths between the mouth and the forecourt come out at 17 %: not step-free.
        'spots': [[-40, -45, -2.8, 'ground']],
        # The streets and bus stops round the station are level with the platforms (terrain, above); without these
        # the builder put the bus stops of Bahnhof Süd on the forecourt's slope
        'ground': [[-28, -80, 0], [-64, -2, 0], [-55, -36, 0], [-130, 66, 0], [-40, 45, 0]],
        'entrances': [
            ['Station building (Poststrasse, bus station)', -10, 30, 0],
            ['Guyer-Zeller-Strasse (south side)', -55, -36, 0],
            ['North-west underpass (Morgenstrasse)', -135, 75, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'uster': {
        'name': 'Uster',
        'origin': (8.71800, 47.35090),
        'bbox': (47.3464, 8.7122, 47.3544, 8.7252),
        'extent': (-165, -125, 165, 150),
        # The station on the line to Rapperswil: the side platform 1 on the south-west side with the bus station
        # along it (Uster, Bahnhof) and the island platform 2/3 (OSM draws them about 320 m long, north-west to
        # south-east), the main underpass in the middle (a ramp and stairs to each platform) from the bus station to
        # Industriestrasse on the north-east side, and the smaller underpasses at the north-west and south-east ends.
        # Left out: Uster, Stadthaus and Uster, Stadtpark, stops of their own 200-300 m south.
        'uics': ['8503125', '8573504'],
        # OSM gives no level here (the underpasses are tunnel=yes, layer=-1). Level 0 is the surface of the platforms,
        # about 463.5 m above sea level: swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch,
        # 10.12.2026) reads 463.5-464.2 on the track bed and the platforms. The streets north-east of the tracks are
        # level with them (463.2-463.7); south-west of the bus station the town falls gently (461.6 at 120 m).
        #   -1  -4.9  the underpasses: 28 and 30 steps on the stairs from the platforms (4.8-5.1 m at 17 cm a step);
        #             the ramps to platform 1 and 2/3 (43 and 42 m in OSM) come out at 11-12 %
        'levels': {
            -1: (-4.9, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # The main underpass (way 1029365480) rises towards its north-east mouth on Industriestrasse: terrain
            # reads 460.7 m (-2.8) at the mouth and 461.6, 463.2 on the open path up from it (way 28527062). It is
            # split at the foot of the stairs to platform 2/3 (node 638334465): level -1 to there, then up to the mouth
            # (the spot below). Without it the builder put the whole underpass, the mouth and the streets beyond it
            # on level -1 (Industriestrasse 4.9 m under the platforms).
            ['drop', 1029365480],
            ['way', [313359278, 638334465], {'highway': 'footway', 'layer': '-1', 'tunnel': 'yes', 'level': '-1'}],
            ['way', [638334465, 9490299590], {'highway': 'footway', 'layer': '-1', 'tunnel': 'yes'}],
        ],
        # swisstopo terrain (as above), relative to the platforms (463.5 m): the mouth of the main underpass and the
        # path up from it, and the streets south-west of the bus station
        'spots': [[9.6, 19.9, -2.8, 'bridge'], [8.6, 34.2, -1.9, 'ground'], [20.8, 48.8, -0.3, 'ground'],
                  [-50, 0, 0.3, 'ground'], [-100, 20, -0.4, 'ground'], [-30, -50, -1.0, 'ground'],
                  [-120, -60, -1.9, 'ground'], [0, -60, 0.4, 'ground'], [60, -80, 0.5, 'ground'],
                  [-80, -20, -0.7, 'ground']],
        # the streets north-east of the tracks, level with the platforms (terrain, above)
        'ground': [[24, 60, 0], [40, 80, 0], [60, 30, 0], [-40, 60, 0], [100, 60, 0], [-100, 120, 0], [150, 20, 0]],
        'entrances': [
            ['Bus station (south-west side, main underpass)', 14, -38, 0],
            ['Industriestrasse (north-east side, main underpass)', 24, 60, 0],
            ['South-east underpass', 113, -119, 0],
            ['North-west underpass', -118, 106, 0],
        ],
        'area_names': [[11, -12, -1, 'Underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'dietikon': {
        'name': 'Dietikon',
        'origin': (8.40499, 47.40578),
        'bbox': (47.4018, 8.3985, 47.4098, 8.4115),
        'extent': (-120, -200, 180, 130),
        # The station of the Limmat valley: platform 1/11 on the west side (with the Aargau Verkehr's platform 12 at its
        # south end), the island platforms 3/4 and 5/6 (OSM draws them 280-330 m long, north-north-west to south-south-
        # east), the south underpass with stairs and a lift to every platform, the north underpass with ramps from the
        # island platforms and from Bahnhofplatz, and the Limmattalbahn's tram stops and the buses round the station
        # (Dietikon, Bahnhof). Left out: Dietikon Zentrum and the other bus stops of the town centre, stops of their own.
        'uics': ['8503508', '8587020'],
        # Level 0 is the surface of the platforms and the streets round the station, about 388.8 m above sea level:
        # swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 387.9-389.0 on the
        # track bed, Bahnhofplatz and the streets east of the tracks (390.1-390.7 south-west of the station).
        #   -1  -5.5  the south underpass: 32 and 33 steps on its stairs from every platform and from the street (5.4-
        #             5.6 m at 17 cm a step)
        # The north underpass is not as deep, though OSM has it on level -1 too: 26 steps on its stairs from
        # Zentralstrasse (4.4 m). It goes on level -0.8 (4.4 m down; osm_edits), so its ramps from the island
        # platforms and Bahnhofplatz (31-35 m in OSM) come out at 13-14 % (at the south underpass's depth, 17-18 %).
        'levels': {
            -1: (-5.5, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the north underpass, its ramps and its stairs 4.4 m down (see the levels)
            ['tags', 'way', 36738055, {'level': '-0.8'}],
            ['tags', 'way', 105931857, {'level': '0;-0.8'}],
            ['tags', 'way', 105932442, {'level': '0;-0.8'}],
            ['tags', 'way', 105932446, {'level': '0;-0.8'}],
            ['tags', 'way', 36816303, {'level': '0;-0.8'}],
            ['tags', 'way', 1531526068, {'level': '0;-0.8'}],
            # The lifts of the south underpass (highway=elevator nodes on its way, no level in OSM) stand inside the
            # outlines of platforms 12, 1/11, 3/4 and 5/6, beside the stairs up to each; OSM draws no path from them
            # onto the platform: a short one each (to the middle of the platform, 2 m)
            ['tags', 'node', 8778539777, {'level': '-1;0'}],
            ['tags', 'node', 9724554539, {'level': '-1;0'}],
            ['tags', 'node', 8778539775, {'level': '-1;0'}],
            ['tags', 'node', 9724554538, {'level': '-1;0'}],
            ['way', [8778539777, [24.6, -106.3]], {'highway': 'footway', 'level': '0'}],
            ['way', [9724554539, [35.7, -98.1]], {'highway': 'footway', 'level': '0'}],
            ['way', [8778539775, [53.5, -91.2]], {'highway': 'footway', 'level': '0'}],
            ['way', [9724554538, [68.6, -89.7]], {'highway': 'footway', 'level': '0'}],
            # the lift at the east end of the south underpass, up to the street beside the stairs there
            ['tags', 'node', 10833994335, {'level': '-1;0'}],
        ],
        'entrances': [
            ['Bahnhofplatz (west side)', -30, 10, 0],
            ['South underpass, west (Limmattalbahn)', 17, -89, 0],
            ['South underpass, east', 87, -80, 0],
            ['Zentralstrasse (north underpass)', 23, 84, 0],
        ],
        'area_names': [[50, -94, -1, 'South underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'waedenswil': {
        'name': 'Wädenswil',
        'origin': (8.67522, 47.22931),
        'bbox': (47.2253, 8.6687, 47.2333, 8.6817),
        'extent': (-130, -130, 110, 110),
        # The station between the town and the lake: platform 1 on the town side with the bus station beside it
        # (Wädenswil, Bahnhof, edges A-F) and the Südostbahn's bay platform 9 on its other side at the south end, the
        # island platform 2/3 (about 400 m long, north-north-west to south-south-east), the north underpass with stairs
        # and a lift to platform 2/3, from the lake side (Seeplatz) to the town (Gerbestrasse), and the south underpass
        # with stairs to both platforms. Left out: Wädenswil (See), the boat landing 100 m away.
        'uics': ['8503206', '8503798'],
        # OSM has the island platform 2/3 as a multipolygon (relation 7776453), platform 1 as a way.
        # Level 0 is the surface of the platforms and the town-side streets, about 408.0 m above sea level: swisstopo
        # terrain (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 407.7-408.1 on the track bed and
        # 408.2-408.8 at the bus station and in the streets of the town; the lake side is lower (406.5-407.0).
        #   -1  -4.3  the underpasses: 24 steps on the stairs from platform 2/3 to the north underpass, 26 on those to the
        #             south underpass (4.1-4.4 m at 17 cm a step)
        'levels': {
            -1: (-4.3, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # The SBB kerb line of track 9 (the bay platform, 72 m) runs all along the west side of the south end of
            # OSM's platform 1 (way 89688049, within 0.3 m of its outline): the outline is the platform of 1 and 9
            ['tags', 'way', 89688049, {'ref': '1;9'}],
        ],
        # swisstopo terrain (as above), relative to the platforms (408.0 m): the lake side, the west end of the north
        # underpass on Gerbestrasse and the passage south from the south underpass, where it opens (404.2 m)
        'spots': [[60, -40, -1.3, 'ground'], [70, 0, -1.5, 'ground'], [20, 40, -1.0, 'ground'], [7, 60, -0.4, 'ground'],
                  [-89, 4, -1.6, 'ground'], [14, -76, -3.8, 'ground']],
        # the bus station and the streets of the town, level with the platforms (terrain, above)
        'ground': [[-30, -5, 0], [-60, 30, 0], [-50, -60, 0], [0, -90, 0], [-40, -10, 0]],
        'entrances': [
            ['Bus station (town side)', -25, 15, 0],
            ['Gerbestrasse (north underpass)', -89, 4, 0],
            ['Seeplatz (lake side, north underpass)', 18, 37, -0.24],
            ['Lake side (south underpass)', 55, -37, -0.22],
        ],
        'area_names': [[8, 42, -1, 'North underpass'], [30, -50, -1, 'South underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'thalwil': {
        'name': 'Thalwil',
        'origin': (8.56477, 47.29598),
        'bbox': (47.292, 8.5583, 47.3, 8.5713),
        'extent': (-140, -130, 120, 120),
        # The junction of the lake line and the Zimmerberg line on the hillside above the lake: the island platforms
        # 3/4 and 5/6 (OSM draws them about 360 m long, north-west to south-east), the underpass in the middle with
        # stairs to both platforms and up to the station building on the lake side, and the footbridges at the north
        # and south ends, each with stairs and lifts to both platforms, level with the streets of the town centre up
        # the hill. The buses of Thalwil, Bahnhof stop on the lake side. Left out: Thalwil Zentrum (8573167) up the
        # hill, a stop of its own.
        'uics': ['8503202', '8573168'],
        # Level 0 is the surface of the platforms, about 435.2 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads 435.2-435.3 on the track bed. The town rises to the
        # west (440.3-446.5 within 100 m), the lake side falls away to the east (434.3 beside the station building,
        # 428.8-430.3 60-90 m east).
        #   -1  -4.3  the underpass: 25 steps on each of its four stairs from the platforms (4.3 m at 17 cm a step)
        #    1  +6.7  the footbridges: 39 and 40 steps on their stairs from the platforms (6.6-6.8 m); terrain at the
        #             west end of the south one reads 441.5 (+6.3)
        'levels': {
            -1: (-4.3, 'Underpass'),
            0: (0.0, 'Platforms'),
            1: (6.7, 'Footbridges'),
        },
        'level_height': 4.0,
        # ATLAS has an edge 2 7 m east of the kerb of track 3 (SBB's BehiG stop-edge points), where neither OSM has a
        # platform or a stop position nor SBB's data a kerb (it has 3-6 only): left out, else a route to "platform 2"
        # ends on a path beside the tracks.
        'skip_edges': [['8503202', -5, -6, 'edge 2: no platform in OSM, no kerb of a track 2 in SBB\'s data']],
        'osm_edits': [
            # the underpass (way 379882546, tunnel=yes, layer=-1, no level) all on level -1: without it the builder made
            # it a 45 m ramp up to the platforms
            ['tags', 'way', 379882546, {'level': '-1'}],
        ],
        # swisstopo terrain (as above), relative to the platforms (435.2 m): the town up the hill and the lake side
        'spots': [[-80, -40, 8.1, 'ground'], [-100, -60, 11.3, 'ground'], [-36, -88, 8.4, 'ground'],
                  [-120, 0, 8.5, 'ground'], [20, -120, 9.0, 'ground'], [-60, 30, 0.5, 'ground'],
                  [60, 0, -4.9, 'ground'], [80, 40, -6.4, 'ground'], [100, -100, -1.3, 'ground'],
                  [30, 20, -0.9, 'ground'], [0, 40, -0.6, 'ground'], [50, -57, -0.4, 'ground']],
        'entrances': [
            ['Station building (Bahnhofstrasse, lake side)', 20, 15, 0],
            ['South footbridge (Gotthardstrasse)', -4, -78, 1],
            ['North footbridge', -90, 36, 1],
        ],
        'area_names': [[-15, 12, -1, 'Underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'effretikon': {
        'name': 'Effretikon',
        'origin': (8.68668, 47.42581),
        'bbox': (47.4218, 8.6802, 47.4298, 8.6932),
        'extent': (-110, -130, 120, 130),
        # The junction of the lines to Winterthur and to Pfäffikon: platform 1 on the west side with the station
        # building and the bus station beside it (Effretikon, Bahnhof), the island platforms 2/3 and 5/6 (OSM draws
        # them up to 330 m long, south-south-west to north-north-east), and the underpass from the station building to
        # the east side with stairs to both island platforms. OSM maps no lift here: the island platforms have stairs
        # only in the model. Left out: Effretikon, Zentrum (8575919), a stop of its own 190 m north.
        'uics': ['8503305', '8575918'],
        # Level 0 is the surface of the platforms and the streets on the west side, about 510.8 m above sea level:
        # swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 510.6 on the track bed
        # and 510.2-510.9 at the bus station and in the streets west of the station; east of the tracks the ground falls
        # (510.3 where the underpass comes out, 509.3 100 m east).
        #   -1  -4.5  the underpass: 26 and 27 steps on its stairs from the platforms and from the station building
        #             (4.4-4.6 m at 17 cm a step); 19 steps (3.2 m) up to its east exit
        'levels': {
            -1: (-4.5, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # The stairs at the east end of the underpass (way 777152926) have 19 steps (3.2 m) and are tagged
            # level=-1;0, but the footway on from their top to the street (ways 1578710135, 55624915, 9 m) is tagged
            # incline=down towards them, and terrain reads 510.3 m (-0.5) on the street: the top of the stairs is a
            # landing 1.3 m below the platforms, from which the footway rises to the street. Without the level the
            # stairs take their rise from the step count.
            ['tags', 'way', 777152926, {'level': None}],
        ],
        # swisstopo terrain (as above), relative to the platforms (510.8 m): the streets east of the tracks
        'spots': [[75, -30, -0.5, 'ground'], [100, -50, -1.5, 'ground'], [100, 0, -0.4, 'ground'],
                  [30, 60, -0.5, 'ground']],
        # the bus station and the streets west of the station, level with the platforms (terrain, above)
        'ground': [[-30, 0, 0], [-30, -50, 0], [-60, 30, 0], [-30, -100, 0]],
        'entrances': [
            ['Station building (bus station)', -12, 2, 0],
            ['East side (underpass)', 73, -28, 0],
        ],
        'area_names': [[30, -12, -1, 'Underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'buelach': {
        'name': 'Bülach',
        'origin': (8.53621, 47.52395),
        'bbox': (47.5199, 8.5297, 47.5279, 8.5427),
        'extent': (-150, -150, 150, 150),
        # The island station: platforms 1/2, 3/4 and 5/6 between the tracks (north-west to south-east), the station
        # building on the island of platform 3/4, and the underpass from platform 1/2 under the tracks to
        # Schaffhauserstrasse in the east, with a ramp to 1/2 and 5/6, stairs and a spiral ramp to 3/4, and two exits
        # in the east. Platform 3/4 runs on south-east past the end of tracks 5/6 and meets the sidewalk of
        # Bahnhofring at grade towards the bus station (Bülach, Bahnhof, A-E). OSM maps no lift. OSM has 3/4 as
        # platforms 3 and 4, 1/2 and 5/6 as multipolygons (relations 13389499 and 5759547). Left out: the bus
        # stops Bülach, Bahnhof Ost (8580622) and Bülach, Güterbahnhof (8580636) on Schaffhauserstrasse.
        'uics': ['8503400', '8503702'],
        # Level 0 is the surface of the platforms, about 428.1 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 428.1 on the track bed and 427.8-428.3 at the bus station
        # and along the south end of platform 3/4. East of the tracks Schaffhauserstrasse climbs: 427.2-427.4 at the
        # lower east exit, 432.2-432.3 at the upper one (spots below).
        #   -1  -4.6  the underpass: 27 steps on the stairs to platform 3/4 (4.6 m at 17 cm a step); its lower east
        #             exit has 22 steps (3.7 m, to 427.2), its upper one 44 steps (to 432.3, 8.7 m: 20 cm a step)
        'levels': {
            -1: (-4.6, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # The two east exits of the underpass are tagged level=-1;0, but neither ends at the height of the
            # platforms (terrain, above): the 22 steps of way 386957529 end 0.9 m below them, the 44 steps of way
            # 386957525 and the spiral path beside them (way 386957526) 4.1 m above. Without the level they take
            # their height from the step count and the spots below.
            ['tags', 'way', 386957529, {'level': None}],
            ['tags', 'way', 386957525, {'level': None}],
            ['tags', 'way', 386957526, {'level': None}],
            # the bus platforms of Bülach, Bahnhof Ost and Bülach, Güterbahnhof on Schaffhauserstrasse, stops of their
            # own that are not in this model: no path reaches the first in OSM, and the second (drawn without a
            # height) would hold the lower east exit on the level of the platforms
            ['drop', 688391445],
            ['drop', 688391444],
        ],
        # swisstopo terrain (as above), relative to the platforms (428.1 m): Schaffhauserstrasse east of the tracks
        'spots': [[92, 2, -0.8, 'ground'], [113, -26, -0.7, 'ground'], [110, 25, 4.1, 'ground']],
        # the bus station and Bahnhofring, level with the platforms (terrain, above)
        'ground': [[100, -95, 0], [120, -110, 0], [60, -75, 0]],
        'entrances': [
            ['Bahnhofring (bus station)', 100, -90, 0],
            ['Schaffhauserstrasse (underpass)', 92, 5, -0.05],
            ['Schaffhauserstrasse, upper (underpass)', 108, 23, 1.0],
        ],
        'area_names': [[50, -14, -1, 'Underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'wallisellen': {
        'name': 'Wallisellen',
        'origin': (8.59193, 47.41272),
        'bbox': (47.4087, 8.5854, 47.4167, 8.5984),
        'extent': (-150, -150, 240, 150),
        # The island platforms 3/4 and 5/6 (west-north-west to east-south-east; multipolygons in OSM, relations 9310569
        # and 9310568), the Glattalbahn and bus stops on Bahnhofplatz on the north side (Wallisellen, Bahnhof),
        # and two underpasses: the west one from Bahnhofplatz to Richtistrasse and Signumplatz in the south, with
        # stairs to both islands and a ramp to 3/4, and the east one from Bahnhofplatz to Richtiring, with ramps to
        # both islands and to both sides. OSM tags no level here: the heights come from the step counts and terrain. A path
        # along the north side of the tram stop (way 46603899, 59 m, no incline in OSM) ends at the foot of the stairs
        # from Bahnhofplatz in the west underpass: it is taken as the ramp down beside them (7.6 %). OSM marks platform
        # 5/6 wheelchair=no; its ramp from the east underpass is 11.6 % steep (39 m for 4.5 m). The extent reaches
        # east to the east underpass and the ends of the islands.
        'uics': ['8503129', '8587655'],
        # Level 0 is the surface of the platforms, about 431.2 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads 431.0-431.4 on the track bed and 430.8-431.1 on
        # Bahnhofplatz north of the tracks. The Richti quarter south of them is lower: 429.3-429.5 on Signumplatz and
        # Richtistrasse, 430.0 on Richtiring (spots below).
        #   -1  -4.5  the underpasses: 26 steps (two flights) from the west one to platform 5/6 and 23 to
        #             Bahnhofplatz (4.4 and 3.9 m at 17 cm a step, the square 0.3 m below the platforms), 28 to 3/4
        #             (4.8 m); 20 and 21 steps from the east one to Richtiring (3.4-3.6 m, from 430.0) and 22 to
        #             Bahnhofplatz (3.7 m)
        'levels': {
            -1: (-4.5, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # The west underpass (tagged layer=-1 only) is level -1 from its south mouth to the stairs at its north
            # end; without the level the builder let it rise along its 94 m.
            ['tags', 'way', 55640880, {'level': '-1'}],
            # the ramps from the east underpass up to the islands (incline=up, 39 and 42 m long, inside the islands'
            # outlines): without a level they would stay on the level of the platforms
            ['tags', 'way', 108022573, {'level': '-1;0'}],
            ['tags', 'way', 108022592, {'level': '-1;0'}],
        ],
        # swisstopo terrain (as above), relative to the platforms (431.2 m): the Richti quarter south of the tracks
        'spots': [[0, -87, -1.8, 'ground'], [-16, -118, -1.9, 'ground'], [30, -100, -1.7, 'ground'],
                  [46, -137, -1.7, 'ground'], [-135, -137, -2.8, 'ground'], [100, -149, -1.9, 'ground'],
                  [124, -98, -1.3, 'ground'], [150, -110, -1.2, 'ground']],
        # Bahnhofplatz and the streets north of the tracks, level with the platforms (terrain, above)
        'ground': [[13, 1, 0], [60, 20, 0], [130, -29, 0], [-30, 20, 0]],
        'entrances': [
            ['Bahnhofplatz (west underpass)', 13, 1, 0],
            ['Bahnhofplatz (east underpass)', 130, -29, 0],
            ['Richtistrasse (west underpass)', 0, -87, -0.36],
            ['Richtiring (east underpass)', 150, -108, -0.3],
        ],
        'area_names': [[20, -30, -1, 'West underpass'], [154, -75, -1, 'East underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'rueti': {
        'name': 'Rüti ZH',
        'origin': (8.85408, 47.26048),
        'bbox': (47.2565, 8.8476, 47.2645, 8.8606),
        'extent': (-150, -150, 170, 130),
        # Platform 1 on the south side with the bus station along it (Rüti ZH, Bahnhof), the island platform 2/3
        # (north-west to south-east), and two underpasses: the west one, a foot and cycle tunnel from the south side
        # to Haltbergstrasse and Caspar-Honegger-Strasse in the north, with stairs to both platforms; and the east one
        # from the bus station to a cutting on the north-east side, with a ramp down from each platform and stairs
        # to 2/3. OSM maps no lift.
        'uics': ['8503121', '8576103'],
        # Level 0 is the surface of the platforms and the bus station, about 482.0 m above sea level: swisstopo terrain
        # (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 481.7-482.3 on the track bed and
        # 481.5-482.3 round the bus station. North of the tracks the ground climbs (483.0 at the west underpass's
        # stairs, 485.4-486.8 on Haltbergstrasse), and the west underpass comes out on Caspar-Honegger-Strasse in a
        # cutting at 479.4; the east underpass's north end opens into a cutting at 478.3 that rises east to the
        # street (spots below).
        #   -1  -4.5  the underpasses: 26 steps from the west one to the south side, 31 to platform 2/3 and 34 to
        #             Haltbergstrasse (4.4-5.8 m at 17 cm a step: about 4.8 m below the platforms); 27 steps from the
        #             east one to platform 2/3 (4.6 m) and 11 + 11 to the bus station (3.7 m, from 481.5)
        'levels': {
            -1: (-4.5, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # The paths in the two tunnels are tagged layer=-1 only.
            ['tags', 'way', 351188949, {'level': '-1'}],
            ['tags', 'way', 351940889, {'level': '-1'}],
            ['tags', 'way', 1540281838, {'level': '-1'}],
            ['tags', 'way', 351940886, {'level': '-1'}],
            # The west tunnel (way 24977099, foot and cycle) begins on the arcade of platform 1 (node 271397560), 1.4 m
            # from its next node, at the foot of the 26 steps down from the south side: terrain reads 482.1 there,
            # the height of the platform, and every other way into the tunnel has 26-34 steps. It is redrawn from its
            # second node on, on level -1; its north end rises to the cutting on Caspar-Honegger-Strasse (way
            # 1120841684, spot below).
            ['drop', 24977099],
            ['way', [14024386796, 3577412069, 3577412068, 14024386789, 14024386788, 14024386787, 3577412071, 348273227],
             {'highway': 'footway', 'motor_vehicle': 'no', 'foot': 'designated', 'bicycle': 'designated',
              'layer': '-1', 'tunnel': 'yes', 'level': '-1'}],
            # The tunnel and the path on from it to Caspar-Honegger-Strasse are highway=service with
            # motor_vehicle=no and foot=designated: a foot and cycle path, walked as a footway (the builder leaves
            # service roads out).
            ['tags', 'way', 1120841684, {'highway': 'footway'}],
            ['tags', 'way', 351940885, {'highway': 'footway'}],
        ],
        # swisstopo terrain (as above), relative to the platforms (482.0 m)
        'spots': [[-28, 46, -2.6, 'ground'], [-40, 70, -2.7, 'ground'], [-35, 55, -0.7, 'ground'],
                  [7, 34, 1.0, 'ground'], [16, 20, 1.4, 'ground'], [40, 37, 3.4, 'ground'], [60, 30, 4.8, 'ground'],
                  [100, 20, 3.9, 'ground'], [139, 33, 3.8, 'ground'], [155, -71, 0.1, 'ground'],
                  [170, -60, 1.1, 'ground'], [-50, 0, -2.1, 'ground'],
                  [-30, -5, -0.9, 'ground']],
        # the bus station and the streets south of the tracks, level with the platforms (terrain, above)
        'ground': [[40, -40, 0], [86, -86, 0], [120, -90, 0], [0, -40, 0]],
        'entrances': [
            ['Bus station', 40, -40, 0],
            ['South side (west underpass)', -22, -1, 0],
            ['Haltbergstrasse (west underpass)', 7, 34, 0.22],
            ['Caspar-Honegger-Strasse (west underpass)', -28, 46, -0.58],
            ['North-east side (east underpass)', 155, -71, 0],
        ],
        'area_names': [[-16, 20, -1, 'West underpass'], [118, -63, -1, 'East underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'schwerzenbach': {
        'name': 'Schwerzenbach ZH',
        'origin': (8.65867, 47.38439),
        'bbox': (47.3804, 8.6522, 47.3884, 8.6652),
        'extent': (-130, -130, 150, 110),
        # Platform 1 on the east side with the bus station beside it (Schwerzenbach ZH, Bahnhof), the island platform
        # 2/3 (north-west to south-east), and the underpass from Kornstrasse in the south-west (stairs and a lift) to
        # Bahnstrasse and Widumstrasse in the north-east (stairs and a ramp), with a ramp to each platform, stairs to
        # 2/3 and to the bus station. A second, small underpass 130 m south-east is in the model as the builder infers
        # it (level -1 under the tracks; OSM gives it no level and no steps).
        'uics': ['8503127', '8576127'],
        # Level 0 is the surface of the platforms and the bus station, about 443.3 m above sea level: swisstopo
        # terrain (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 443.2-443.6 on the track bed
        # and 443.2-443.5 at the bus station; Kornstrasse and Bahnstrasse lie 0.4-0.7 m lower (spots below).
        #   -1  -4.2  the underpass: 26 and 25 steps on the stairs from the platforms (4.3-4.4 m at 17 cm a step), 24 to
        #             the bus station (4.1 m), 20 to Widumstrasse and 18 to Kornstrasse (3.4 and 3.1 m, from 0.6 and
        #             0.7 m below the platforms)
        'levels': {
            -1: (-4.2, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the paths in the underpass are tagged layer=-1 only: without a level the builder let it rise along its
            # 78 m to the stairs at its south-west end
            ['tags', 'way', 587409551, {'level': '-1'}],
            ['tags', 'way', 715294348, {'level': '-1'}],
            ['tags', 'way', 1291918638, {'level': '-1'}],
            ['tags', 'way', 10997880, {'level': '-1'}],
            # the ramp from the underpass up to platform 1 (incline=up, 32 m), as the one to 2/3 (way 108911218)
            ['tags', 'way', 639089116, {'level': '-1;0'}],
        ],
        # swisstopo terrain (as above), relative to the platforms (443.3 m)
        'spots': [[-5, -36, -0.7, 'ground'], [35, 47, -0.6, 'ground'], [0, 53, -0.4, 'ground']],
        # the bus station, level with the platforms (terrain, above)
        'ground': [[60, -15, 0], [80, -30, 0]],
        'entrances': [
            ['Bus station', 60, -15, 0],
            ['Kornstrasse (underpass)', -5, -36, 0],
            ['Bahnstrasse (underpass)', 0, 53, 0],
            ['Widumstrasse (underpass)', 35, 47, 0],
        ],
        'area_names': [[15, 5, -1, 'Underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'horgen': {
        'name': 'Horgen',
        'origin': (8.59669, 47.26170),
        'bbox': (47.2588, 8.5924, 47.2646, 8.6009),
        'extent': (-170, -92, 165, 45),
        # The station on the lake line between the lake and the town: the island platform 3/4 (a multipolygon in OSM,
        # relation 14195106, about 310 m long, west-north-west to east-south-east, its stairwells drawn as holes), the
        # bus station along Bahnhofstrasse on the town side (Horgen, Bahnhof, A-F), the main underpass in the middle
        # (stairs to the platform, the lake side and Bahnhofstrasse), the west underpass (stairs and a ramp from the
        # platform, stairs and a 15 % path from the bus station, a ramp up to Seegartenstrasse on the lake side), and
        # the footbridge at the east end with lifts and stairs to the platform, the lake side and Bahnhofstrasse, on to
        # the Piazza deck of the Schinzenhof up the hill. Left out: the car ferry's landing Horgen (See) (8503672) and
        # the bus stops in the town, stops of their own.
        'uics': ['8503204', '8503855'],
        # Level 0 is the surface of the platform and the bus station, about 409.1 m above sea level: swisstopo terrain
        # (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 408.8-409.4 along the platform and
        # 409.1-409.3 at the bus station. Bahnhofstrasse east of the bus station lies 0.5-1.2 m lower (407.9-408.6),
        # the lake side 0.1-0.8 m lower (408.3-409.0), Seegartenstrasse west of the station 1.1 m lower (408.0).
        #   -1  -4.6  the main underpass: 26 steps on the stairs from the platform (4.4 m at 17 cm a step), 24 from the
        #             lake side and 23 from Bahnhofstrasse (4.1 and 3.9 m, from 0.8 and 0.6 m below the platform)
        #    1  +6.8  the footbridge: 40 steps on its stairs from the lake side (6.8 m). The Piazza at its south end is
        #             level with it: 26 steps up from Bahnhofstrasse (408.2 m) to a terrace at 412.6 m (terrain reads
        #             412.5 there), then 22 steps up to the Piazza (3.7 m: 416.3 m, against 415.9 m for the footbridge)
        # The west underpass is not as deep: 19 steps from the bus station (3.2 m) and 25 from the platform (4.3 m),
        # its north mouth open to the lake side at 405.3 m (terrain). It goes on level -0.8 (3.7 m down; osm_edits).
        'levels': {
            -1: (-4.6, 'Underpass'),
            0: (0.0, 'Street level'),
            1: (6.8, 'Footbridge'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the main underpass (tunnel=yes, layer=-1, no level) on level -1
            ['tags', 'way', 17501481, {'level': '-1'}],
            ['tags', 'way', 642564616, {'level': '-1'}],
            # the west underpass and the ways down to it (OSM has level -1 or 0;-1 on some of them) on level -0.8, see
            # the levels; the stairs from the platform (way 119806476) are tagged level=-1 alone
            ['tags', 'way', 68537245, {'level': '-0.8'}],
            ['tags', 'way', 642564634, {'level': '-0.8'}],
            ['tags', 'way', 1235575725, {'level': '-0.8'}],
            ['tags', 'way', 68537491, {'level': '0;-0.8'}],
            ['tags', 'way', 119806476, {'level': '0;-0.8'}],
            ['tags', 'way', 293130182, {'level': '0;-0.8'}],
            ['tags', 'way', 642564643, {'level': '0;-0.8'}],
            # The path from Seegartenstrasse down to the west underpass's mouth (way 290608265, 34 m) is tagged level=-1
            # all along; it starts on the street, 1.1 m below the platform (spot below).
            ['tags', 'way', 290608265, {'level': None}],
            # The stairs from the lake side and from Bahnhofstrasse into the main underpass are tagged level=0;-1 and
            # -1;0, but neither street is at the height of the platform (terrain, above): they take their height from
            # the step count.
            ['tags', 'way', 17501476, {'level': None}],
            ['tags', 'way', 124902901, {'level': None}],
        ],
        # swisstopo terrain (as above), relative to the platform (409.1 m): Seegartenstrasse and Bahnhofstrasse
        'spots': [[-123, 41.6, -1.1, 'ground'], [30, -40, -0.7, 'ground'], [0, -30, -0.5, 'ground'],
                  [53.9, -53.7, -1.0, 'ground']],
        # The bus station is level with the platform. The lift from the footbridge down to Bahnhofstrasse (OSM: level
        # 0;1) stops on level 0, though the street at its door reads 407.9 m (1.2 m lower): a lift serves whole levels
        # in the model, and the street falls from it to the spot above.
        'ground': [[-50, -18, 0], [-80, -12, 0], [71.2, -61.4, 0]],
        'entrances': [
            ['Bus station (Bahnhofstrasse)', -50, -18, 0],
            ['Bahnhofstrasse (underpass)', 38.8, -38.2, -0.15],
            ['Lake side (underpass)', 58, 3.2, 0],
            ['Seegartenstrasse (west underpass)', -123, 41.6, -0.13],
            ['Bahnhofstrasse (footbridge lift)', 71, -61, 0],
            ['Lake side (footbridge lift)', 91, -8, 0],
            ['Piazza (footbridge)', 60, -87, 1],
        ],
        'area_names': [[48, -20, -1, 'Underpass'], [-97, 12, -0.8, 'West underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'oberglatt': {
        'name': 'Oberglatt ZH',
        'origin': (8.51039, 47.47022),
        'bbox': (47.4673, 8.5061, 47.4731, 8.5146),
        'extent': (-110, -160, 120, 160),
        # Platform 1 on the east side with the bus stop beside it at the same height (Oberglatt ZH, Bahnhof), the
        # island platform 2/3 (a multipolygon in OSM, relation 9343582; both about 320 m long, south-south-east to
        # north-north-west), and the underpass in the middle: stairs (33 steps) and a ramp to 2/3, stairs and a ramp to
        # platform 1, on east under the bus stop to an open forecourt with ramps up to Allmendstrasse and
        # Kaiserstuhlstrasse, and west to a cutting with stairs and a path up to Zürcherstrasse on the hillside. OSM maps
        # no lift. The bus stop's westbound edge on Zürcherstrasse has no platform in OSM; it is tied to the nearest
        # path (31 m from ATLAS).
        'uics': ['8503312', '8573237'],
        # OSM gives no level here (the underpass is tunnel=yes, layer=-1). Level 0 is the surface of the platforms and the
        # bus stop, about 430.7 m above sea level: swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch,
        # 10.12.2026) reads 430.3-430.8 on the platforms and at the bus stop. The hillside to the west climbs (432.2-
        # 432.9 at the top of the west stairs, 436.5 on Zürcherstrasse), the ground to the east falls (428.6-429.4).
        #   -1  -4.4  the underpass: terrain reads its two open ends, the forecourt in the east (426.2-426.3 over 8 m)
        #             and the cutting in the west (426.4-426.5), 4.3-4.5 m below the platforms. The stairs to 2/3 have 33
        #             steps (5.6 m at 17 cm a step; 13 cm here): the measured floor wins. The ramps to 2/3 (40 m) and
        #             to platform 1 (36 m) come out at 11 and 12 %.
        'levels': {
            -1: (-4.4, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the underpass (tagged layer=-1 only) and the paths in the west cutting on level -1 (terrain, above)
            ['tags', 'way', 680201206, {'level': '-1'}],
            ['tags', 'way', 11286912, {'level': '-1'}],
            ['tags', 'way', 639322285, {'level': '-1'}],
            ['tags', 'way', 1282401738, {'level': '-1'}],
            ['tags', 'way', 1282401739, {'level': '-1'}],
            # The ramp to platform 1 is drawn in two parts (way 1274739109 in the tunnel, 18 m, and way 639322284 on
            # the platform, 18 m), both incline=up: one way with level=-1;0 over the same nodes, so the climb runs
            # over the whole 36 m (12 %) instead of the builder sharing it out between them.
            ['drop', 1274739109],
            ['drop', 639322284],
            ['way', [6024408786, 11836107331, 6024408787], {'highway': 'footway', 'incline': 'up', 'level': '-1;0'}],
        ],
        # swisstopo terrain (as above), relative to the platforms (430.7 m): the top of the west stairs and the path
        # beside them up to Zürcherstrasse, the ramps and stairs up from the east forecourt
        'spots': [[-23.7, 14.8, 1.5, 'ground'], [63.3, 2.0, -1.3, 'ground'], [57.2, 69.8, -2.1, 'ground'],
                  [50.1, 46.7, -1.4, 'ground'], [-28.7, 17.3, 2.2, 'ground']],
        # the bus stop, level with the platforms; the east forecourt, level with the underpass (terrain, above)
        'ground': [[22.6, 17.7, 0], [50.2, 34.1, -1], [48.4, 39.8, -1]],
        'entrances': [
            ['Bus stop (east side)', 22.6, 17.7, 0],
            ['Kaiserstuhlstrasse (underpass)', 57.2, 69.8, -0.47],
            ['Allmendstrasse (underpass)', 63.3, 2.0, -0.21],
            ['West side (underpass)', -28.7, 17.3, 0.57],
        ],
        'area_names': [[20, 18, -1, 'Underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'affoltern-albis': {
        'name': 'Affoltern am Albis',
        'origin': (8.44620, 47.27586),
        'bbox': (47.273, 8.442, 47.2788, 8.4504),
        'extent': (-110, -140, 115, 140),
        # The station of the Knonaueramt: platform 1 on the south-east side with the station building and Bahnhofplatz
        # with the bus station beside it (Affoltern a.A., Bahnhof, A-D), the island platform 2/3 (OSM draws both about
        # 320 m long, south-west to north-east), and the underpass in the middle: stairs and a ramp from each platform,
        # and 37 steps up to Alte Obfelderstrasse on the north-west side, which lies higher. OSM maps no lift. Left
        # out: the foot and cycle tunnel 130 m south-west with stairs up to the end of platform 2/3 (ways 117127415 and
        # 117127407): OSM has no step count on the stairs (drawn 23 m long) and nothing gives the tunnel's height.
        'uics': ['8502224', '8573178'],
        # Level 0 is the surface of the platforms, about 494.6 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads 494.4-494.9 on the platforms and 494.2 at the bus
        # station. The north-west side climbs: 496.6 at the top of the underpass's stairs, 497.0 on Alte
        # Obfelderstrasse (spots below).
        #   -1  -4.4  the underpass: 26 steps on the stairs from each platform (4.4 m at 17 cm a step); 37 steps up to
        #             Alte Obfelderstrasse (6.3 m: 496.5 m, terrain 496.6)
        'levels': {
            -1: (-4.4, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the underpass under the tracks (tunnel=yes, layer=-1, no level) on level -1
            ['tags', 'way', 184538933, {'level': '-1'}],
            # The ramp from platform 1 runs along the platform: 19 m in the open (way 184538932) and 19 m under the
            # station building (way 184538935, tunnel=yes), neither with a level or an incline, inside the platform's
            # outline. Without levels the whole 4.4 m went into the covered part (24 %). It is taken to fall evenly
            # over both (11.6-11.8 %), through level -0.5 where they meet.
            ['tags', 'way', 184538935, {'level': '-0.5;-1'}],
            ['tags', 'way', 184538932, {'level': '0;-0.5'}],
            # the stairs from the platforms are tagged level=-1 alone; their tops are on the platforms
            ['tags', 'way', 184172480, {'level': '0;-1'}],
            ['tags', 'way', 184172483, {'level': '0;-1'}],
            # the stairs up to Alte Obfelderstrasse (level=-1 alone) take their height from the step count
            ['tags', 'way', 184172484, {'level': None}],
            # the ramp up to platform 2/3 (way 184172486, 33 m, tagged level=-1) ends on the platform: 13.2 %
            ['tags', 'way', 184172486, {'level': '-1;0'}],
            # the foot and cycle tunnel at the south-west end and its stairs to platform 2/3, left out (see above)
            ['drop', 117127407],
            ['drop', 117127415],
        ],
        # swisstopo terrain (as above), relative to the platforms (494.6 m): Alte Obfelderstrasse north-west of the
        # tracks
        'spots': [[-2.2, 23.0, 2.0, 'ground'], [2.6, 31.5, 2.4, 'ground']],
        # the bus station on Bahnhofplatz, level with the platforms (terrain, above)
        'ground': [[50, 17, 0], [21, -20, 0]],
        'entrances': [
            ['Bahnhofplatz (bus station)', 30, 4, 0],
            ['Alte Obfelderstrasse (underpass)', 2.6, 31.5, 0.64],
        ],
        'area_names': [[6, 5, -1, 'Underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'bassersdorf': {
        'name': 'Bassersdorf',
        'origin': (8.62601, 47.43850),
        'bbox': (47.4356, 8.6218, 47.4414, 8.6303),
        'extent': (-130, -75, 150, 60),
        # Platform 1 on the north side along the station building, level with the bus station (Bassersdorf, Bahnhof)
        # and Bahnhofstrasse, the island platform 2/3 (a multipolygon in OSM, relation 9336524, its stairwell and ramp
        # drawn as holes; west to east), and the underpass from the north side, by 25 steps from the bus station and a
        # 49 m ramp, under the tracks to the lower ground south of them, where it comes out at grade, with stairs and
        # a ramp up to 2/3. A path runs on from its south mouth to Pöschenstrasse and the stop Bassersdorf, Bahnhof Süd.
        # Platform 1 needs no crossing (OSM: wheelchair=no on it, which the model does not use). OSM maps no lift.
        # Left out: the Wallisellerwegli foot and cycle tunnel 150 m west, outside the extent.
        'uics': ['8503307', '8503700', '8510517'],
        # Level 0 is the surface of the platforms, about 455.0 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 454.6-455.4 on the platforms and 454.6-455.1 at the bus
        # station and on the north side. South of the tracks the ground is lower: 451.3-451.4 at the underpass's south
        # mouth, rising to 453.4 on Pöschenstrasse (spots below).
        #   -1  -4.0  the underpass: 25 steps on the stairs from the bus station (4.3 m at 17 cm a step, from 455.1 m);
        #             its south mouth reads 451.3 (3.7 m down)
        'levels': {
            -1: (-4.0, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the underpass under the tracks (tunnel=yes, layer=-1, no level) on level -1
            ['tags', 'way', 638970305, {'level': '-1'}],
            # the ramp up to platform 2/3 (way 104596502, incline=up, 35 m, no level), drawn in a hole of the platform:
            # from the underpass to the platform (11.3 %)
            ['tags', 'way', 104596502, {'level': '-1;0'}],
            # The ramp from the north side (incline=down, no level) is drawn in two parts: 30 m in the open (way
            # 638970306) and 20 m under the tracks (way 857918785, tunnel=yes). Without levels the solver put the fall
            # unevenly on them (12 % in places); it is taken to fall evenly over both (8.1 %), through level -0.6 where
            # they meet.
            ['tags', 'way', 638970306, {'level': '0;-0.6'}],
            ['tags', 'way', 857918785, {'level': '-0.6;-1'}],
        ],
        # swisstopo terrain (as above), relative to the platforms (455.0 m): the path from the underpass's south mouth
        # to Pöschenstrasse and the stop Bahnhof Süd
        'spots': [[-2.3, -22, -3.6, 'ground'], [50, -33, -1.7, 'ground'], [86.8, -41.3, -1.6, 'ground'],
                  [79.1, -58.6, -2.0, 'ground']],
        # the bus station, the top of the north ramp and the path west along the tracks (454.4 m, cut by the extent),
        # level with the platforms (terrain, above)
        'ground': [[0, 25, 0], [-24.7, 34.9, 0], [-101.5, 53.6, 0]],
        'entrances': [
            ['Bus station (north side)', 0, 25, 0],
            ['South side (underpass)', -2.3, -22, -1],
        ],
        'area_names': [[2, 0, -1, 'Underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'pfaeffikon': {
        'name': 'Pfäffikon ZH',
        'origin': (8.78539, 47.36677),
        'bbox': (47.3639, 8.7812, 47.3697, 8.7896),
        'extent': (-125, -110, 100, 120),
        # The station on the line to Wetzikon: two side platforms (north-west to south-east), platform 1 on the south-
        # west side with the station building and Bahnhofstrasse, platform 2 on the north-east side with the bus station
        # along its back (Pfäffikon ZH, Bahnhof; the bus platform, way 676838367, runs 4 m from platform 2's centre
        # line, between it and the bus lane), and the underpass at the north-west end: stairs from platform 1, a ramp
        # from platform 2 and stairs to Zelglistrasse on the north-east side, an open cutting with 10 steps and a path up
        # to Bahnhofstrasse on the south-west side. OSM draws both platforms as lines (their centres), with no path
        # along them. Left out: the level crossings of Russikerstrasse and Hittnauerstrasse, 230-290 m away.
        'uics': ['8503301', '8573499'],
        # Level 0 is the surface of the platforms, about 547.7 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 547.3-548.0 along both platforms and 548.0-548.2 at the bus
        # station and on Zelglistrasse; Bahnhofstrasse south-west of the tracks lies 0.5-0.8 m lower (546.9-547.2).
        #   -1  -4.4  the underpass: OSM counts no steps on its stairs, but its south-west mouth is open, and terrain
        #             reads its floor there: 543.3-543.7 m at the foot of the stairs from platform 1. The 10 steps from
        #             Bahnhofstrasse (546.9 m) end 1.7 m lower, at 545.2 m (-2.4 m), where the open cutting climbs
        #             to from the mouth (about 10 %).
        'levels': {
            -1: (-4.4, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # The underpass (way 32845721, tunnel=yes, layer=-1, no level) runs from Zelglistrasse under the tracks to
            # the foot of the 10 steps on the south-west side. It is level -1 to its mouth (node 5565823227, where the
            # stairs from platform 1 come down); from there it climbs in the open cutting to the foot of the steps
            # (spot below).
            ['drop', 32845721],
            ['way', [370015771, 5565823227], {'highway': 'footway', 'layer': '-1', 'tunnel': 'yes', 'level': '-1'}],
            ['way', [5565823227, 370015775], {'highway': 'footway', 'layer': '-1', 'tunnel': 'yes'}],
            ['tags', 'way', 581786559, {'level': '-1'}],
            # The platforms are lines (railway=platform, the centre of each); the paths that reach them end on their
            # nodes. A path along each, on its nodes, so the stops are reached by what OSM maps (without it the builder
            # tied platform 1 to the bus station across both tracks).
            ['way', [2919830757, 8236772842, 8236772853, 8236772871, 2919830306, 2919830760, 5565823231, 2919830761],
             {'highway': 'footway'}],
            ['way', [5565823223, 1429451832, 3406951345, 1421479129, 3565578146], {'highway': 'footway'}],
            # the bus platform (a line too, highway=platform, no path to it in OSM)
            ['way', [6338020947, 6338020948], {'highway': 'footway'}],
        ],
        # The bus platform and platform 2 are one paved strip between track 2 and the bus lane (their centre lines lie
        # 4 m apart, nothing mapped between them): walked across at three places.
        'links': [[17.4, -5.7, 14.5, -8.4, 0], [-10.0, 24.3, -12.8, 21.7, 0], [45.0, -35.8, 42.0, -38.6, 0]],
        # swisstopo terrain and the step count (as above), relative to the platforms (547.7 m): the foot of the 10 steps
        # in the cutting, Bahnhofstrasse at their top and at the path up from the cutting
        'spots': [[-93.8, 58.2, -2.4, 'bridge'], [-103.4, 49.5, -0.8, 'ground'], [-81.7, 45.1, -0.5, 'ground'],
                  [-85.4, 39.1, -0.7, 'ground']],
        # The stairs from the underpass up to Zelglistrasse (way 32845724, 13 m, no step count) end at the street,
        # level with the platforms (terrain 547.7 m).
        'ground': [[-75.3, 93.7, 0]],
        'entrances': [
            ['Bus station (Zelglistrasse)', 17.4, -5.7, 0],
            ['Station building (Bahnhofstrasse)', -29.6, -0.8, 0],
            ['Bahnhofstrasse (underpass)', -82.1, 46.3, 0],
            ['Zelglistrasse (underpass)', -75.3, 93.7, 0],
        ],
        'area_names': [[-75, 75, -1, 'Underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'dietlikon': {
        'name': 'Dietlikon',
        'origin': (8.61937, 47.42002),
        'bbox': (47.4171, 8.6151, 47.4229, 8.6236),
        'extent': (-130, -175, 85, 150),
        # The station on the line to Winterthur, on a shelf between the village up the hill in the west and the lower
        # ground in the east: platform 1 on the west side with the station building and the bus stops along
        # Bahnhofstrasse (Dietlikon, Bahnhof West), the island platform 2/3 (a multipolygon in OSM, relation 5763916,
        # about 310 m long, south-south-west to north-north-east), and three ways across the tracks: the main underpass
        # (stairs from both platforms, a ramp from each, out at grade on Claridenstrasse in the east), the north
        # underpass (stairs from the island, a path down from the north end of platform 1, out at grade on the east
        # side), and the footbridge Bahnbrüggli over the south end of the platforms (46 steps from each platform, a
        # path down the hill to Dornenstrasse in the west, a ramp and 28 steps down to Claridenstrasse in the east).
        # OSM maps no lift: the island is reached by ramps, 15-17 % steep as OSM draws them (25 and 28 m for 4.2 m),
        # which the model does not count as step-free. Left out: Dietlikon, Bahnhof Ost and Dietlikon, Schwimmbad,
        # bus stops of their own 120-200 m away.
        'uics': ['8503306', '8588314'],
        # Level 0 is the surface of the platforms, about 445.4 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 445.2-445.5 along the platforms and on Bahnhofstrasse by the
        # station building. The village rises to the west (451-457 within 60-100 m), the east side lies lower: 442.0-
        # 442.6 where the main underpass comes out on Claridenstrasse, 441.5-442.3 at the north underpass's mouths.
        #   -1  -4.2  the main underpass: 23 steps from Bahnhofstrasse (3.9 m at 17 cm a step) and 26 from the island
        #             (4.4 m)
        #    1  +7.8  the Bahnbrüggli: 46 steps up from platform 1 and 46 from the island (7.8 m); its east stairs come
        #             down 28 steps to 447.7 m (terrain), so the bridge stands at 452.5-453.2 m
        # The north underpass is not as deep: it opens at grade at both ends (442.3 m at its west mouth, 3.1 m below
        # the platforms). It goes on level -0.74 (3.1 m down; osm_edits); OSM counts no steps on its stairs.
        'levels': {
            -1: (-4.2, 'Underpass'),
            0: (0.0, 'Street level'),
            1: (7.8, 'Footbridge'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the north underpass (OSM: level=-1), the path from its west mouth and the stairs down to it from the island,
            # 3.1 m down (see the levels)
            ['tags', 'way', 14007937, {'level': '-0.74'}],
            ['tags', 'way', 387338512, {'level': '-0.74'}],
            ['tags', 'way', 387338516, {'level': '0;-0.74'}],
            ['tags', 'node', 3906390705, {'level': None}],
            # The ends of the Bahnbrüggli are tagged level=0 on their nodes, but none is at the height of the platforms:
            # the top of its east ramp on Claridenstrasse reads 448.5 m, the foot of its east stairs 447.7 m and the end
            # of the path down to Dornenstrasse 451.4 m (terrain; spots below). Without the tag they take their height
            # from the spots.
            ['tags', 'node', 1240354110, {'level': None}],
            ['tags', 'node', 132843078, {'level': None}],
            ['tags', 'node', 1240354109, {'level': None}],
        ],
        # swisstopo terrain (as above), relative to the platforms (445.4 m): Claridenstrasse at the main underpass's
        # east mouth, the path at the north underpass's west mouth, and the ends of the Bahnbrüggli
        'spots': [[27.9, 9.3, -3.4, 'ground'], [25.7, -6.3, -2.8, 'ground'], [38.6, 138.4, -2.9, 'ground'],
                  [-31, -127.1, 3.1, 'ground'], [-45.9, -168.1, 2.3, 'ground'], [-123.6, -121.8, 6.0, 'ground']],
        # Bahnhofstrasse and the bus stops beside platform 1, level with the platforms (terrain, above)
        'ground': [[-33, 0, 0], [-20, 20, 0]],
        'entrances': [
            ['Bahnhofstrasse (station building)', -20, 20, 0],
            ['Claridenstrasse (underpass)', 25.7, -6.3, -0.74],
            ['North underpass, east side', 68.7, 126.7, -0.87],
            ['Bahnbrüggli, Claridenstrasse', -31, -127.1, 0.35],
            ['Bahnbrüggli, Dornenstrasse', -123.6, -121.8, 0.88],
        ],
        'area_names': [[8, 20, -1, 'Underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'duebendorf': {
        'name': 'Dübendorf',
        'origin': (8.62298, 47.40046),
        'bbox': (47.3976, 8.6187, 47.4034, 8.6272),
        'extent': (-145, -95, 150, 85),
        # The station on the line to Uster: the island platform 3/4 (a multipolygon in OSM, relation 9310415, about
        # 300 m long, west-north-west to east-south-east, its west end on the bridge over Ueberlandstrasse's foot and
        # cycle path), the station building and the bus station on the south side (Dübendorf, Bahnhof), the stops of
        # Dübendorf, Bahnhof Nord on Ueberlandstrasse on the north side, and the long foot and cycle underpass from the
        # south-west (Bahnhofstrasse, at its own height) to the north-east (Wangenstrasse), with stairs and a ramp to
        # the platform, stairs to the station building, and stairs with a bicycle ramp and a lift up to the north
        # side. At the west end of the platform stairs go down to the path under the railway bridge. Left out:
        # Dübendorf, Lindenplatz and the other stops of the town, stops of their own.
        'uics': ['8503128', '8587653', '8590548'],
        # Level 0 is the surface of the platform, about 440.3 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 440.3 along the platform (the track bed 439.6-439.8). The
        # station building and the bus station on the south side lie 0.6-0.7 m lower (439.6-439.7); south-west of them
        # the town falls to the Glatt (437.4 on Bahnhofstrasse at the underpass's south-west mouth, 435.6 at the mouth
        # itself). Ueberlandstrasse on the north side is higher: 441.1-441.4 beside the station, rising east (442.1 at
        # 90 m, 443.3 at 140 m) and falling west to 433.0 where its foot and cycle path passes under the railway at the
        # platform's west end.
        #   -1  -4.6  the underpass: 27 steps on the stairs from the platform (4.6 m at 17 cm a step), 25 from the
        #             station building (4.3 m, from 0.6 m below the platform); terrain at its south-west mouth reads
        #             435.6 (-4.7)
        #    1  +1.2  the north side at the lift: terrain reads 441.4-441.5 at its door and on Ueberlandstrasse beside it
        'levels': {
            -1: (-4.6, 'Underpass'),
            0: (0.0, 'Platforms'),
            1: (1.2, 'North side'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # The underpass (way 149481330, tunnel=yes, layer=-1, no level) is level from its south-west mouth to the
            # foot of the stairs up to the north side (node 10091839526); from there it rises 40 m to its north-east
            # mouth in a cutting (terrain 439.1-439.2, 1.1 m below the platform; spots below). Without it the builder
            # let the whole underpass slope between its mouths.
            ['drop', 149481330],
            ['way', [565449829, 11606541763, 11606541764, 1366943238, 1366943242, 761495943, 761495960, 1366943251,
                     11606541752, 11606541753, 1366943252, 10654472049, 10091839526],
             {'highway': 'footway', 'foot': 'designated', 'layer': '-1', 'tunnel': 'yes', 'level': '-1'}],
            ['way', [10091839526, 4546660927, 1366943259, 1366943261],
             {'highway': 'footway', 'foot': 'designated', 'layer': '-1', 'tunnel': 'yes'}],
            # the stairs (27 steps) and the ramp (37 m) from the platform are tagged level=-1 alone
            ['tags', 'way', 85255866, {'level': '0;-1'}],
            ['tags', 'way', 162363184, {'level': '0;-1'}],
            # the stairs from the station building (25 steps) are tagged level=0;-1, but their top is 0.6 m below the
            # platform (terrain, above): they take their height from the step count
            ['tags', 'way', 60826818, {'level': None}],
            # The lift (OSM: level=-1;0) goes up to the north side, 1.2 m above the platform: level 1 here.
            ['tags', 'way', 1144695289, {'level': '-1;1'}],
            # The stairs beside it climb in two flights from the underpass to the north side, the upper one (25 steps)
            # winding round (ways 1144695290 and 312650425, with a bicycle ramp): one flight from -1 to 1 here, so the
            # steps between do not land on level 0 halfway up (5.8 m in all; terrain reads 441.5 at the top).
            ['drop', 1144695290],
            ['drop', 312650425],
            ['way', [10091839526, 10091839522, 3185181833, 3185181831, 3185181829, 3185181830, 3185181832, 3185181834,
                     3185181835, 3185181836, 10654472073, 10654472074, 3185181838],
             {'highway': 'steps', 'incline': 'up', 'level': '-1;1', 'ramp': 'yes', 'ramp:bicycle': 'yes',
              'handrail': 'yes'}],
            # A passage and stairs into the basement of the shop south of the bus station (ways 639067263 and 639067262,
            # building 442997265): not part of the station, a dead end on level -1 in the model.
            ['drop', 639067263],
            ['drop', 639067262],
            # Ueberlandstrasse's foot and cycle path (way 723982428, a sidewalk) passes under the railway bridge at the
            # platform's west end, 7.3 m below the platform (terrain 433.0), where the stairs from the platform come
            # down to it: that stretch is marked as a tunnel, so the platform's outline above it (on the bridge) does
            # not hold it on level 0. The path to the foot of the stairs (way 44934670) likewise.
            ['drop', 723982428],
            ['way', [6790031821, 6790031822, 565825596, 5271530230],
             {'highway': 'path', 'foot': 'designated', 'bicycle': 'designated', 'footway': 'sidewalk', 'lit': 'yes'}],
            ['way', [5271530230, 569773384, 473709397],
             {'highway': 'path', 'foot': 'designated', 'bicycle': 'designated', 'lit': 'yes', 'tunnel': 'yes',
              'layer': '-1'}],
            ['way', [473709397, 565463448, 473709398, 1599246857, 565463451, 9533247829, 473709399, 565463452, 1599246856,
                     11573575513, 11573575516, 6403467981, 6403467984, 4546660941, 4242516686, 4546660942, 6516153545,
                     6516153546, 748319800, 11573575501, 11573575491, 11573575494, 473709413, 11573575489, 11573575476,
                     473709414, 11573575487, 6953057655, 473709415, 6953057656, 473709416, 473709417, 566507795, 566507789,
                     11271505052, 5491980139, 566585548],
             {'highway': 'path', 'foot': 'designated', 'bicycle': 'designated', 'footway': 'sidewalk', 'lit': 'yes'}],
            ['tags', 'way', 44934670, {'tunnel': 'yes', 'layer': '-1'}],
            # The stairs from the west end of the platform down to it carry step_count=50 (8.5 m at 17 cm a step), more
            # than the 7.3 m both flights (ways 105307655 and 545427183) climb together: the count of both, taken from
            # the heights at the ends instead.
            ['tags', 'way', 105307655, {'step_count': None}],
        ],
        # swisstopo terrain (as above), relative to the platform (440.3 m): the underpass's north-east mouth and the path
        # up from it to Wangenstrasse (2.5 m in 26 m: the model draws it steeper, up to 15 %, where it passes levels 0
        # and 1, and does not count it step-free; the lift is the step-free way), the stairs up to Alpenstrasse,
        # Bahnhofstrasse south-west of the station, the station building and the bus station, Ueberlandstrasse along
        # the north side, and its path under the railway bridge
        'spots': [[60.5, 28.7, -1.1, 'ground'], [63.2, 27.9, -1.2, 'ground'], [85.8, 23.5, 1.3, 'ground'],
                  [61.7, 34.1, -1.3, 'ground'], [63.4, 43.4, 2.5, 'ground'], [61.1, 56.6, 3.5, 'ground'],
                  [-33, -53, -2.9, 'ground'], [4.7, -29.4, -0.6, 'ground'], [20, -52, -0.7, 'ground'],
                  [-136.1, 80.1, -7.3, 'bridge'], [-138.7, 81.5, -7.4, 'bridge'], [-115.7, 93.6, -7.0, 'ground'],
                  [-88.9, 94.5, -5.6, 'ground'], [-60.6, 87.4, -3.4, 'ground'], [-31, 69.4, -1.7, 'ground'],
                  [-13.9, 55.4, -0.8, 'ground'], [20.2, 32, 0.8, 'ground'], [69.7, -4.2, 1.4, 'ground'],
                  [91.7, -13.6, 1.8, 'ground'], [140, -40, 3.0, 'ground']],
        # the north side at the lift, level 1 (terrain, above)
        'ground': [[24.6, 13.8, 1], [30, 22.7, 1], [42.7, 12.5, 1]],
        'entrances': [
            ['Station building (bus station)', 7.5, -31, 0],
            ['South-west (underpass, Bahnhofstrasse)', -33, -53, -0.69],
            ['North side (lift and stairs, Ueberlandstrasse)', 30, 22.7, 1],
            ['North-east (underpass, Wangenstrasse)', 85.8, 23.5, 1],
            ['Path under the railway (west end)', -138.7, 81.5, -1.79],
        ],
        'area_names': [[0, -15, -1, 'Underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'meilen': {
        'name': 'Meilen',
        'origin': (8.64452, 47.26975),
        'bbox': (47.2669, 8.6403, 47.2726, 8.6488),
        'extent': (-195, -75, 150, 95),
        # the hillside north of the station and the gardens down by the lake south-west of it: not part of the station
        'extent_cut': [(-140, 70, 150, 95), (-195, -75, -90, -40)],
        # The station on the right bank of the lake: the island platform 2/3 (a multipolygon in OSM, relation 10875146,
        # about 310 m long, west-north-west to east-south-east, its stairwell and ramp drawn as holes), the bus station
        # on the lake side along Dorfstrasse (Meilen, Bahnhof), the underpass west of the platform's middle (stairs and
        # a ramp to the platform, stairs to Dorfstrasse and to the north side, and a sloping path out to the west along
        # the tracks), and the west underpass at the platform's west end (stairs to the platform, to Kirchgasse and to
        # Obere Kirchgasse). OSM maps no lift.
        'uics': ['8503104', '8576080'],
        # Level 0 is the surface of the platform and the bus station, about 420.8 m above sea level: swisstopo terrain
        # (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 420.7-420.9 along the platform (the
        # track bed 420.0-420.2). The lake side lies a little lower (419.5-420.1 at the bus station and on
        # Dorfstrasse), the north side climbs (420.9 at the top of the underpass's north stairs, 424.2 25 m on).
        #   -1  -4.6  the underpasses: 27 steps on the stairs from the platform to each (4.6 m at 17 cm a step), 28 from
        #             the north side (4.8 m, from 0.1 m above the platform)
        # The main underpass rises 0.75 m to its south end (-0.85, 3.85 m down): 19 steps from Dorfstrasse (3.2 m, from
        # 0.7 m below the platform), and terrain reads 416.9 m where it opens to the path west.
        'levels': {
            -1: (-4.6, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # The main underpass (way 30715517, tunnel=yes, layer=-1, no level) on level -1 from its north stairs to the
            # foot of the stairs and the ramp from the platform, then up 0.75 m to its south end (see the levels).
            ['drop', 30715517],
            ['way', [339703372, 3903058288], {'highway': 'footway', 'layer': '-1', 'tunnel': 'yes', 'level': '-1'}],
            ['way', [3903058288, 3903058287, 3903058286], {'highway': 'footway', 'layer': '-1', 'tunnel': 'yes',
                                                           'level': '-1;-0.85', 'incline': 'up'}],
            # The path from its south end out west along the tracks (way 60080361 in the tunnel, then way 679292420,
            # 23 m) climbs to the path along Dorfstrasse: terrain reads 416.9, 417.7, 418.2 and 419.2 m along it (2.3 m,
            # 10 %). Given these heights as levels, so the snap of the ground to whole levels does not make it steeper.
            ['tags', 'way', 60080361, {'level': '-0.85'}],
            ['tags', 'way', 679292420, {'level': '-0.85;-0.35', 'incline': 'up'}],
            # the west underpass (tunnel=yes, layer=-1, no level) and its stairs from the platform (27 steps)
            ['tags', 'way', 86985398, {'level': '-1'}],
            ['tags', 'way', 148116995, {'level': '-1'}],
            ['tags', 'way', 86985400, {'level': '-1;0'}],
            # the stairs (27 steps) and the ramp (35 m, 13 %) from the platform down into the main underpass
            ['tags', 'way', 230941449, {'level': '-1;0'}],
            ['tags', 'way', 230941448, {'level': '-1;0'}],
            # The foot and cycle underpass east of the platform's end (ways 808108178, 105582135, 60080070, 86985597,
            # 695885494), outside the model's extent: without heights it pulled the pavement along Dorfstrasse and the
            # bus station down to level -1.
            ['drop', 808108178],
            ['drop', 105582135],
            ['drop', 60080070],
            ['drop', 86985597],
            ['drop', 695885494],
        ],
        # swisstopo terrain (as above), relative to the platform (420.8 m): the tops of the stairs to Dorfstrasse and
        # the north side, the path along Dorfstrasse west of the station, the north side up the hill (the pavement
        # climbs 3.3 m in 30 m; in the model it is steeper, 12-16 %), Dorfstrasse further west, and the tops of the
        # west underpass's stairs to Kirchgasse and Obere Kirchgasse
        'spots': [[-52.2, -4.5, -0.7, 'ground'], [-30.5, 43.8, 0.1, 'ground'], [-65.6, 15.1, -0.6, 'ground'],
                  [-11.8, 66.9, 3.4, 'ground'], [-100, -20, -1.4, 'ground'],
                  [-185.1, 72.8, -0.7, 'ground'], [-173.5, 88.1, -0.4, 'ground']],
        # the bus station and Dorfstrasse along it, level with the platform (0.7-1.3 m lower in the terrain, within what
        # the builder snaps to the level): OSM draws the bus platforms as lines with no path to them
        'ground': [[0, -34, 0], [30, -45, 0], [60, -62, 0], [-50, -20, 0]],
        'entrances': [
            ['Bus station (Dorfstrasse)', 0, -34, 0],
            ['Dorfstrasse (underpass)', -52.2, -4.5, 0],
            ['North side (underpass)', -30.5, 43.8, 0],
            ['Dorfstrasse (path to the underpass)', -65.6, 2.1, -0.29],
            ['Kirchgasse (west underpass)', -185.1, 72.8, 0],
            ['Obere Kirchgasse (west underpass)', -173.5, 88.1, 0],
        ],
        'area_names': [[-41.5, 18.5, -1, 'Underpass'], [-168, 75, -1, 'West underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'staefa': {
        'name': 'Stäfa',
        'origin': (8.72263, 47.24052),
        'bbox': (47.2373, 8.7178, 47.2437, 8.7274),
        'extent': (-232, -95, 165, 90),
        # The station on the right bank of the lake: the island platform 3/4 (way 120176991, about 320 m long, west-north-
        # west to east-south-east, on a bridge over the Goethestrasse underpass at its middle), the station building and
        # the bus station south of it (Stäfa, Bahnhof), the east underpass through the embankment at the platform's east
        # end (stairs down from both ends of a stairwell in the platform; out at grade on both sides), and at the
        # platform's west end a ramp down to the foot and cycle tunnel under the tracks. OSM maps no lift. Left out:
        # the west underpass under the platform's middle (two flights of stairs down from the platform, ways 305442526
        # and 120177019, stairs up to the north side, way 7771369; its way south, way 269295445, is foot=no): it is
        # closed, OSM counts no steps on its stairs, and nothing gives its depth.
        'uics': ['8503107', '8576101'],
        # Level 0 is the surface of the platform, about 414.8 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 414.1-414.9 along the platform's edges (the track bed at the
        # low end), flat from end to end. The streets round it lie within 2 m of it; the ground east of the station
        # falls to 410.9-412.2 south of the embankment.
        #   -1  -3.5  the underpasses. OSM counts no steps on any stair here and tags no level; the depths come from
        #             terrain where an underpass is open. The east underpass is out at grade on both sides of the
        #             embankment: 410.9 m at its south end, 411.6 at its north end on the Bahnweg (-3.9 and -3.2), so
        #             about -3.35 at the foot of the stairs from the platform. The west foot and cycle tunnel reads 410.5
        #             and 411.9 at its mouths (-4.3, -2.9) and 411.2 in the open cutting where the ramp from the
        #             platform leaves it (-3.6); the ramp reads 412.2, 413.1 and 414.0 on its way up (27 m for 3.5 m:
        #             13 %).
        # Levels below -1 are extrapolated at 4 m a level: -1.1 is -3.9 m, -1.2 is -4.3 m. Above 0: 0.175 is +0.7 m.
        'levels': {
            -1: (-3.5, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the west underpass and its stairs, left out (see above)
            ['drop', 1568716904],
            ['drop', 305442526],
            ['drop', 120177019],
            ['drop', 7771369],
            ['drop', 269295445],
            ['drop', 269295433],
            # the east underpass (way 5137422, tunnel=yes, layer=-1, no level): level -1 under the tracks, rising to
            # its ends at grade (see the levels), and the stairs down to it from the platform
            ['drop', 5137422],
            ['way', [35637399, 2736597312], {'highway': 'footway', 'layer': '-1', 'tunnel': 'yes', 'level': '-1.1;-1',
                                             'incline': 'up'}],
            ['way', [2736597312, 1348076203, 2736597319], {'highway': 'footway', 'layer': '-1', 'tunnel': 'yes',
                                                           'level': '-1'}],
            ['way', [2736597319, 35637427], {'highway': 'footway', 'layer': '-1', 'tunnel': 'yes', 'level': '-1;-0.91',
                                             'incline': 'up'}],
            ['tags', 'way', 120177014, {'level': '-1;0'}],
            ['tags', 'way', 325280304, {'level': '-1;0'}],
            # the paths at its ends, at their terrain heights: the Bahnweg along the tracks down to its north end
            # (416.1 m 80 m east, 414.2 and 412.3 on the way), the stairs up from there to the path along the tracks
            # (413.5 m at the top), the footway west from its south end (412.1 m at the far end) and the stairs south
            # (411.9 m at the top)
            ['tags', 'way', 8041135, {'level': '0.325;-0.91', 'incline': 'down'}],
            ['tags', 'way', 5137421, {'level': '-0.91;-0.37'}],
            ['tags', 'way', 5137419, {'level': '-1.1;-0.77', 'incline': 'up'}],
            ['tags', 'way', 33191560, {'level': '-1.1;-0.83'}],
            ['tags', 'way', 268309271, {'level': '-0.74;-0.37', 'incline': 'up'}],
            # the foot and cycle tunnel at the west end (way 1030730363), rising from its south mouth to its north
            # mouth, level -1 where the ramp from the platform leaves it (way 120177016), and the ramp (way 1030730368)
            ['drop', 1030730363],
            ['way', [9501009758, 11685867135, 9501009772, 1348076569],
             {'highway': 'path', 'foot': 'designated', 'layer': '-1', 'tunnel': 'yes', 'level': '-1.2;-1',
              'incline': 'up'}],
            ['way', [1348076569, 9501009774, 384957812],
             {'highway': 'path', 'foot': 'designated', 'layer': '-1', 'tunnel': 'yes', 'level': '-1;-0.83',
              'incline': 'up'}],
            ['tags', 'way', 120177016, {'level': '-1'}],
            ['tags', 'way', 1030730368, {'level': '-1;0', 'incline': 'up'}],
            # the paths at its mouths, at their terrain heights: south (410.5 m) up to the path along the tracks
            # (413.5 m at the east end) and to Bahnhofstrasse west (412.9 m), north (411.9 m) up to Hüldelistrasse
            # (415.5 m)
            ['tags', 'way', 5137322, {'level': '-1.2'}],
            ['tags', 'way', 590138172, {'level': '-1.2;-0.37', 'incline': 'up'}],
            ['tags', 'way', 1030730367, {'level': '-0.54;-1.2', 'incline': 'down'}],
            ['tags', 'way', 33651183, {'level': '-0.83;0.175', 'incline': 'up'}],
            # the 12 steps (2 m) up from that path to the path along the top of the tunnel (414.7 m)
            ['tags', 'way', 1030730369, {'level': '-0.51'}],
            ['tags', 'way', 1030730364, {'level': '-0.51;0.05'}],
            # the footway on the railway bridge over the Goethestrasse underpass (way 1030401712, bridge=yes, layer=1):
            # level with the street at both ends (terrain 414.2 and 414.7 m)
            ['tags', 'way', 1030401712, {'level': '0'}],
            # The pavement through the Goethestrasse underpass (way 268289711, tunnel=yes, layer=-1, 410.5-410.6 m at
            # its ends): a street under the railway with no way to the platform; without heights it pulled the streets
            # round the station down to the underpass's level.
            ['drop', 268289711],
        ],
        # the bus station and the path along the station building, level with the platform (413.9-414.3 m, within what
        # the builder snaps to the level)
        'ground': [[-60, -17, 0], [-30, -20, 0], [-88, -12, 0]],
        'entrances': [
            ['Bus station (Bahnhof)', -60, -17, 0],
            ['Bahnweg (east underpass)', 125.4, -39.9, -0.91],
            ['South side (east underpass)', 109.2, -74.3, -1.1],
            ['Foot and cycle tunnel (south)', -201.6, 5.7, -1.2],
            ['Foot and cycle tunnel (north)', -193.3, 51.2, -0.83],
        ],
        'area_names': [[118, -58, -1, 'East underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'kloten': {
        'name': 'Kloten',
        'origin': (8.58255, 47.44781),
        'bbox': (47.4446, 8.5778, 47.451, 8.5874),
        'extent': (-150, -105, 175, 125),
        # The station in the town centre, on the line from Zürich Oerlikon to Winterthur under the airport's approach:
        # the island platform 3/4 (a multipolygon in OSM, relation 9336822, about 360 m long, south-west to north-east,
        # its stairwells and the ramp drawn as holes), the station building on the north-west side with the forecourt
        # and the bus stops (Kloten, Bahnhof), and two underpasses. The east underpass runs from the forecourt (26 steps
        # and a switchback ramp down) under the tracks to the south-east side (25 steps, 12+10 steps and 13 steps up,
        # near the bus stops Kloten, Breitistrasse/Bahnhof), with 27 steps and a 43 m ramp up to the island. The west
        # underpass, 140 m south-west, has 15+14 steps up to the island and stairs to both sides (20, 37 and 40
        # steps). OSM maps no lift, and the ramp from the forecourt is drawn too short to be step-free (see below):
        # the island is step-free only from the underpass, by its 43 m ramp.
        'uics': ['8503308', '8587420', '8590693'],
        # Level 0 is the surface of the island, about 447.2 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 447.1-447.2 along it. The forecourt lies a little lower
        # (446.5-446.7), the south-east side a little higher near the underpass (447.1-447.5) and lower at its south
        # end (446.1); the ground round the west underpass is 446.3-448.4.
        #   -1  -4.6  the underpasses: 27 steps from the island to the east underpass (4.6 m at 17 cm a step). The east
        #             underpass rises to its south end: the 25 steps and the 12+10 steps up from it reach the
        #             south-east side at 447.5 and 447.1 m (terrain), so their feet lie 4.0 and 3.9 m below the island,
        #             and the 13 steps at its south end reach 446.1 m, so its south mouth lies 3.3 m below it (terrain
        #             reads 444.9 at the foot of these stairs, in the open). The 26 steps from the forecourt put the
        #             forecourt 0.2 m below the island (terrain: 0.5-0.7 m). The west underpass: 15+14 steps from the
        #             island (4.9 m), 20 steps from the north-west side (446.3 m: 4.3 m below the island), 37 and 40
        #             steps from the higher ground north-west and south (448.0 and 448.4 m: 5.5 and 5.6 m below it):
        #             it is put on the same level, and its stairs take the counts as they come.
        'levels': {
            -1: (-4.6, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # The east underpass (way 43067402, tunnel=yes, layer=-1, no level): level -1 from the forecourt's stairs to
            # the foot of the stairs and the ramp from the island, then rising 1.3 m to its south mouth (see the levels)
            ['drop', 43067402],
            ['way', [539515656, 1205536563], {'highway': 'footway', 'layer': '-1', 'tunnel': 'yes', 'level': '-1'}],
            ['way', [1205536563, 1205536536, 1998528165, 539515651], {'highway': 'footway', 'layer': '-1', 'tunnel': 'yes',
                                                                      'level': '-1;-0.72', 'incline': 'up'}],
            # the 27 steps up to the island (way 104482680: level=-1 alone and incline=down, drawn from the underpass)
            ['tags', 'way', 104482680, {'level': '-1;0', 'incline': 'up'}],
            # the ramp up to the island (way 633731423, level=-1 alone, 43 m for 4.6 m: 10.7 %), drawn in a hole of
            # the island from its top down to the underpass
            ['tags', 'way', 633731423, {'level': '0;-1'}],
            # the 26 steps down from the forecourt (way 633731424, level=-1 alone) take their height from the count.
            # The switchback ramp beside them (way 639113562, level=0;-1, 28 m) runs from the covered path along the
            # station building to the forecourt, where a path joins it (node 5981940725, way 1281394191), before it
            # turns down: only its last 16 m go down to the underpass, too steep to count as step-free (29 %; its true
            # length is not mapped, as with Bülach's spirals).
            ['tags', 'way', 633731424, {'level': None}],
            ['drop', 639113562],
            ['way', [5981940724, 5981940725], {'highway': 'footway', 'level': '0'}],
            ['way', [5981940725, 5981940726, 539515656], {'highway': 'footway', 'level': '0;-1', 'incline': 'down'}],
            # the west underpass (ways 104482686 and 633731420, tunnel=yes, layer=-1, no level) and its stairs up to
            # the island in two flights (ways 104482690, 15 steps, and 104482671, 14 steps)
            ['tags', 'way', 104482686, {'level': '-1'}],
            ['tags', 'way', 633731420, {'level': '-1'}],
            ['tags', 'way', 104482690, {'level': '-1;-0.48'}],
            ['tags', 'way', 104482671, {'level': '-0.48;0'}],
            # two flights of the west underpass's exits are footways with a step count (4 and 7 steps): stairs
            ['tags', 'way', 1237480634, {'highway': 'steps'}],
            ['tags', 'way', 1237480633, {'highway': 'steps'}],
            # the footbridge over the line to Bülach south-west of the station (way 1384364348, bridge=yes, layer=1, no
            # level), at the model's edge and not on the way to any platform
            ['drop', 1384364348],
        ],
        # the forecourt and the bus stops north-west of the station building, level with the island (446.0-446.7 m in
        # the terrain, within what the builder snaps to the level), and the bus stops on the south-east side
        'ground': [[92, 100, 0], [115, 15, 0]],
        'entrances': [
            ['Forecourt (station building)', 88, 92, 0],
            ['South-east side (east underpass)', 100.9, 37.0, 0],
            ['Breitistrasse (east underpass)', 136.7, 10.8, -0.24],
            ['North-west side (west underpass)', -95.4, 1.7, 0],
            ['South side (west underpass)', -83.5, -92.6, 0],
        ],
        'area_names': [[100, 55, -1, 'East underpass'], [-97, -40, -1, 'West underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'richterswil': {
        'name': 'Richterswil',
        'origin': (8.70648, 47.20929),
        'bbox': (47.2061, 8.7017, 47.2125, 8.7113),
        'extent': (-125, -195, 135, 145),
        # The station on the left bank of the lake: platform 1 on the town side along the station building, at grade
        # with the forecourt and the bus station south of it (Richterswil, Bahnhof, A-E), platform 2 on the lake side
        # (both about 360 m long, north-west to south-east), and the underpass at the south-east end: from a sunken
        # forecourt on the town side (stairs and a long ramp up to the bus station, stairs down from Chrüzweg, a path up
        # to Chrüzweg south) under the tracks to the Strandweg along the lake side, with stairs up to platform 2. The
        # Strandweg reaches platform 2 at grade at its north-west end and next to the underpass. OSM maps no lift.
        'uics': ['8503207', '8576106'],
        # Level 0 is the surface of the platforms, about 408.2 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 408.1-408.5 along both, and 408.0-408.5 at the station
        # building and the bus station. The Strandweg on the lake side lies lower (406.7-407.7) and falls to the
        # underpass.
        #   -1  -3.5  the underpass. OSM counts no steps here and tags no level; terrain reads its floor where it is
        #             open: 404.6-404.9 m in the sunken forecourt on the town side, 405.1 m where the Strandweg goes under
        #             cover on the lake side (-3.1), and the stairs up to platform 2 in the open (405.9 and 407.4 m on
        #             the way up).
        'levels': {
            -1: (-3.5, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the underpass (ways 25558932 and 293344131, tunnel=yes, layer=-1, no level), rising 0.4 m to the lake
            # side, and the paths of the sunken forecourt (ways 819517695, 42886324, 819517694, 47288760)
            ['tags', 'way', 293344131, {'level': '-0.89'}],
            ['tags', 'way', 25558932, {'level': '-0.89;-1'}],
            ['tags', 'way', 819517695, {'level': '-1'}],
            ['tags', 'way', 42886324, {'level': '-1'}],
            ['tags', 'way', 819517694, {'level': '-1'}],
            ['tags', 'way', 47288760, {'level': '-1'}],
            # the stairs from the lake side up to platform 2 (ways 293344132 and 293344135, no step count; terrain reads
            # 405.9 m at their joint), whose landing (way 293344136) a path joins to the platform (way 293344134); the
            # step from its end into a notch of the platform's outline (way 293344133, 2 m) climbs nothing in the model
            ['tags', 'way', 293344132, {'level': '-0.89;-0.66'}],
            ['tags', 'way', 293344135, {'level': '-0.66;0'}],
            ['tags', 'way', 293344136, {'level': '0'}],
            ['drop', 293344133],
            # from the sunken forecourt: the ramp up to the bus station (ways 44819713 and 44819714, 56 m for 3.5 m;
            # terrain 405.7 m at their joint) and the stairs beside its upper part (way 44819716), the stairs from
            # Chrüzweg (way 44819711), the path up to Chrüzweg south (way 819517693, 39 m, 408.8 m at its top), and
            # the steps up towards platform 1 (way 819517692, from 404.7 to 407.1 m) and the path on to it
            ['tags', 'way', 44819713, {'level': '-1;-0.71', 'incline': 'up'}],
            ['tags', 'way', 44819714, {'level': '-0.71;0', 'incline': 'up'}],
            ['tags', 'way', 44819716, {'level': '-0.71;0'}],
            ['tags', 'way', 44819711, {'level': '0;-1'}],
            ['tags', 'way', 819517693, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 44819712, {'level': '-1'}],
            ['tags', 'way', 819517692, {'level': '-1;-0.31'}],
            ['tags', 'way', 119925772, {'level': '0;-0.31'}],
            # The Strandweg (way 25809109) falls to the underpass in its last 27 m: 407.6 m, 405.8 halfway and 405.1
            # where it goes under cover (2.5 m, 9 %). Drawn as its own way with these heights as levels, so the snap
            # of the ground to whole levels does not make it steeper.
            ['drop', 25809109],
            ['way', [242334823, 281509807, 8617791908, 281509808, 1139552931, 281509809],
             {'highway': 'footway', 'lit': 'yes', 'name': 'Strandweg'}],
            ['way', [281509809, 2969360501], {'highway': 'footway', 'lit': 'yes', 'name': 'Strandweg',
                                              'level': '-0.17;-0.89', 'incline': 'down'}],
        ],
        # swisstopo terrain (as above), relative to the platforms (408.2 m): the Strandweg on the lake side
        'spots': [[52.5, -29.0, -1.0, 'ground'], [-12.1, 38.2, -1.5, 'ground'], [-64.5, 93.4, -0.5, 'ground']],
        # the station building, the bus station and the forecourt, level with the platforms
        'ground': [[90, -160, 0], [75, -100, 0]],
        'entrances': [
            ['Bus station (Bahnhof)', 90, -160, 0],
            ['Chrüzweg (forecourt)', 22.0, -111.0, 0],
            ['Strandweg (underpass)', 69.3, -62.2, -0.89],
            ['Strandweg north-west', -64.5, 93.4, 0],
        ],
        'area_names': [[62, -75, -1, 'Underpass'], [42, -95, -1, 'Sunken forecourt']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'maennedorf': {
        'name': 'Männedorf',
        'origin': (8.69269, 47.25336),
        'bbox': (47.2502, 8.6879, 47.2566, 8.6975),
        'extent': (-130, -100, 135, 100),
        # the village up the hill north-east of the track (2-10 m above the platform): not part of the station
        'extent_cut': [(-10, 25, 135, 100), (-30, 32, -10, 100), (-45, 40, -30, 100), (45, -15, 135, 25)],
        # The station on the right bank of the lake, on the single-track line: platform 1 on the lake side of the track
        # (OSM draws it as a line, way 34354355, about 310 m long, north-west to south-east, with paths along it), at
        # grade with the station building, Bahnhofstrasse and the bus station south-east of it (Männedorf, Bahnhof),
        # and the Brunngasse, a lane that dips under Bahnhofstrasse and the railway in the middle of the platform: from
        # where it lies open between the two, stairs climb to the platform (two flights, the upper one 9 steps), and
        # north-east of the track it climbs to the village, with stairs up to the path along the track. OSM maps no
        # lift; the platform needs none.
        'uics': ['8503106', '8576029'],
        # Level 0 is the surface of the platform, about 420.0 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 420.0-420.2 along it. Bahnhofstrasse in front of the station
        # building lies 1 m lower (419.0), the bus station 0.5 m lower (419.5); the town falls to the lake south-west.
        #   -1  -4.3  the Brunngasse under the railway. OSM tags no level and counts steps only on the upper flight of
        #             the stairs to the platform (9 steps, 1.5 m); terrain reads the lane where it lies open between
        #             Bahnhofstrasse and the railway: 415.7-415.8 m, and the stairs on their way up (417.7, 419.7). The
        #             lane falls south-west (415.3 where it comes out from under Bahnhofstrasse, 413.4 30 m on) and rises
        #             north-east (416.8 where it comes out from under the railway, 417.6 at the foot of the stairs up to
        #             the path along the track, 422.2 in the village).
        # Levels below -1 are extrapolated at 4 m a level (-1.1 is -4.7 m), above 0 likewise (0.55 is +2.2 m).
        'levels': {
            -1: (-4.3, 'Brunngasse'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the Brunngasse (ways 1015847264, 1015847253, 117648439 and 1015847260, tunnel=yes and layer=-1 where it is
            # covered, no level) at its terrain heights, rising north-east out from under the railway
            ['tags', 'way', 208656040, {'level': '-1.1;-1.05'}],
            # the lane south-west of it (way 144917493, 413.0-415.3 m) and the path that runs south-east from its mouth
            # along the lane's level (way 22337978: 415.3-415.7 m, then down to 412.1), with the stairs from it up to
            # the bus station (ways 513363028, 208656042, and the little bridge 208656041, 419.0 m)
            ['tags', 'way', 144917493, {'level': '-1.68;-1.1', 'incline': 'up'}],
            ['drop', 22337978],
            ['way', [2189322675, 9370121319, 2189322674, 9370087710, 9370121325, 2189322021],
             {'highway': 'footway', 'foot': 'yes', 'level': '-1.9;-1.03', 'incline': 'up'}],
            ['way', [2189322021, 2189322018, 34091328], {'highway': 'footway', 'foot': 'yes', 'level': '-1.03;-1.1'}],
            ['tags', 'way', 513363028, {'level': '-1.03;-0.23'}],
            ['tags', 'way', 208656042, {'level': '-0.23'}],
            ['tags', 'way', 208656041, {'level': '-0.23'}],
            # the foot tunnel under the railway at the platform's north-west end (way 254428318, tunnel=yes, layer=-1,
            # no level), between Bahnhofstrasse, which falls to the lake there, and the lower ground north-east of the
            # embankment: 414.8 m at its north-east end, where it is drawn from, and 413.6 m at its south-west end
            ['tags', 'way', 254428318, {'level': '-1.23;-1.53', 'incline': 'down'}],
            ['tags', 'way', 1015847264, {'level': '-1.05;-1'}],
            ['tags', 'way', 1015847253, {'level': '-1'}],
            ['tags', 'way', 117648439, {'level': '-1'}],
            ['tags', 'way', 1015847260, {'level': '-1;-0.74', 'incline': 'up'}],
            ['tags', 'way', 140684333, {'level': '-0.74;-0.56', 'incline': 'up'}],
            ['tags', 'way', 22337980, {'level': '-0.56;0.55', 'incline': 'up'}],
            # the stairs up to the platform: a flight without a step count (way 151176065, tunnel=yes) and 9 steps
            # (way 140684331) to the path along the platform
            ['tags', 'way', 151176065, {'level': '-1;-0.42'}],
            ['tags', 'way', 140684331, {'level': '-0.42;0'}],
            # the stairs from the Brunngasse up to the path along the track north-east of it (way 151176212)
            ['tags', 'way', 151176212, {'level': '-0.56;0'}],
        ],
        # swisstopo terrain (as above), relative to the platform (420.0 m): Bahnhofstrasse in front of the station
        # building, the bus station, and Bahnhofstrasse falling north-west along the platform to the lake
        'spots': [[-23.0, -18.2, -1.0, 'ground'], [-2.3, -32.4, -1.0, 'ground'], [50.0, -50.0, -0.5, 'ground'],
                  [-100.4, 50.0, -4.3, 'ground'], [-120.8, 65.4, -5.8, 'ground'], [-125.5, 76.2, -6.5, 'ground']],
        'entrances': [
            ['Bus station (Bahnhof)', 30, -35, 0],
            ['Bahnhofstrasse (station building)', -23.0, -18.2, -0.23],
            ['Brunngasse (south-west)', -10.1, -37.2, -1.1],
            ['Brunngasse (north-east)', 19.0, 1.5, -0.56],
        ],
        'area_names': [[3.5, -17.5, -1, 'Brunngasse']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'naenikon': {
        'name': 'Nänikon-Greifensee',
        'origin': (8.68513, 47.37002),
        'bbox': (47.3668, 8.6803, 47.3732, 8.6899),
        'extent': (-130, -135, 160, 110),
        # the housing up the slope north-east of platform 1 (1.5-3.3 m above it) and the gardens south-west of the
        # Stationsweg: not part of the station
        'extent_cut': [(40, 0, 160, 110), (-20, 50, 40, 110), (-60, 95, -20, 110), (-130, -135, 40, -60)],
        # The station on the line from Zürich to Uster: two side platforms (OSM draws them as lines, ways 51733545 and
        # 97202797 with their pieces on the bridge, about 260 m long, north-west to south-east), platform 1 north-east
        # of the tracks with the path along it and the bus stop on Grabenstrasse (Nänikon-Greifensee, Bahnhof), platform
        # 2 south-west of them along the Stationsweg. The ways across: at the south-east end the Stationsstrasse foot
        # underpass (way 49186119), with stairs up to platform 1 and a ramp down from the Stationsweg beside platform 2;
        # at the north-west end the railway crosses Greifenseestrasse on a bridge, and stairs come down from both
        # platforms to its pavement (way 45961541), with a ramp beside the stairs on the north-east side. OSM maps no
        # lift.
        'uics': ['8503126', '8507906'],
        # Level 0 is the surface of the platforms, about 450.0 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 450.0 along both, flat from end to end. The ground falls
        # south-west of the Stationsweg (447.0-447.9 at Stationsstrasse) and rises north-east of platform 1.
        #   -1  -3.6  the Stationsstrasse underpass. OSM counts no steps here and tags no level; terrain reads its floor
        #             at both open mouths: 446.2 m at its south-west end (446.5 at the foot of the stairs and the path up
        #             to Stationsstrasse there), 446.6 m at its north-east end, at the foot of the stairs up to platform 1
        #             and of the path that climbs to Stationsstrasse (449.1 m, 23 m on: 11 %).
        # Greifenseestrasse's pavement under the railway bridge lies lower still: 445.1-445.5 m (-4.5 to -4.9) where the
        # stairs come down to it, at the level extrapolated below -1 at 4 m a level (-1.25 is -4.6 m).
        'levels': {
            -1: (-3.6, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the underpass (way 49186119, tunnel=yes, layer=-1, no level) and the paths at its mouths: the
            # Stationsstrasse path south-west (ways 576990878, 576990876: 446.2-446.5 m, up to 447.9 at Stationsstrasse)
            # and its stairs (way 576990880, 446.5 to 449.4 m), the covered path north-east (way 37641824, 446.6 to 449.1
            # m), the stairs from it up to platform 1 (way 52171472) and the covered ramp from the Stationsweg down into
            # the underpass (way 124470386, 22.7 m for 3.6 m: 16 %)
            ['tags', 'way', 49186119, {'level': '-1'}],
            ['tags', 'way', 576990878, {'level': '-1'}],
            ['tags', 'way', 576990875, {'level': '-1'}],
            ['tags', 'way', 576990876, {'level': '-0.58;-1', 'incline': 'down'}],
            ['tags', 'way', 576990880, {'level': '-1;-0.17'}],
            ['tags', 'way', 37641824, {'level': '-1;-0.25', 'incline': 'up'}],
            ['tags', 'way', 52171472, {'level': '-1;0'}],
            ['tags', 'way', 124470386, {'level': '0;-1', 'incline': 'down'}],
            # Greifenseestrasse's pavement (way 45961541, path=sidewalk, no level) passes under the railway bridge at the
            # platforms' north-west end, 4.5-4.9 m below them (terrain 445.1-445.5 m): that stretch marked as a tunnel,
            # so the platforms' outlines above it (on the bridge) do not hold it on level 0. The pavement at its terrain
            # heights as levels (falling from 447.6 m in the north to 444.5 m in the south-west), so the snap of the
            # ground to whole levels does not lift it.
            ['drop', 45961541],
            ['way', [585266052, 312796775, 9517462092, 312796776, 9517462075, 312796777, 9517462089, 312796778, 312796779,
                     1385427493, 1385427487, 312796780, 312796781, 312793019, 1385427449, 312799245, 1385427438,
                     1385427437, 910347393],
             {'highway': 'path', 'foot': 'designated', 'bicycle': 'designated', 'path': 'sidewalk',
              'level': '-1.25;-0.67', 'incline': 'down'}],
            ['way', [910347393, 1385427432, 292805374, 910352368],
             {'highway': 'path', 'foot': 'designated', 'bicycle': 'designated', 'path': 'sidewalk', 'tunnel': 'yes',
              'layer': '-1', 'level': '-1.33;-1.25', 'incline': 'down'}],
            ['way', [910352368, 317431253, 1385427423, 292806142, 1385427417, 1385427401, 3110400689],
             {'highway': 'path', 'foot': 'designated', 'bicycle': 'designated', 'path': 'sidewalk',
              'level': '-1.48;-1.33', 'incline': 'down'}],
            # the ramp down to it from the path along platform 1 (way 77339840, 89 m from 449.8 to 445.4 m: 448.4 m at
            # node 910348105, 446.9 and 445.7 at the ends of the stairs beside it), level with the platforms at its top,
            # where the ground is within the snap of level 0 (449.5 m), and the stairs that cut it short (ways 77339893,
            # 77339894 and 550410186: OSM's incline=up on the lowest flight is drawn downhill)
            ['drop', 77339840],
            ['way', [317430327, 910347398], {'highway': 'footway', 'level': '0'}],
            ['way', [910347398, 6478409551, 910347400, 1385427428, 910348105],
             {'highway': 'footway', 'level': '-0.45;0', 'incline': 'down'}],
            ['way', [910348105, 6478409552, 6478409553, 910348106, 910348107, 910347401, 6478409555, 6478409554,
                     910347402, 910353070, 6478409556, 910347393],
             {'highway': 'footway', 'level': '-1.25;-0.45', 'incline': 'down'}],
            ['tags', 'way', 77339893, {'level': '-1.16;-0.84', 'incline': 'down'}],
            ['tags', 'way', 77339894, {'level': '-0.72;-0.45'}],
            ['tags', 'way', 550410186, {'level': '-0.45;0'}],
            ['tags', 'way', 77339839, {'level': '0'}],
            # the Stationsweg on the railway bridge (way 28526222, layer=1), level with platform 2 (terrain 449.7-449.9 m
            # at its ends)
            ['tags', 'way', 28526222, {'level': '0'}],
            # The cycle bridge over Greifenseestrasse north of the railway (way 28876899) and Grabenstrasse's bridge
            # beside it (way 4962740): nothing measures their decks (swisstopo's terrain model leaves bridges out), and
            # they lead away from the station.
            ['drop', 28876899],
            ['drop', 4962740],
        ],
        # swisstopo terrain (as above), relative to the platforms (450.0 m): the path along platform 1 where it falls to
        # the cycle bridge, and Stationsstrasse on both sides of the tracks
        'spots': [[-70.4, 91.3, -3.1, 'ground'], [146.8, -75.7, -0.9, 'ground'], [79.4, -123.1, -1.3, 'ground']],
        # platform 1's path and the bus stop on Grabenstrasse, level with the platforms (449.9-450.1 m)
        'ground': [[71.4, -31.9, 0], [116.5, -68.9, 0]],
        'entrances': [
            ['Bus stop (Bahnhof)', 97, -50, 0],
            ['Stationsstrasse (underpass, south-west)', 63.9, -125.3, -0.61],
            ['Stationsstrasse (underpass, north-east)', 146.8, -75.7, -0.14],
            ['Greifenseestrasse', -91.9, 41.1, -1.33],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'ruemlang': {
        'name': 'Rümlang',
        'origin': (8.53354, 47.45373),
        'bbox': (47.4505, 8.5288, 47.4569, 8.5383),
        'extent': (-125, -145, 120, 140),
        # the housing south-west of the station building and the business park east of the tracks: not part of the
        # station
        'extent_cut': [(40, -20, 120, 140), (-125, -145, -30, -55)],
        # The station on the line from Zürich Oerlikon to Niederglatt: the island platform 3/4 (relation 9341106, about
        # 330 m long, north-west to south-east, roofed in its middle), the station building and the bus stop (Rümlang,
        # Bahnhof) west of the tracks, and the underpass in the middle of the island: stairs and a ramp up to the island
        # through two wells in it, stairs up into the station building, a ramp up to the bus stop, and east of the
        # tracks out at grade to Klotenerstrasse. OSM maps no lift.
        'uics': ['8503311', '8573241'],
        # Level 0 is the surface of the island, about 430.0 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 429.3-430.0 along it and 429.4-430.5 round the station
        # building and the bus stop. The ground east of the tracks lies lower (426.6-427.7).
        #   -1  -3.8  the underpass. OSM counts no steps here and tags levels only on the stairs into the station
        #             building (level=-1;0); terrain reads the floor where the underpass comes out east of the tracks:
        #             426.2 m at its mouth, rising to 427.6-427.7 at Klotenerstrasse 15 m on. Its ramp up to the bus stop
        #             is covered for its first 9 m and open after: 427.4 m there, 428.5 at its top.
        'levels': {
            -1: (-3.8, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the underpass (ways 10656496 and 754014032, tunnel=yes, layer=-1, no level) and the path out east to
            # Klotenerstrasse (way 1163798924, drawn from there, 427.7 m)
            ['tags', 'way', 10656496, {'level': '-1'}],
            ['tags', 'way', 754014032, {'level': '-1'}],
            ['tags', 'way', 1163798924, {'level': '-1;-0.61', 'incline': 'down'}],
            # the stairs and the ramp up to the island through its wells (ways 117361350 and 639097885, 41 m: 9 %)
            ['tags', 'way', 117361350, {'level': '-1;0'}],
            ['tags', 'way', 639097885, {'level': '-1;0', 'incline': 'up'}],
            # the ramp up to the bus stop (way 362356271, covered, then way 1281372472 in the open: 427.2 m where it
            # comes out, 428.5 at its top), the stairs from its top up to the bus stop (way 757540370, layer=-1) and the
            # path from its top to the station building's forecourt (way 753893438, 429.8 m)
            ['tags', 'way', 362356271, {'level': '-1;-0.74'}],
            ['tags', 'way', 1281372472, {'level': '-0.74;-0.39'}],
            ['tags', 'way', 757540370, {'level': '-0.39;0'}],
            ['tags', 'way', 753893438, {'level': '-0.39;0', 'incline': 'up'}],
            # Bahnhofplatz in front of the station building (way 47844338, highway=service): the square people cross
            # between the building, the bus stop and the path to the ramp; walked
            ['tags', 'way', 47844338, {'highway': 'footway'}],
        ],
        'entrances': [
            ['Bahnhofplatz', -43.5, -8.0, 0],
            ['Bus stop (Bahnhof)', -60, 22, 0],
            ['Klotenerstrasse (underpass)', 28.1, -0.3, -0.61],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'uetikon': {
        'name': 'Uetikon',
        'origin': (8.67964, 47.25868),
        'bbox': (47.2555, 8.6748, 47.2619, 8.6844),
        'extent': (-150, -100, 170, 95),
        # the village up the hill north-east of the station and the gardens down to the lake south-west of the tracks
        # (4 m below the platforms): not part of the station
        'extent_cut': [(20, 0, 170, 95), (-30, 60, 20, 95), (80, -15, 110, 0), (-150, -100, -80, 10),
                       (-80, -100, -20, -15), (-20, -100, 40, -40), (40, -100, 100, -62)],
        # The station on the right bank of the lake: platform 1 on the town side (OSM draws it as a line, way 72016759,
        # about 320 m long, north-west to south-east), at grade with the station building, the forecourt and the bus
        # stops north of it (Uetikon am See, Bahnhof), and the island platform 2/3 (way 115613723) on the lake side. Two
        # underpasses lead to the island: the west one from a sunken path north of the tracks (20 steps up to the
        # station building's side, a path and 10 steps up to platform 1, a path up to the forecourt), with stairs and a
        # ramp up to the island in opposite directions; and the Weihernweg at the island's east end, a public foot
        # underpass open at both ends, with 24 steps up to the island. OSM maps no lift.
        'uics': ['8503105', '8587951'],
        # Level 0 is the surface of the platforms, about 414.5 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 414.1-414.6 on them and 414.0-414.6 at the station building
        # and the bus stops. The ground climbs north-east of the tracks and falls to the lake south-west of them (the
        # path along the shore at 410.3-410.5).
        #   -1  -3.3  the west underpass. OSM tags no level; terrain reads its floor at its open north mouth: 411.2 m
        #             (the 20 steps from there up to the station building's side, 414.0 m at the top, would make it 3.4 m,
        #             0.6 m deeper: the measured floor is taken). The sunken path from the mouth rises to 412.8 m at the
        #             foot of the 10 steps up to platform 1 (1.7 m: 414.2 m at the top, as terrain reads it).
        # The Weihernweg underpass lies at 411.7 m at its north mouth and 411.1 m at its south mouth (terrain, both open;
        # its 24 steps up to the island would make it 4.1 m deep), between levels -0.85 and -1.03 (levels below -1 are
        # extrapolated at 4 m a level: -1.03 is -3.4 m).
        'levels': {
            -1: (-3.3, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the west underpass (way 72016762, tunnel=yes, layer=-1, no level), from its north mouth to the island, and
            # the stairs and the ramp up to the island (ways 115613726 and 639052581, 36 m: 9 %; both start where the
            # underpass ends)
            ['tags', 'way', 72016762, {'level': '-1'}],
            ['tags', 'way', 115613726, {'level': '-1;0'}],
            ['tags', 'way', 639052581, {'level': '-1;0', 'incline': 'up'}],
            # the sunken path at its north mouth (way 592786902, 411.2 to 412.8 m), the 10 steps from it up to platform
            # 1's path (way 592786903), the path from it up to the forecourt (way 639052582, 414.0 m at the top) and the
            # 20 steps from the mouth up to the station building's side (way 72016761)
            ['tags', 'way', 592786902, {'level': '-1;-0.52', 'incline': 'up'}],
            ['tags', 'way', 592786903, {'level': '-0.52;0'}],
            ['tags', 'way', 639052582, {'level': '-0.52;0', 'incline': 'up'}],
            ['tags', 'way', 72016761, {'level': '-1;0'}],
            # the Weihernweg underpass (way 72016880, tunnel=yes, layer=-1, drawn from its north mouth to its south
            # mouth) and the 24 steps from the island's east end down to it (way 1124149449)
            ['tags', 'way', 72016880, {'level': '-1.03;-0.85', 'incline': 'down'}],
            ['tags', 'way', 1124149449, {'level': '-0.93;0'}],
            # the Rankweg's tunnel under the road at the model's north edge (way 35779545): a path up the hill, away
            # from the station
            ['drop', 35779545],
        ],
        # swisstopo terrain (as above), relative to the platforms (414.5 m): the Weihernweg falling along the tracks to
        # the underpass's north mouth (416.4, 414.5 and 412.6 m on the way; its top up the hill, 418.5 m, left out), and
        # the path from its south mouth towards the lake
        'spots': [[95.7, -21.0, 1.9, 'ground'], [118.2, -31.1, 0.0, 'ground'],
                  [139.0, -38.7, -1.9, 'ground'], [146.7, -80.5, -3.4, 'ground']],
        'entrances': [
            ['Bus stop (Bahnhof)', -60, 62, 0],
            ['Weihernweg (north)', 118.2, -31.1, 0],
            ['Weihernweg (lake side)', 146.7, -80.5, -1],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'birmensdorf': {
        'name': 'Birmensdorf ZH',
        'origin': (8.43711, 47.35767),
        'bbox': (47.3545, 8.4323, 47.3609, 8.4419),
        'extent': (-170, -110, 200, 150),
        # the village up the hill north of the tracks and the streets below the station to the south and west (down to
        # 16 m below the platforms): not part of the station
        'extent_cut': [(-20, 25, 200, 150), (-100, 60, -20, 150), (-170, 85, -100, 150), (60, -15, 200, 25),
                       (100, -30, 200, -15), (140, -50, 200, -30), (170, -60, 200, -50), (-170, 0, -130, 40),
                       (-170, -110, -40, 0), (-40, -110, 90, -72), (90, -110, 200, -100)],
        # The station on the line from Zürich to Affoltern am Albis, on the hillside above Zürcherstrasse: two side
        # platforms (ways 81676806 and 42746217, about 300 m long, west-north-west to east-south-east), platform 2 on the
        # hill side with the path along it, platform 1 with the station building along its south side, and below them
        # the Zürcherstrasse with the bus stops of Bahnhof Süd (D, E) and, further east and higher, of the bus station
        # (Birmensdorf ZH, Bahnhof, A-C). The underpass in the middle runs from the path along platform 2, which falls to
        # its north mouth, down the slope under the tracks and the station building to its south mouth above
        # Zürcherstrasse (a path and 34 steps down to it); from its middle stairs climb to platform 1 and the station
        # building, and a ramp turns back under the station building up to the passage through it (stairs from its
        # landing up to the path east of the building). OSM maps no lift.
        'uics': ['8502221', '8573718', '8583870'],
        # Level 0 is the surface of the platforms, about 488.0 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 487.6-488.1 on them, the station building's paths and the
        # path along platform 2. Zürcherstrasse below falls from 486 m in the east to 470 m in the west.
        #   -1  -4.5  the underpass at the foot of the stairs and the ramp in its middle. OSM counts steps only on the
        #             way down to Zürcherstrasse and tags no level; terrain reads the floor at both open mouths: 484.2 m
        #             at the north mouth (-3.8), where the path along platform 2 comes down to it (46 m from 488.0 m: 8
        #             %), and 482.8 m at the south mouth (-5.2), so 483.5 m in the middle. The ramp from there to the
        #             passage through the station building is 56 m long (two legs under the building): 7.5 %.
        #   -2  -9.5  Zürcherstrasse at the bus stops of Bahnhof Süd (478.3-478.9 m). The 34 steps down to it from the
        #             south mouth would be 5.8 m; terrain reads 4.7 (482.8 to 478.1 m), which is taken.
        'levels': {
            -2: (-9.5, 'Bahnhof Süd'),
            -1: (-4.5, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the underpass (way 37886728, tunnel=yes, layer=-1, no level), split where the stairs and the ramp leave
            # it, falling from the north mouth to the south mouth
            ['drop', 37886728],
            ['way', [444612283, 951778147], {'highway': 'footway', 'layer': '-1', 'tunnel': 'yes', 'level': '-1;-0.84',
                                             'incline': 'down'}],
            ['way', [951778147, 444612284], {'highway': 'footway', 'layer': '-1', 'tunnel': 'yes', 'level': '-1.14;-1',
                                             'incline': 'down'}],
            # the path along platform 2 down to the north mouth (way 81676801) and the stairs from there up to platform
            # 2 (way 37886729)
            ['tags', 'way', 81676801, {'level': '-0.84;0', 'incline': 'down'}],
            ['tags', 'way', 37886729, {'level': '-0.84;0'}],
            # from the middle: the stairs up to platform 1 (way 81676804) with the flight from their landing to the
            # passage through the station building (ways 82108123, 82108125), and the ramp under the building up to the
            # passage (way 82108116, tunnel=yes, 56 m), with the stairs from its landing up to the path east of the
            # building (way 82108121)
            ['tags', 'way', 81676804, {'level': '-1;0'}],
            ['tags', 'way', 82108123, {'level': '-0.36;0'}],
            ['tags', 'way', 82108125, {'level': '0'}],
            ['tags', 'way', 82108116, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 82108121, {'level': '-0.48;0'}],
            # from the south mouth: the path down to Zürcherstrasse (way 42746211: 481.5 and 480.1 m on the way, 480.0
            # at its end) and the 34 steps (way 37886730, 478.1 m at the foot)
            ['tags', 'way', 42746211, {'level': '-1.7;-1.14', 'incline': 'down'}],
            ['tags', 'way', 37886730, {'level': '-2.06;-1.14'}],
            # the path past the bus stops of Bahnhof Süd from the end of that path to the foot of the steps (way
            # 381729789, 479.6 to 477.4 m) and the path from the steps to it (way 1385120590)
            ['tags', 'way', 381729789, {'level': '-2.22;-1.78', 'incline': 'down'}],
            ['tags', 'way', 1385120590, {'level': '-2.22;-2.06', 'incline': 'down'}],
            # the bus platforms of Bahnhof Süd, D (way 381729783, 479.4 to 478.3 m) and E (way 381729785, 477.4 to
            # 478.9 m), and the short paths between them and that path (477.2-477.4 m)
            ['tags', 'way', 381729783, {'level': '-2.04;-1.82', 'incline': 'down'}],
            ['tags', 'way', 381729785, {'level': '-2.22;-1.92', 'incline': 'up'}],
            ['tags', 'way', 1385120585, {'level': '-2.04'}],
            ['tags', 'way', 1385120586, {'level': '-1.82'}],
            ['tags', 'way', 1453993236, {'level': '-2.24'}],
            ['tags', 'way', 1130788065, {'level': '-2.24'}],
            ['tags', 'way', 1385120589, {'level': '-2.24'}],
            ['tags', 'way', 1385120588, {'level': '-2.24'}],
            # Zürcherstrasse's sidepath along the bus station (way 380719594, 485.9 m at its east end, 483.3 at bus stop
            # C, 479.6 at its west end: evenly), the bus platforms C and B (ways 82108130 and 208741885, 484.0-485.7 m)
            # and the path between them (way 82108129), and the path from the sidepath's east end up to the tip of
            # platform 1 (way 680771946, 27 m from 485.9 to 487.6 m: 6 %)
            ['tags', 'way', 380719594, {'level': '-1.78;-0.47', 'incline': 'down'}],
            ['tags', 'way', 82108130, {'level': '-0.99;-0.47', 'incline': 'down'}],
            ['tags', 'way', 208741885, {'level': '-0.89;-0.51', 'incline': 'up'}],
            ['tags', 'way', 82108129, {'level': '-0.89;-0.8', 'incline': 'up'}],
            ['tags', 'way', 680771946, {'level': '-0.47;0', 'incline': 'down'}],
            # the path from the foot of the 11 steps down from the platforms' east end to the sidepath (way 701139610,
            # 484.1-484.3 m)
            ['tags', 'way', 701139610, {'level': '-0.87;-0.8', 'incline': 'up'}],
            # Zürcherstrasse (foot=use_sidepath): people walk on its sidepaths, which are in the model
            ['drop', 81234783],
            ['drop', 387015494],
            ['drop', 1385120582],
        ],
        # swisstopo terrain (as above), relative to the platforms (488.0 m): the Stationsweg and Zürcherstrasse's sidepath
        # west of the bus stops of Bahnhof Süd, the path from the platforms' east end down to the bus station, the
        # street east of it, and the path at the platforms' west end
        'spots': [[7.0, -58.9, -10.8, 'ground'], [2.6, -47.1, -10.8, 'ground'], [32.6, -67.6, -10.9, 'ground'],
                  [105.7, -68.0, -2.0, 'ground'], [102.2, -57.0, -1.2, 'ground'], [186.0, -96.0, -1.1, 'ground'],
                  [-149.0, 82.0, -9.0, 'ground']],
        'entrances': [
            ['Bus station (Bahnhof)', 111, -74, -0.8],
            ['Bahnhof Süd (bus stops)', 20, -51, -2.04],
            ['Path along platform 2 (west)', -13.8, 15.3, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'kilchberg': {
        'name': 'Kilchberg ZH',
        'origin': (8.547945, 47.324215),
        'bbox': (47.3211, 8.5431, 47.3273, 8.5521),
        'extent': (-60, -175, 50, 170),
        # Weinbergstrasse and the village up the hill west of the tracks (8-26 m above the platforms) and the slope
        # down to the lake east of Bahnhofstrasse (to 12 m below them): not part of the station. Kept on the west only
        # the footbridge's landing and the stairs at the north-west corner; the path east from the south underpass's
        # east mouth (421.8 m 18 m on) leaves the model there.
        'extent_cut': [(-60, -175, 18, -110), (-60, -110, -2, -60), (-60, -60, -12, -22), (-60, -22, -40, -8),
                       (-60, -8, -26, 55), (-60, 55, -40, 72), (-60, 72, -34, 110), (-60, 110, -46, 170),
                       (30, -120, 50, 170), (45, -175, 50, -139)],
        # The station on the hillside above the left bank of the lake: two side platforms, about 320 m long, north-north-
        # west to south-south-east, platform 1 on the lake side at grade with Bahnhofstrasse, Bahnhofplatz and the bus
        # stop (Kilchberg ZH, Bahnhof), platform 2 on the hill side with the station building behind it. Three ways
        # across: a footbridge in the middle from Weinbergstrasse (which lies 8 m above the platforms there) over both
        # tracks, with a lift down to each platform, 47 steps down to platform 2 and stairs down to Bahnhofstrasse; an
        # underpass at the north from platform 2 to Bahnhofplatz (stairs only); and a public foot underpass at the south
        # end, open at both ends, with steps up to both platforms.
        'uics': ['8503200', '8590673'],
        # Level 0 is the surface of the platforms, about 424.5 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 424.3-424.8 on them, 423.7-424.1 on Bahnhofstrasse and
        # Bahnhofplatz.
        #    1  +8.0  the footbridge (way 111640637, bridge=yes, layer=1, no level). Terrain reads 432.3 m where it
        #             lands on Weinbergstrasse (open ground; +7.8), and the 47 steps from the same street down to
        #             platform 2 (way 111640650, level=1) make 8.0 m. OSM puts the lifts on level 0 and 1 (layer=0;1).
        #   -1  -3.9  the north underpass (way 639113551, tunnel=yes, layer=-1). Not open: its stairs lie in cuts too
        #             narrow for the terrain model (it reads 424.6 at their foot). OSM counts 23 steps down to it from
        #             platform 2, twice (ways 639113548 and 639113549): 3.9 m; and 19 from Bahnhofplatz (way 639113547),
        #             whose top is 0.5 m lower (424.0 m): 3.7 m. The floor from the platform's two stairs is taken.
        # The south underpass (way 111640624, tunnel=yes, layer=-1) is open at both ends: terrain reads its floor at
        # 421.6 m at its west mouth (-2.9 m; its 20 steps up to platform 2 would make it 3.4 m) and at 421.2 m at its
        # east mouth (-3.3 m; the 17 and 5 steps up to platform 1 would make it 3.7 m). The measured floor is taken:
        # levels -0.74 and -0.85 (3.9 m a level between -1 and 0).
        'levels': {
            -1: (-3.9, 'Underpass'),
            0: (0.0, 'Street level'),
            1: (8.0, 'Footbridge'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the footbridge on level 1, redrawn with a node where the path from the platform 2 lift meets it (OSM draws
            # the two lifts, nodes 12157691829 and 12157691830, as bare nodes 9 and 5 m north of the footbridge with no
            # path to it; layer=0;1); the path from its west end to Weinbergstrasse (way 16504019, 432.3 m at both
            # ends), the 47 steps from the street down to platform 2 and the stairs from its east end down to
            # Bahnhofstrasse (way 33051102, no steps counted; 423.9 m at the foot)
            ['node', 'liftW', -5.9, -10.8],
            ['drop', 111640637],
            ['way', [1271393412, 1271393444, 'liftW', 170405935],
             {'highway': 'footway', 'bridge': 'yes', 'layer': '1', 'level': '1', 'lit': 'yes', 'surface': 'asphalt'}],
            ['way', [12157691829, 'liftW'], {'highway': 'footway', 'bridge': 'yes', 'layer': '1', 'level': '1'}],
            ['way', [12157691830, 170405935], {'highway': 'footway', 'bridge': 'yes', 'layer': '1', 'level': '1'}],
            ['tags', 'node', 12157691829, {'level': '0;1'}],
            ['tags', 'node', 12157691830, {'level': '0;1'}],
            ['tags', 'way', 16504019, {'level': '1'}],
            ['tags', 'way', 111640650, {'level': '0;1'}],
            ['tags', 'way', 33051102, {'level': '0;1'}],
            # the north underpass and its stairs: 23 steps from platform 2's middle and 23 from its north part (with a
            # path drawn beside them, way 639113550, footway, level=-1, incline=down), 19 up to Bahnhofplatz
            ['tags', 'way', 639113551, {'level': '-1'}],
            ['tags', 'way', 639113548, {'level': '-1;0'}],
            ['tags', 'way', 639113549, {'level': '-1;0'}],
            ['tags', 'way', 639113550, {'level': '-1;0'}],
            ['tags', 'way', 639113547, {'level': '-1;0'}],
            # the 35 steps from Weinbergstrasse down to platform 2's north part (way 111640639, level=-1 in OSM, counted
            # from the street): terrain 430.3 m at the top, 424.6 m at the foot (+5.8 m; 35 steps make 6.0 m)
            ['tags', 'way', 111640639, {'level': '0;0.73'}],
            # the south underpass (drawn from its west mouth to its east mouth), the 20 steps from the west mouth up to
            # platform 2, the 17 steps from the east mouth up to a path (423.6 m) and the 5 steps from it up to
            # platform 1's south tip, and the sunken path
            # from Weinbergstrasse along the tracks down to the west mouth (way 111640622: 424.9 m at platform 2's south
            # tip, 421.6 m at the mouth, 24 m on)
            ['tags', 'way', 111640624, {'level': '-0.85;-0.74', 'incline': 'down'}],
            ['tags', 'way', 111640651, {'level': '-0.74;0'}],
            ['tags', 'way', 111640626, {'level': '-0.85;-0.23'}],
            ['tags', 'way', 111642619, {'level': '-0.23;0'}],
            ['tags', 'way', 904194125, {'level': '-0.23'}],
            ['tags', 'way', 904194124, {'level': '-0.23'}],
            ['drop', 111640622],
            ['way', [1271393463, 13168232582, 1271393438],
             {'highway': 'footway', 'level': '0', 'lit': 'yes', 'surface': 'asphalt'}],
            ['way', [1271393438, 1271393476],
             {'highway': 'footway', 'level': '-0.74;0', 'incline': 'down', 'lit': 'yes', 'surface': 'asphalt'}],
        ],
        # swisstopo terrain (as above), relative to the platforms (424.5 m): the ground at the foot of platform 1's
        # south steps
        'spots': [[42.0, -151.0, -0.7, 'ground']],
        'entrances': [
            ['Bus stop (Bahnhof)', 17, 38, 0],
            ['Weinbergstrasse (footbridge)', -31.3, -16.7, 1],
            ['Weinbergstrasse (stairs, north-west)', -36, 63.3, 0.73],
            ['South underpass (east mouth)', 39.3, -139.4, -0.85],
            ['Weinbergstrasse (south)', 23.9, -170.6, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'herrliberg': {
        'name': 'Herrliberg-Feldmeilen',
        'origin': (8.613015, 47.2818),
        'bbox': (47.2786, 8.6084, 47.2850, 8.6178),
        'extent': (-115, -125, 115, 130),
        # Seestrasse below the station south-west of the tracks (down to 408 m) and the hillside north-east of them
        # (to 433 m): not part of the station. Kept the forecourt and Seestrasse's pavement down to the north-west
        # underpass, the stop Bahnhof West, the stop Bahnhof Ost and the paths down to the underpasses on the hill side,
        # and the footbridge's landing.
        'extent_cut': [(-115, -125, -50, 15), (-115, 15, -70, 40), (-115, 40, -90, 72), (-50, -125, 30, -25),
                       (-50, 70, 115, 130), (-10, 20, 115, 70), (25, -15, 60, 20), (60, -50, 115, 40),
                       (90, -85, 115, -50)],
        # The station on the right bank of the lake: one island platform 2/3 (relation 8742910, about 320 m long,
        # north-west to south-east) between the tracks, the station building and the forecourt with the bus stops
        # (Herrliberg-Feldmeilen, Bahnhof) south-west of it, at grade with the platform. Three ways to the island: the
        # middle underpass from the forecourt (stairs only); a footbridge from the island's middle (42 steps) to the
        # hillside north-east; and at the island's north-west end a ramp down inside the island into the north-west
        # underpass, which runs under the tracks from Seestrasse's pavement and the stop Bahnhof West (4.6 m below the
        # platform, at grade with the underpass) to the hill side, where cycle-path tunnels go on along the tracks and
        # 32 steps lead up to the stop Bahnhof Ost's street. OSM maps no lift.
        'uics': ['8503103', '8588011', '8590647', '8595723'],
        # Level 0 is the surface of the platform, about 423.5 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 423.1-424.0 on it and 423.3-423.4 on the forecourt.
        #   -1  -4.6  the north-west underpass (way 177896878, tunnel=yes, layer=-1): open at its south-west mouth, where
        #             terrain reads its floor (418.9 m) at grade with Seestrasse's pavement (418.7 m); 32 steps lead
        #             from its north-east end up to 424.9 m (5.4 m: 419.5 m there, level -0.88).
        #    1  +7.1  the footbridge (ways 115600243 and 115600242, bridge=yes, layers 1 and 2): 42 steps up from the
        #             island; terrain reads 430.8 m where it lands on the hillside (+7.3).
        # The ramp from the island's north-west end (way 115600226, footway, level=-1, incline=down, 31 m, and the
        # tunnel at its foot, way 115600208, 12 m) runs from the platform down to the underpass, 4.5 m in 43 m (11 %);
        # terrain reads 422.3 m in its open cut 16 m from the top (11 % gives 422.0). The middle underpass (way
        # 115600238) is not open: OSM counts 24 steps down to it from the forecourt (4.1 m) and 26 from the island,
        # twice (4.4 m): -4.1 m, level -0.9 (4.6 m a level between -1 and 0).
        'levels': {
            -1: (-4.6, 'Underpass'),
            0: (0.0, 'Street level'),
            1: (7.1, 'Footbridge'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the middle underpass and its stairs: 24 steps from the forecourt, 26 from the island twice
            ['tags', 'way', 115600238, {'level': '-0.9'}],
            ['tags', 'way', 115600228, {'level': '-0.9;0'}],
            ['tags', 'way', 628267838, {'level': '-0.9;0'}],
            ['tags', 'way', 115600239, {'level': '-0.9;0'}],
            # the footbridge: 42 steps up from the island, the deck to the hillside
            ['tags', 'way', 115600243, {'level': '0;1'}],
            ['tags', 'way', 115600242, {'level': '1'}],
            # the north-west underpass (drawn from its south-west mouth to the hill side), the path from Seestrasse's
            # pavement into it, the ramp from the island down to it, the tunnel at the ramp's foot, the short tunnel
            # and the 32 steps up to the hill side, and the cycle-path tunnel from the hill side along the tracks down
            # to it (way 115600224, 45 m; 424.3 m at its open south-east end: 5.1 m, 11 %)
            ['tags', 'way', 177896878, {'level': '-1;-0.88', 'incline': 'up'}],
            ['tags', 'way', 1482305999, {'level': '-1'}],
            ['tags', 'way', 115600226, {'level': '-0.69;0', 'incline': 'down'}],
            ['tags', 'way', 115600208, {'level': '-0.97;-0.69', 'incline': 'down'}],
            ['tags', 'way', 115600223, {'level': '-0.88'}],
            ['tags', 'way', 115600231, {'level': '-0.88;0.2'}],
            ['tags', 'way', 115600224, {'level': '-0.92;0.11', 'incline': 'down'}],
            # the cycle path down the hillside to that tunnel's mouth (way 115600207): terrain 429.0 m at the top, 424.3 m
            # at the mouth (4.7 m in 46 m: 10 %)
            ['tags', 'way', 115600207, {'level': '0.11;0.77', 'incline': 'down'}],
            # the cycle-path tunnel on from the underpass north-west along the tracks (way 601350998): leaves the model
            ['drop', 601350998],
            # the stop Bahnhof Ost's platform (way 1465616729, highway=platform, no path to it) lies along Bünishoferstrasse
            # on the hill side, 2.1-2.5 m above the island (terrain): on that height, with a path to the pavement next to
            # it (way 1244230125, 5.6 m), which OSM does not draw
            ['tags', 'way', 1465616729, {'level': '0.32'}],
            ['way', [13442554993, 11565612801], {'highway': 'footway', 'level': '0.32'}],
        ],
        # swisstopo terrain (as above), relative to the platform (423.5 m): Seestrasse's pavement falling from the
        # forecourt to the north-west underpass and the stop Bahnhof West; the hill side at the stop Bahnhof Ost, at the
        # top of the 32 steps, and where the cycle path comes down from the hillside
        'spots': [[-55.6, 24.6, -0.8, 'ground'], [-59.5, 30.5, -1.2, 'ground'], [-66.1, 41.0, -2.0, 'ground'],
                  [-82.0, 67.7, -3.5, 'ground'], [-88.2, 77.2, -4.5, 'ground'], [-92.1, 82.7, -4.8, 'ground'],
                  [-95.0, 85.5, -5.2, 'ground'], [-99.3, 81.6, -5.6, 'ground'],
                  [-57.9, 93.7, 2.5, 'ground'], [-65.0, 100.0, 2.1, 'ground'], [-71.7, 109.6, 1.7, 'ground'],
                  [-81.2, 111.8, 1.3, 'ground'], [-13.2, 31.4, 5.5, 'ground'],
                  [23.2, 9.2, 7.6, 'ground']],
        'entrances': [
            ['Bus stops (Bahnhof)', -28, -13, 0],
            ['Bus stop Bahnhof West', -95, 85.5, -1],
            ['Bus stop Bahnhof Ost', -65, 100, 0.27],
            ['Footbridge (hillside)', 23.2, 9.2, 1],
            ['Cycle path (hillside)', -13.2, 31.4, 0.77],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'erlenbach': {
        'name': 'Erlenbach ZH',
        'origin': (8.59183, 47.305645),
        'bbox': (47.3026, 8.5868, 47.3090, 8.5962),
        'extent': (-105, -145, 95, 152),
        # The hillside east of the tracks (2-3 m above the platform, rising): not part of the station, and no way from it
        # to the island; and Poststrasse and the streets falling west to Seestrasse and the lake. Kept on the north
        # Bahnhofstrasse down to Drusbergstrasse, the road under the railway, which the stairs from the island's tip
        # reach, and the road a few metres east of the bridge.
        'extent_cut': [(89, -145, 95, -104), (69, -104, 95, -53), (38, -53, 95, -10), (16, -10, 95, 21),
                       (1, 21, 95, 85), (-29, 85, 95, 120), (-50, 120, 95, 152), (-105, -145, -50, 20), (-105, 20, -70, 50),
                       (-105, 50, -90, 95)],
        # The station on the right bank of the lake: one island platform 2/3 (way 115537869, about 320 m long, north-
        # north-west to south-south-east) between the two tracks, under a roof for most of its length, and the station
        # building on the lake side (west) with Bahnhofstrasse and the bus stop (Erlenbach ZH, Bahnhof) in front of it,
        # at about the height of the platform. The underpass runs from the station building under track 2 into the
        # island: 26 steps and a ramp inside the island up to the platform; into it stairs inside the station building
        # from Bahnhofstrasse and, from the south, a path from Bahnhofstrasse and a covered ramp along track 2. At the
        # island's north tip 29 steps go down to Drusbergstrasse, which passes under the railway there. The stairs at
        # its south tip up to the Lerchenbergstrasse bridge are left out (below).
        'uics': ['8503102', '8587965'],
        # Level 0 is the surface of the island, about 419.6 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 419.5-419.6 along it and 419.2-419.3 at its north end;
        # Bahnhofstrasse and the forecourt read 418.5-419.1.
        #   -1  -5.3  Drusbergstrasse under the railway bridge at the island's north end (way 109146083, tunnel=yes,
        #             layer=-1): terrain reads the road under the bridge at 414.2-414.4 m, 414.3 m where the path from
        #             the stairs meets it; the 29 steps from the island's tip (way 115537890, 419.3 m there) make 4.9 m,
        #             414.4 m. The road's ends: 414.0 m (west) and 414.7 m (east).
        # The underpass (way 445383073, tunnel=yes, no level) at the foot of the 26 steps from the island (way 445383074,
        # level=-1): 4.4 m below the platform, 415.2 m; level -0.83. It is closed and its stairs and ramps lie under
        # roofs (the station building, the island's roof way 115537885 and the ramp's roof way 1299378652), so terrain
        # does not reach it: the step count measures it.
        'levels': {
            -1: (-5.3, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the underpass and its stairs: the 26 steps and the ramp inside the island (way 445383075, 37 m: 12 %)
            ['tags', 'way', 445383074, {'level': '-0.83;0'}],
            ['tags', 'way', 445383075, {'level': '-0.83;0'}],
            # the stairs inside the station building from its door on Bahnhofstrasse (way 445383072, no step count; their
            # top at 419.0 m, -0.6 m, on level 0 as the street is, so 3.8 m down to the underpass) are drawn 3.3 m long in
            # plan, steeper than any stair; they are redrawn 6.4 m long (the least 22 steps of 29 cm need) along the line of
            # the stairs and the underpass they lead into (way 445383073), whose first 3 m they take
            ['node', 'stairW', -24.2, 8.5],
            ['drop', 445383072],
            ['drop', 445383073],
            ['way', [4428215677, 'stairW'],
             {'highway': 'steps', 'level': '-0.83;0', 'incline': 'down', 'handrail': 'yes'}],
            ['way', ['stairW', 4428215683, 4428215676], {'highway': 'footway', 'tunnel': 'yes', 'level': '-0.83'}],
            # from the south: the path from Bahnhofstrasse (way 639070876: terrain 418.5 m at the street, falling to
            # 417.8-418.0 m at its east end, in the open; the street end as the builder places the street there, the
            # east end -1.7 m) and the steps from the service road (way 639070875: 419.1 m at
            # the top) to the head of the covered ramp along track 2 (way 639070877, under the roof way 1299378652, 24.5 m,
            # into the underpass where it joins it under the station building's corner): from 417.9 m (-1.7 m, terrain
            # at its open end) down to the underpass (-4.4 m): 11 %. Terrain cannot see under its roof.
            ['tags', 'way', 639070877, {'level': '-0.83;-0.32', 'incline': 'down'}],
            ['tags', 'way', 639070876, {'level': '-0.32;0'}],
            ['tags', 'way', 639070875, {'level': '-0.32;0'}],
            # the 29 steps from the island's north tip down to Drusbergstrasse and the path from their foot to the road
            ['tags', 'way', 115537890, {'level': '-1;0'}],
            ['tags', 'way', 115537837, {'level': '-1'}],
            # the stairs from the island's south tip up to the Lerchenbergstrasse road bridge (way 109146114, no step
            # count): swisstopo's terrain model leaves the bridge out, and it reads 420.9 and 426.6 m at the ends of the
            # bridge's way, which would put the deck 4.5 m above the platform, too low over the catenary; nothing
            # measures the bridge, so its stairs are left out
            ['drop', 109146114],
            ['drop', 15242419],
        ],
        # swisstopo terrain (as above), relative to the platform (419.6 m): Drusbergstrasse at the ends of the railway
        # bridge and west of it; Bahnhofstrasse at the station building, south of it and falling north to Drusbergstrasse
        # (418.8 m at the forecourt, 413.9 m at the junction); the service roads north-west
        'spots': [[-80.7, 129.6, -5.6, 'ground'], [-55.9, 143.9, -4.9, 'ground'], [-99.3, 117.2, -5.7, 'ground'],
                  [-40.3, 1.2, -0.8, 'ground'], [-47.4, 21.5, -0.8, 'ground'], [-51.1, 28.4, -0.9, 'ground'], [-37.2, -22.9, -1.3, 'ground'], [-73.0, 69.9, -2.1, 'ground'], [-67.8, 60.0, -1.4, 'ground'],
                  [-92.4, 105.2, -5.0, 'ground'], [-52.5, 67.7, -0.7, 'ground'],
                  [-76.6, 118.0, -0.9, 'ground']],
        'entrances': [
            ['Bus stop (Bahnhof)', -37.4, 13.1, 0],
            ['Bahnhofstrasse (south, ramp)', -38.3, -14.4, 0],
            ['Drusbergstrasse (under the railway)', -68.1, 139.1, -1],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'oberwinterthur': {
        'name': 'Oberwinterthur',
        'origin': (8.759833, 47.506943),
        'bbox': (47.5047, 8.7557, 47.5111, 8.7651),
        'extent': (-135, -135, 80, 160),
        # the village north-west of the station (rising to 2.8 m above the platforms), the platforms' north end with
        # the north underpass (left out, below), the streets south of the south underpass and the Gleisweg along the
        # tracks south-east of it: not part of the station
        'extent_cut': [(-135, 100, 0, 160), (-135, 45, -70, 100), (40, -135, 80, -110), (-135, -135, -12, -98.5)],
        # The station where the lines to Frauenfeld and to Stein am Rhein leave the line to Winterthur: one island
        # platform 3/4 (ways 75330118 and 251424762, about 320 m long, south-south-west to north-north-east, the two
        # outlines sharing the footway and the ramp along its middle), the station building and the bus stops
        # (Oberwinterthur, Bahnhof, A-C) on the west side, Hegifeld on the east side. Three underpasses: the south one, a
        # foot and cycle tunnel open at both ends, with 25 steps up to the island's south end; the middle one from a
        # sunken forecourt under a canopy west of the tracks, with 28 steps and a ramp up to the island; and the north
        # one (left out, below). OSM maps no lift.
        'uics': ['8506016', '8587017'],
        # Level 0 is the surface of the island platform, about 457.6 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads 457.5-457.7 on it. The streets on both sides lie
        # 0.5-1.5 m lower (456.1-457.1) and are drawn level with it (ground within 0.15 of a level snaps to it), so the
        # ramps from them down to the underpasses are drawn with 4.3 m where they climb about 3.4 m.
        #   -1  -4.3  the south underpass (way 37373731, a foot and cycle tunnel, layer=-1, no level), open at both
        #             ends: terrain reads its floor at 453.3 m at its west mouth and 453.8 at its east mouth, and the 25
        #             steps from the island down to it (way 1162742639) make 4.25 m. The middle underpass (way
        #             114720319, layer=-1): terrain reads 453.4-453.8 m in the open well at its west mouth; the 28
        #             steps up to the island (way 114720300) would make it 0.5 m deeper at their foot. The measured
        #             floor is taken for both.
        'levels': {
            -1: (-4.3, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        # ATLAS has an edge 2 at the south tip of OSM's platform 2 (way 114720295), a strip 1.9 m wide between the
        # siding (track 1) and track 2 with no path onto it, and SBB's data has no kerb and no sector sign on track 2
        # (3 and 4 only): the edge and the strip are left out.
        'skip_edges': [['8506016', -24, -27, 'edge 2: no kerb of a track 2 in SBB\'s data (3 and 4 only), no sector '
                                              'sign, and OSM has no path onto its platform']],
        'osm_edits': [
            ['drop', 114720295],
            # the middle underpass, the 28 steps up to the island and the ramp beside them inside the island's outline
            # (way 114720293, 37 m: 11.5 %)
            ['tags', 'way', 114720319, {'level': '-1'}],
            ['tags', 'way', 114720300, {'level': '-1;0'}],
            ['tags', 'way', 114720293, {'level': '-1;0'}],
            # the sunken forecourt under the canopy west of the middle underpass. OSM draws a ramp from the mouth to a
            # landing (way 966975427) and on from the landing to the street (way 114720322), both incline=down the
            # way they are drawn, which contradict each other and the terrain: it reads 453.4-453.8 m at the mouth,
            # 455.1-455.3 on the landing and 456.7 on the street. Redrawn as one ramp from the mouth over the landing
            # up to the street (39 m). The east branch: a landing (455.4-455.6 m) with stairs without a step count
            # down to the mouth (way 702056300) and up to the street (ways 702056299 and 1135136644: 456.3-456.4 m)
            ['drop', 966975427],
            ['drop', 114720322],
            ['way', [6592982599, 1298772415], {'highway': 'footway', 'covered': 'yes', 'level': '-1', 'lit': 'yes'}],
            ['way', [1298772415, 1298772348, 6592982601, 1298772393, 1298772395],
             {'highway': 'footway', 'covered': 'yes', 'level': '-1;0', 'lit': 'yes', 'surface': 'asphalt'}],
            ['tags', 'way', 702056300, {'level': '-1;-0.49'}],
            ['tags', 'way', 702056301, {'level': '-0.49', 'incline': None}],
            ['tags', 'way', 114720303, {'level': '-0.49', 'incline': None}],
            ['tags', 'way', 966975428, {'level': '-0.49', 'incline': None}],
            ['tags', 'way', 702056299, {'level': '-0.49;-0.3'}],
            ['tags', 'way', 1135136644, {'level': '-0.49;-0.28'}],
            # the south underpass, its branch to the foot of the island's 25 steps, and the path out of its west mouth
            # north to the street (way 903733997: 453.3 m at the mouth, 456.7 at its top, 49 m), joined to the
            # pavement by a piece of cycleway (way 903733998, foot=designated, 3 m) that is walked
            ['tags', 'way', 37373731, {'level': '-1'}],
            ['tags', 'way', 75330134, {'level': '-1'}],
            ['tags', 'way', 1162742639, {'level': '-1;0'}],
            ['tags', 'way', 4249801, {'level': '-1'}],
            ['tags', 'way', 903733997, {'level': '-1;0'}],
            ['tags', 'way', 903733998, {'highway': 'path'}],
            # east of it: the open path out of its east mouth (way 37373730: 453.3-453.8 m, 454.1 at its end) and the
            # 20 steps up to Hegifeld (way 732435477: 456.4 m at the top, 3.1 m; 20 steps make 3.4)
            ['tags', 'way', 37373730, {'level': '-1;-0.81'}],
            ['tags', 'way', 732435478, {'level': '-1'}],
            ['tags', 'way', 732435477, {'level': '-1;-0.28'}],
            # the 12 steps from that path up to the Gleisweg (way 966124657: terrain 453.3 m at the foot, 456.3 at the
            # top, where 12 steps make 2.0 m) and the Gleisweg along the tracks south-east (out of the model); the long
            # paths south out of the model (ways 903733999, 757879783)
            ['drop', 966124657],
            ['drop', 966124659],
            ['drop', 966124658],
            ['drop', 903733999],
            ['drop', 757879783],
            # the north underpass (way 75330181, layer=-1): terrain reads its floor only at its east mouth (453.8 m);
            # its west mouth is covered, with a flight 3 m long up to the street (way 75330147), and OSM counts no steps
            # on the stairs from the island's north tip down to it (way 75330122). Its depth there is not measured:
            # left out; the island keeps the middle and the south underpasses.
            ['drop', 75330122],
            ['drop', 75330181],
            ['drop', 75330147],
        ],
        # swisstopo terrain (as above), relative to the platform (457.6 m): north of the forecourt, and the east side
        # falling to the south underpass
        'spots': [[24.5, 94.0, -1.3, 'ground'], [-22.7, -81.8, -1.1, 'ground'], [30.0, -74.0, -1.6, 'ground'],
                  [61.6, -56.1, -0.9, 'ground'], [-3.8, -94.1, -3.0, 'ground'], [13.2, -62.7, -1.5, 'ground'],
                  [54.9, -24.2, -0.8, 'ground'], [75.3, -11.8, -0.6, 'ground']],
        'entrances': [
            ['Forecourt and bus stop A (ramp to the underpass)', 18.5, 83.7, 0],
            ['South underpass (west)', -54.2, -30.1, 0],
            ['South underpass (east)', -7.9, -101.4, -0.81],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'bonstetten': {
        'name': 'Bonstetten-Wettswil',
        'origin': (8.468015, 47.325955),
        'bbox': (47.3228, 8.4632, 47.3292, 8.4728),
        'extent': (-40, -170, 60, 170),
        # The station on the line from Zürich to Affoltern am Albis, in the flat valley floor between Bonstetten and
        # Wettswil: one island platform 2/3 (way 73735845, about 320 m long, south-south-west to north-north-east) between
        # the tracks, and east of them the station building, the bus station (Bonstetten-Wettswil, Bahnhof, A-D) and
        # Stationsstrasse, about 0.6 m lower. Nothing reaches the island from the west. One way to it: the short
        # underpass at the north end of the platform roof, under track 2 only, with a ramp down inside the island from
        # the south and stairs down inside it from the north, and on the east side 24 steps and a switchback ramp up to
        # the bus station (from its landing 10 steps up to bus stop A). OSM maps no lift.
        'uics': ['8502222', '8573726'],
        # Level 0 is the surface of the platform, about 528.7 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 528.7-528.8 along the island and 527.9-528.2 on the bus
        # station and the paths east of the tracks (-0.5 to -0.8; within 0.15 of a level of 0, so drawn on it).
        #   -1  -4.5  the underpass (way 822637097, tunnel=yes, layer=-1, no level). It lies under the platform roof
        #             and the roof over the east side, where terrain does not see it (it reads 528.2-528.7 over its
        #             stairs). OSM counts 26 steps down to it from the island (way 86219316): 4.4 m (524.3 m); and 24 from
        #             the path east of the tracks (way 86219330, level=-1; its top 528.2 m): 4.1 m (524.1 m). The mean
        #             of the two, 524.2 m, is taken.
        # The landing where the east ramp turns back lies 10 steps (way 86219312: 1.7 m) below bus stop A (528.1 m):
        # 526.4 m, -2.3 m, level -0.51.
        'levels': {
            -1: (-4.5, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the underpass and its short pieces at the foot of the island's stairs and of the east stairs
            ['tags', 'way', 822637097, {'level': '-1'}],
            ['tags', 'way', 86219320, {'level': '-1'}],
            ['tags', 'way', 822637096, {'level': '-1'}],
            # the 26 steps from the island and the 24 steps from the east side
            ['tags', 'way', 86219316, {'level': '-1;0'}],
            ['tags', 'way', 86219330, {'level': '-1;0'}],
            # the ramp inside the island, drawn in three parts from the platform down to the stairs' foot (ways 86219310,
            # 24.9 m, open; 822637099, 11.3 m, tunnel; 822637098, 4.6 m): 4.5 m in 40.8 m (11 %), its levels shared out
            # by length (a ramp in parts takes the whole rise in the covered part otherwise)
            ['tags', 'way', 86219310, {'level': '-0.61;0', 'incline': 'down'}],
            ['tags', 'way', 822637099, {'level': '-0.89;-0.61', 'incline': 'down'}],
            ['tags', 'way', 822637098, {'level': '-1;-0.89', 'incline': 'down'}],
            # the switchback ramp on the east side (way 86219322, incline=down, drawn from the path at bus stop A north
            # along the bus station, then back south down to the underpass): split at its turn (node 1000833448), the
            # landing 10 steps below bus stop A; 2.3 m in 27 m (8 %), then 2.2 m in 23 m (10 %); the path from the
            # landing to the foot of the 10 steps (way 822637100) and the steps (way 86219312)
            ['drop', 86219322],
            ['way', [1000833480, 1000833433, 1000833448],
             {'highway': 'footway', 'level': '-0.51;0', 'incline': 'down', 'lit': 'yes', 'surface': 'concrete'}],
            ['way', [1000833448, 1000833514],
             {'highway': 'footway', 'level': '-1;-0.51', 'incline': 'down', 'lit': 'yes', 'surface': 'concrete'}],
            ['tags', 'way', 822637100, {'level': '-0.51'}],
            ['tags', 'way', 86219312, {'level': '-0.51;0'}],
        ],
        'entrances': [
            ['Bus station (Bahnhof)', 31, 10, 0],
            ['Stationsstrasse (north)', 44, 47.5, 0],
            ['Station building (south)', 31, -26, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'dielsdorf': {
        'name': 'Dielsdorf',
        'origin': (8.460195, 47.481715),
        'bbox': (47.4785, 8.4554, 47.4849, 8.4650),
        'extent': (-115, -145, 100, 160),
        # the village west of the tracks south of the station building and the paths east of the tracks beyond the
        # north underpass's east side: not part of the station (the south underpass, left out, led to the former)
        'extent_cut': [(-115, -145, -28, 40), (-28, -145, 10, -30), (15, 95, 100, 160), (-50, 125, 100, 160)],
        # The terminus of the line from Zürich Oerlikon (S15): one island platform 2/3 (relation 9363956, about 330 m
        # long, north-north-west to south-south-east) between tracks 2 and 3, the station building and the siding of
        # track 1 west of it, the bus station (Dielsdorf, Bahnhof) at the platform's north end beyond Bahnhofstrasse.
        # The island is reached through the north underpass, a foot and cycle path under the tracks from Niederhasli-
        # strasse in the east (open, in a cutting) to the bus station's side in the west (open, a ramp up and stairs),
        # with a ramp from the island down to it through a slot in the platform and stairs down to it from beside the
        # station building. A second, short underpass further south (stairs only, from the island to the path along
        # the west side; ways 255533170, 352557050, 255533169) is left out: it is closed, OSM counts no steps on either
        # stair, and terrain reads its two stairwells 1.3 m apart (427.1 m at the foot of the west stairs, 425.8 m in
        # the slot in the island), both in cuts too narrow for the terrain model, so nothing measures its floor.
        'uics': ['8503315', '8573277'],
        # Level 0 is the surface of the platform, about 429.1 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 429.1-429.2 on the island from its north end to 80 m south
        # of the station building, falling to 428.4 m at its south tip (drawn flat), 429.1 m on the station building's
        # side and 429.3-429.6 m at the bus station.
        #   -1  -4.3  the north underpass (way 352557046, tunnel=yes, layer=-1, no level) at its east mouth, where
        #             terrain reads its floor (424.8 m at 2 m out of cover; the path up to Niederhaslistrasse rises from
        #             there at 10.6 %: 425.5 m at 8 m, 427.4 m at 26 m). At its west mouth terrain reads 426.1 m 2 m out
        #             of cover, on the path rising to the bus station's side (426.3-427.2 m), so the floor rises
        #             1.2 m westward over the underpass's 49 m (2.5 %). OSM counts no steps here; the floor in between
        #             is taken as rising evenly between the two measured mouths.
        'levels': {
            -1: (-4.3, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the north underpass, drawn from its east mouth (424.8 m) to its west mouth (426.0 m), split where the
            # ramp from the island (425.2 m: -0.905) and the stairs from the station building's side (425.6 m: -0.82)
            # reach it
            ['drop', 352557046],
            ['way', [3583216409, 6048369827], {'highway': 'path', 'foot': 'designated', 'bicycle': 'designated',
                                               'layer': '-1', 'tunnel': 'yes', 'level': '-1;-0.905', 'incline': 'up',
                                               'lit': 'yes', 'surface': 'paved'}],
            ['way', [6048369827, 6310185602], {'highway': 'path', 'foot': 'designated', 'bicycle': 'designated',
                                               'layer': '-1', 'tunnel': 'yes', 'level': '-0.905;-0.82',
                                               'incline': 'up', 'lit': 'yes', 'surface': 'paved'}],
            ['way', [6310185602, 3583216404, 3583216410], {'highway': 'path', 'foot': 'designated',
                                                           'bicycle': 'designated', 'layer': '-1', 'tunnel': 'yes',
                                                           'level': '-0.82;-0.72', 'incline': 'up', 'lit': 'yes',
                                                           'surface': 'paved'}],
            # the ramp from the island down to it through the slot in the platform (way 642487051, level=-1, 39 m:
            # 3.9 m, 10 %; terrain does not see into the slot, so its slope follows from the floor it reaches) and the
            # stairs from the station building's side (way 352557048, level=-1, no step count; 429.1 m at the top)
            ['tags', 'way', 642487051, {'level': '-0.905;0', 'incline': 'down'}],
            ['tags', 'way', 352557048, {'level': '-0.82;0'}],
            # the east side: the path out of the east mouth up to Niederhaslistrasse (way 352557045, drawn from the
            # street to the mouth: 427.1-427.4 m from the street to the junction with the path along the tracks,
            # 424.8 m at the mouth, 26.5 m on: 9 %), split at that junction; the streets there lie at 427.1-427.5 m
            ['drop', 352557045],
            ['way', [10082817294, 282748012, 6473275960], {'highway': 'path', 'foot': 'designated',
                                                          'bicycle': 'designated', 'level': '-0.42', 'lit': 'yes',
                                                          'surface': 'paved'}],
            ['way', [6473275960, 3583216409], {'highway': 'path', 'foot': 'designated', 'bicycle': 'designated',
                                               'level': '-1;-0.42', 'incline': 'down', 'lit': 'yes',
                                               'surface': 'paved'}],
            # the west side: the path out of the west mouth (way 352557047), which climbs to a bend at the foot of the
            # stairs to the bus station (427.2 m) and turns back up to the station building's side (429.2 m at the
            # top, 19 m on: 11 %); the short path at that bend (way 697501476, level=-1) and the stairs from it up to
            # the bus station (way 639060198, level=-1, no step count; 429.3 m at the top)
            ['drop', 352557047],
            ['way', [3583216410, 3583216405], {'highway': 'path', 'foot': 'designated', 'bicycle': 'designated',
                                               'level': '-0.72;-0.44', 'incline': 'up', 'lit': 'yes',
                                               'surface': 'paved'}],
            ['way', [3583216405, 3583216406, 6550479564], {'highway': 'path', 'foot': 'designated',
                                                          'bicycle': 'designated', 'level': '-0.44;0',
                                                          'incline': 'up', 'lit': 'yes', 'surface': 'paved'}],
            ['tags', 'way', 697501476, {'level': '-0.44'}],
            ['tags', 'way', 639060198, {'level': '-0.44;0'}],
            # the bus station: the path from the station building's side (way 697501475) ends on the bus lane (way
            # 833326639, access=no) 11.8 m short of the path at bus platform A (way 697501469), which also reaches it
            # only over the bus lane; the pavement of the bus station between them, which OSM draws as the bus lane
            ['way', [1328302578, 6550479545], {'highway': 'footway', 'surface': 'paving_stones'}],
            # the south underpass, left out (see above), and the two short paths at the top of its stairs on the island
            ['drop', 255533170],
            ['drop', 352557050],
            ['drop', 255533169],
            ['drop', 642487049],
            ['drop', 642487050],
        ],
        # swisstopo terrain (as above), relative to the platform (429.1 m): Rudolf-Maag-Strasse and the paths east of
        # the tracks (427.2-427.5 m)
        'spots': [[-15.9, 121.3, -1.9, 'ground'], [-12.6, 111.8, -1.6, 'ground'], [-5.5, 107.8, -1.9, 'ground'],
                  [-11.3, 118.3, -1.8, 'ground']],
        'entrances': [
            ['Bus station (Bahnhof)', -92.7, 124.1, 0],
            ['Niederhaslistrasse (north underpass)', -0.7, 108.0, -0.42],
            ['Station building', -68.8, 86.9, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'fehraltorf': {
        'name': 'Fehraltorf',
        'origin': (8.750175, 47.385075),
        'bbox': (47.3819, 8.7456, 47.3883, 8.755),
        'extent': (-110, -95, 110, 95),
        # The station on the line from Effretikon to Hinwil, on flat ground in the village: two side platforms (ways
        # 108748089 and 108748088, about 180 m long, north-west to south-east), platform 1 on the north-east side with
        # the station building, the bus stops (Fehraltorf, Bahnhof) and Bahnhofstrasse at grade with it, platform 2 on
        # the south-west side with the tennis courts and the paths to Am Talbach behind it, about 1 m below it. One way
        # across: the underpass in the middle, reached from the bus stops by a covered ramp that turns back on itself
        # beside platform 1 (and stairs down to its turn from the station building's side), and on the south-west side
        # open onto a forecourt, from which a ramp climbs to platform 2 along the tracks, stairs lead up to it and a path
        # leads on to the village. OSM maps no lift and no step count here.
        'uics': ['8503302', '8573507'],
        # Level 0 is the surface of the platforms, about 531.9 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 531.9-532.0 on them and 531.7-531.9 at the bus stops.
        #   -1  -3.0  the underpass (way 29240622, tunnel=yes, layer=-1, no level, no incline). Open at its south-west
        #             mouth: terrain reads the forecourt there, outside the roof over the stairs, at 528.7-529.0 m
        #             (way 29240621: 529.1, 528.7 and 529.0 m at its nodes). OSM counts no steps on any stair here and
        #             the north-east ramp is under a roof (terrain reads 531.7-531.8 m over it), so the floor is the
        #             forecourt's: 528.9 m. It lies only 2.4 m under the rails, so the floor probably dips under the
        #             tracks; nothing maps that, and it is drawn flat.
        'levels': {
            -1: (-3.0, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the underpass and the open forecourt at its south-west mouth
            ['tags', 'way', 29240622, {'level': '-1'}],
            ['tags', 'way', 29240621, {'level': '-1'}],
            # the covered ramp from the bus stops down to the underpass (way 27250380, footway, layer=-1, incline=down,
            # 49 m: 3.0 m, 6 %), and the 5 m from the end of the bus platform to its top (way 742730681, level=-1 in
            # OSM, at grade: terrain 531.7 m at the bus platform); the ramp turns back on itself, and the stairs from
            # the station building's side (way 172333407, level=-1 in OSM, no step count) land on its turn, 26 m down
            # it: on its even slope, level -0.53 (1.6 m down)
            ['tags', 'way', 742730681, {'level': '0'}],
            ['tags', 'way', 27250380, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 172333407, {'level': '-0.53;0'}],
            # from the forecourt: the ramp up to platform 2's south-east part (way 108748100, 41 m: terrain 529.0 m at
            # its foot, 530.2 m 15 m on, 531.9 m at the platform: 7 %); the path from platform 2 to the stairs
            # (way 172333415: 531.5 m at the platform's edge, 530.9-531.0 m at the top of the stairs, the ground behind
            # the platform) and the stairs down to the forecourt (way 172333416, no step count)
            ['tags', 'way', 108748100, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 172333415, {'level': '-0.3;0', 'incline': 'down'}],
            ['tags', 'way', 172333416, {'level': '-1;-0.3'}],
        ],
        # swisstopo terrain (as above), relative to the platforms (531.9 m): the path from the forecourt out to the
        # village south-west of the station, and the street north-west of the station building
        'spots': [[-29.6, -6.7, -2.3, 'ground'], [-44.2, -18.3, -1.6, 'ground'], [-61.9, -39.3, -1.8, 'ground'],
                  [-21.5, 43.7, -0.6, 'ground']],
        'entrances': [
            ['Bus stops (Bahnhof)', -1.9, 27.5, 0],
            ['Bahnhofstrasse (east)', 33.5, 48.6, 0],
            ['Forecourt (south-west, Am Talbach)', -61.9, -39.3, -0.64],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'rueschlikon': {
        'name': 'Rüschlikon',
        'origin': (8.55484, 47.30754),
        'bbox': (47.3041, 8.5506, 47.3103, 8.5594),
        'extent': (-108, -215, 85, 140),
        # the hillside west of the platforms south of Weingartenstrasse's bend and north of Nidelbadstrasse's bus stops
        # (Weingartenstrasse and Alte Landstrasse climbing 2-13 m above the platforms), and the streets north of
        # Dorfstrasse: not part of the station
        'extent_cut': [(-108, -215, -58, 72), (-58, -215, 8, -100), (-108, 122, -35, 140)],
        # The station on the left bank of the lake, on the line from Zürich to Thalwil: two side platforms (ways
        # 111698538 and 113971013, about 290 m long, north-north-west to south-south-east), platform 1 on the east side
        # with the station building and Bahnhofstrasse, platform 2 on the west side along Weingartenstrasse. The ground
        # falls from the hillside in the west (Nidelbadstrasse with the bus stops Rüschlikon, Bahnhof, 6.4 m above the
        # platforms) to the lake in the east. One measured way across: the north underpass at the platforms' north end,
        # open at its west end (stairs up to platform 2's path and a path from Weingartenstrasse), open beside the tracks
        # where a ramp climbs north to Bahnhofstrasse, with stairs up to platform 1, and on under Bahnhofstrasse to its
        # east mouth on Pilgerweg, where the ground lies 5 m below the platforms. OSM maps no lift. The south underpass
        # (way 111698547, layer=-1, from the station building's side under platform 1 and the tracks to platform 2) is
        # left out: it is closed, its stairs lie under the platform roofs (ways 111698548, 111698532 and 639097755, no
        # step count, terrain reads 433.7 m over them, the platform's own height), so nothing measures its floor.
        'uics': ['8503201', '8590771'],
        # Level 0 is the surface of the platforms, about 433.7 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 433.6-433.7 all along both. The path along the east side of
        # platform 1 (way 111694116) lies 0.85 m lower (432.8-432.9; 6 steps up to the platform), Bahnhofstrasse east
        # of the station building 1.7 m lower (432.0), Weingartenstrasse in the west 0.6 m lower to 1.5 m higher.
        #   -1  -4.8  the north underpass (ways 111694189 and 111694142, tunnel=yes, layer=-1, no level) at its east
        #             mouth on Pilgerweg, where terrain reads its floor (428.9 m; Pilgerweg 428.4-428.8 m). It is open
        #             at two more points, where terrain reads it too: 429.8 m at its west mouth (-3.9 m: level -0.81)
        #             and 429.5 m at the foot of the open ramp beside the tracks (-4.2 m: -0.88), so it falls 0.6 m
        #             under Bahnhofstrasse. The step counts make it 0.3-1.0 m deeper:
        #             21 steps from Weingartenstrasse's side (433.1 m) make 429.5 m, the 6 and 18 steps from the path
        #             beside platform 1 (432.8 m) 428.7 m, the 20 steps from Bahnhofstrasse (432.0 m) 428.6 m where
        #             terrain's floor gives 429.2 m. The measured floor is taken.
        #    1  +6.4  Nidelbadstrasse at the bus stops (440.1 m)
        'levels': {
            -1: (-4.8, 'Underpass'),
            0: (0.0, 'Street level'),
            1: (6.4, 'Nidelbadstrasse'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the north underpass: from its west mouth to the foot of the ramp beside the tracks, and on under
            # Bahnhofstrasse to its east mouth
            ['tags', 'way', 111694189, {'level': '-0.88;-0.81', 'incline': 'down'}],
            # (OSM joins the pavement of Pilgerweg and Bahnhofstrasse, way 1088409623, which climbs from the east mouth
            # to the street corner at 431.2 m, to the underpass under that corner, 2 m lower: redrawn without that
            # node, and the pavement joined to Bahnhofstrasse's, way 998727366, 6.7 m south at the top of the 20 steps)
            ['drop', 111694142],
            ['way', [1271958490, 1271958584, 9971954314, 2337328406, 2800588530],
             {'highway': 'footway', 'foot': 'yes', 'layer': '-1', 'tunnel': 'yes', 'level': '-1;-0.88',
              'incline': 'down'}],
            ['way', [9971954316, 2337328405], {'highway': 'footway', 'footway': 'sidewalk'}],
            # the open ramp beside the tracks up to Bahnhofstrasse (way 111694146, wheelchair=yes: terrain 429.5 m at
            # its foot, 432.1 m 18.7 m on, 432.0 m at the street: 14 %; the street drawn at its snapped level -0.2)
            ['tags', 'way', 111694146, {'level': '-0.88;-0.2', 'incline': 'up'}],
            # the 21 steps up to Weingartenstrasse's side of platform 2 (way 111694138; 433.1 m at the top, drawn on
            # level 0, which the street there is snapped to)
            ['tags', 'way', 111694138, {'level': '-0.81;0'}],
            # the path from Weingartenstrasse down to the west mouth (way 1260735565: terrain 435.2 m at the top, 429.8
            # at the mouth, 33 m: 16 %; the top drawn on level 0, which the street there is snapped to)
            ['tags', 'way', 1260735565, {'level': '-0.81;0', 'incline': 'down'}],
            # the path beside platform 1 (way 111694116, 0.85 m below it), its 6 steps up to the platform in the middle
            # and at the north end and its ramp up at the south (way 1091391710, 12 m: 7 %); from its north end 6 steps
            # down to a landing (terrain 432.1 m) and 18 steps on down to the underpass
            ['tags', 'way', 111694116, {'level': '-0.18'}],
            ['tags', 'way', 111694096, {'level': '-0.18;0'}],
            ['tags', 'way', 111694186, {'level': '-0.18;0'}],
            ['tags', 'way', 1091391710, {'level': '-0.18;0', 'incline': 'up'}],
            ['tags', 'way', 1091391709, {'level': '-0.33;-0.18'}],
            ['tags', 'way', 111694191, {'level': '-0.33'}],
            ['tags', 'way', 1091391708, {'level': '-0.88;-0.33'}],
            # the paths at its south end in front of the station building (432.9-433.1 m) and the short stairs from
            # them up to the platform
            ['tags', 'way', 111694156, {'level': '-0.18'}],
            ['tags', 'way', 111694184, {'level': '-0.18'}],
            ['tags', 'way', 111694126, {'level': '-0.18;0'}],
            # the 20 steps from Bahnhofstrasse down into the underpass under it (way 224889261: 432.0 m at the top,
            # drawn at the street's snapped level; the floor there 429.2 m)
            ['tags', 'way', 224889261, {'level': '-0.94;-0.2'}],
            # the south underpass, left out (see above)
            ['drop', 111698547],
            ['drop', 111698548],
            ['drop', 111698532],
            ['drop', 639097755],
            # the passage under Nidelbadstrasse at the bus stops and the paths down to it on the far side (the bus
            # stops are reached along the pavements)
            ['drop', 111698542],
            ['drop', 111694108],
            ['drop', 1090605255],
            ['drop', 1090674306],
        ],
        # swisstopo terrain (as above), relative to the platforms (433.7 m): Weingartenstrasse and Nidelbadstrasse up
        # the hill in the west, Bahnhofstrasse, the station building's side and Pilgerweg in the east
        'spots': [[-44.2, 94.3, 0.3, 'ground'], [-52.4, 92.9, 1.5, 'ground'], [-62.5, 105.0, 2.0, 'ground'],
                  [-84.1, 121.5, 5.0, 'ground'], [-92.8, 130.7, 6.0, 'ground'], [-63.5, 96.6, 1.9, 'ground'],
                  [-80.6, 96.2, 3.6, 'ground'], [-91.4, 92.2, 6.4, 'ground'], [-91.7, 82.6, 6.7, 'ground'],
                  [-99.6, 110.4, 5.9, 'ground'], [-99.1, 90.6, 6.5, 'ground'],
                  [19.3, 35.5, -1.7, 'ground'], [47.4, -33.4, -1.5, 'ground'], [61.9, -67.7, -1.7, 'ground'],
                  [34.9, -32.2, -1.2, 'ground'], [41.5, -68.0, -1.1, 'ground'],
                  [9.7, 98.1, -4.3, 'ground'], [-0.8, 86.8, -2.5, 'ground'], [21.9, 79.4, -5.1, 'ground'],
                  [40.3, 30.4, -5.3, 'ground'], [26.0, 19.2, -2.8, 'ground'], [-1.4, 108.5, -3.3, 'ground'],
                  [-12.3, 111.5, -2.3, 'ground'], [-19.4, 134.3, -1.4, 'ground'],
                  [-9.5, -0.1, -0.6, 'ground'], [-19.4, 31.3, -0.7, 'ground']],
        'entrances': [
            ['Bahnhofstrasse (station building)', 47.4, -33.4, -0.23],
            ['Bahnhofstrasse (ramp to the north underpass)', -26.0, 109.3, -0.2],
            ['Pilgerweg (north underpass)', 16.4, 95.2, -1],
            ['Weingartenstrasse', -32.2, 71.4, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'andelfingen': {
        'name': 'Andelfingen',
        'origin': (8.67687, 47.59365),
        'bbox': (47.5907, 8.6733, 47.5969, 8.6827),
        'extent': (-140, -36, 170, 36),
        # the hillside south of the tracks east of the west underpass (Ob der Gass and Notariatsweg, climbing to 4-12 m
        # above the platforms): not part of the station
        'extent_cut': [(-70, -36, 170, -15), (118, -15, 170, -1)],
        # The station on the line from Winterthur to Schaffhausen, on a terrace above the Thur: two side platforms drawn
        # as lines (ways 116726857 and 116726858, about 230 and 275 m long, west to east), platform 1 on the north side
        # with the station building, Bahnhofplatz and the bus stops (Andelfingen, Bahnhof), platform 2 on the south
        # side below the hillside of Ob der Gass. Two underpasses, both with counted steps: the west one with a ramp
        # from Humlikonerstrasse in the north and a switchback ramp from Ob der Gass in the south, 27 steps from the
        # north side and 37 from Ob der Gass by a landing that a short bridge joins to platform 2's west end; the east
        # one with 19 steps from the south side at platform 2's east end and 17 steps up to the north side. OSM maps no
        # lift. Landstrasse crosses the tracks east of the station at grade (level crossings with barriers, for the
        # road and its pavement), the shortest way between the platforms.
        'uics': ['8506047', '8573196'],
        # Level 0 is the surface of the platforms, about 403.3 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 403.2-403.4 on them. Humlikonerstrasse and Bahnhofplatz in
        # the north lie 0.5-1 m lower, Ob der Gass at the west underpass 1.7 m higher (405.0 m).
        #   -1  -4.45 the west underpass (way 61982294, tunnel=yes, layer=-1, no level), open at both ends: terrain
        #             reads 398.8-398.9 m at its mouths, the 27 steps from the north side (403.2 m) make 398.6 m and the
        #             37 steps from Ob der Gass (405.0 m) 398.7 m. The east underpass (way 263379115) lies at -4.0
        #             (level -0.9): terrain 399.3 m at both ends, 19 steps from the south side (402.6 m) 399.4 m.
        'levels': {
            -1: (-4.45, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the west underpass and its short piece at the foot of the 37 steps
            ['tags', 'way', 61982294, {'level': '-1'}],
            ['tags', 'way', 293897144, {'level': '-1'}],
            # the 27 steps from the north side (way 69754837, level=-1 in OSM)
            ['tags', 'way', 69754837, {'level': '-1;0'}],
            # the ramp from the north mouth to Humlikonerstrasse (way 61982296: terrain 398.8 m at the mouth, 399.2 m
            # where it turns back 11 m on, 402.5 m 34 m further at the north side's path: 10 %), split at its turn
            ['drop', 61982296],
            ['way', [772807038, 834440544, 834440552],
             {'highway': 'footway', 'level': '-1;-0.9', 'incline': 'up'}],
            ['way', [834440552, 772807026], {'highway': 'footway', 'level': '-0.9;0', 'incline': 'up'}],
            ['way', [772807026, 130240740], {'highway': 'footway'}],
            # the switchback ramp from Ob der Gass down to the south mouth (way 61982305, layer=-1: terrain 405.0 m at
            # the street, 402.9 m at the turn 31 m on, 398.9 m at the mouth 43 m further: 7 and 9 %), split at its
            # turn; the street at its top drawn at its snapped level 0.34 (+1.4 m)
            ['drop', 61982305],
            ['way', [834440547, 772807047], {'highway': 'footway', 'level': '0.34'}],
            ['way', [772807047, 772807033, 772807029],
             {'highway': 'footway', 'level': '-0.09;0.34', 'incline': 'down'}],
            ['way', [772807029, 7326254555, 772807022],
             {'highway': 'footway', 'level': '-1;-0.09', 'incline': 'down'}],
            # the 37 steps from Ob der Gass (way 293897147, level=-1 in OSM), split at the landing that the bridge from
            # platform 2's west end reaches (way 293897146: terrain 403.4 m, the platform's height)
            ['drop', 293897147],
            ['way', [772807047, 2974737420], {'highway': 'steps', 'level': '0;0.34', 'incline': 'down'}],
            ['way', [2974737420, 834440551], {'highway': 'steps', 'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 293897146, {'level': '0'}],
            # the east underpass, the 19 steps from the south side and the 17 steps up to the north side (401.8 m at
            # the top: its snapped level -0.17)
            ['tags', 'way', 263379115, {'level': '-0.9'}],
            ['tags', 'way', 263379116, {'level': '-0.9;0'}],
            ['tags', 'way', 263379114, {'level': '-0.9;-0.17'}],
        ],
        # swisstopo terrain (as above), relative to the platforms (403.3 m): Ob der Gass west of the underpass, the
        # north side east of the station
        'spots': [[-118.2, -32.9, 3.0, 'ground'], [158.2, 20.1, -1.3, 'ground'], [135.3, 16.8, -0.5, 'ground'],
                  [-112.5, 0.2, -0.7, 'ground']],
        'entrances': [
            ['Bahnhofplatz (bus stops)', 93.6, 29.5, 0],
            ['Humlikonerstrasse (west underpass)', -64.2, 14.8, 0],
            ['Ob der Gass (west underpass)', -108.5, -22.2, 0.34],
            ['East underpass (north side)', 151.5, 22.6, -0.17],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'buchs-daellikon': {
        'name': 'Buchs-Dällikon',
        'origin': (8.43651, 47.45328),
        'bbox': (47.4502, 8.4310, 47.4566, 8.4403),
        'extent': (-120, -75, 125, 50),
        # The station on the line from Zürich Oerlikon to Wettingen, on the flat floor of the Furttal: one platform 1 (way
        # 114321370, about 220 m long, west-north-west to east-south-east) on the north side of the two tracks, with
        # Bahnhofplatz and the bus stop (Buchs-Dällikon, Bahnhof) at grade beside it; the other bus stop south of the
        # tracks. One way across: the short underpass at the platform's east end, open at both ends: on the north side a
        # ramp down along the tracks from the platform (and stairs beside it) and a path down from the north, on the
        # south side a ramp up along the tracks to the south bus stop (and stairs beside it) and a path up to the south.
        # OSM maps no lift and counts no steps here.
        'uics': ['8503527', '8576260'],
        # Level 0 is the surface of the platform, about 424.8 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 424.7-424.8 along it, 424.4-424.6 at the bus stops.
        #   -1  -4.4  the underpass (way 114315832, tunnel=yes, layer=-1, no level), open at both ends, where terrain
        #             reads its floor: 420.3-420.5 m at the north mouth, 420.3 m at the south mouth. The ramps to it
        #             lie in open cuts, where terrain reads them falling evenly (the north one 423.6, 422.5 and 421.3 m
        #             10, 20 and 30 m down it; the south one 423.3, 422.3, 421.3 and 420.4 m).
        'levels': {
            -1: (-4.4, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the underpass and its short piece at the north mouth
            ['tags', 'way', 114315832, {'level': '-1'}],
            ['tags', 'way', 751041407, {'level': '-1'}],
            # the north side: the ramp from the platform's east end down along the tracks (way 637104275, 41 m: 10 %),
            # the stairs beside it (way 637104276, no step count) and the path down from the north (way 27738871: terrain
            # 425.2 m at its top, 47 m: 10 %)
            ['tags', 'way', 637104275, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 637104276, {'level': '-1;0'}],
            ['tags', 'way', 27738871, {'level': '-1;0', 'incline': 'down'}],
            # the south side: the ramp up along the tracks to the bus stop (way 114315820, 49 m: 9 %), the stairs beside
            # it (way 114315827, no step count; 423.9 m at the top) and the path up to the south (way 114315823: terrain
            # 424.6 m 47 m from the mouth), split at the foot of the stairs
            ['tags', 'way', 114315820, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 114315827, {'level': '-1;0', 'incline': 'up'}],
            ['drop', 114315823],
            ['way', [1295229221, 1295229065, 1295229254], {'highway': 'path', 'foot': 'designated',
                                                          'bicycle': 'designated', 'level': '-1'}],
            ['way', [1295229254, 1295229126], {'highway': 'path', 'foot': 'designated', 'bicycle': 'designated',
                                               'level': '-1;0', 'incline': 'up'}],
        ],
        'entrances': [
            ['Bahnhofplatz (north)', -53.2, 26.0, 0],
            ['South side (bus stop)', 62.0, -24.6, 0],
            ['Path from the south (underpass)', 114.8, -69.4, 0],
            ['Path from the north (underpass)', 102.2, 43.2, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'winterthur-seen': {
        'name': 'Winterthur Seen',
        'origin': (8.767275, 47.48689),
        'bbox': (47.4842, 8.7621, 47.4906, 8.7715),
        'extent': (-90, -160, 70, 165),
        # the streets climbing the hillside north-east of the station (3.5-5.7 m above the platforms): not part of it
        'extent_cut': [(0, 100, 70, 165)],
        # The station on the line from Winterthur to Rapperswil, in the Seen quarter: two side platforms (ways 80992545
        # and 80992538, about 310 m long, north-north-west to south-south-east), platform 1 on the west side with the
        # station building, Kanzleistrasse and the bus stop (Winterthur, Seen), platform 2 on the east side below the
        # hillside of Brunnerstrasse. One way across: the underpass in the middle, from the station building's
        # basement under both tracks to the east side, with a switchback ramp up to the west side beside the station
        # building and 22 steps up from inside it, 28 steps up to platform 2 and a ramp along it, and 4, 11 and 18 steps
        # up to the east side. OSM maps no lift.
        'uics': ['8506002', '8590997'],
        # Level 0 is the surface of the platforms, about 468.35 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads 468.2-468.5 on them and 468.0-468.2 on the west side.
        # The east side lies 1-3 m higher (469.3-471.6 m).
        #   -1  -4.25 the underpass (ways 38349840, 638254022, 677727208, level=-1 in OSM) at its east end, where
        #             terrain reads its floor at the foot of the open ramp along platform 2 (464.1 m; the ramp falls
        #             evenly from 468.5 m, terrain reading 465.7 and 464.6 m 22 and 33 m down it) and in the open
        #             stairwell of the 28 steps from platform 2 (464.0 m); the 28 steps make 463.7 m, the 33 steps from
        #             the east side (469.7 m) 464.1 m. The floor rises westward: the 22 steps from the west side
        #             (468.2 m) reach it at 464.5 m (-3.85 m, level -0.91) in the station building's basement, and at
        #             the west end of the underpass, beside the station building, terrain reads the open switchback ramp
        #             falling at 10 % to 465.5 m 3 m from its foot: 465.2 m (-3.15 m, level -0.74). OSM's incline=up on
        #             the indoor ramp from that end east to the 22 steps (way 852425856) contradicts it and is turned;
        #             its incline=up on the piece under the tracks (way 38349840, 9 m) is not measured and is dropped.
        'levels': {
            -1: (-4.25, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the underpass from the east end under the tracks to the foot of the 22 steps and on to the west end
            ['tags', 'way', 38349840, {'level': '-1', 'incline': None}],
            ['tags', 'way', 852425857, {'level': '-1;-0.91', 'incline': 'up'}],
            ['tags', 'way', 849816897, {'level': '-0.91'}],
            ['tags', 'way', 638254023, {'level': '-0.91;0'}],
            ['tags', 'way', 852425856, {'level': '-0.91;-0.74', 'incline': 'down'}],
            ['tags', 'way', 237882047, {'level': '-0.74'}],
            # the switchback ramp from the west end up to the west side (way 116605590, level=0;-1 in OSM: 36 m, 2.9 m,
            # 8 %; terrain reads it 465.5, 466.6, 466.8, 467.6 and 468.1 m along it)
            ['tags', 'way', 116605590, {'level': '-0.74;0', 'incline': 'up'}],
            # the stairs up to the east side: 4 steps, a landing, 11 steps, a landing, 18 steps (OSM's levels -0.7 and
            # -0.5 on the landings are its own; from the floor by the step counts: 464.8 m and 466.7 m); the east side
            # at the top (469.7 m, +1.35 m) drawn at its snapped level 0.27
            ['tags', 'way', 852425860, {'level': '-1;-0.84'}],
            ['tags', 'way', 849816899, {'level': '-0.84'}],
            ['tags', 'way', 38366887, {'level': '-0.84;-0.4'}],
            ['tags', 'way', 849816901, {'level': '-0.4'}],
            ['tags', 'way', 849816903, {'level': '-0.4;0.27'}],
        ],
        # swisstopo terrain (as above), relative to the platforms (468.35 m): the east side climbing north-east, the
        # streets south-west of the station
        'spots': [[0.7, 45.0, 0.95, 'ground'], [17.1, 63.0, 2.35, 'ground'], [41.2, 71.6, 3.25, 'ground'],
                  [-60.0, -60.0, -2.75, 'ground'], [-40.0, -120.0, -2.85, 'ground'], [40.0, -60.0, -0.65, 'ground']],
        'entrances': [
            ['Station building (Kanzleistrasse)', -44.7, 38.3, 0],
            ['East side (stairs to the underpass)', -0.4, 54.9, 0.27],
            ['East side (ramp to platform 2)', 3.5, 14.3, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'horgen-oberdorf': {
        'name': 'Horgen Oberdorf',
        'origin': (8.5895, 47.2588),
        'bbox': (47.2555, 8.5852, 47.2619, 8.5945),
        'extent': (-160, -90, 95, 165),
        # The station lies on a shelf of the slope: the hillside south-west of it climbs to 8-33 m above the platforms
        # (Fabrikgasse, the Panorama quarter), the ground north-east of Oberdorfstrasse falls 7-31 m towards the
        # lake. Both are left out, as boxes stepped along the tracks.
        'extent_cut': [(-160, -90, -95, 74), (-95, -90, -72, 45), (-72, -90, -15, -15), (-15, -90, 20, -50),
                       (-100, 135, 95, 165), (-70, 110, -40, 135), (-40, 85, 95, 135), (0, 45, 95, 85),
                       (15, 35, 95, 45), (40, 10, 95, 35), (75, -30, 95, 10)],
        # The station on the line from Thalwil to Zug, above Horgen: the island platform of tracks 3 and 4 (way
        # 111842105, about 320 m long, north-west to south-east), where the trains stop, and the platform of track 1
        # (way 1572452221) along the station building on Oberdorfstrasse; track 1 is a siding without overhead
        # line in OSM, and SBB's stop-edge points (BehiG) number its edge 1 as OSM does (ATLAS calls it quay 2).
        # Two ways onto the island: the underpass from the station building, 22 steps down, under track 1 to the
        # island, and up onto it by 24 steps or by a ramp in its middle (47 m); and the footbridge north-west of the
        # station building, from Oberdorfstrasse (46 steps, a lift) over the tracks to the island (43 steps, a lift)
        # and on through a building to Fabrikgasse on the hillside, with 43 steps down in that building to
        # Dammstrasse beside the tracks.
        'uics': ['8502208', '8573554'],
        # Level 0 is the surface of the platforms, about 484.0 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads 484.0-484.1 on the island and 483.6-483.8 in
        # front of the station building and on Dammstrasse.
        #   -1  -3.95 the underpass (way 128416242, level=-1 in OSM; 111842100, tunnel=yes), all under the station
        #             building and the island's roof, by OSM's step counts: the 22 steps from the station building
        #             (483.8 m) make its floor 480.06 m, the 24 steps from the island (484.1 m) 480.02 m.
        #    1  +7.4  the footbridge (way 1365395627, bridge=yes, layer=1), by OSM's step counts: the 46 steps from
        #             Oberdorfstrasse (483.7 m) make it 491.5 m, the 43 steps from the island (484.0 m) 491.3 m; at its
        #             west end, out of the building it runs into, terrain reads 491.3 m.
        'levels': {
            -1: (-3.95, 'Underpass'),
            0: (0.0, 'Street level'),
            1: (7.4, 'Footbridge'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the underpass: OSM's level=-1 on the stairs and the ramp is their foot; the ramp from the island
            # (47 m, 3.95 m: 8.4 %) and the stairs reach level 0 at their top
            ['tags', 'way', 111842098, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 111842100, {'level': '-1'}],
            ['tags', 'way', 111842101, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 128416242, {'level': '-1;0', 'incline': 'down'}],
            # the footbridge (OSM gives no level: layer=1) and its stairs
            ['tags', 'way', 1365395627, {'level': '1'}],
            ['tags', 'way', 1319609713, {'level': '0;1', 'incline': 'down'}],
            ['tags', 'way', 1319609715, {'level': '0;1', 'incline': 'up'}],
            ['tags', 'way', 1572452222, {'level': '1'}],
            # its lifts (highway=elevator nodes, no level in OSM): at its east end beside Oberdorfstrasse, on the
            # node where the bridge and the path to the street meet, and on the island, at the end of a short path
            # from the bridge; OSM draws no path from that one onto the island: a short one (2 m, along it)
            ['tags', 'node', 12644129264, {'level': '0;1'}],
            ['tags', 'node', 14325424411, {'level': '0;1'}],
            ['way', [14325424411, [-33.7, 28.9]], {'highway': 'footway', 'level': '0'}],
            # its west end: the passage through the building to Fabrikgasse, and the 43 steps down inside it to the
            # path to Dammstrasse (drawn 3.9 m long: a stair tower; by the count its foot is 484.1 m, Dammstrasse
            # at the path's end 483.7 m)
            ['tags', 'way', 1319609716, {'level': '1'}],
            ['tags', 'way', 1365561502, {'level': '0;1', 'incline': 'up'}],
            ['tags', 'way', 1365561503, {'level': '0'}],
            # The ways from Oberdorfstrasse to the lift at the footbridge's east end and to the steps at the south
            # end of platform 1 are highway=service, which the builder leaves out (public, no access tags; OSM's
            # footways to the lift, to the foot of the 46 steps and to the steps end on them): walked as footways
            ['tags', 'way', 404089478, {'highway': 'footway'}],
            ['tags', 'way', 111842099, {'highway': 'footway'}],
            ['tags', 'way', 111842102, {'highway': 'footway'}],
            # the steps at the south end of platform 1 (no step count): terrain reads 483.7 m at their top and
            # 483.8 m at their foot (483.6 m 3 m on), a step or two: on level 0
            ['tags', 'way', 1573750224, {'level': '0'}],
            # ATLAS's edge 2 of the station lies 0.9 m from track 1, 3.4 m from platform 1 (OSM ref 1; SBB's
            # stop-edge points number this edge 1 too): the outline is the platform of 1 and 2
            ['tags', 'way', 1572452221, {'ref': '1;2'}],
        ],
        # swisstopo terrain (as above), relative to the platforms (484.0 m): Fabrikgasse at the footbridge's west
        # end, Dammstrasse at the north-west edge, and Oberdorfstrasse falling north-west and south-east of the
        # station
        'spots': [[-69.4, -1.5, 8.1, 'ground'], [-143.1, 130.5, -0.5, 'ground'], [-55.2, 101.4, -4.8, 'ground'],
                  [-30.5, 74.0, -2.3, 'ground'], [-18.2, 60.3, -1.1, 'ground'], [71.0, -29.8, -1.1, 'ground'],
                  # the path along platform 1 from Oberdorfstrasse to the steps at its south end
                  [53.3, -29.0, -0.3, 'ground'], [58.9, -40.3, -0.2, 'ground'], [79.0, -55.0, -0.2, 'ground']],
        'entrances': [
            ['Station building (Oberdorfstrasse)', 39.4, -6.2, 0],
            ['Oberdorfstrasse (footbridge)', -10.1, 31.3, 0],
            ['Fabrikgasse (footbridge)', -69.4, -1.5, 1.04],
            ['Dammstrasse', -46.1, 26.9, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'hedingen': {
        'name': 'Hedingen',
        'origin': (8.44549, 47.29909),
        'bbox': (47.2956, 8.4403, 47.3026, 8.4507),
        'extent': (-120, -142, 120, 138),
        # The hillside rising north-east of the tracks (Fliederstrasse, Hofackerstrasse, 501-505 m) and the residential
        # lanes far west of Unterdorfstrasse (487-490 m): not part of the station.
        'extent_cut': [(15, 50, 120, 138), (80, -25, 120, 50), (-120, -142, -55, 80), (-55, -142, -15, -60)],
        # The station on the line from Zürich to Affoltern am Albis: two side platforms 1 and 2 (ways 117106257 and
        # 117106258, about 305 m long, north-west to south-east), platform 1 on the north-east side along the station
        # building and Bahnhofplatz (at about platform height, 0.5-1.0 m lower), platform 2 on the south-west side
        # above Unterdorfstrasse (4-7 m lower). Three underpasses and a level crossing at the south-east end:
        #   - the main underpass in the middle (way 266019699), open at grade onto the lower west side, with stairs and
        #     ramps up to both platforms (43 m to platform 2, 50 m switchback to platform 1 / Bahnhofplatz);
        #   - the south-east underpass (way 266019696), open at its east mouth, with stairs up to both platforms, a
        #     ramp out to Bahnhofplatz and stairs to Arnistrasse, right beside the level crossing;
        #   - the north-west Breitenweg underpass (way 147699903), open at both ends, reaching platform 1 via Bahnweg.
        # OSM maps no lift and no step count here.
        'uics': ['8502223'],
        # Level 0 is the surface of the platforms, about 497.4 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads 497.3-497.8 along both platforms and 496.4-497.1 on
        # Bahnhofplatz and the level crossing.
        #   -1  -4.0  the middle underpass (way 266019699, tunnel=yes, layer=-1, no level). Open at its west mouth
        #             onto the path from Unterdorfstrasse (way 813369805): terrain reads 492.9 m at (1.7, -27.3) in the
        #             open, rising gently to 493.0-493.1 m approaching the canopy and 493.4 m at the mouth (6.3, -23.4)
        #             and junction (7.5, -22.4); platform 2's 43 m ramp falls smoothly to 493.4 m, and the foot of the
        #             east stairs reads 493.4 m too.
        # The south-east underpass (way 266019696) is open at its east mouth (91.7, -101.6), where terrain reads
        # 493.8 m (-3.6 m, level -0.9; rising along way 266019695 to 496.4 m). The north-west Breitenweg underpass
        # (way 147699903) is open at both mouths, 494.6 and 494.7 m (-2.8 m, level -0.7).
        'levels': {
            -1: (-4.0, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the middle underpass (493.4 m, level -1), its west approach from Unterdorfstrasse (492.9 m, level -1.125
            # -> drawn on -1 at the mouth), and its ramps and stairs up to both platforms (tagged level=-1 in OSM)
            ['tags', 'way', 266019699, {'level': '-1'}],
            ['tags', 'way', 813369805, {'level': '-1'}],
            ['tags', 'way', 639089023, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 639089024, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 266019701, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 266019702, {'level': '-1;0', 'incline': 'down'}],
            # the south-east underpass (493.8 m at its open east mouth, level -0.9), its east ramp (way 266019695,
            # 29 m: 493.8 to 496.4 m) and stairs (ways 639089019, 639089022, 266019687)
            ['tags', 'way', 266019696, {'level': '-0.9'}],
            ['tags', 'way', 266019698, {'level': '-0.9'}],
            ['tags', 'way', 266019695, {'level': '-0.9;0', 'incline': 'up'}],
            ['tags', 'way', 639089019, {'level': '-0.9;0', 'incline': 'down'}],
            ['tags', 'way', 639089022, {'level': '-0.9;0', 'incline': 'down'}],
            ['tags', 'way', 266019687, {'level': '-0.9;0', 'incline': 'down'}],
            # the step-free path from the east ramp and Bahnhofplatz (way 642533017) stops at the station building's
            # north-west wall (node 6048644263), 2.4 m from platform 1's corner (node 1319198383), leaving platform 1
            # (wheelchair=yes in OSM) without a step-free link; continue it along the building wall under canopy 813369809
            ['way', [6048644262, 1319198383], {'highway': 'footway', 'surface': 'asphalt'}],
            # two short kerb flights onto the south ends of platforms 1 and 2 (2.3-2.4 m, ~0.7 m rise from the crossing
            # at 496.7 m to the platforms at 497.4 m) carry level=1 in OSM; Bahnhofplatz and the crossing are drawn on
            # level 0 (within 0.7 m of the platforms), so put these kerb steps on level 0 too
            ['tags', 'way', 639089018, {'level': '0', 'incline': None}],
            ['tags', 'way', 639089021, {'level': '0', 'incline': None}],
            ['tags', 'way', 266019692, {'level': '0', 'incline': None}],
            ['tags', 'way', 266019694, {'level': '0', 'incline': None}],
            # the north-west Breitenweg underpass (open at both mouths: 494.6 and 494.7 m, level -0.7), its east
            # landing (way 147699899, 2.1 m flat at 495.2 m = -0.55) and stairs up to Bahnweg (497.1 m) and Breitenweg
            ['tags', 'way', 147699903, {'level': '-0.7'}],
            ['tags', 'way', 147699902, {'level': '-0.7;-0.55', 'incline': 'up'}],
            ['tags', 'way', 147699899, {'level': '-0.55'}],
            ['tags', 'way', 575675973, {'level': '-0.55;0', 'incline': 'up'}],
            ['tags', 'way', 575675974, {'level': '-0.55;0', 'incline': 'up'}],
        ],
        # swisstopo terrain (as above), relative to the platforms (497.4 m): west side paths on Unterdorfstrasse
        # (490.6-492.9 m) and Arnistrasse south of the crossing (496.8 m at (94.6, -135.7), falling west towards
        # Unterdorfstrasse)
        'spots': [[-20.9, -2.4, -5.0, 'ground'], [-46.2, -23.8, -6.8, 'ground'], [-5.0, -94.0, -5.9, 'ground'],
                  [11.7, -84.4, -5.3, 'ground'], [94.6, -135.7, -0.6, 'ground']],
        'entrances': [
            ['Bahnhofplatz (station building)', 35.5, -18.7, 0],
            ['Unterdorfstrasse (west underpass)', 1.7, -27.3, -1],
            ['Zwillikerstrasse (south-east crossing)', 100.6, -111.6, 0],
            ['Breitenweg (north-west)', -72.6, 109.3, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'urdorf': {
        'name': 'Urdorf',
        'origin': (8.43523, 47.39112),
        'bbox': (47.3876, 8.4300, 47.3946, 8.4404),
        'extent': (-186, -108, 178, 52),
        # The hillside south of Stationsstrasse (rising to 453 m) and north of the tracks (Schürrainweg drops 15 m
        # in 84 steps towards Schlieren): not part of the station.
        'extent_cut': [(-100, -108, 178, -50), (-186, 15, 115, 52)],
        # The station on the line from Zürich to Affoltern am Albis (postal address Urdorf, lying in Schlieren): two
        # side platforms 1 and 2 (ways 86039490 and 86039482, about 320 m long, west-south-west to east-north-east),
        # platform 1 on the south side along the station building and Stationsstrasse, platform 2 on the north side.
        # One underpass in the middle (way 86039471), with stairs and a ramp up to each platform (46 m switchback on
        # the south side, 47 m on the north side), plus the Bahnhofstrasse level crossing at the west end and a path
        # along the north side at the east end. OSM maps no lift.
        'uics': ['8502220'],
        # Level 0 is the surface of the platforms, about 443.0 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads 442.7-442.9 on platform 1 (442.8 m at the stairs),
        # 442.5-443.4 on platform 2 (443.3 m at the stairs), and 442.4 on Stationsstrasse.
        #   -1  -4.8  the underpass (way 86039471, tunnel=yes, layer=-1, no level). Its stairs and ramps lie under the
        #             platform roofs (ways 1285134218 and 854254305), where terrain cannot see its floor; OSM's step
        #             counts measure it: 27 steps down from platform 1 (way 86039451, top 442.8 m -> 438.21 m) and 30
        #             steps up to platform 2 (ways 86039477 and 934977443, a single flight split 2 m from its top with
        #             step_count=30 copied onto both parts; top 443.3 m -> 438.20 m). Both give 438.2 m (-4.8 m).
        'levels': {
            -1: (-4.8, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the underpass, its south stairs (27 steps) and south switchback ramp (way 86039485, 46 m: 10 %), and
            # its north ramp onto platform 2 (way 86039469, 47 m: 10 %)
            ['tags', 'way', 86039471, {'level': '-1'}],
            ['tags', 'way', 86039451, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 86039485, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 86039469, {'level': '-1;0', 'incline': 'up'}],
            # the north stairs up to platform 2 are split 2 m from the top (ways 86039477, 15.8 m, and 934977443,
            # 2.0 m), both carrying step_count=30; merge them into one 30-step flight
            ['drop', 86039477],
            ['drop', 934977443],
            ['way', [998439007, 8664354223, 998438947],
             {'highway': 'steps', 'level': '-1;0', 'incline': 'up', 'step_count': '30',
              'handrail': 'yes', 'ramp': 'no', 'surface': 'asphalt'}],
            # on the south side, the entrance path from Stationsstrasse and the underpass (way 86039455, node
            # 998438884) passes 1.75 m south of platform 1's outline without joining it, leaving no path onto platform
            # 1 in the middle (only 130 m away at its west end); link it past the station building's east corner onto
            # platform 1's outline (node 11921915699, 3.7 m)
            ['way', [998438884, 11921915699], {'highway': 'footway', 'surface': 'asphalt'}],
            # east end of platform 2: way 86039470 (1.9 m long, tagged step_count=12) links platform 2 (442.6 m) to
            # the north path (441.7 m, 0.9 m lower, which joins platform 2's east tip at grade 40 m further east);
            # both sit on level 0 in the model (platform 2 falls ~1 m eastward and is drawn flat)
            ['tags', 'way', 86039470, {'level': '0', 'incline': None, 'step_count': None}],
            # Schürrainweg (way 25905811, 84 steps down north into Schlieren) and the tunnel far west beyond the
            # level crossing (way 86039484, x=-209) leave the station
            ['drop', 25905811],
            ['drop', 86039484],
        ],
        'entrances': [
            ['Stationsstrasse (station building)', -20.8, -32.1, 0],
            ['Bahnhofstrasse (west crossing)', -137.3, -91.8, 0],
            ['East path (platform 2)', 170.9, 41.7, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'illnau': {
        'name': 'Illnau',
        'origin': (8.72260, 47.40882),
        'bbox': (47.4053, 8.7174, 47.4123, 8.7278),
        'extent': (-75, -168, 72, 200),
        # The steep hillside rising west of platform 2 (Hagenstrasse, 524-533 m, reached by 62 steps and hillside
        # stairs 744994216) and the village valley falling east of Stationsstrasse (Schmitteweg / Gupfenstrasse,
        # 505-511 m): not part of the station.
        'extent_cut': [(-75, -168, -10, -25), (-75, -25, -35, 110), (-75, 105, -55, 130),
                       (45, 5, 72, 200), (50, -55, 72, 5)],
        # The station on the line from Effretikon to Hinwil: two side platforms 1 and 2 (ways 108728025 and 323016015,
        # about 320 m long, north-north-west to south-south-east), platform 1 on the east side along the station
        # building, the bus stop (Illnau, Bahnhof) and Stationsstrasse, platform 2 on the west side at the foot of the
        # hillside. One underpass in the middle (way 348034531), with stairs and long ramps up to both platforms, plus
        # the Effretikerstrasse level crossing at the north end and 38 steps down to Stationsstrasse at the south end
        # of platform 1 (where the railway crosses the street on a bridge). OSM maps no lift.
        'uics': ['8503303', '8575927'],
        # Level 0 is the surface of the platforms, about 517.6 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads 517.5-517.7 along both platforms and 516.7-517.3 at
        # the station building and bus stop.
        #   -1  -4.6  the underpass (way 348034531, tunnel=yes, layer=-1, no level). Open at both mouths: terrain
        #             reads 513.0 m at the west mouth (9.0, -60.5 and 10.5, -60.0) and 513.0-513.2 m at the east
        #             cutting mouth (25.2, -55.7 and 27.3, -62.3, outside roof 108728027). OSM's step counts agree to
        #             0.1-0.2 m: 28 steps from platform 2 (way 348034536, top 517.6 m -> 512.84 m) and 22 steps from
        #             platform 1's side (way 348034520, top 516.8 m -> 513.06 m). Floor taken at 513.0 m (-4.6 m).
        'levels': {
            -1: (-4.6, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the underpass and its east cutting passage (513.0 m, level -1), and the two flights of stairs (22 and 28
            # steps, tagged level=-1 in OSM)
            ['tags', 'way', 348034531, {'level': '-1'}],
            ['tags', 'way', 348034543, {'level': '-1'}],
            ['tags', 'way', 348034520, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 348034536, {'level': '-1;0', 'incline': 'down'}],
            # west ramp from platform 2's path down to the west mouth (way 348034547, 42 m: terrain falls evenly from
            # 515.2 m at (20.7, -99.0) = level -0.52 to 513.0 m at the mouth = -1, 5.3 %); way 893899712 rises north
            # from there to 517.6 m beside platform 2 (level 0)
            ['tags', 'way', 348034547, {'level': '-1;-0.52', 'incline': 'down'}],
            # east ramp from the east cutting mouth (513.2 m = -1) up through the cutting (way 744314223, 18 m to
            # 514.6 m = -0.65, 7.7 %), short turn (way 348034550, -0.65), and up to platform 1's side (way 893899717,
            # 35 m to 516.8 m = 0, 6.4 %)
            ['tags', 'way', 744314223, {'level': '-1;-0.65', 'incline': 'up'}],
            ['tags', 'way', 348034550, {'level': '-0.65'}],
            ['tags', 'way', 893899717, {'level': '-0.65;0', 'incline': 'up'}],
            # south end of platform 1: 38 steps (way 323016013) from Stationsstrasse (511.2 m, -6.4 m = -1.39) up to
            # platform 1 (517.8 m, level 0): 38 steps make 6.46 m, matching terrain within 0.14 m
            ['tags', 'way', 323016013, {'level': '-1.39;0', 'incline': 'up'}],
            # steep hillside stairs west of platform 2 (way 744314220, 62 steps up to 529 m) and east stairs down to
            # Schmitteweg (way 119925692, 27 steps to 508.8 m): leave the station
            ['drop', 744314220],
            ['drop', 119925692],
            # bus turnaround / forecourt east of platform 1: OSM maps the bus platform (way 710507838) without a
            # footway to platform 1 or across the open asphalt forecourt (way 120104292, service=driveway) to
            # Stationsstrasse (node 1347451515, 5 m from the north-west bus stop), and way 642568758 from the 5 steps
            # stops on Stationsstrasse (sidewalk=separate) 5.9 m short of the east sidewalk (node 13595395238)
            ['way', [3542619295, 6680149243], {'highway': 'footway', 'surface': 'asphalt'}],
            ['way', [6680149242, 6680149244, 1347451451, 6970423742, 1347451666, 6970423741,
                     1347451524, 1347451485, 1347451333, 1347451515], {'highway': 'footway', 'surface': 'asphalt'}],
            ['way', [6048888582, 13595395238], {'highway': 'footway', 'surface': 'asphalt'}],
        ],
        # swisstopo terrain (as above), relative to 517.6 m: Stationsstrasse along the station building and bus stop
        # (516.4-516.9 m), descending south to the underpass ramp and south stairs (511.2-515.9 m), path south of the
        # west ramp (513.4-515.2 m), and the Schmitteweg / Effretikonerstrasse valley east of the station (511.0-513.9 m)
        'spots': [[-16.9, 104.8, -0.7, 'ground'], [7.9, 45.3, -1.0, 'ground'], [15.9, 29.4, -1.0, 'ground'],
                  [22.5, 6.3, -0.8, 'ground'], [27.1, -5.4, -0.8, 'ground'], [30.8, -2.2, -0.9, 'ground'],
                  [31.5, -32.3, -1.2, 'ground'], [34.8, -45.7, -1.7, 'ground'], [39.8, -48.7, -2.0, 'ground'],
                  [35.4, -79.0, -3.0, 'ground'], [43.8, -76.5, -3.2, 'ground'], [56.8, -100.3, -4.3, 'ground'],
                  [60.2, -111.7, -4.8, 'ground'], [55.3, -153.1, -6.4, 'ground'], [60.3, -162.9, -6.4, 'ground'],
                  [20.7, -99.0, -2.4, 'ground'], [31.3, -135.8, -4.2, 'ground'],
                  [8.7, 89.4, -5.7, 'ground'], [-14.6, 133.2, -3.7, 'ground'], [27.1, 52.6, -6.6, 'ground']],
        'entrances': [
            ['Bus stop (Illnau, Bahnhof)', 24.9, -44.8, 0],
            ['Stationsstrasse (south, underpass ramp)', 35.4, -79.0, -0.65],
            ['Effretikerstrasse (north crossing)', -36.3, 149.6, 0],
            ['Stationsstrasse (south stairs)', 55.3, -153.1, -1.39],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'opfikon': {
        'name': 'Opfikon',
        'origin': (8.56160, 47.42980),
        'bbox': (47.4265, 8.5566, 47.4333, 8.5668),
        'extent': (-85, -150, 80, 195),
        # The cut-and-cover underground S-Bahn station on the Zürich Oerlikon–Kloten line, just east of Glattbrugg
        # (excluded west of x = -85): one island platform 1/2 below ground (relation 5763755 in the tunnel, extending
        # south into the open cutting as way 108032638; about 320 m long, south-south-west to north-north-east),
        # reached from street level by two pairs of stairs and lifts: south entrance on Giebeleichstrasse with the
        # bus stops (Opfikon, Bahnhof) and north entrance on Schaffhauserstrasse. No ramps.
        'uics': ['8503340', '8590742'],
        # Level 0 is the street cover above the station, falling northwards from 434.7-435.1 m at Giebeleichstrasse
        # and the south stairs/lift to 432.4-432.8 m at Schaffhauserstrasse and the north stairs/lift: swisstopo
        # terrain (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026).
        #   -1  -6.7  the island platform 1/2: measured from swisstopo terrain at both open ends of the tunnel, which
        #             falls northwards parallel to the street (about 1.1 % grade). In the open south cutting
        #             (way 108032638, covered=no), terrain reads the platform at 429.8 m (south tip), 429.4 m (middle)
        #             and 428.9 m at the south portal (y = -80); at the open north portal (y = +182..185), terrain
        #             reads the tracks at 425.6-425.8 m (+0.55 m P55 platform = 426.2 m). That puts the platform
        #             6.4-6.8 m below the street along the station (mean 6.7 m; OSM tags 47 steps on the south stairs,
        #             way 387321786, which would make 8.0 m at 17 cm/step or 7.0 m at 15 cm/step).
        'levels': {
            -1: (-6.7, 'Platform'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the uncovered south extension of the island platform carries ref=1/2 (while the main relation 5763755
            # carries ref=1;2); normalise so both parts belong to tracks 1 and 2
            ['tags', 'way', 108032638, {'ref': '1;2'}],
        ],
        # ATLAS lists four unnumbered edges for Opfikon, Bahnhof (two on Giebeleichstrasse near the south lift and two
        # on Schaffhauserstrasse near the north lift, the north pair both carrying bearing 0); name each by its street
        'stop_names': [
            [17.8, -43.4, 'Opfikon, Bahnhof (Giebeleichstrasse, towards south-east)', 'bus'],
            [-17.7, -17.4, 'Opfikon, Bahnhof (Giebeleichstrasse, towards north-west)', 'bus'],
            [39.9, 156.4, 'Opfikon, Bahnhof (Schaffhauserstrasse, north-west side)', 'bus'],
            [50.2, 149.8, 'Opfikon, Bahnhof (Schaffhauserstrasse, south-east side)', 'bus'],
        ],
        'entrances': [
            ['Giebeleichstrasse (south lift, bus stops)', -1.6, -40.6, 0],
            ['Giebeleichstrasse (south stairs)', 7.7, -11.6, 0],
            ['Schaffhauserstrasse (north stairs)', 36.7, 130.2, 0],
            ['Schaffhauserstrasse (north lift)', 42.1, 170.0, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'eglisau': {
        'name': 'Eglisau',
        'origin': (8.51500, 47.57264),
        'bbox': (47.5692, 8.5098, 47.5756, 8.5202),
        'extent': (-170, -75, 180, 80),
        # The junction station south-west of Eglisau (lines from Bülach, Winterthur and Schaffhausen): side platform 1
        # (way 120840190) on the north side with the station building and Bahnhofstrasse (and the bus stop Eglisau,
        # Bahnhof 55 m north of the station building), and island platform 2/3 (relation 13386784) south of track 1.
        # One underpass at the east end of the station (ways 175935760, 175935757, 997665365), with stairs and a
        # switchback ramp on the north side and stairs and a ramp up through the well in island platform 2/3. OSM maps
        # no lift.
        'uics': ['8503402', '8510939'],
        # Level 0 is the surface of the platforms around the underpass, about 390.8 m above sea level: swisstopo
        # terrain (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 390.7-390.8 m on platforms 1
        # and 2/3 near the underpass (falling slightly to 390.0 m at their west ends, drawn flat), 390.1-390.2 m at
        # the station building and top of the north stairs, and 388.1 m north on Bahnhofstrasse at the bus stop.
        #   -1  -4.4  the underpass (386.4 m): measured by both OSM step counts and the open switchback ramp on the
        #             north side. On the open switchback ramp (way 175935763, uncovered), terrain reads 390.5 m at the
        #             top on platform 1, 388.9 m at the mid-ramp turn (74.2, -14.0), and descends evenly at ~10 % to
        #             387.3 m at the portal (90.0, -22.7; -3.5 m = -0.80). Continuing that slope through the 7.6 m
        #             tunnel mouth (way 175935757) to the main underpass junction (97.1, -25.3) reaches 386.4 m
        #             (-4.4 m, 11.8 %), matching OSM's 22 steps on the north stairs (way 175935759, top 390.2 m ->
        #             386.46 m) to 0.06 m and 28 steps on the island stairs (way 175935758, top 390.8 m -> 386.04 m)
        #             within 0.4 m. Island ramp (way 175935756, 34.7 m) climbs 4.4 m at 12.7 %.
        'levels': {
            -1: (-4.4, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # split the open switchback ramp (way 175935763) at its measured mid-ramp turn (388.9 m, level -0.43),
            # where the side path from Bahnhofstrasse (way 639068687) joins it, descending to the portal at 387.3 m
            # (-0.80) and continuing down way 175935757 (7.6 m, 11.8 %) to the underpass junction (-1, 386.4 m)
            ['drop', 175935763],
            ['way', [1864969614, 1864969616, 1864969617],
             {'highway': 'footway', 'level': '-0.43;0', 'incline': 'down', 'surface': 'asphalt'}],
            ['way', [1864969617, 1864969615],
             {'highway': 'footway', 'level': '-0.43', 'surface': 'asphalt'}],
            ['way', [1864969615, 1864969612],
             {'highway': 'footway', 'level': '-0.80;-0.43', 'incline': 'down', 'surface': 'asphalt'}],
            ['tags', 'way', 175935757, {'level': '-1;-0.80', 'incline': 'up'}],
            # side stairs (way 639068685, 2.5 m) and path (way 639068687, 6.7 m) from Bahnhofstrasse's path down to
            # the switchback ramp's turn landing (-0.43)
            ['tags', 'way', 639068685, {'level': '-0.30;-0.07', 'layer': None}],
            ['tags', 'way', 639068687, {'level': '-0.43;-0.30', 'incline': 'down'}],
            # open asphalt station forecourt (ways 97597438 and 97597436, tagged highway=service) linking platform 1's
            # path (175935761) and the station building to Bahnhofstrasse and its footway (11338491) to the bus stop,
            # plus Bahnhofweg (872980240, motor_vehicle=no) and the short forecourt road west (175934503)
            ['tags', 'way', 97597438, {'highway': 'unclassified'}],
            ['tags', 'way', 97597436, {'highway': 'unclassified'}],
            ['tags', 'way', 175934503, {'highway': 'unclassified'}],
            ['tags', 'way', 872980240, {'highway': 'path'}],
        ],
        # swisstopo terrain (as above), relative to 390.8 m: Bahnhofstrasse falling gently north to the bus stop
        # (388.1 m) and Industriestrasse north-west of the station (385.8-386.2 m)
        'spots': [[86.8, 0.0, -1.1, 'ground'], [93.3, -2.3, -1.2, 'ground'], [96.3, 5.8, -1.5, 'ground'],
                  [107.1, 36.1, -2.7, 'ground'], [147.7, -18.4, -1.3, 'ground'],
                  [7.3, 56.6, -5.0, 'ground'], [-64.4, 69.0, -4.6, 'ground']],
        'entrances': [
            ['Bus stop (Eglisau, Bahnhof)', 107.1, 36.1, -0.66],
            ['Station building (forecourt)', 104.2, -6.5, 0],
            ['Bahnhofstrasse (west forecourt)', 86.8, 0.0, -0.14],
            ['Bahnhofweg (east)', 147.7, -18.4, -0.21],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'niederhasli': {
        'name': 'Niederhasli',
        'origin': (8.48951, 47.47811),
        'bbox': (47.4747, 8.4843, 47.4816, 8.4945),
        'extent': (-195, -80, 165, 85),
        # The single-platform station on the Oberglatt–Niederweningen line: side platform 1 (way 117969703, 319 m long,
        # north of the track) with the station building and bus turnaround (Niederhasli, Bahnhof) on Stationsstrasse at
        # grade with it. Two ways under the track: the middle foot and cycle underpass (way 27339253), open at both
        # ends with ramps and stairs on both sides, and at the west end Seestrasse and its foot/cycle path under the
        # railway bridge (ways 833440310, 833440314), with a footbridge from the west tip of platform 1 over Seestrasse
        # (way 671866636) and 30 steps down to its west sidewalk (way 551229905), plus a stepped path from platform 1
        # down to Stationsstrasse. OSM maps no lift.
        'uics': ['8503314', '8590723'],
        # Level 0 is the surface of platform 1, about 424.0 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 423.5 m at its west tip, 423.8 m at the station building,
        # 424.3-424.4 m at the middle underpass (425.0 m at its far east end, drawn flat), and 423.3-423.8 m at the
        # bus turnaround.
        #   -1  -4.2  the middle underpass (way 27339253, tunnel=yes, layer=-1, highway=cycleway, foot=yes): open at
        #             both mouths, where terrain reads 419.8 m south (29.8, -17.1) and 419.8 m north (33.7, -2.0).
        #             Its north ramp climbs 4.2 m in 41 m (10.3 %) up to platform 1; its south ramp climbs 3.0 m in
        #             39 m (7.6 %) to Seebruggstrasse (422.8 m). At the west end, Seestrasse and the path under the
        #             railway bridge lie open at 418.6-418.8 m (-5.2 to -5.4 m); the 30 steps down from the west
        #             footbridge (way 551229905) make 5.1 m (418.7 + 5.1 = 423.8 m, matching platform 1 at 423.6 m).
        'levels': {
            -1: (-4.2, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # platform 1 carries no ref tag in OSM, and railway=halt node 984028481 erroneously carries the bus stop's
            # uic_ref (8590723 instead of 8503314), which otherwise turns the bus stop into a train stop
            ['tags', 'way', 117969703, {'ref': '1'}],
            ['tags', 'node', 984028481, {'uic_ref': '8503314', 'uic_name': 'Niederhasli'}],
            # middle foot & cycle underpass (tagged highway=cycleway, foot=yes): open at 419.8 m (-1) at both mouths;
            # split north ramp (27339255) at node 300118730 (423.8 m, level 0) where way 639324435 branches to platform 1
            ['tags', 'way', 27339253, {'highway': 'path', 'level': '-1'}],
            ['tags', 'way', 27339254, {'highway': 'path', 'level': '-1;-0.29', 'incline': 'down'}],
            ['drop', 27339255],
            ['way', [300118729, 300118730],
             {'highway': 'path', 'foot': 'yes', 'bicycle': 'yes', 'level': '-1;0', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [300118730, 434321722],
             {'highway': 'path', 'foot': 'yes', 'bicycle': 'yes', 'level': '0', 'surface': 'asphalt'}],
            ['tags', 'way', 117969692, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 117969696, {'level': '-1;0', 'incline': 'up'}],
            # station forecourt service road with sidewalk (653526209, 27373266, 1434441268) connecting Stationsstrasse,
            # the bus turnaround (689986875, access=no, bus=yes: linked along its pavement), the station building
            # entrance (639324433), the middle underpass ramp/stairs and Farnweg
            ['tags', 'way', 653526209, {'highway': 'unclassified'}],
            ['tags', 'way', 27373266, {'highway': 'unclassified'}],
            ['tags', 'way', 1434441268, {'highway': 'unclassified'}],
            ['way', [104683718, 6473278520, 6473278519, 104683844], {'highway': 'footway', 'surface': 'asphalt'}],
            # west end: foot/cycle underpass (833440310: 419.9 m north = -0.98 to 418.6 m south = -1.29) and sidewalk
            # under the railway bridge (833440314: 418.6-418.8 m = -1.26), footbridge at platform height (671866636:
            # level 0, 423.6 m) and 30 steps down to Seestrasse's west sidewalk (551229905: 0 to -1.26)
            ['tags', 'way', 833440310, {'level': '-1.29;-0.98', 'incline': 'down'}],
            ['tags', 'way', 833440314, {'level': '-1.26'}],
            ['tags', 'way', 671866636, {'level': '0', 'layer': None}],
            ['tags', 'way', 551229905, {'level': '-1.26;0', 'incline': 'down'}],
            # stepped path from Stationsstrasse (420.5 m) up to the west tip of platform 1 (423.9 m, level 0):
            # 4 + 4 + 8 steps with gently sloping landings in between
            ['tags', 'way', 833440322, {'level': '-0.83;-0.69', 'incline': 'up'}],
            ['tags', 'way', 833440317, {'level': '-0.69;-0.55', 'incline': 'up'}],
            ['tags', 'way', 833440315, {'level': '-0.55;-0.38', 'incline': 'up'}],
            ['tags', 'way', 833440323, {'level': '-0.38;-0.26', 'incline': 'up'}],
            ['tags', 'way', 833440308, {'level': '-0.26;0', 'incline': 'up'}],
        ],
        # swisstopo terrain (as above), relative to 424.0 m: south ramp top & Seebruggstrasse (422.8-423.4 m),
        # bus turnaround & Stationsstrasse falling west toward Seestrasse (423.3 down to 418.7 m)
        'spots': [[68.0, -26.9, -1.2, 'ground'], [13.4, -21.0, -0.6, 'ground'],
                  [-70.0, 40.0, -0.7, 'ground'], [-84.6, 49.1, -0.8, 'ground'],
                  [-126.2, 55.9, -2.0, 'ground'], [-157.3, 63.5, -3.5, 'ground'],
                  [-159.3, 40.0, -4.1, 'ground'], [-156.0, 25.3, -5.4, 'ground'],
                  [-156.0, 15.0, -5.2, 'ground'], [-172.0, 27.5, -5.4, 'ground'],
                  [-175.3, 43.2, -5.3, 'ground'], [-175.9, 46.4, -5.1, 'ground'],
                  [-179.1, 61.6, -4.5, 'ground']],
        'entrances': [
            ['Bus stop (Niederhasli, Bahnhof)', -72.5, 39.5, 0],
            ['Seebruggstrasse (south underpass)', 68.0, -26.9, -0.06],
            ['Farnweg (east)', 33.3, 12.8, 0],
            ['Seestrasse (west footbridge)', -175.3, 43.2, -1.13],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'uerikon': {
        'name': 'Uerikon',
        'origin': (8.75196, 47.23571),
        'bbox': (47.2320, 8.7465, 47.2395, 8.7575),
        'extent': (-180, -30, 180, 48),
        # Exclude the hillside climbing north-east along Stationsstrasse / Poststrasse (y > 40, 428-436 m) and the
        # steep stairs down towards Seestrasse south of Schoorensteig.
        'extent_cut': [(105, 30, 180, 48)],
        # The lake-shore station between Stäfa and Feldbach on the Rechtsufrige Zürichseebahn: one island platform 2/3
        # (way 120183207, 340 m long, west to east), reached by one underpass (way 639052837) beneath both tracks from
        # Stationsstrasse and the bus stop (Uerikon, Bahnhof, 8576057) on the north side (with Max Vogt's service
        # building and canopy over the north entrance) to Schoorensteig and Rietlirain on the south (lake) side.
        # Stairs and ramps on both the north side (35.5 m switchback) and inside the island (38.3 m). OSM maps no lift.
        'uics': ['8503108', '8576057'],
        # Level 0 is the surface of island platform 2/3, 426.5 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 426.5-426.6 m uniformly along the whole 340 m island, and
        # 425.8-426.0 m along Stationsstrasse and at both bus stops north of the station.
        #   -1  -4.1  the underpass (422.4 m): OSM counts no steps and gives no level here, and the north stairs,
        #             north switchback ramp and island ramp all lie under canopies (ways 1279751668, 1279751670,
        #             761911953) where terrain cannot see them. Its south mouth (node 281076269 at (64.6, -4.8)) opens
        #             clear of roof 1279751668 onto Schoorensteig, where swisstopo terrain reads a flat 422.4 m across
        #             the open landing (y = -4.5 to -7.0), putting the underpass floor 4.1 m below the island (matching
        #             the 38.3 m island ramp at 10.7 % and the 35.5 m north switchback ramp at 11.5 %).
        'levels': {
            -1: (-4.1, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # the underpass tunnel (way 639052837), island stairs (639052841, 11.5 m) and island ramp (639052842,
            # 38.3 m: 10.7 %), and north stairs (25771034, 8.6 m)
            ['tags', 'way', 639052837, {'level': '-1'}],
            ['tags', 'way', 639052841, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 639052842, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 25771034, {'level': '-1;0', 'incline': 'down'}],
            # split the north switchback ramp (way 639052839, 35.5 m) at node 6022122197 (14.8 m from the top, where
            # the covered east steps way 639052840, 3.6 m, meet it): linear slope along the 35.5 m ramp puts that
            # landing at -0.42 (-1.7 m, ~424.8 m), giving 11.5-11.6 % on both ramp legs and 47 % on the 3.6 m steps
            ['drop', 639052839],
            ['way', [11879791580, 6022122195, 11879791585, 6022122197],
             {'highway': 'footway', 'level': '-0.42;0', 'incline': 'down', 'surface': 'asphalt'}],
            ['way', [6022122197, 6022122196, 6022122194],
             {'highway': 'footway', 'level': '-1;-0.42', 'incline': 'down', 'surface': 'asphalt'}],
            ['tags', 'way', 639052840, {'level': '-0.42;0', 'incline': 'up'}],
            # split Schoorensteig (way 25771033) at the edge of the open south mouth landing (node 7118678797,
            # 422.4 m = -1), then rising smoothly 2.3 m in 24.4 m (9.4 %) to Rietlirain (node 281076268, 424.7 m = -0.44);
            # Rietlirain (way 25771031, 57.5 m) falls gently from (-7.6, -12.7) at 427.1 m (0) down to 424.7 m (-0.44)
            ['drop', 25771033],
            ['way', [281076269, 7118678798, 7118678797],
             {'highway': 'footway', 'name': 'Schoorensteig', 'level': '-1', 'surface': 'asphalt'}],
            ['way', [7118678797, 2622427285, 281076268],
             {'highway': 'footway', 'name': 'Schoorensteig', 'level': '-1;-0.44', 'incline': 'up', 'surface': 'asphalt'}],
            ['tags', 'way', 25771031, {'level': '-0.44;0', 'incline': 'down'}],
            # bus loop / station forecourt (way 397468564, tagged highway=service): carries bus stop Uerikon, Bahnhof
            # (node 4002629919) and is the only link between the station entrance path (way 25771030) and Stationsstrasse
            ['tags', 'way', 397468564, {'highway': 'unclassified'}],
            # hillside stairs leaving the station to Poststrasse north (1034229093) and down to Seestrasse south (25771032)
            ['drop', 1034229093],
            ['drop', 25771032],
        ],
        # swisstopo terrain (as above), relative to 426.5 m: Rietlirain west (-50, -17: 427.5 m) and Stationsstrasse /
        # Untere Stationsstrasse (425.8-427.4 m)
        'spots': [[-50.0, -17.0, 1.0, 'ground'], [65.8, 36.0, -0.6, 'ground'], [72.7, 37.5, -0.5, 'ground'],
                  [98.7, 23.4, -0.7, 'ground'], [-50.0, 36.0, 0.9, 'ground']],
        'entrances': [
            ['Stationsstrasse (bus stop, station building)', 63.5, 31.6, 0],
            ['Untere Stationsstrasse (east)', 98.7, 23.4, 0],
            ['Schoorensteig (south underpass)', 62.7, -7.2, -1],
            ['Rietlirain (south-west)', 45.6, -18.5, -0.44],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'urdorf-weihermatt': {
        'name': 'Urdorf Weihermatt',
        'origin': (8.43029, 47.38093),
        'bbox': (47.3772, 8.4248, 47.3847, 8.4358),
        'extent': (-80, -180, 95, 165),
        # Exclude the residential paths of In der Fadmatt west of the platforms (falling away from the embankment) and
        # the hillside east of Uetlibergweg.
        'extent_cut': [(-80, -35, -35, 145), (-80, -180, -50, -110)],
        # The halt south of Urdorf on the Knonaueramt line (Zürich–Affoltern–Zug): two side platforms 1 (east) and 2
        # (west), about 320 m long, north-north-west to south-south-east on a gentle embankment climbing ~3.5 m
        # southwards. A middle pedestrian underpass (way 38771088, open at both mouths) links In der Breiti and the
        # bus stop Urdorf Weihermatt, Bahnhof (8590834, on Uitikonerstrasse 7-8 m below the platforms) to Uetlibergweg
        # and platform 1 via a 46 m open east ramp (way 38771086) and three short flights of stairs (8 + 8 + 7 = 23
        # steps). Platform 2 is reached from In der Breiti by 38 steps (way 83019634) in the middle, and step-free at
        # its south end via Uitikonerstrasse (way 38914004) and the south ramp (way 83019624). OSM maps no lift.
        'uics': ['8502229', '8590834'],
        # Level 0 is the surface of the platforms around the middle underpass and stairs, 457.7 m above sea level:
        # swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 457.2-457.8 m on
        # platform 1 and 457.7 m on platform 2 there (the platforms climb ~3.5 m from 454.8 m at their north tips to
        # 458.3 m at their south tips, drawn flat as at Wipkingen and Saalsporthalle).
        #   -1  -4.3  the middle underpass (way 38771088, 453.4 m mean): completely open at both mouths (tracks cross
        #             on a bridge, no roofs near y = -80). Terrain reads 453.7 m at the east mouth (44.6, -78.0),
        #             453.6 m midway, and 453.1 m at the west mouth (31.7, -84.7). Confirmed by the east ramp
        #             (way 38771086: terrain falls evenly from 457.8 to 453.7 m over 46 m, 8.9 %) and the east stairs
        #             (ways 1186854693/1186854694/1186854692: 8 + 8 + 7 = 23 steps = 3.91 m at 17 cm/step vs 3.7 m
        #             terrain, 454.1 to 457.8 m).
        #   West of the underpass, In der Breiti (way 38771087) falls smoothly from 453.1 m to 451.8 m at the foot of
        #   the 38 steps to platform 2 (way 83019634; terrain delta 5.9 m vs 6.46 m at 17 cm/step, 0.56 m disagreement)
        #   and down to 450.5 m at the Uitikonerstrasse bus turnaround and 449.7 m (-8.0 m) at bus stop Weihermatt
        #   Bahnhof.
        'levels': {
            -2: (-8.0, 'Uitikonerstrasse'),
            -1: (-4.3, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.3,
        'osm_edits': [
            # the middle underpass (way 38771088, 14.5 m, 453.7 m east to 453.1 m west = level -1)
            ['tags', 'way', 38771088, {'level': '-1'}],
            # split the open east ramp (way 38771086, 46 m) at node 11022666896 (east stairs branch, 2 m from mouth,
            # terrain 453.7 m = -0.93) and node 459794953 (platform 1 link way 45020876, 457.6 m = level 0): 37.1 m
            # ramp climbing 4.0 m (10.8 %)
            ['drop', 38771086],
            ['way', [459794950, 459794953], {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            ['way', [459794953, 462271802, 1318982295, 1318982292, 11022666896],
             {'highway': 'footway', 'level': '-0.93;0', 'incline': 'down', 'surface': 'asphalt'}],
            ['way', [11022666896, 459794956], {'highway': 'footway', 'level': '-1;-0.93', 'incline': 'down', 'surface': 'asphalt'}],
            # east stairs from the east mouth up to Uetlibergweg and platform 1 (8 + 8 + 7 = 23 steps, matching terrain
            # 453.7 -> 454.1 -> 455.4 -> 456.6 -> 457.8 m to 0.2 m)
            ['tags', 'way', 45020874, {'level': '-0.93;-0.84', 'incline': 'up'}],
            ['tags', 'way', 1186854693, {'level': '-0.84;-0.53', 'incline': 'up'}],
            ['tags', 'way', 1186854695, {'level': '-0.53'}],
            ['tags', 'way', 1186854694, {'level': '-0.53;-0.26', 'incline': 'up'}],
            ['tags', 'way', 1186854691, {'level': '-0.26'}],
            ['tags', 'way', 45020875, {'level': '-0.26'}],
            ['tags', 'way', 1186854692, {'level': '-0.26;0', 'incline': 'up'}],
            ['tags', 'way', 1186854690, {'level': '0'}],
            # split Uetlibergweg east of platform 1 (way 37888326) at its measured terrain heights: 457.8 m (0) at
            # node 459794950, falling gently to 456.6 m (-0.26) at node 283220432 (east stairs) and rising to 457.0 m
            # (-0.16) at node 570802487 (south 10 steps)
            ['drop', 37888326],
            ['way', [283220435, 283220429, 570818144, 459794950],
             {'highway': 'track', 'name': 'Uetlibergweg', 'level': '0', 'surface': 'asphalt'}],
            ['way', [459794950, 1318982297, 283220432],
             {'highway': 'track', 'name': 'Uetlibergweg', 'level': '-0.26;0', 'incline': 'down', 'surface': 'asphalt'}],
            ['way', [283220432, 1318982284, 283220431, 570802487],
             {'highway': 'track', 'name': 'Uetlibergweg', 'level': '-0.26;-0.16', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [570802487, 569036400, 569036401, 569036402, 569036398, 286406657],
             {'highway': 'track', 'name': 'Uetlibergweg', 'level': '-0.16', 'surface': 'asphalt'}],
            # split In der Breiti (way 38771087, 32.9 m) at the foot of the 38 steps (node 965933118, 451.8 m = -1.43)
            # down to the Uitikonerstrasse crossing (node 1318982286, 450.5 m = -1.78): 7.9 % overall
            ['drop', 38771087],
            ['way', [459794958, 10175221298, 965933118],
             {'highway': 'footway', 'name': 'In der Breiti', 'level': '-1.43;-1', 'incline': 'down', 'surface': 'asphalt'}],
            ['way', [965933118, 1318982286],
             {'highway': 'footway', 'name': 'In der Breiti', 'level': '-1.78;-1.43', 'incline': 'down', 'surface': 'asphalt'}],
            # 38 steps (way 83019634) up from In der Breiti (451.8 m = -1.43) to platform 2 (457.7 m = 0); OSM tags
            # incline=down against the node order (965933118 -> 951385949)
            ['tags', 'way', 83019634, {'level': '-1.43;0', 'incline': 'up'}],
            # Uitikonerstrasse bus turnaround (way 38914003, 450.5-451.0 m = -1.78), crossing (1382823635), street to
            # bus stop Weihermatt Bahnhof (way 85985730: 449.7 m = -2 to 450.5 m = -1.78), bus platform (way 85985744,
            # level -2, linked 7.5 m across the pavement to bus stop node 283803393)
            ['tags', 'way', 1382823635, {'level': '-1.78'}],
            ['tags', 'way', 1382823634, {'level': '-1.78'}],
            ['tags', 'way', 1382823633, {'level': '-1.78'}],
            ['tags', 'way', 38914003, {'level': '-1.78'}],
            ['tags', 'way', 85985730, {'level': '-2;-1.78', 'incline': 'up'}],
            ['tags', 'way', 85985744, {'level': '-2'}],
            ['way', [283803393, 998029473], {'highway': 'footway', 'level': '-2', 'surface': 'asphalt'}],
            # south access to platform 2: Uitikonerstrasse (way 38914004, tagged highway=service) split at node
            # 965933093 (455.8 m = -0.44), climbing smoothly from the bus turnaround (-1.78, 89 m at 6.0 %) to the
            # 30 m south ramp (way 83019624, 6.4 % in the flat-platform model, 9.1 % in terrain) up to platform 2
            ['drop', 38914004],
            ['way', [462271097, 12802766819, 283803405, 1318982273, 283803406, 965933093],
             {'highway': 'unclassified', 'name': 'Uitikonerstrasse', 'level': '-1.78;-0.44', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [965933093, 11022666891, 283803410, 1318982267, 3865294232, 11022666887, 1318982260, 569036399, 283803413, 286406657],
             {'highway': 'unclassified', 'name': 'Uitikonerstrasse', 'level': '-0.44;0', 'incline': 'up', 'surface': 'asphalt'}],
            ['tags', 'way', 83019624, {'level': '-0.44;0', 'incline': 'up'}],
            # south steps on platform 1 (way 45020877, 10 steps, 5.1 m): terrain falls from 458.1 m on platform 1 to
            # 457.0 m on Uetlibergweg (OSM tags incline=up backwards); drop 0.7 m below level 0 (-0.16) onto Uetlibergweg
            ['tags', 'way', 45020877, {'level': '-0.16;0', 'incline': 'down'}],
        ],
        # swisstopo terrain (as above), relative to 457.7 m: Uitikonerstrasse west of bus stop, Sportweg, In der Breiti
        # south, and In der Fadmatt west of platform 2
        'spots': [[-70.0, -65.0, -9.3, 'ground'], [-10.7, -118.9, -7.2, 'ground'], [42.7, -161.2, -4.9, 'ground'],
                  [-20.1, -41.9, -4.6, 'ground']],
        'entrances': [
            ['Bus stop (Urdorf Weihermatt, Bahnhof)', -32.5, -91.9, -2],
            ['In der Breiti (west underpass)', 16.6, -92.4, -1.43],
            ['Uetlibergweg (east ramp)', 38.6, -42.0, 0],
            ['Uitikon / south access (platform 2)', 70.8, -170.6, -0.44],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'elgg': {
        'name': 'Elgg',
        'origin': (8.86391, 47.49858),
        'bbox': (47.4948, 8.8584, 47.5023, 8.8694),
        'extent': (-145, -45, 98, 48),
        # Exclude the eastern Bergstrasse road bridge / stairs (x > 85, south of platform 2/3; road bridge height not
        # measured by terrain and serves no platform) and the hillside paths climbing north of Stutzstrasse.
        'extent_cut': [(80, -45, 98, -14), (25, 16, 98, 48)],
        # The station north of Elgg on the Winterthur–St. Gallen line: island platform 2/3 (relation 8419372, 231 m
        # long, west-north-west to east-south-east) and side platform 1 (way 1279867112, 91 m line along siding track
        # 199510554 beside the Max Vogt station building; SBB BehiG lists kerbs on tracks 2 and 3 only), with bus stop
        # Elgg, Bahnhof (8581613) on Bahnhofstrasse immediately south of the station building. One underpass in the
        # middle (ways 319327933 and 1064571247) with stairs and a ramp up to island 2/3, stairs through the station
        # building and a south-east cutting ramp (way 319327906) to Bahnhofstrasse and platform 1, and an open north
        # mouth onto Äntenschnabel (switchback ramp and stairs up to Stutzstrasse). OSM maps no lift.
        'uics': ['8506014', '8581613'],
        # Level 0 is the surface of island platform 2/3, 507.4 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads a dead-flat 507.4 m along the entire 231 m island, 507.0-507.2
        # along side platform 1, and 506.9-507.4 along Bahnhofstrasse and at bus stop Elgg, Bahnhof.
        #   -1  -3.9  the underpass (503.5 m): OSM counts no steps here, and the island stairs/ramp and south stairs lie
        #             under roofs (ways 1279867117 and 1279867110). Terrain measures it at BOTH open ends: at its open
        #             north mouth clear of roof 1279867117 (node 8418577822 at (-18.3, 18.5)), terrain reads a flat
        #             503.5 m across x = -20..-17, y = 18..19 (-3.9 m below island 2/3), and along the open south-east
        #             cutting ramp (way 319327906, 25.7 m), terrain falls linearly from 507.1 m at (10.7, -14.2) to
        #             504.3 m at its tunnel portal (node 3257412387 at (-14.3, -8.5), 10.9 %), continuing 10.5 m through
        #             way 1064571247 at 7.6 % to 503.5 m. Island ramp (way 603789571, 35.7 m) climbs 3.9 m at 10.9 %.
        #    1  +4.1  Stutzstrasse on the hillside north of the tracks (511.5 m at nodes 3257412418 and 3257412422),
        #             reached from the north mouth by the Äntenschnabel switchback ramp (ways 319327912 + 319327957)
        #             and 22 m stairs (way 1435027742).
        'levels': {
            -1: (-3.9, 'Underpass'),
            0: (0.0, 'Street level'),
            1: (4.1, 'Stutzstrasse'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # main underpass tunnel (way 319327933, 503.5 m = level -1), island stairs (603789569, 10.8 m) and island
            # ramp (603789571, 35.7 m: 10.9 %), both tagged level=-1 in OSM
            ['tags', 'way', 319327933, {'level': '-1'}],
            ['tags', 'way', 603789569, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 603789571, {'level': '-1;0', 'incline': 'down'}],
            # south stairs through the station building (way 637109054, 8.6 m, + covered way 1279867111, 2.8 m = 11.4 m
            # total): share out the drop proportionally at node 11880919537 (-0.75)
            ['tags', 'way', 637109054, {'level': '-0.75;0', 'incline': 'down'}],
            ['tags', 'way', 1279867111, {'level': '-1;-0.75', 'incline': 'down'}],
            # south-east cutting ramp (way 319327906, 25.7 m: terrain 504.3 m = -0.79 at portal node 3257412387 up to
            # 507.1 m = 0 at node 3257412382, 10.9 %) and its 10.5 m tunnel leg (way 1064571247, -0.79 down to -1, 7.6 %)
            ['tags', 'way', 319327906, {'level': '-0.79;0', 'incline': 'up'}],
            ['tags', 'way', 1064571247, {'level': '-1;-0.79', 'incline': 'down'}],
            # platform 1 (way 1279867112) is drawn as a bare line with no footway along or to it; add a level-0 path
            # along it and link it 3.1 m across the open asphalt forecourt from the top of the south-east ramp
            # (node 3257412382 at (10.7, -14.2) to (11.5, -11.2) on platform 1)
            ['node', 'p1_join', 11.5, -11.2],
            ['way', [11880919539, 'p1_join', 11880919540], {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            ['way', [3257412382, 'p1_join'], {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            # north exit onto Äntenschnabel: cutting path (way 319327912, 29.4 m: 503.5 m = -1 up to 506.2 m = -0.31,
            # 9.2 %), upper switchback ramp (way 319327957, split at its level-0 hairpin turn node 13190179712 at
            # 507.1 m, rising 4.4 m in 81 m = 5.4 % to Stutzstrasse at 511.5 m = 1), and north stairs (way 1435027742,
            # 22.2 m, -1 up to 1)
            ['tags', 'way', 319327912, {'level': '-1;-0.31', 'incline': 'up'}],
            ['drop', 319327957],
            ['way', [3257412419, 6199255465, 13190179712],
             {'highway': 'footway', 'name': 'Äntenschnabel', 'level': '-0.31;0', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [13190179712, 13190179621, 3257412423, 3257412418, 3257412422],
             {'highway': 'footway', 'name': 'Äntenschnabel', 'level': '0;1', 'incline': 'up', 'surface': 'asphalt'}],
            ['tags', 'way', 1435027742, {'level': '-1;1', 'incline': 'up'}],
            ['tags', 'way', 1435027743, {'level': '1'}],
            ['tags', 'way', 1478870769, {'level': '1'}],
            ['tags', 'way', 29209560, {'level': '1'}],
            # drop east Bergstrasse bridge stairs (way 319327910, unmeasured road bridge) and far hillside stairs
            ['drop', 319327910],
        ],
        # swisstopo terrain (as above), relative to 507.4 m: Bahnhofstrasse flat along level 0 (506.9-507.6 m)
        'ground': [[-42.3, -27.6, 0], [15.1, -21.9, 0], [-89.4, -16.1, 0]],
        # ATLAS lists two unnumbered west-facing bus edges along the same 15 m covered bay (bearings 285 and 270)
        'stop_names': [
            [-42.1, -24.0, 'Elgg, Bahnhof (west bay)', 'bus'],
            [-32.3, -27.3, 'Elgg, Bahnhof (east bay)', 'bus'],
        ],
        'entrances': [
            ['Bus stop (Elgg, Bahnhof)', -28.8, -25.8, 0],
            ['Bahnhofstrasse (south-east ramp)', 15.1, -21.9, 0],
            ['Äntenschnabel (north underpass)', -18.3, 18.5, -1],
            ['Stutzstrasse (north)', 4.3, 38.4, 1],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'marthalen': {
        'name': 'Marthalen',
        'origin': (8.656125, 47.63092),
        'bbox': (47.6275, 8.6510, 47.6345, 8.6615),
        'extent': (-55, -118, 48, 145),
        # The station south of Marthalen on the Winterthur–Schaffhausen line: two side platforms 1 (east, way
        # 259265900) and 2 (west, way 259265901), ~220 m long, elevated on a 4.6 m embankment above the bus station
        # (Marthalen, Bahnhof, 8506875, bays A–C on the north-east forecourt) and Ruedelfingerstrasse (which passes
        # under the tracks at the north end). One pedestrian underpass (way 313881371, tunnel=yes, layer=-1) crosses
        # under both tracks at grade with the bus station and forecourt, with 27 steps (ways 313881365 and 313881374)
        # and a long open ramp (ways 313881367, 56 m, and 313881369, 60 m) climbing up to each platform. OSM maps no
        # lift.
        'uics': ['8506048', '8506875'],
        # Level 0 is the surface of platforms 1 and 2, 414.6 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 414.4–414.8 m along both platforms (tracks at 413.8–414.0 m).
        #   -1  -4.6  the underpass and bus station forecourt (410.0 m): measured independently by swisstopo terrain at
        #             BOTH open mouths (east mouth 410.1 m at (3.5, 51.5) and (5.1, 51.8); west mouth 409.8 m at
        #             (-16.0, 48.8) and (-17.5, 48.6)) and by BOTH 27-step staircases (ways 313881365 and 313881374:
        #             27 × 0.17 m = 4.59 m → 410.0 m from platform 414.6 m; all three agree to 0.1–0.2 m). Both ramps
        #             climb linearly from 410.2 / 409.8 m to 414.9 m (east 8.3 %, west 7.7 %). The bus station bays A–C
        #             sit along the north-east forecourt footway at 409.9 m (A), 409.4 m (B) and 409.0 m (C), level
        #             with the underpass, before Ruedelfingerstrasse dips to 406.4–407.8 m under the railway bridge.
        'levels': {
            -1: (-4.6, 'Underpass'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 4.6,
        'osm_edits': [
            # underpass tunnel and open east/west mouths at level -1 (409.8-410.1 m)
            ['tags', 'way', 313881371, {'level': '-1'}],
            ['tags', 'way', 313881364, {'level': '-1'}],
            ['tags', 'way', 398882396, {'level': '-1'}],
            # 27-step staircases up to platform 1 (313881365) and platform 2 (313881374)
            ['tags', 'way', 313881365, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 313881374, {'level': '-1;0', 'incline': 'up'}],
            # east ramp up to platform 1 (way 313881367, 55.1 m from 410.2 m to 414.9 m = 8.3 %, tagged highway=track,
            # vehicle=no): split before the 1.4 m flat top onto platform 1
            ['drop', 313881367],
            ['way', [2646240422, 4016184432], {'highway': 'footway', 'level': '-1;0', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [4016184432, 3199225604], {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            # west ramp up to platform 2 (way 313881369, 59.5 m from west mouth 409.8 m to 414.9 m = 7.7 %): split at
            # west mouth node 3199225619 (-1) and ramp top node 4016184429 (0)
            ['drop', 313881369],
            ['way', [3199225614, 3199225619], {'highway': 'footway', 'level': '-1', 'surface': 'concrete'}],
            ['way', [3199225619, 4016184429], {'highway': 'footway', 'level': '-1;0', 'incline': 'up', 'surface': 'concrete'}],
            ['way', [4016184429, 2646240410, 10776263832], {'highway': 'footway', 'level': '0', 'surface': 'concrete'}],
            # platform footways: ways 313881363 (platform 1) and 313881368 (platform 2) carry access=no + foot=yes in
            # OSM (no vehicles) which the builder would drop; clear access and tag level 0 along the platforms
            ['tags', 'way', 1158781234, {'level': '0'}],
            ['tags', 'way', 313881363, {'access': None, 'level': '0'}],
            ['tags', 'way', 313881368, {'access': None, 'level': '0'}],
            # bus station forecourt footway (48011488: 409.0-410.2 m), bus bay links (692806829-6831) and bus platforms
            # A, B, C (692806832-6834) all sit at the lower underpass level (-1) below the embankment
            ['tags', 'way', 48011488, {'level': '-1'}],
            ['tags', 'way', 692806829, {'level': '-1'}],
            ['tags', 'way', 692806830, {'level': '-1'}],
            ['tags', 'way', 692806831, {'level': '-1'}],
            ['tags', 'way', 692806832, {'level': '-1'}],
            ['tags', 'way', 692806833, {'level': '-1'}],
            ['tags', 'way', 692806834, {'level': '-1'}],
            ['tags', 'way', 1536590242, {'level': '-1'}],
            # east footpath (way 259265902) rises gently from 410.2 m (-1) at the east ramp foot to 411.5 m at the
            # parking edge; keep on level -1 near the station
            ['tags', 'way', 259265902, {'level': '-1'}],
            # north loop under the railway bridge (Ruedelfingerstrasse, 406.4-409.0 m) and west approach track
            # (414226308, 406.4 to 409.6 m): keep at lower level (-1)
            ['tags', 'way', 692806828, {'level': '-1'}],
            ['tags', 'way', 414226308, {'level': '-1'}],
            ['tags', 'way', 314110602, {'level': '-1'}],
            ['tags', 'way', 314110601, {'level': '-1'}],
            # drop agricultural farm tracks west of platform 2 (not part of the station; climb to 416.8 m)
            ['drop', 1536590243],
            ['drop', 398882389],
        ],
        'entrances': [
            ['Bus station (bays A–C)', 4.0, 62.2, -1],
            ['East underpass (P+R / village path)', 5.6, 47.1, -1],
            ['West underpass (Bahnweg)', -24.8, 47.6, -1],
            ['Ruedelfingerstrasse (north underpass)', -14.7, 128.9, -1],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'rafz': {
        'name': 'Rafz',
        'origin': (8.54277, 47.603165),
        'bbox': (47.5998, 8.5375, 47.6068, 8.5485),
        'extent': (-130, -118, 132, 145),
        # The station at Rafz on the Eglisau–Schaffhausen line: one island platform 3/4 (way 120856967, ~320 m long,
        # south-west to north-east), reached by one underpass (ways 639303856 and 120856969) under track 3 from the
        # station building, Bahnhofstrasse and the two covered bus bays (Rafz, Bahnhof, 8573709) on the north-west
        # side. Stairs (way 916940754, 20 steps) and a ramp (way 120856970, 29 m) descend on the north-west side, and
        # a ramp (way 916940755, 31.4 m, plus the 14.3 m covered island leg of way 120856969) climbs onto island 3/4.
        # OSM maps no lift.
        'uics': ['8503404', '8573709'],
        # Level 0 is the surface of island platform 3/4, 424.1 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads a dead-flat 424.1–424.2 m along the island midline
        # (tracks 3 and 4 at 423.3 m), 423.4–423.6 m at the station building forecourt, 423.1–423.4 m at the two bus
        # bays and 422.6–422.9 m along Bahnhofstrasse.
        #   -1  -3.8  the underpass (420.3 m): measured independently by OSM's 20 steps (way 916940754, from the
        #             forecourt at 423.6 m: 20 × 0.17 m = 3.40 m → 420.2 m) and by swisstopo terrain descending dead
        #             linearly along the north ramp (way 120856970 straight leg (88.8, 105.9) → (75.0, 93.6): 422.7 m
        #             down to 420.8 m over 16.2 m = 11.7 %, projecting 2.3 m to portal node 8516370560 at 420.5 m; the
        #             portal itself lies under the wide bus-station canopy way 695994908 where terrain interpolates up
        #             to 421.2–422.2 m). Taking 420.3 m (-3.8 m) matches both within 0.2 m.
        'levels': {
            -1: (-3.8, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 3.8,
        'osm_edits': [
            # underpass tunnel (639303856 and crossing leg of 120856969) at level -1; split 120856969 at turn node
            # 1354086324 (82.6, 74.3) under the island so we can inspect the covered island leg
            ['tags', 'way', 639303856, {'level': '-1'}],
            ['tags', 'way', 120856969, {'level': '-1'}],
            # north stairs (way 916940754, 20 steps) and north ramp (way 120856970, 29.0 m from bus footpath 423.1 m
            # down to portal: split at top bend node 6535542698 where terrain reads 422.7 m = -0.37? Keep as one smooth
            # ramp from level 0 at 6535542697 down to -1 at 8516370560: 29.0 m, 13.1 % in flat-street model, 9.7 % real)
            ['tags', 'way', 916940754, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 120856970, {'level': '-1;0', 'incline': 'down'}],
            # island ramp (way 916940755, 31.4 m from 8516370562 up to 1354086320 on island 3/4: 12.1 %)
            ['tags', 'way', 916940755, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 283274173, {'level': '0'}],
            # station forecourt service roads (443909109, 687379310) connecting Bahnhofstrasse to the station entrance
            # footway (695994913) and bus bays (695994909, 695994911, 695994914), plus a 6.9 m crossing across the bus
            # lane entrance from node 4414271617 (62.7, 101.8) onto the bus walkway (695994909) at (67.5, 96.8)
            ['tags', 'way', 443909109, {'highway': 'unclassified'}],
            ['tags', 'way', 687379310, {'highway': 'unclassified'}],
            ['drop', 695994909],
            ['node', 'bus_cross', 67.5, 96.8],
            ['way', [6535467282, 'bus_cross', 6535467281, 6535542697, 8516369479, 6535542694],
             {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            ['way', [4414271617, 'bus_cross'], {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
        ],
        'ground': [[57.2, 109.8, 0], [94.9, 134.5, 0], [51.7, 91.5, 0]],
        'stop_names': [
            [73.6, 106.7, 'Rafz, Bahnhof (west bay)', 'bus'],
            [94.6, 125.5, 'Rafz, Bahnhof (east bay)', 'bus'],
        ],
        'entrances': [
            ['Bus station / Bahnhofstrasse', 74.0, 103.8, 0],
            ['Station building (forecourt)', 55.9, 86.4, 0],
            ['Bahnhofstrasse (west)', 25.0, 88.0, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'zollikon': {
        'name': 'Zollikon',
        'origin': (8.56952, 47.33732),
        'bbox': (47.3340, 8.5645, 47.3408, 8.5748),
        'extent': (-68, -155, 70, 158),
        # Exclude the steep hillside residential paths east of Bahnhofstrasse (Bahnsteig 60 steps climbing to 424.6 m,
        # Sägegasse and Guggerstrasse) and the far-north uncounted underpass (way 78145134 at y = 183 m).
        'extent_cut': [(38, 40, 70, 158), (55, -155, 70, 40), (-68, 125, -20, 158)],
        # The Goldküste station between Zürich Tiefenbrunnen and Küsnacht on the Rechtsufrige Zürichseebahn: one island
        # platform 2/3 (way 108005065, ~320 m long, north-north-west to south-south-east), with the station building
        # and forecourt (way 946785306, sett-paved service lane) along the east side below Bahnhofstrasse, where bus
        # stop Zollikon, Bahnhof (8576184) has three bays (two at the station, one 65 m north-west). Two underpasses
        # reach island 2/3: the middle underpass (way 803279747, stairs only: two 20-step flights to the island, two
        # 16-step flights to the forecourt), and the south Annastrasse foot underpass (way 803279742, open at both
        # ends), which carries the step-free 33 m ramp (way 1436117813) up onto island 2/3 and links to the station
        # forecourt by the 52 m Annastrasse ramp (way 803279746) and to the lake side (Seestrasse). OSM maps no lift.
        'uics': ['8503100', '8576184'],
        # Level 0 is the surface of island platform 2/3, 415.8 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads a dead-flat 415.8–415.9 m along the island,
        # 415.1–415.3 m along the station forecourt (-0.6 m = level -0.15), and 414.9–416.5 m along Bahnhofstrasse at
        # the three bus bays (climbing southwards to 419.9 m = +4.1 m at the 30-step stair way 136109645).
        #   -1    -4.1  Annastrasse underpass (way 803279742, 411.7 m mean): open at BOTH mouths, where terrain reads
        #               411.9 m east (35.4, -63.9; 412.0 m just east) and 411.5 m west (19.8, -68.6; 411.4 m just west).
        #               Island ramp (way 1436117813, 33.0 m) climbs 4.1 m at 12.4 %; Annastrasse east ramp (way
        #               803279746, 52.0 m) climbs 3.5 m from 411.7 m to forecourt 415.2 m at 6.7 %.
        #  -0.83  -3.4  middle underpass (way 803279747, 412.4 m): measured by all four counted staircases and open
        #               east stairwell terrain — island stairs (ways 70521994 and 70522000, 20 steps each: 415.8 - 3.40
        #               = 412.40 m), east forecourt stairs (ways 70521993 and 70521999, 16 steps each: 415.2 - 2.72 =
        #               412.48 m), and terrain at open stairwell nodes 841530604 / 12255863784 (412.7–412.8 m); all
        #               agree within 0.3–0.4 m.
        #   +1    +4.1  Bahnhofstrasse south (419.9 m at node 1493541660, top of 30-step stairs way 136109645: terrain
        #               4.8 m vs 5.1 m at 17 cm/step, agreeing within 0.3 m).
        'levels': {
            -1: (-4.1, 'Underpass'),
            0: (0.0, 'Street level'),
            1: (4.1, 'Bahnhofstrasse (south)'),
        },
        'level_height': 4.1,
        'osm_edits': [
            # south Annastrasse underpass (way 803279742, open at 411.9 m east / 411.5 m west = -1), its east mouth
            # stub (70521550), the 33 m island ramp (1436117813, 12.4 %), the 52 m Annastrasse east ramp (803279746,
            # 6.7 % up to forecourt -0.15) and the steep 47 m path from upper Bahnhofstrasse (736757662, 17.9 %)
            ['tags', 'way', 803279742, {'level': '-1'}],
            ['tags', 'way', 70521550, {'level': '-1'}],
            ['tags', 'way', 1436117813, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 803279746, {'level': '-1;-0.15', 'incline': 'down'}],
            ['tags', 'way', 736757662, {'level': '-1;1', 'incline': 'down'}],
            ['tags', 'way', 70521549, {'level': '-1'}],
            # middle underpass (way 803279747 + east landing 70521992, level -0.83 = -3.4 m, 412.4 m), two 20-step
            # flights up to island 2/3 (70521994, 70522000), and two 16-step flights up to the forecourt (-0.15); OSM
            # tags way 70521999 incline=up backwards against its node order (1493537315 top -> 841530604 bottom)
            ['tags', 'way', 803279747, {'level': '-0.83'}],
            ['tags', 'way', 70521992, {'level': '-0.83'}],
            ['tags', 'way', 70521994, {'level': '-0.83;0', 'incline': 'up'}],
            ['tags', 'way', 70522000, {'level': '-0.83;0', 'incline': 'up'}],
            ['tags', 'way', 70521993, {'level': '-0.83;-0.15', 'incline': 'up'}],
            ['tags', 'way', 70521999, {'level': '-0.83;-0.15', 'incline': 'down'}],
            # station forecourt service lanes (sett-paved pedestrian plaza along station building, 415.1-415.3 m =
            # level -0.15): make walkable and connect gently (way 803279759, 12.3 m, 5 %) up to Bahnhofstrasse (0)
            ['tags', 'way', 946785306, {'highway': 'unclassified', 'level': '-0.15'}],
            ['tags', 'way', 70659711, {'highway': 'unclassified', 'level': '-0.15'}],
            ['tags', 'way', 803279758, {'highway': 'footway', 'level': '-0.15'}],
            ['tags', 'way', 803279759, {'highway': 'footway', 'level': '-0.15;0', 'incline': 'up'}],
            ['tags', 'way', 803279760, {'level': '-0.15'}],
            ['tags', 'way', 803279762, {'level': '-0.15'}],
            ['tags', 'way', 136109359, {'level': '-0.15'}],
            ['tags', 'way', 803279756, {'level': '-0.15'}],
            ['tags', 'way', 136109646, {'level': '-0.15'}],
            # stairs between Bahnhofstrasse and the forecourt (-0.15): 9 steps at bus stop (803279755, 416.5 -> 415.1),
            # 12 steps south of bus stop (803279749, 417.0 -> 415.3; top at +0.29 on sloping sidewalk 803279761), and
            # 30 steps from upper Bahnhofstrasse south (136109645, 419.9 = level 1 down to forecourt -0.15)
            ['tags', 'way', 803279751, {'level': '0'}],
            ['tags', 'way', 803279755, {'level': '-0.15;0', 'incline': 'down'}],
            ['tags', 'way', 70521997, {'level': '0.29'}],
            ['tags', 'way', 803279749, {'level': '-0.15;0.29', 'incline': 'down'}],
            ['tags', 'way', 1324450122, {'level': '1'}],
            ['tags', 'way', 136109645, {'level': '-0.15;1', 'incline': 'down'}],
            # split Bahnhofstrasse west sidewalk (way 803279761, 54.8 m) climbing smoothly from bus stop (7513993952,
            # level 0) past 12-step top (7513993970, +0.29 = 417.0 m) to upper Bahnhofstrasse (7514008715 / 6897920981,
            # level 1 = 419.9-420.4 m)
            ['drop', 803279761],
            ['way', [6897920981, 7514008715], {'highway': 'footway', 'level': '1', 'surface': 'asphalt'}],
            ['way', [7514008715, 12255863783, 12255863780, 12255863781, 7513993970],
             {'highway': 'footway', 'level': '0.29;1', 'incline': 'down', 'surface': 'asphalt'}],
            ['way', [7513993970, 7513993952],
             {'highway': 'footway', 'level': '0;0.29', 'incline': 'down', 'surface': 'asphalt'}],
            # east bus platform way 1120779650 lacks highway=platform tag; Bahnhofstrasse north (687779786) & west
            # sidewalk (88818214) stay at level 0 through the bus stops, and Bahnhofstrasse south (687779787) rises
            # from 0 at bus stop (615133087) to 1 at south end
            ['tags', 'way', 1120779650, {'highway': 'platform', 'level': '0'}],
            ['tags', 'way', 210551679, {'level': '0'}],
            ['tags', 'way', 687779786, {'level': '0'}],
            ['tags', 'way', 88818214, {'level': '0'}],
            ['tags', 'way', 687779787, {'level': '0;1', 'incline': 'down'}],
            # drop steep 60-step hillside stairs (Bahnsteig way 1324450123 -> 424.6 m), far-north hillside stairs
            # (way 379761059 at y = 156 m) and upper street stubs
            ['drop', 1324450123],
            ['drop', 379761059],
            ['drop', 50801482],
            ['drop', 50801481],
            ['drop', 803279764],
            ['drop', 49509710],
            ['drop', 108005079],
            ['drop', 803279750],
        ],
        'stop_names': [
            [28.7, 39.8, 'Zollikon, Bahnhof (towards north-west)', 'bus'],
            [27.2, 27.6, 'Zollikon, Bahnhof (south bay, towards south-east)', 'bus'],
            [-5.3, 92.9, 'Zollikon, Bahnhof (north bay, towards south-east)', 'bus'],
        ],
        'entrances': [
            ['Bahnhofstrasse (bus stops)', 25.2, 26.7, 0],
            ['Station forecourt (middle underpass)', 16.6, 26.4, -0.15],
            ['Annastrasse (lake side, west underpass)', 19.8, -68.6, -1],
            ['Bahnhofstrasse (south, 30 steps)', 46.1, -15.7, 1],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'huentwangen-wil': {
        'name': 'Hüntwangen-Wil',
        'origin': (8.51411, 47.58261),
        'bbox': (47.5790, 8.5085, 47.5860, 8.5195),
        'extent': (-108, -190, 80, 150),
        # Exclude industrial service roads east of the tracks and the unrelated 80 km/h Eglisauerstrasse road/cycle
        # underpass north of the station (does not serve the platform).
        'extent_cut': [(35, -190, 80, -30), (-108, 35, -15, 150)],
        # The station between Eglisau and Rafz on the Bülach–Schaffhausen line: one island platform 3/4 (way
        # 104373913, ~320 m long, south-south-west to north-north-east), reached by one underpass near its south end
        # (way 300510099, tunnel=yes, layer=-1) linking Signalstrasse and the bus station (Hüntwangen-Wil, Bahnhof,
        # 8576290: bays A–C plus an east edge on Signalstrasse) on the south-east side to Bahnhofstrasse and the
        # station building on the west side. Three ramps (island 45.1 m, east 21.3 m, west 41.8 m) plus west stairs
        # (way 639096884, 17.7 m, no step count). OSM maps no lift.
        'uics': ['8503403', '8576290'],
        # Level 0 is the surface of island platform 3/4 at the ramp top (-31.5, -63.9), 393.8 m above sea level:
        # swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 393.7 m at the south
        # end, 393.8 m at the ramp top, 394.1 m in the middle and 395.0–395.3 m at the north end (~1.5 m slope drawn
        # flat). Signalstrasse and all four bus stop edges on the south-east side sit 1.8 m lower at 391.8–392.2 m
        # (level -0.43); Bahnhofstrasse on the west side lies at 392.8–393.2 m.
        #   -1  -4.2  the underpass (389.6 m): OSM counts no steps here, and the west stairs and lower half of the
        #             west ramp lie under roof way 548105126. Measured independently by THREE open swisstopo terrain
        #             readings agreeing to 0.1–0.2 m: (1) a flat 389.6 m floor at the open east mouth landing
        #             ((-42.0, -109.0), (-43.7, -110.2), (-41.7, -108.2)), reached by the open 21.3 m east ramp
        #             falling linearly from 391.9 m (10.8 %); (2) the open 33.4 m island ramp (way 639096882), falling
        #             dead linearly from 393.8 m to 390.9 m at d = 29.2 m (9.9 %), continuing through its 11.7 m
        #             tunnel leg (way 790982216, 45.1 m total) to 389.5–389.6 m (9.3 % overall); and (3) the open
        #             upper half of the 41.8 m west ramp (way 639096883, clear of roof 548105126), falling linearly
        #             from 393.2 m to 391.9 m over 15.7 m (8.3 %), projecting to 389.7 m (8.6 % overall).
        'levels': {
            -1: (-4.2, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.2,
        'osm_edits': [
            # main underpass tunnel (way 300510099) at level -1 (389.6 m)
            ['tags', 'way', 300510099, {'level': '-1'}],
            # island ramp: open 33.4 m leg (way 639096882: 393.8 m = 0 down to 390.7 m = -0.74 at portal node
            # 7394434930, 9.3 %) and 11.7 m tunnel leg (way 790982216: -0.74 down to -1 = 389.6 m, 9.4 %)
            ['tags', 'way', 639096882, {'level': '-0.74;0', 'incline': 'down'}],
            ['tags', 'way', 790982216, {'level': '-1;-0.74', 'incline': 'down'}],
            ['tags', 'way', 642568747, {'level': '0'}],
            ['tags', 'way', 642568748, {'level': '0'}],
            # east ramp (way 790982217): split at open east mouth landing node 7394434929 (-42.0, -109.0: flat
            # 389.6 m = -1) so the 21.3 m ramp drops from Signalstrasse/bus forecourt (-0.43 = 392.0 m) to -1 (11.2 %,
            # matching real 10.8 %)
            ['drop', 790982217],
            ['way', [3045830497, 7394434929],
             {'highway': 'footway', 'level': '-1;-0.43', 'incline': 'down', 'surface': 'asphalt'}],
            ['way', [7394434929, 3045830498],
             {'highway': 'footway', 'level': '-1', 'surface': 'asphalt'}],
            # west ramp (way 639096883, 41.8 m from Bahnhofstrasse snapped level -0.09 down to -1: 9.1 %, 8.6 % real)
            # and west stairs (way 639096884, 17.7 m from Bahnhofstrasse -0.09 down to -1)
            ['tags', 'way', 639096883, {'level': '-1;-0.09', 'incline': 'down'}],
            ['tags', 'way', 639096884, {'level': '-1;-0.09', 'incline': 'down'}],
            # south-east bus bays A-C and their paved walkway sit flat at 391.9-392.2 m (-1.8 m = level -0.43);
            # Signalstrasse east (ways 1218961488/1218961489, carrying the unnumbered east bus edge at (-15, -126))
            # stays untagged (outdoor) so the unnumbered bus edge ties cleanly 3 m from its ATLAS position via spots
            ['tags', 'way', 790982213, {'level': '-0.43'}],
            ['tags', 'way', 790982214, {'level': '-0.43'}],
            ['tags', 'way', 790982215, {'level': '-0.43'}],
            ['tags', 'way', 1218961492, {'level': '-0.43'}],
            ['tags', 'way', 722282483, {'level': '-0.43'}],
            ['tags', 'way', 722282485, {'level': '-0.43'}],
            ['tags', 'way', 722282486, {'level': '-0.43'}],
            ['tags', 'way', 1021479226, {'level': '-0.43'}],
            # drop unrelated Eglisauerstrasse secondary road and cycleway underpass at the north end
            ['drop', 234105251],
            ['drop', 974236742],
            ['drop', 974236744],
            ['drop', 974236756],
            ['drop', 234105252],
        ],
        # swisstopo terrain (as above), relative to 393.8 m: Signalstrasse east (391.8-392.0 m) and Bahnhofstrasse
        # west (392.8-393.2 m, snapped to -0.09)
        'spots': [[-15.0, -126.0, -2.0, 'ground'], [22.7, -142.5, -1.9, 'ground'], [-56.0, -162.0, -1.6, 'ground'],
                  [-84.8, -88.3, -1.0, 'ground'], [-99.3, -126.7, -0.9, 'ground'], [-87.3, -133.3, -0.6, 'ground']],
        'entrances': [
            ['Bus station (Signalstrasse, bays A–C)', -48.1, -130.0, -0.43],
            ['Bahnhofstrasse (west stairs)', -84.8, -88.3, -0.09],
            ['Bahnhofstrasse (west ramp)', -87.3, -133.3, -0.09],
            ['Signalstrasse (east)', -16.6, -129.1, -0.47],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'kuesnacht-goldbach': {
        'name': 'Küsnacht Goldbach',
        'origin': (8.576210, 47.326445),
        'bbox': (47.3228, 8.5710, 47.3300, 8.5814),
        'extent': (-130, -178, 120, 178),
        # Cut out the steep hillside residential streets east of the station (Rebhaldensteig, Bühlstrasse, upper
        # Zürichstrasse, 422-445 m) and Seestrasse down at the lake shore (408.3 m) to the south-west.
        'extent_cut': [(18, 55, 120, 178), (78, -50, 120, 55), (-130, -178, -42, 30)],
        # The station on the right-bank Lake Zürich line (S6/S16) north-west of Küsnacht: two side platforms 1 (east /
        # hillside, way 108005068) and 2 (west / lakeside, way 108005066), ~320 m long, linked by three crossings:
        # (1) a central pedestrian underpass (way 55489916, tunnel=yes, layer=-1) with stairs up to both platforms
        # (ways 639307502 and 639307504), a 41 m ramp up to Zürichstrasse and platform 1 (way 108005069) and a 38 m
        # path down to Kusenstrasse (way 108005067); (2) Goldbacherstrasse passing under the railway bridges at the
        # north end (ways 15219819 and 108005061) with a 66 m ramp up to platform 1 (way 114223358) and 50 steps plus a
        # narrow 31 m concrete channel up to platform 2 (ways 639307497 and 639307499); (3) Boglerenstrasse passing
        # under the railway bridges at the south end (ways 15219826 and 108005062) with ramps up to platform 2 (way
        # 50656244, 48 m) and platform 1 (way 50656237, 31 m), plus Schiffliweg west ramp up to platform 2 (way
        # 537507741, 39 m) and east access onto platform 1 (way 1075494362). No bus stop within 450 m; no lift.
        'uics': ['8503141'],
        # Level 0 is the surface of platforms 1 and 2 at the middle underpass, 417.5 m above sea level: swisstopo
        # terrain (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 417.3-417.6 m on both platforms
        # at the middle underpass (tracks 416.7-416.9 m); both platforms climb gently ~2 m northwards from 416.4 m
        # south to 418.4-418.9 m north (drawn flat at level 0).
        #   -1  -4.0  the middle pedestrian underpass (413.5 m): OSM counts no steps on its two platform staircases
        #             (ways 639307502 and 639307504), and neither mouth has any canopy overhead. swisstopo terrain
        #             reads BOTH open mouths directly in crisp open troughs: east mouth (8.9, 0.9) at 413.7 m (-3.8 m)
        #             and west mouth (-4.5, -8.6) at 413.4 m (-4.1 m), taking 413.5 m (-4.0 m, matching both to 0.1-0.2 m).
        #             The open 41.2 m east ramp (way 108005069) descends linearly from Zürichstrasse (417.7 m) to the
        #             east mouth (413.7 m: 9.7 %). West of the underpass, way 108005067 (37.9 m) descends gently to
        #             Kusenstrasse (411.9 m = -1.40, 4.0 %).
        #             At the north end, swisstopo terrain strips the railway bridges and reads Goldbacherstrasse
        #             directly at 413.0 m west (way 54375372, -1.12) and 413.7 m east (node 6024310803, -0.95). On the
        #             west side, way 639307497 carries step_count=50 (8.5 m at 17 cm/step) against 5.9 m in terrain
        #             (413.0 -> 418.9 m, 2.6 m disagreement; terrain taken); the parallel concrete strip way 639307499
        #             (31.3 m, 0.36 m wide in AV, 18.8 % real) is a bicycle/stroller channel along the steps and is
        #             dropped so step-free routing does not send wheelchairs up it. At the south end, terrain reads
        #             Boglerenstrasse directly under the railway bridges at 412.6-412.7 m (-1.20).
        'levels': {
            -1: (-4.0, 'Underpass'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # middle underpass tunnel (way 55489916) at level -1 (413.5 m), stairs up to platforms 1 & 2, east ramp
            # down from Zürichstrasse/platform 1 (way 108005069, 41.2 m, 9.7 %) and west path down to Kusenstrasse
            # (way 108005067, 37.9 m down to Kusenstrasse at 412.5 m = level -1.25)
            ['tags', 'way', 55489916, {'level': '-1'}],
            ['tags', 'way', 639307502, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 639307504, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 108005069, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 108005067, {'level': '-1.20;-1', 'incline': 'down'}],
            # north end (Goldbacherstrasse under railway bridge, ways 52880241, 54375592, 8423485 and 54375372 at
            # 412.7-413.7 m = level -1): east ramp to platform 1 (way 114223358, 66.4 m, 6.0 % drawn / 6.9 % real),
            # west 50-step stairs (way 639307497, 30.6 m, terrain 413.0 -> 418.9 m = 5.9 m vs 50 steps = 8.5 m);
            # drop parallel 0.36 m-wide 18.8 % concrete bicycle/stroller channel (way 639307499)
            ['tags', 'way', 52880241, {'level': '-1'}],
            ['tags', 'way', 54375592, {'level': '-1'}],
            ['tags', 'way', 8423485, {'level': '-1'}],
            ['tags', 'way', 54375372, {'level': '-1'}],
            ['tags', 'way', 114223358, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 639307497, {'level': '-1;0', 'incline': 'up'}],
            ['drop', 639307499],
            # south and west streets (Kusenstrasse way 15242513 and Boglerenstrasse under south railway bridge, ways
            # 217651896 and 1430792758, 411.9-412.7 m = level -1.20): south-west ramp to platform 2 (way 50656244,
            # 48.2 m, 9.3 % real / 10.0 % drawn), south-east ramp to platform 1 (way 50656237, 31.1 m, 12.5 % real /
            # 15.4 % drawn), and Schiffliweg west ramp to platform 2 (way 537507741, 38.6 m, 11.9 % real / 12.4 %
            # drawn)
            ['tags', 'way', 15242513, {'level': '-1.20'}],
            ['tags', 'way', 217651896, {'level': '-1.20'}],
            ['tags', 'way', 1430792758, {'level': '-1.20'}],
            ['tags', 'way', 50656244, {'level': '-1.20;0', 'incline': 'up'}],
            ['tags', 'way', 50656237, {'level': '-1.20;0', 'incline': 'up'}],
            ['tags', 'way', 537507741, {'level': '-1.20;0', 'incline': 'up'}],
            # Schiffliweg east service stub (way 50655990) made walkable so Schiffliweg east connects to platform 1
            ['tags', 'way', 50655990, {'highway': 'footway'}],
            # drop dead-end private walkway stub into Goldbach Center (way 1327215785) and unrelated hillside/lakeside ways
            ['drop', 1327215785],
            ['drop', 639307500],
            ['drop', 55423627],
            ['drop', 708451389],
            ['drop', 54375423],
            ['drop', 39215598],
            ['drop', 140644517],
            ['drop', 144489208],
            ['drop', 39215550],
            ['drop', 55423374],
            ['drop', 39215520],
            ['drop', 1350010626],
            ['drop', 217651897],
        ],
        # swisstopo terrain (as above), relative to 417.5 m: Zürichstrasse (+0.2 to +2.1 m) and Schiffliweg east
        # (-0.6 to +1.0 m)
        'spots': [[-15.7, 34.0, 0.2, 'ground'], [24.0, 58.0, 2.1, 'ground'],
                  [58.7, -62.0, -0.6, 'ground'], [76.5, -54.8, 1.0, 'ground']],
        'entrances': [
            ['Zürichstrasse (platform 1)', -15.7, 34.0, 0],
            ['Kusenstrasse (middle underpass)', -34.1, -31.2, -1.20],
            ['Goldbacherstrasse (north)', -118.9, 153.2, -1],
            ['Boglerenstrasse (south)', 100.9, -159.5, -1.20],
            ['Schiffliweg (east)', 58.7, -62.0, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'henggart': {
        'name': 'Henggart',
        'origin': (8.684650, 47.565360),
        'bbox': (47.5618, 8.6794, 47.5690, 8.6899),
        'extent': (-58, -184, 64, 140),
        # The station on the Winterthur–Schaffhausen line (S12/S33): two side platforms 1 (west, way 116725378) and 2
        # (east, way 116725377), ~235 m long, with level crossings at both ends (Oberwilerstrasse south, Alte
        # Andelfingerstrasse north), bus station Henggart, Bahnhof (8573701: island platform way 502363045 with two
        # bays plus an eastbound/westbound stop on Oberwilerstrasse) south of the south level crossing, and one
        # symmetric pedestrian underpass at the south end of the platforms with switchback ramps and staircases on both
        # sides. OSM maps no lift.
        'uics': ['8506046', '8573701'],
        # Level 0 is the surface of platforms 1 and 2 at the south underpass, 434.2 m above sea level: swisstopo
        # terrain (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 434.1-434.3 m on both platforms
        # at the south end (falling ~0.8 m northwards to 433.3-433.7 m at the north end, drawn flat) and 433.7-434.1 m
        # across Oberwilerstrasse and the bus station.
        #   -1  -4.6  the underpass (429.6 m): measured independently by OSM's step counts on all six staircases and by
        #             swisstopo terrain along the open east switchback ramp (and a terrain peek in the west ramp turn):
        #             - South staircases: two flights with a mid-landing at 431.0 m (-3.23 m = level -0.70): upper 19
        #               steps (west way 620327155, AV 6.3 m; east way 620327154, AV 6.6 m, where OSM swapped 8 and 19
        #               with way 639096846) + lower 8 steps (west way 639096848, AV 2.6 m; east way 639096846, AV
        #               2.7 m, tagged incline=up from the cross-tunnel to the mid-landing) = 27 steps x 0.17 m = 4.59 m
        #               -> 429.6 m.
        #             - North staircases and switchback ramps: open east outer ramp (way 639096844, 32.1 m clear of
        #               canopy way 1497347042) descends linearly in terrain from 434.2 m to 431.3 m at the north turn
        #               landing (35.8, -75.9) (9.0 %), matching the 17-step north flights on BOTH sides (ways 639096845
        #               and 639096850: 17 x 0.17 m = 2.89 m -> 431.3 m = level -0.63; west turn terrain peek also reads
        #               431.4-431.5 m at (14, -86)/(16, -86)). The inner ramp legs (17.9 m east, 17.2 m west) descend
        #               from 431.3 m (-0.63) to 429.6 m (-1) at 9.5-9.9 %, passing right through an open terrain peek
        #               of 430.5 m at (36.7, -88.1) (midpoint of the east inner leg).
        #             - AV Kanton Zürich (Tunnel_Unterfuehrung_Galerie, y = -98.9..-92.2) confirms the cross-tunnel
        #               joins the bottom nodes 6022536671 and 6022536666 at the foot of the 8-step stairs and inner
        #               ramps; OSM erroneously anchored way 620327156 4.6 m too far south at the mid-landing nodes
        #               5860908098 and 5860908096.
        'levels': {
            -1: (-4.6, 'Underpass'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 4.6,
        'osm_edits': [
            # re-anchor cross-tunnel way 620327156 to the true underpass bottom nodes 6022536671 and 6022536666 at
            # level -1 (429.6 m), matching AV Tunnel_Unterfuehrung_Galerie and letting both switchback ramps enter the
            # tunnel step-free
            ['drop', 620327156],
            ['way', [6022536671, 6022536666],
             {'highway': 'footway', 'level': '-1', 'layer': '-1', 'tunnel': 'yes', 'surface': 'concrete', 'lit': 'yes'}],
            # west south stairs: 19 steps down from level 0 to mid-landing (-0.70, 431.0 m) and 8 steps up from -1 to -0.70
            ['tags', 'way', 620327155, {'level': '-0.70;0', 'incline': 'down'}],
            ['tags', 'way', 639096848, {'level': '-1;-0.70', 'incline': 'up'}],
            # east south stairs: fix OSM's swapped step_count (8 <-> 19) confirmed by AV stair lengths (6.6 m vs 2.7 m)
            ['tags', 'way', 620327154, {'level': '-0.70;0', 'incline': 'down', 'step_count': '19'}],
            ['tags', 'way', 639096846, {'level': '-1;-0.70', 'incline': 'up', 'step_count': '8'}],
            # north 17-step staircases up from mid-landing (-0.63, 431.3 m) to platforms 1 & 2 (0)
            ['tags', 'way', 639096850, {'level': '-0.63;0', 'incline': 'up'}],
            ['tags', 'way', 639096845, {'level': '-0.63;0', 'incline': 'up'}],
            # west switchback ramp: split way 639096847 (remove ground-level stub from 5001676578 into the sunken
            # turn landing 6022536673, re-linking 5001676578 flat 6.3 m north at level 0 to platform 1 entry
            # 6022536674); outer ramp 6022536670 -> 6022536673 (31.4 m: 0 to -0.63, 9.2 %); split way 639096849 into
            # flat turn landing 6022536673 -> 6022536672 (-0.63) and inner ramp 6022536672 -> 6022536671 (17.2 m:
            # -0.63 to -1, 9.9 %)
            ['drop', 639096847],
            ['way', [6022536670, 6022536673],
             {'highway': 'footway', 'level': '-0.63;0', 'incline': 'down', 'surface': 'asphalt', 'lit': 'yes'}],
            ['way', [5001676578, 6022536674],
             {'highway': 'footway', 'level': '0', 'surface': 'asphalt', 'lit': 'yes'}],
            ['drop', 639096849],
            ['way', [6022536673, 6022536672],
             {'highway': 'footway', 'level': '-0.63', 'surface': 'concrete', 'lit': 'yes'}],
            ['way', [6022536672, 6048797796, 6022536671],
             {'highway': 'footway', 'level': '-1;-0.63', 'incline': 'down', 'surface': 'concrete', 'lit': 'yes'}],
            # east switchback ramp (way 639096844): split into flat top (6022536662 -> 7125152822, level 0), outer
            # ramp (7125152822 -> 6022536664, 32.1 m: 0 to -0.63, 9.0 %), flat north turn landing (6022536664 ->
            # 6022536665, -0.63) and inner ramp (6022536665 -> 6048797798 -> 6022536666, 17.9 m: -0.63 to -1, 9.5 %)
            ['drop', 639096844],
            ['way', [6022536662, 7125152822],
             {'highway': 'footway', 'level': '0', 'surface': 'concrete', 'lit': 'yes'}],
            ['way', [7125152822, 6022536664],
             {'highway': 'footway', 'level': '-0.63;0', 'incline': 'down', 'surface': 'concrete', 'lit': 'yes'}],
            ['way', [6022536664, 6022536665],
             {'highway': 'footway', 'level': '-0.63', 'surface': 'concrete', 'lit': 'yes'}],
            ['way', [6022536665, 6048797798, 6022536666],
             {'highway': 'footway', 'level': '-1;-0.63', 'incline': 'down', 'surface': 'concrete', 'lit': 'yes'}],
            # connect bus island platform (way 502363045, isolated by access=no bus-only service lanes in OSM) via a
            # 5.7 m crossing from node 6443218851 to its north tip (12707918667) and the 7.1 m northern leg of
            # foot=yes bus entry way 502370152 from 6443218851 to Oberwilerstrasse crossing node 1315208607
            ['way', [12707918667, 6443218851, 1315208607],
             {'highway': 'footway', 'footway': 'crossing', 'surface': 'asphalt'}],
            # drop unrelated highway A4 trunk and distant west/east residential stubs
            ['drop', 297070976],
            ['drop', 1524233008],
            ['drop', 13872122],
            ['drop', 13872129],
            ['drop', 13872098],
            ['drop', 40005922],
            ['drop', 40005839],
            ['drop', 40005871],
            ['drop', 47296281],
        ],
        'entrances': [
            ['Bus station (Henggart, Bahnhof)', 24.3, -152.7, 0],
            ['Oberwilerstrasse (west)', 0.1, -140.6, 0],
            ['Oberwilerstrasse (east)', 50.7, -132.8, 0],
            ['Alte Andelfingerstrasse (north)', -26.8, 134.6, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'niederglatt': {
        'name': 'Niederglatt ZH',
        'origin': (8.503470, 47.487070),
        'bbox': (47.4835, 8.4980, 47.4910, 8.5090),
        'extent': (-78, -158, 92, 208),
        # The station on the Wehntal/Bülach line (S9): one long island platform 5/6 (relation 9349350, ~314 m), the
        # station building and bus stop Niederglatt ZH, Bahnhof (8510952) west of the tracks on Bahnhofstrasse, and
        # two underpasses: (1) the main covered middle underpass (way 11842943) with stairs and ramps on both the west
        # forecourt side and the island; (2) the north foot and cycle underpass (way 31899603) linking Bahnhofstrasse
        # and Südstrasse with stairs (way 639324686) up onto the island's north end. OSM maps no lift.
        'uics': ['8503313', '8510952'],
        # Level 0 is the surface of island platform 5/6, 424.7 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads a flat 424.7-424.8 m all along the island (tracks
        # 424.1 m, P 55) and 424.1-424.5 m across the west forecourt, bus stop 8510952 (424.2 m) and Bahnhofstrasse.
        #   -1  -3.8  both underpasses (420.9-421.0 m):
        #             - Middle underpass (way 11842943): covered at both ends by platform canopy way 118178352 and
        #               west canopy way 692359665, where terrain reads flat ground (424.4-424.8 m). Measured by OSM's
        #               step_count=21 on west stairs way 639324684 (from 424.5 m at (-16.1, 58.3) down 21 x 0.17 m =
        #               3.57 m -> 420.9 m, -3.8 m below the 424.7 m island). Both ramps are step-free at this depth:
        #               island ramp way 639324681 (34.8 m, 10.9 %) and west ramp way 639324685 (32.1 m, 10.6 % real /
        #               11.8 % drawn).
        #             - North underpass (way 31899603): independently measured in open swisstopo terrain at both open
        #               mouths, agreeing with the middle underpass to 0.1 m: east mouth node 357278890 (58.2, 121.5)
        #               reads 421.0 m (climbing linearly along open ramp way 31899602 to 423.7 m on Südstrasse over
        #               22.0 m = 12.3 %); west open cutting way 31899601 falls linearly from 423.1 m at node
        #               1170455393 (23.2, 197.1) to 421.3 m 2.8 m outside portal node 357278885 (31.7, 178.9) at
        #               10.7 %, projecting to 421.0 m at the portal.
        'levels': {
            -1: (-3.8, 'Underpass'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 3.8,
        'osm_edits': [
            # middle underpass tunnel (way 11842943) at level -1 (420.9 m), west 21-step stairs (way 639324684), west
            # ramp (way 639324685, 32.1 m), island stairs (way 639324682) and island ramp (way 639324681, 34.8 m)
            ['tags', 'way', 11842943, {'level': '-1'}],
            ['tags', 'way', 639324684, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 639324685, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 639324682, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 639324681, {'level': '-1;0', 'incline': 'up'}],
            # west bus/forecourt lane (way 639324680, highway=service) made walkable past bus stop 8510952 (-15.0,
            # 82.9) and connected 10.3 m across the flat open forecourt (424.2-424.3 m = level 0) to west ramp top node
            # 6024428241 (-2.14, 86.27), which OSM leaves as a dead end; north of the forecourt the lane stays untagged
            # so it follows Bahnhofstrasse smoothly as a walk
            ['drop', 639324680],
            ['node', 'bus_bay', -14.6, 81.2],
            ['node', 'ramp_join', -12.4, 86.3],
            ['way', [1170455903, 6024428238, 'bus_bay', 'ramp_join'],
             {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            ['way', ['ramp_join', 373774969, 1784107261, 373774974, 13338541044, 373774977],
             {'highway': 'footway', 'surface': 'asphalt'}],
            ['way', ['ramp_join', 6024428241], {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            # north underpass tunnel (way 31899603) at level -1 (421.0 m), north island stairs (way 639324686), and
            # split open cutting ramps on west (way 31899601: Bahnhofstrasse at 423.1 m, snapped to -0.39, 20.1 m ramp
            # at 11.5 % down to -1) and east (way 31899602: 22.0 m ramp up from -1 to Südstrasse at 423.7 m = -0.26,
            # 12.3 % real / 12.8 % drawn); Südstrasse east kept flat at its measured height (-0.26)
            ['tags', 'way', 31899603, {'level': '-1'}],
            ['tags', 'way', 639324686, {'level': '-1;0', 'incline': 'up'}],
            ['drop', 31899601],
            ['way', [357278892, 1170455393], {'highway': 'footway', 'surface': 'asphalt'}],
            ['way', [1170455393, 357278885], {'highway': 'footway', 'level': '-1;-0.39', 'incline': 'down', 'surface': 'asphalt'}],
            ['drop', 31899602],
            ['way', [357278890, 6473275890], {'highway': 'footway', 'level': '-1;-0.26', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [6473275890, 104681040], {'highway': 'footway', 'level': '-0.26', 'surface': 'asphalt'}],
            ['tags', 'way', 11698653, {'level': '-0.26'}],
            ['tags', 'way', 1232462972, {'level': '-0.26'}],
            # drop unrelated side streets and east-side residential steps outside station access
            ['drop', 10657159],
            ['drop', 672440232],
            ['drop', 1454443474],
            ['drop', 1556266086],
            ['drop', 1556266087],
            ['drop', 1556266088],
            ['drop', 961042033],
            ['drop', 961042034],
            ['drop', 961042032],
            ['drop', 961042036],
        ],
        # swisstopo terrain (as above), relative to 424.7 m: Bahnhofstrasse falling gently north (-1.1 m at 130 m,
        # -1.6 m at 197-199 m -> snaps to -0.39); forecourt & bus stop sit flat at level 0 (424.1-424.5 m)
        'ground': [[-35.6, 61.3, 0]],
        'spots': [[-7.4, 129.7, -1.1, 'ground'], [15.1, 199.1, -1.6, 'ground'], [23.2, 197.1, -1.6, 'ground']],
        'entrances': [
            ['Bahnhofstrasse (bus stop)', -14.6, 81.2, 0],
            ['Bahnhofstrasse (station forecourt)', -35.6, 61.3, 0],
            ['Bahnhofstrasse (north underpass)', 15.1, 199.1, -0.39],
            ['Südstrasse (east underpass)', 66.3, 94.2, -0.26],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'otelfingen': {
        'name': 'Otelfingen',
        'origin': (8.38854, 47.45508),
        'bbox': (47.4515, 8.3830, 47.4590, 8.3945),
        'extent': (-125, -62, 128, 78),
        # The station in the Furttal (S6): two side platforms 1 (north, way 114392893) and 2 (south, way 114392894),
        # ~220 m long, bus stop Otelfingen, Bahnhof (8576235) directly on the north side of platform 1 under its
        # canopy, and one pedestrian and cycle underpass (way 91650284, tunnel=yes, layer=-1) linking Bahnhofstrasse
        # north to Neue Riedstrasse south with stairs and long step-free ramps up to both platforms. OSM maps no lift.
        'uics': ['8503528', '8576235'],
        # Level 0 is the surface of side platforms 1 and 2, 427.7 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads a flat 427.4-427.8 m along both platforms (tracks
        # 427.0 m, BehiG P 55) and 427.2-427.4 m along the bus bay and Riedstrasse behind platform 1. Neue Riedstrasse
        # south of platform 2 sits dead flat at 426.3 m (level -0.33).
        #   -1  -4.2  the pedestrian and cycle underpass (423.5 m): measured independently by swisstopo terrain at
        #             both open mouths AND by all three OSM step counts, all agreeing within 0.05-0.21 m:
        #             - Open north mouth node 6006620640 (38.2, 25.9): 423.5 m (-4.2 m); open south mouth node
        #               1064853786 (44.0, 10.1): 423.5 m (-4.2 m).
        #             - Platform 1 stairs (way 637074928, step_count=26): 26 x 0.17 m = 4.42 m vs 4.30 m terrain
        #               (427.8 -> 423.5 m, 0.12 m diff).
        #             - Platform 2 stairs (way 91650291, step_count=25): 25 x 0.17 m = 4.25 m vs 4.20 m terrain
        #               (423.5 -> 427.7 m, 0.05 m diff).
        #             - North Bahnhofstrasse stairs (way 91650285, step_count=17): 17 x 0.17 m = 2.89 m vs 3.10 m
        #               terrain (424.0 m = -0.88 at node 1064853800 up to 427.1 m on Bahnhofstrasse, 0.21 m diff).
        #             - All three open ramps follow terrain linearly: north ramp way 91650295 (46 m at 7.4 %), south
        #               ramp way 91650290 (16.7 m at 8.4 % to node 1064853763 at 424.9 m = -0.67, then 20.7 m at
        #               6.8 % to Neue Riedstrasse at 426.3 m = -0.33), and platform 2 ramp way 91650286 (39 m at
        #               7.8-8.1 % from 424.9 m past the Neue Riedstrasse link at 426.3 m up to platform 2 at 427.7 m).
        'levels': {
            -1: (-4.2, 'Underpass'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 4.2,
        'osm_edits': [
            # underpass tunnel (way 91650284) at level -1 (423.5 m), platform 1 26-step stairs (way 637074928),
            # platform 2 25-step stairs (way 91650291), and north 17-step stairs from north ramp (-0.88) to
            # Bahnhofstrasse (0)
            ['tags', 'way', 91650284, {'level': '-1'}],
            ['tags', 'way', 637074928, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 91650291, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 91650285, {'level': '-0.88;0', 'incline': 'up'}],
            # split north ramp (way 91650295): gentle approach from Bahnhofstrasse (1064853768, 426.5 m -> snapped
            # -0.20) to 5617313052 (426.9 m = -0.19), 39.1 m ramp down to 17-step foot 1064853800 (424.0 m = -0.88,
            # 7.4 %), 6.9 m ramp to north mouth 6006620640 (423.5 m = -1, 7.2 %), and 1.1 m portal stub to 1064853798
            ['drop', 91650295],
            ['way', [1064853768, 5617313052], {'highway': 'footway', 'surface': 'asphalt'}],
            ['way', [5617313052, 1064853762, 1064853784, 1064853759, 1064853800],
             {'highway': 'footway', 'level': '-0.88;-0.19', 'incline': 'down', 'surface': 'asphalt'}],
            ['way', [1064853800, 6006620640],
             {'highway': 'footway', 'level': '-1;-0.88', 'incline': 'down', 'surface': 'asphalt'}],
            ['way', [6006620640, 1064853798], {'highway': 'footway', 'level': '-1', 'surface': 'asphalt'}],
            # split south ramp (way 91650290): 1.7 m portal stub at -1, 16.7 m ramp up to P2 ramp junction 1064853763
            # (424.9 m = -0.67, 8.4 %), and 20.7 m ramp up to Neue Riedstrasse (426.3 m = -0.33, 6.8 %)
            ['drop', 91650290],
            ['way', [1064853765, 1064853786], {'highway': 'footway', 'level': '-1', 'surface': 'asphalt'}],
            ['way', [1064853786, 1064853763],
             {'highway': 'footway', 'level': '-1;-0.67', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [1064853763, 14049724573, 1064853760],
             {'highway': 'footway', 'level': '-0.67;-0.33', 'incline': 'up', 'surface': 'asphalt'}],
            # split platform 2 ramp (way 91650286): flat turn at -0.67, 18.0 m ramp to Neue Riedstrasse link
            # 1064853789 (-0.33, 7.8 %), 17.2 m ramp to platform 2 entry 1064853770 (0, 8.1 %), and flat top along P2
            ['drop', 91650286],
            ['way', [1064853763, 11466857071], {'highway': 'footway', 'level': '-0.67', 'surface': 'asphalt'}],
            ['way', [11466857071, 1064853785, 11466857072, 1064853789],
             {'highway': 'footway', 'level': '-0.67;-0.33', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [1064853789, 1064853795, 11466857073, 11466857074, 1064853770],
             {'highway': 'footway', 'level': '-0.33;0', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [1064853770, 1064853792], {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            # Neue Riedstrasse south of platform 2 sits dead flat at 426.3 m (level -0.33), with 7-step stairs
            # (way 637074927) and 6-step stairs + 7.6 m footway (ways 1235297236 and 1235297235) up to platform 2 (0)
            ['tags', 'way', 91650287, {'level': '-0.33'}],
            ['tags', 'way', 113742986, {'level': '-0.33'}],
            ['tags', 'way', 91650288, {'level': '-0.33'}],
            ['tags', 'way', 637074927, {'level': '-0.33;0', 'incline': 'up'}],
            ['tags', 'way', 1235297236, {'level': '-0.19;0', 'incline': 'down'}],
            ['tags', 'way', 1235297235, {'level': '-0.33;-0.19', 'incline': 'down'}],
            # west 4-step access onto platform 1 from parking footway way 1074459931 (427.1 m = -0.14)
            ['tags', 'way', 1074459931, {'level': '-0.14'}],
            ['tags', 'way', 637074926, {'level': '-0.14;0', 'incline': 'up'}],
            # bus loop service roads (ways 91650293 and 113728757) and Riedstrasse behind platform 1 (way 96332856)
            # made walkable; direct 8.6 m link across the open bus bay from stop_position 1064853771 (-20.4, 9.8)
            # onto bus_stop node 7074720029 (-17.6, 1.7) on platform 1's north edge under the shared canopy
            ['tags', 'way', 91650293, {'highway': 'footway'}],
            ['drop', 113728757],
            ['node', 'bus_bay', -15.8, 11.8],
            ['way', [1064853771, 'bus_bay', 1064853793], {'highway': 'footway', 'level': '0', 'surface': 'concrete'}],
            ['way', [1064853793, 1064853780, 1064853768], {'highway': 'footway', 'surface': 'concrete'}],
            ['way', [1064853771, 7074720029], {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            ['tags', 'way', 96332856, {'highway': 'unclassified', 'level': '0'}],
            # drop unrelated distant residential paths, agricultural tracks and bridge outside the station
            ['drop', 26460420],
            ['drop', 67026992],
            ['drop', 67027174],
            ['drop', 91650289],
            ['drop', 96332855],
            ['drop', 160644118],
            ['drop', 160644121],
            ['drop', 160644123],
            ['drop', 160644125],
            ['drop', 468697825],
            ['drop', 468697827],
            ['drop', 468697828],
            ['drop', 468697834],
            ['drop', 38617541],
            ['drop', 38617553],
        ],
        # swisstopo terrain (as above), relative to 427.7 m: Bahnhofstrasse gently dipping from 427.1 m at the 17-step
        # top (28.5, 48.3 -> snaps to 0) to 426.5 m at the north ramp top (-11.0, 29.6 -> snaps to -0.20) and 426.9 m
        # west (-61.2, 7.2 -> snaps to -0.06)
        'ground': [[28.5, 48.3, 0]],
        'spots': [[-11.0, 29.6, -1.2, 'ground'], [0.3, 26.8, -1.2, 'ground'], [-61.2, 7.2, -0.8, 'ground']],
        'entrances': [
            ['Bus stop (Otelfingen, Bahnhof)', -15.8, 11.8, 0],
            ['Bahnhofstrasse (north ramp)', -11.0, 29.6, -0.19],
            ['Neue Riedstrasse (south)', 30.2, -20.6, -0.33],
            ['Riedstrasse (east)', 101.6, 55.4, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'seuzach': {
        'name': 'Seuzach',
        'origin': (8.73935, 47.53557),
        'bbox': (47.5320, 8.7340, 47.5395, 8.7450),
        'extent': (-126, -132, 138, 128),
        # Cut out hillside residential streets north-east of Bahnstrasse (Gotthelfstrasse, Brandbühlweg, Bachtobelstrasse,
        # 460-465 m) and lower residential streets south-west of Stationsstrasse (Bachwiesenstrasse, Stadlerstrasse,
        # 446-451 m): not part of the station.
        'extent_cut': [(-25, 55, 138, 128), (25, 0, 138, 55), (70, -65, 138, 0),
                       (-126, -132, -25, -20), (-126, -20, -80, 15)],
        # The station on the Winterthur–Etzwilen line (S11/S29): two ~315 m side platforms 1 (south-west, way
        # 116582443) and 2 (north-east, way 116582447) running NW-SE, bus stops Seuzach, Bahnhof (8576297: a bus bay
        # platform way 315997018 beside platform 1 under the shared canopy and a northbound stop on Stationsstrasse
        # beside platform 1's NW access), and one pedestrian underpass network at the NW end linking both platforms,
        # Bahnstrasse north-east and both sides of Stationsstrasse south-west via stairs and three open cutting ramps.
        # OSM maps no lift.
        'uics': ['8506020', '8576297'],
        # Level 0 is the surface of side platforms 1 and 2, 455.5 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads 455.2-456.0 m along both platforms (BehiG P 55) and
        # 455.4-455.9 m at the SE bus bay and station forecourt. Stationsstrasse falls NW from 455.5 m beside the
        # station building to 453.7 m at the P1 west ramp top (-85.5, 45.8) and 453.1 m at the SW ramp top (-95.4, 41.6).
        #   -1  -3.9  the underpass network (451.6 m): measured independently by three open terrain mouths and two
        #             agreeing OSM step counts (all within 0.1-0.3 m of 451.6 m):
        #             - NE open mouth node 1313973620 (-43.4, 61.6): 451.8 m (-3.7 m), reached by open cutting ramp
        #               way 755328765 falling linearly from 455.4 m (level 0, beside platform 2 entry way 755328766)
        #               over 42.1 m (8.6 % real / 9.3 % drawn).
        #             - P1 west open ramp way 116582460 (17.6 m): reads 452.0 m 1.9 m outside portal 1313973600 and
        #               climbs linearly at 10.3 % to 453.2-453.7 m on Stationsstrasse NE sidewalk (projecting to
        #               451.8 m at the portal; 10.8 % real / 12.2 % drawn).
        #             - SW open ramp way 199042445 (21.9 m): reads 451.3 m 1.9 m outside portal 2090957004 and climbs
        #               linearly at 9.8 % to 453.1 m on Stationsstrasse SW sidewalk (8.2 % real / 6.1 % drawn).
        #             - Covered P1 stairs (way 116582452, step_count=24): 455.4 - 24 x 0.17 m = 451.32 m (0.28 m diff).
        #             - SW stairs (way 139371437, step_count=23): 455.4 - 23 x 0.17 m = 451.49 m (0.11 m diff).
        #             - Measurement disagreement (>0.5 m): NE stairs way 116582451 carry step_count=38 (6.46 m at
        #               17 cm/step) from underpass mouth 1313973620 (451.8 m) past platform 2 junction 1313973617
        #               (455.6 m, level 0) up to Bahnstrasse 6974064680 (457.6 m, +2.1 m = level +0.54) against 5.80 m
        #               in swisstopo terrain (3.8 m lower + 2.0 m upper: 0.66 m disagreement; terrain taken and way
        #               116582451 split at platform 2 junction 1313973617).
        'levels': {
            -1: (-3.9, 'Underpass'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 3.9,
        'osm_edits': [
            # underpass tunnel network at level -1 (451.6 m)
            ['tags', 'way', 116582462, {'level': '-1'}],
            ['tags', 'way', 199042446, {'level': '-1'}],
            ['tags', 'way', 139371451, {'level': '-1'}],
            ['tags', 'way', 1479632942, {'level': '-1'}],
            ['tags', 'way', 1479632943, {'level': '-1'}],
            ['tags', 'way', 1478604817, {'level': '-1'}],
            # covered P1 stairs (24 steps) and SW stairs (23 steps)
            ['tags', 'way', 116582452, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 1157304439, {'level': '0'}],
            ['tags', 'way', 139371437, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 139371431, {'level': '0'}],
            # split NE 38-step staircase (way 116582451) at platform 2 junction node 1313973617 (455.6 m = level 0):
            # lower flight (-1 to 0, 3.8 m terrain), upper flight (0 to +0.54 = 457.6 m on Bahnstrasse, 2.0 m terrain;
            # 5.8 m total vs 38 x 0.17 = 6.46 m)
            ['drop', 116582451],
            ['way', [1313973620, 1313973617],
             {'highway': 'steps', 'handrail': 'yes', 'incline': 'up', 'ramp': 'no', 'level': '-1;0', 'surface': 'paving_stones'}],
            ['way', [1313973617, 6974064680],
             {'highway': 'steps', 'handrail': 'yes', 'incline': 'up', 'ramp': 'no', 'level': '0;0.54', 'surface': 'paving_stones'}],
            ['tags', 'way', 744983820, {'level': '0'}],
            ['tags', 'way', 116582464, {'level': '0.54'}],
            # NE cutting ramp (way 755328765, 42.1 m from platform 2 / Bahnstrasse at 455.4 m = 0 down to NE mouth -1,
            # 8.6 % real / 9.3 % drawn) and upper Bahnstrasse service alley way 913470726 (63.1 m, 3.6 %) made walkable
            ['tags', 'way', 755328765, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 755328766, {'level': '0'}],
            ['tags', 'way', 913470726, {'highway': 'footway', 'level': '0;0.54', 'incline': 'up'}],
            # P1 west ramp (way 116582460, 17.6 m from portal -1 up to Stationsstrasse NE sidewalk at snapped -0.43:
            # 12.6 % drawn / 10.8 % real) and SW ramp (way 199042445, 21.9 m from portal -1 up to Stationsstrasse SW
            # sidewalk at snapped -0.68: 5.7 % drawn / 8.2 % real)
            ['tags', 'way', 116582460, {'level': '-1;-0.43', 'incline': 'up'}],
            ['tags', 'way', 199042445, {'level': '-1;-0.68', 'incline': 'up'}],
            # connect SE bus bay platform (way 315997018, isolated in OSM) to platform 1 (6.4 m from NW tip
            # 3221154746 to 1313973571 under the shared canopy) and to bus loop service ways 116582467 & 1127561086
            # (made walkable at level 0)
            ['tags', 'way', 116582467, {'highway': 'footway', 'level': '0'}],
            ['tags', 'way', 1127561086, {'highway': 'footway', 'level': '0'}],
            ['tags', 'way', 315997018, {'level': '0'}],
            ['way', [3221154746, 1313973571], {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            ['way', [3221154746, 1423005253], {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            ['way', [3221154745, 6440875969], {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            # SE platform 2 7-step access (way 764451998: 455.8 -> 456.8 m = +0.33, 7 x 0.17 = 1.19 m vs 1.0 m terrain)
            ['tags', 'way', 764451998, {'level': '0;0.33', 'incline': 'up'}],
            ['tags', 'way', 764451999, {'level': '0.33;0.46', 'incline': 'up'}],
            # drop unrelated hillside/valley streets and service roads outside station access
            ['drop', 913094398],
            ['drop', 1191555328],
            ['drop', 913094397],
            ['drop', 845104083],
            ['drop', 116582448],
            ['drop', 1367268107],
            ['drop', 1367163356],
            ['drop', 13872897],
            ['drop', 13872895],
            ['drop', 1157304436],
            ['drop', 1157304437],
            ['drop', 144013670],
            ['drop', 135309587],
            ['drop', 844844724],
            ['drop', 844844718],
            ['drop', 912411405],
            ['drop', 116582457],
            ['drop', 116582465],
            ['drop', 140785832],
            ['drop', 844844728],
            ['drop', 845111129],
            ['drop', 1293302419],
            ['drop', 1293302420],
            ['drop', 1293302421],
        ],
        # swisstopo terrain (as above), relative to 455.5 m: Stationsstrasse NE and SW sidewalks falling smoothly NW
        'ground': [[-56.4, 26.1, 0], [-54.1, 9.1, 0], [-21.9, -5.1, 0]],
        'spots': [[-70.3, 37.4, -0.8, 'ground'], [-85.5, 45.8, -1.8, 'ground'], [-104.4, 57.9, -3.0, 'ground'],
                  [-73.6, 25.5, -1.0, 'ground'], [-95.4, 41.6, -2.4, 'ground'], [-115.5, 54.1, -3.7, 'ground']],
        'stop_names': [
            [-1.5, -12.2, 'Seuzach, Bahnhof (bus bay)', 'bus'],
            [-67.6, 33.2, 'Seuzach, Bahnhof (Stationsstrasse)', 'bus'],
        ],
        'entrances': [
            ['Bus bay (Seuzach, Bahnhof)', -1.5, -12.2, 0],
            ['Stationsstrasse (bus stop, north-west)', -70.3, 37.4, -0.08],
            ['Stationsstrasse (south-west ramp)', -95.4, 41.6, -0.68],
            ['Bahnstrasse (north-east, 38 steps)', -28.6, 50.3, 0.54],
            ['Platform 2 (south-east)', 111.8, -105.5, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'knonau': {
        'name': 'Knonau',
        'origin': (8.46670, 47.22062),
        'bbox': (47.2170, 8.4610, 47.2245, 8.4725),
        'extent': (-90, -166, 95, 166),
        # Cut out steep hillside residential streets south-west (Möslistrasse / Mösliweg, 443-445 m) and downhill
        # Bahnhofweg / Husmattstrasse north-west (431-433 m): not part of the station.
        'extent_cut': [(-90, -166, -42, -85), (-90, 45, -48, 166)],
        # The station on the Knonaueramt line (S5): two ~315 m side platforms 1 (west, way 117181290) and 2 (east,
        # way 117181291), bus stops Knonau, Bahnhof (8583364) on both sides of Chamstrasse west of the station, and
        # one central foot and cycle underpass (way 25118287, tunnel=yes, layer=-1) passing under both tracks and
        # Zürichstrasse (east) with open ramps and stairs to both platforms, Chamstrasse west and Zürichstrasse east.
        # OSM maps no lift.
        'uics': ['8502226', '8583364'],
        # Level 0 is the surface of side platforms 1 and 2, 436.8 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads a dead-flat 436.7-436.9 m along both platforms
        # (BehiG P 55) and 436.0-436.4 m on the station forecourt and Zürichstrasse east (436.2-436.3 m). Chamstrasse
        # west of the station slopes gently northwards from 436.3 m (-63 m) past bus stops 8583364 (435.6-435.9 m)
        # to 435.4 m at the west ramp top (-55.7, -26.6).
        #   -1  -4.0  the pedestrian and cycle underpass (432.8 m): OSM counts no steps on its three staircases
        #             (ways 132039562, 132039563 and 414784000, and tags level=-1 on those stairs and on open ramp
        #             way 414784001), and no canopy covers any of the four portals (confirmed against AV
        #             Tunnel_Unterfuehrung_Galerie). Measured directly in open swisstopo terrain at ALL FOUR portals,
        #             all agreeing within 0.2-0.4 m of 432.8 m:
        #             - West mouth node 273482692 (-14.4, -5.3): 432.80 m (-4.0 m), with west stairs dropping smoothly
        #               from 436.1-436.2 m and open west ramp way 25118286 (46.6 m) climbing linearly via the platform
        #               1 branch node 5017539593 (-39.1, -18.9: 434.6 m = -0.55; 6.4 %) to Chamstrasse (435.4 m;
        #               5.6 % overall). From node 5017539593, platform 1 ramp way 513237638 (23.7 m) climbs linearly
        #               to the station forecourt (436.1 m; 6.3 % real / 9.3 % drawn).
        #             - Platform 2 ramp portal node 8196276145 (3.8, 16.7): 433.00 m (-3.8 m), reached by open 38.7 m
        #               ramp way 414784001 from platform 2 (437.0 -> 433.0 m, 10.3 %), then 14.2 m tunnel stub way
        #               881254198 nearly flat into the main underpass at node 4159190803.
        #             - Platform 2 stairs foot node 8196276144 (9.7, 0.3): 433.10 m (-3.7 m), reached by stairs way
        #               414784000 from platform 2 (436.7 m), then 3.3 m tunnel stub way 881254197.
        #             - East open cutting mouth node 8196276147 (57.7, 22.0, 1.9 m outside portal 273482691): 432.40 m
        #               (-4.4 m), climbing 33.0 m along open cutting ramp way 25118285 to Zürichstrasse (436.3 m = 0,
        #               11.8 % real / 12.1 % drawn).
        'levels': {
            -1: (-4.0, 'Underpass'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # main underpass tunnel (way 25118287) and short portal stubs at level -1 (432.8 m)
            ['tags', 'way', 25118287, {'level': '-1'}],
            ['tags', 'way', 881254197, {'level': '-1'}],
            ['tags', 'way', 881254198, {'level': '-1'}],
            ['tags', 'way', 881254199, {'level': '-1'}],
            # three uncounted staircases (OSM tags level=-1 -> fix to -1;0) and open platform 2 ramp (way 414784001,
            # 38.7 m, 10.3 %, OSM tags level=-1 -> fix to -1;0)
            ['tags', 'way', 132039562, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 132039563, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 414784000, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 414784001, {'level': '-1;0', 'incline': 'down'}],
            # split west ramp (way 25118286) at platform 1 ramp junction node 5017539593 (434.6 m = -0.55): lower
            # 28.3 m at 6.4 %, upper 18.3 m to Chamstrasse (435.4 m, snapped to -0.29) at 5.7 %; platform 1 branch
            # ramp way 513237638 (23.7 m) climbs from -0.55 up to the station forecourt (level 0, 9.3 % drawn / 6.3 % real)
            ['drop', 25118286],
            ['way', [273482692, 8196276157, 5017539593],
             {'highway': 'footway', 'level': '-1;-0.55', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [5017539593, 13094975934],
             {'highway': 'footway', 'level': '-0.55;-0.24', 'incline': 'up', 'surface': 'asphalt'}],
            ['tags', 'way', 513237638, {'level': '-0.55;0', 'incline': 'up'}],
            # split east cutting ramp (way 25118285) at open mouth node 8196276147 (1.9 m outside portal 273482691):
            # 33.0 m ramp from -1 up to Zürichstrasse (level 0, 12.1 % drawn / 11.8 % real); keep flat top stub
            # way 1149008039 and Zürichstrasse sidewalk ways 1376880972/1376880973 on level 0 at the east exit
            ['drop', 25118285],
            ['way', [273482691, 8196276147], {'highway': 'footway', 'level': '-1', 'surface': 'asphalt'}],
            ['way', [8196276147, 10689614411],
             {'highway': 'footway', 'level': '-1;0', 'incline': 'up', 'surface': 'asphalt'}],
            ['tags', 'way', 1149008039, {'level': '0'}],
            # west station forecourt paths and service access (ways 25118288 and 582690168 made walkable) at level 0
            # (436.0-436.4 m) so Chamstrasse bus stops also connect directly at grade to platform 1
            ['tags', 'way', 582690167, {'level': '0'}],
            ['tags', 'way', 513237636, {'level': '0'}],
            ['tags', 'way', 513237637, {'level': '0'}],
            ['tags', 'way', 181044221, {'level': '0'}],
            ['tags', 'way', 642593083, {'level': '0'}],
            ['tags', 'way', 1208767499, {'level': '0'}],
            ['tags', 'way', 582690168, {'highway': 'footway', 'level': '0'}],
            ['drop', 25118288],
            ['way', [13094977582, 5294105019, 10290119849, 7108553646, 14403367505, 2382162495],
             {'highway': 'footway', 'surface': 'asphalt'}],
            # drop Chamstrasse carriageway where separate sidewalks (ways 1424660525 and 1424659288) carry the bus
            # stops, plus unrelated parking/residential roads and private foot=no ways
            ['drop', 175833172],
            ['drop', 760886168],
            ['drop', 1125260693],
            ['drop', 183056068],
            ['drop', 547961112],
            ['drop', 760886166],
            ['drop', 1208767486],
            ['drop', 229648567],
            ['drop', 513237635],
            ['drop', 25118291],
            ['drop', 38731446],
            ['drop', 209190571],
            ['drop', 229690122],
            ['drop', 406997850],
            ['drop', 406997851],
            ['drop', 1424660522],
            ['drop', 1424660523],
            ['drop', 1424656832],
            ['drop', 1424656834],
            ['drop', 1424659283],
        ],
        # swisstopo terrain (as above), relative to 436.8 m: Chamstrasse sidewalks gently falling from 436.3 m
        # (-40.4, -63.3 -> 0) past bus stops 8583364 to 435.4 m at the west ramp top (-55.7, -26.6 -> snaps to -0.29),
        # and Zürichstrasse east sidewalk gently falling north from 436.2 m (0) to 434.2 m (-2.6 m)
        'ground': [[-40.4, -63.3, 0], [-51.6, -59.6, 0], [71.4, -12.3, 0]],
        'spots': [[-55.7, -26.6, -1.4, 'ground'], [-63.8, -30.5, -1.4, 'ground'], [-43.4, -56.7, -0.8, 'ground'],
                  [36.8, 60.5, -1.4, 'ground'], [9.3, 128.9, -2.2, 'ground']],
        'stop_names': [
            [-61.0, -47.0, 'Knonau, Bahnhof (towards south)', 'bus'],
            [-48.0, -36.0, 'Knonau, Bahnhof (towards north)', 'bus'],
        ],
        'entrances': [
            ['Bus stop (Chamstrasse, north-bound)', -49.0, -43.4, -0.17],
            ['Bus stop (Chamstrasse, south-bound)', -56.5, -47.9, -0.17],
            ['Chamstrasse (west ramp)', -55.7, -26.6, -0.24],
            ['Zürichstrasse (east underpass)', 71.4, -12.3, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'steinmaur': {
        'name': 'Steinmaur',
        'origin': (8.447560, 47.490070),
        'bbox': (47.48657, 8.44256, 47.49357, 8.45256),
        'extent': (-160, -72, 160, 52),
        # Single side platform 1 (way 118037764, ~318 m, tagged layer=1 in OSM) on an embankment and bridge over
        # Burgweg (rail bridge way 22964942, footbridge way 858613343; Burgweg way 25920697 under it has maxheight=3.4
        # and foot=no), with a pedestrian and cycle underpass east of the bridge (way 432737173, tunnel=yes, layer=-1),
        # bus station Steinmaur, Bahnhof (8573275: east bay way 708437245, south-west bay way 708437250, west stop on
        # Bahnhofstrasse) and four direct accesses along Bahnhofstrasse/Lägernstrasse onto platform 1. OSM maps no lift.
        'uics': ['8503316', '8573275'],
        # Level 0 is the surface of platform 1 at the station centre and Burgweg bridge, 451.0 m above sea level:
        # swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 451.2-451.3 m west of
        # the bridge and 450.9 m at the east stairhead (40.5, -7.4); the platform slopes down eastwards to 448.8 m at
        # its far east tip (drawn flat at level 0).
        #   -1  -4.7  the underpass south mouth (446.3 m): open clear of any roof at both ends. Terrain reads 446.3 m
        #             at (53.0, -13.0) and 446.4 m at (53.6, -15.5) (south mouth), confirmed by OSM's counted stairs up
        #             to platform 1: 11 steps (way 56004334) to the mid-landing at (47.5, -17.1) (terrain 448.2 m vs
        #             446.4 + 1.87 = 448.27 m, 0.07 m agreement; -2.8 m = level -0.60), then 13 steps (way 56004333) to
        #             platform 1 (450.9 m vs 448.2 + 2.21 = 450.41 m, 0.49 m; total 24 steps = 4.08 m vs 4.50 m = 0.42 m
        #             agreement), and 6 steps down from the mid-landing (way 438118537) to (52.3, -23.9) (terrain
        #             447.1 m vs 448.2 - 1.02 = 447.18 m, 0.08 m agreement; -3.9 m = level -0.83). At the open north
        #             mouth (48.5, 3.8 .. 47.0, 9.2), terrain reads 445.1-445.0 m (-5.9 m = level -1.25), so underpass
        #             way 432737173 (13.7 m) rises southwards at 8.8 %.
        #             On the west side of Burgweg, stairs way 438118540 connect the forecourt approach (10.2, -21.0,
        #             450.4 m -> snaps to level 0) down to the lower bus bay (16.0, -27.0, terrain 447.6 m = -3.4 m =
        #             level -0.72): OSM tags step_count=9 (1.53 m) against 2.80 m in terrain (1.27 m disagreement;
        #             AV wichtige_Treppe shows two flights there, terrain taken).
        'levels': {
            -1: (-4.7, 'Underpass'),
            0: (0.0, 'Platform'),
        },
        'level_height': 4.7,
        'osm_edits': [
            # platform 1 (tagged layer=1 for the Burgweg crossing) and its Burgweg footbridge approaches at level 0
            ['tags', 'way', 118037764, {'level': '0'}],
            ['tags', 'way', 858613343, {'level': '0'}],
            ['tags', 'way', 858613344, {'level': '0'}],
            ['tags', 'way', 685318921, {'level': '0'}],
            ['tags', 'way', 438118539, {'level': '0'}],
            # underpass way 432737173 rises southwards from open north mouth (445.1 m, -1.25) to open south mouth
            # (446.3 m, -1; 8.8 %); south mouth stub way 432737172 flat at -1
            ['tags', 'way', 432737173, {'level': '-1.25;-1', 'incline': 'up'}],
            ['tags', 'way', 432737172, {'level': '-1'}],
            # split north underpass approach way 673817407 at 305642984 (47.0, 9.2, 445.0 m = -1.25) so the mouth piece
            # stays at -1.25 rather than reading the embankment slope (447.8 m at 4316823461)
            ['drop', 673817407],
            ['way', [702992996, 6310215768, 305642985, 305642984],
             {'highway': 'footway', 'bicycle': 'permissive', 'surface': 'asphalt', 'level': '-1.66;-1.25', 'incline': 'up'}],
            ['way', [305642984, 1394141564, 4316823461],
             {'highway': 'footway', 'bicycle': 'permissive', 'surface': 'asphalt', 'level': '-1.25'}],
            # short Burgweg north link from footway 56004330 (702992988) to Stationsstrasse (443161814, 8.8 m)
            ['way', [443161814, 702992988], {'highway': 'footway', 'surface': 'asphalt'}],
            # south-east staircases (11 + 13 steps up to platform 1, 6 steps down to south path) and bypass path
            ['tags', 'way', 56004334, {'level': '-1;-0.60', 'incline': 'up'}],
            ['tags', 'way', 56004333, {'level': '-0.60;0', 'incline': 'up'}],
            ['tags', 'way', 438118537, {'level': '-0.60;-0.83', 'incline': 'down'}],
            ['tags', 'way', 438118538, {'level': '-0.83'}],
            ['tags', 'way', 685318922, {'level': '-1;-0.83', 'incline': 'up'}],
            # east bus bay platform way 708437245 (446.8-447.5 m -> level -0.80), linked 1.5 m across the kerb from
            # 6657128152 to 4358614807 on footway 56004331 (split at 4358614807 so both halves slope smoothly:
            # 447.0 -> 447.5 m = -0.83 -> -0.80, then 447.5 -> 448.0 m = -0.80 -> -0.64 to Burgweg 702992975), and the
            # 16 m south Burgweg link 702992975 -> 247434185 (448.0 -> 449.2 m = -0.64 -> -0.38) onto Bahnhofstrasse
            ['tags', 'way', 708437245, {'level': '-0.80'}],
            ['way', [4358614807, 6657128152], {'highway': 'footway', 'surface': 'asphalt', 'level': '-0.80'}],
            ['drop', 56004331],
            ['way', [4358614809, 11051423710, 702992923, 11051423709, 4358614807],
             {'highway': 'footway', 'surface': 'asphalt', 'level': '-0.83;-0.80', 'incline': 'up'}],
            ['way', [4358614807, 11051423708, 702992973, 702992975],
             {'highway': 'footway', 'surface': 'asphalt', 'level': '-0.80;-0.64', 'incline': 'up'}],
            ['way', [702992975, 247434185],
             {'highway': 'footway', 'surface': 'asphalt', 'level': '-0.64;-0.38', 'incline': 'up'}],
            # west stairs down to bus bay (terrain 450.4 -> 447.6 m = 2.8 m vs OSM step_count=9 = 1.53 m), and
            # south-west bus platform way 708437250 (448.8 m at stop -> level -0.50); split way 708437249 at
            # 6657142688 (448.5 m) into the 10.9 m approach ramp (-0.72 -> -0.50, 9.5 %) and flat -0.50 link to the bay
            ['tags', 'way', 438118540, {'level': '-0.72;0', 'incline': 'down'}],
            ['drop', 438118541],
            ['way', [4358614812, 6657142690], {'highway': 'footway', 'surface': 'asphalt', 'level': '-0.72'}],
            ['tags', 'way', 708437250, {'level': '-0.50'}],
            ['drop', 708437249],
            ['way', [6657142690, 6657142688],
             {'highway': 'footway', 'surface': 'asphalt', 'level': '-0.72;-0.50', 'incline': 'up'}],
            ['way', [6657142688, 6657142689, 6657142691],
             {'highway': 'footway', 'surface': 'asphalt', 'level': '-0.50'}],
            # station forecourt driveway ways 432737169 and 1190356778 made walkable so Bahnhofstrasse connects to
            # platform 1's ramp (way 1190356782), Burgweg footbridge and two 3-step kerb stairs (put on level 0)
            ['tags', 'way', 432737169, {'highway': 'footway', 'level': '0'}],
            ['tags', 'way', 1190356778, {'highway': 'footway', 'level': '0'}],
            ['tags', 'way', 1190356775, {'level': '0'}],
            ['tags', 'way', 1190356777, {'level': '0'}],
            ['tags', 'way', 1190356781, {'level': '0'}],
            ['tags', 'way', 1190356776, {'level': '0'}],
            ['tags', 'way', 1190356782, {'level': '0'}],
            # drop non-pedestrian Burgweg underpass (foot=no) and unrelated tracks/driveways
            ['drop', 25920697],
            ['drop', 673828585],
            ['drop', 118037930],
            ['drop', 118040018],
            ['drop', 1070761017],
            ['drop', 885131380],
            ['drop', 698180311],
        ],
        # swisstopo terrain (as above), relative to 451.0 m: Bahnhofstrasse, Lägernstrasse, north Burgweg/Stationsstrasse
        'spots': [
            [14.9, -57.7, -1.5, 'ground'],
            [-49.8, -35.1, -0.8, 'ground'],
            [-68.1, -28.3, -0.5, 'ground'],
            [58.0, -35.4, -3.9, 'ground'],
            [111.5, -61.9, -0.8, 'ground'],
            [149.4, -63.0, -0.2, 'ground'],
            [21.6, 31.9, -7.8, 'ground'],
            [11.3, 28.9, -7.6, 'ground'],
            [15.6, 21.3, -7.1, 'ground'],
            [25.5, 43.6, -8.3, 'ground'],
        ],
        'entrances': [
            ['Bahnhofstrasse (west)', -68.1, -28.3, 0],
            ['Burgweg (north underpass)', 11.3, 28.9, -1.66],
            ['Lägernstrasse (south-east)', 58.0, -35.4, -0.83],
            ['Wagenhalde (east)', 149.4, -63.0, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'winkel-am-zuerichsee': {
        'name': 'Winkel am Zürichsee',
        'origin': (8.598840, 47.297480),
        'bbox': (47.29398, 8.59384, 47.30098, 8.60384),
        'extent': (-112, -162, 68, 172),
        # Right-bank Lake Zürich station (S6/S16) on a steep hillside 10 m above Seestrasse: two side platforms 1
        # (west/lakeside, way 115548968, ~323 m) and 2 (east/hillside, way 115548953, ~273 m), linked by the central
        # Islersteig pedestrian underpass (way 129712239, tunnel=yes, layer=-1) with two staircases to each platform
        # (ways 638975737/638975738 west, 638975739/638975740 east) and 21 steps down Islersteig towards Seestrasse
        # (way 138640925). Below on Seestrasse (highway=primary, sidewalk=both) lie the two bus stops of Winkel am
        # Zürichsee, Bahnhof (8507708), linked across Seestrasse by the pedestrian underpass way 1326222949 (tunnel=yes,
        # layer=-1). OSM maps no lift and tags the station wheelchair=no.
        'uics': ['8503111', '8507708'],
        # Level 0 is the surface of side platforms 1 and 2 at the Islersteig underpass, 425.6 m above sea level:
        # swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 425.4-425.7 m on
        # platform 1 and 425.5-425.6 m on platform 2 at the stairheads (both platforms slope gently from 423.8-424.6 m
        # north to 426.1-426.5 m south, drawn flat at level 0).
        #   -1   -3.8  the Islersteig underpass west mouth (421.8 m): open clear of any canopy. Terrain reads 421.8 m
        #              at (3.0, -31.3) and (3.6, -31.2), confirmed independently by all three counted staircases meeting
        #              there: 22 steps up to platform 1 north (way 638975737: 425.4 - 3.74 = 421.66 m, 0.14 m), 22 steps
        #              up to platform 1 south (way 638975738: 425.7 - 3.74 = 421.96 m, 0.16 m), and 21 steps up from
        #              Islersteig west (way 138640925, foot at 418.0 m: 418.0 + 3.57 = 421.57 m, 0.23 m). At the open
        #              east mouth (18.1, -28.9; stair bottoms 17.2, -26.2 and 18.8, -30.9), terrain reads 423.0-423.2 m
        #              (-2.5 m = level -0.66), so underpass way 129712239 (14.0 m) rises eastwards at 9.3 % and the
        #              shorter east platform 2 staircases (ways 638975739/638975740, 6.4 and 6.1 m vs 9.0 m west) climb
        #              2.5 m to 425.6 m.
        #   -2   -9.9  Seestrasse and bus stop Winkel am Zürichsee, Bahnhof (415.7 m): terrain reads 415.8 m at the east
        #              bus stop (-27.9, -35.6), 415.7 m at the west bus stop (-40.0, -32.3) and 415.3-415.7 m on
        #              Winkelstrasse. Between -2 and -1, the foot of the 21-step stairs at (-10.8, -35.9) reads 418.0 m
        #              (-7.6 m = level -1.62).
        #   -3  -12.1  Seestrasse pedestrian underpass (way 1326222949, 413.5 m): open at both mouths, where terrain
        #              reads 413.8 m east (-22.4, -39.3) and 413.3 m west (-42.6, -35.5), reached by the 18.2 m east
        #              loop ramp (way 1326222950, 12.1 %) and the 14.8 m west ramp (way 1326222948, 13.5 %).
        'levels': {
            -3: (-12.1, 'Seestrasse underpass'),
            -2: (-9.9, 'Seestrasse'),
            -1: (-3.8, 'Underpass'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 3.8,
        'osm_edits': [
            # central Islersteig underpass rising eastwards from west mouth (-1, 421.8 m) to east mouth (-0.66, 423.1 m)
            ['tags', 'way', 129712239, {'level': '-1;-0.66', 'incline': 'up'}],
            ['tags', 'way', 1299373880, {'level': '-1'}],
            ['tags', 'way', 1246102935, {'level': '-1'}],
            ['tags', 'way', 1246102937, {'level': '-1'}],
            ['tags', 'way', 638975737, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 638975738, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 1246102938, {'level': '0'}],
            ['tags', 'way', 1246102936, {'level': '0'}],
            ['tags', 'way', 1299373881, {'level': '-0.66'}],
            ['tags', 'way', 1299373882, {'level': '-0.66'}],
            ['tags', 'way', 1299373883, {'level': '-0.66'}],
            ['tags', 'way', 638975739, {'level': '-0.66;0', 'incline': 'up'}],
            ['tags', 'way', 638975740, {'level': '-0.66;0', 'incline': 'up'}],
            ['tags', 'way', 815825866, {'level': '0'}],
            ['tags', 'way', 1299373884, {'level': '0'}],
            ['tags', 'way', 1299373885, {'level': '0'}],
            ['tags', 'way', 115548956, {'level': '0'}],
            ['tags', 'way', 1299373873, {'level': '0'}],
            # east Islersteig way 38978999 climbs 19.7 % inside AV wichtige_Treppe from east mouth (-0.66, 423.1 m) to
            # platform 2's flat loop at 1305115044 (0, 425.5 m); drop the steeper hillside continuation up to Haldenstrasse
            ['drop', 38978999],
            ['way', [1305115016, 1305115044],
             {'highway': 'steps', 'name': 'Islersteig', 'surface': 'asphalt', 'level': '-0.66;0', 'incline': 'up'}],
            # west Islersteig: 21-step stairs way 138640925 (-1.62, 418.0 m -> -1, 421.8 m); split way 115548955 into
            # flat Seestrasse entry (-2), 13.9 m approach ramp (-2 -> -1.62, 14.4 %) and stepped upper section (-1.62 ->
            # -1, 25.9 %, matching AV wichtige_Treppe x=[-2.7, 2.4] alongside way 138640925)
            ['tags', 'way', 138640925, {'level': '-1.62;-1', 'incline': 'up'}],
            ['drop', 138640926],
            ['way', [5736259759, 1520221622], {'highway': 'footway', 'level': '-1.62'}],
            ['drop', 115548955],
            ['way', [1305115071, 12270666022], {'highway': 'footway', 'name': 'Islersteig', 'level': '-2'}],
            ['way', [12270666022, 5736259759],
             {'highway': 'footway', 'name': 'Islersteig', 'level': '-2;-1.62', 'incline': 'up'}],
            ['way', [5736259759, 1430498054],
             {'highway': 'steps', 'name': 'Islersteig', 'level': '-1.62;-1', 'incline': 'up'}],
            # Seestrasse underpass (-3, 413.5 m) with east loop ramp (18.2 m, 12.1 %) and west ramp (14.8 m, 13.5 %)
            ['tags', 'way', 1326222949, {'level': '-3'}],
            ['tags', 'way', 1326222950, {'level': '-3;-2', 'incline': 'down'}],
            ['tags', 'way', 1326222948, {'level': '-3;-2', 'incline': 'down'}],
            # Seestrasse sidewalks (OSM tags sidewalk=both on highway=primary way 95160707 without separate ways) at
            # level -2 connecting both bus stops of 8507708 to Islersteig and Winkelstrasse (crossing Seestrasse via the
            # underpass rather than the primary road)
            ['way', [1305115071, [-27.9, -35.6]],
             {'highway': 'footway', 'footway': 'sidewalk', 'name': 'Seestrasse', 'level': '-2'}],
            ['drop', 39208990],
            ['way', [12270666017, 469665306, [-40.0, -32.3]],
             {'highway': 'footway', 'footway': 'sidewalk', 'name': 'Seestrasse', 'level': '-2'}],
            # keep platform 2 south path flat at level 0 inside extent; drop steep hillside/lakeside streets and distant ways
            ['tags', 'way', 115548950, {'level': '0'}],
            ['drop', 1246102934],
            ['drop', 1246102933],
            ['drop', 115548957],
            ['drop', 38978832],
            ['drop', 15242463],
            ['drop', 115548965],
            ['drop', 115548967],
            ['drop', 8425769],
            ['drop', 38978557],
            ['drop', 38979439],
            ['drop', 140294648],
            ['drop', 138640929],
            ['drop', 700305007],
            ['drop', 813850129],
            ['drop', 813850131],
            ['drop', 813850132],
            ['drop', 813919432],
        ],
        'entrances': [
            ['Seestrasse (east bus stop)', -27.9, -35.6, -2],
            ['Seestrasse / Winkelstrasse (west bus stop)', -40.0, -32.3, -2],
            ['Islersteig (platform 2)', 30.0, -26.1, 0],
            ['Bahnweg (platform 2 north)', -22.9, 70.2, 0],
            ['Platform 2 south path', 50.6, -147.2, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'winterthur-wallrueti': {
        'name': 'Winterthur Wallrüti',
        'origin': (8.760860, 47.517040),
        'bbox': (47.51354, 8.75586, 47.52054, 8.76586),
        'extent': (-105, -165, 85, 165),
        # Cut out unrelated residential driveways and footpaths in the north-east and far south-west corners.
        'extent_cut': [(25, -20, 85, 165), (-105, -165, -35, -75)],
        # Suburban halt on the Winterthur–Frauenfeld line (S8/S30): single side platform 1 (way 116236425, ~319 m),
        # with the Stofflerenweg pedestrian and cycle underpass (sidewalk way 1340577977, road way 720585011,
        # maxheight:physical=2.5, tunnel=yes, layer=-1) passing underneath platform 1, the track and Arvenweg/Eibenweg
        # at y = -45..-49. Stairs (way 116236423) descend directly from platform 1 into the open west cutting; two flat
        # step-free footpaths reach platform 1 from Guggenbühlstrasse on the west side (way 700158703 south-west and
        # way 4264047 north-west). No bus stop within 250 m; no lift.
        'uics': ['8506038'],
        # Level 0 is the surface of platform 1 at the centre and underpass, 458.2 m above sea level: swisstopo terrain
        # (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 458.1-458.2 m from y = -53 to y = 0
        # (the platform rises gently to 459.4 m at its north end and falls to 457.0 m at its south end, drawn flat at
        # level 0).
        #   -1  -3.8  the Stofflerenweg underpass (454.4 m): OSM counts no steps on way 116236423, and there is no roof
        #             over either cutting. swisstopo terrain reads BOTH open mouths directly outside AV
        #             Tunnel_Unterfuehrung_Galerie (x = 2.1..28.9): west mouth at (2, -46.8 .. 2, -49.3) reads 454.5 m
        #             (climbing linearly west at 8.0 % through 455.2 m at the foot of stairs way 116236423 at (-7.5,
        #             -48.7) up to 459.3 m on Guggenbühlstrasse), and east mouth at (23, -43.4) / (26, -44.7) reads
        #             454.3-454.4 m (climbing linearly east at 3.8-5.8 % to 456.5 m at Arvenweg, (75.6, -37.9)). Both
        #             open portals agree within 0.1 m (taken at 454.4 m, -3.8 m below platform 1, ~3.2 m below rail bed
        #             matching maxheight:physical=2.5).
        'levels': {
            -1: (-3.8, 'Underpass'),
            0: (0.0, 'Platform'),
        },
        'level_height': 3.8,
        'osm_edits': [
            # Stofflerenweg underpass sidewalk way 1340577977 at level -1 (454.4 m)
            ['tags', 'way', 1340577977, {'level': '-1'}],
            # split west cutting sidewalk way 700158699 at the foot of the platform stairs (node 12400478840, -7.5,
            # -48.7, terrain 455.2 m = level -0.79): 10.2 m lower ramp (-0.79 to -1, 7.8 %) and 51.5 m upper ramp
            # from Guggenbühlstrasse (459.3 m = +0.29 to -0.79, 8.0 %)
            ['drop', 700158699],
            ['way', [6574977586, 6976620767, 11900879502, 11900879501, 11900879500, 12400478837, 12400478838,
                     12400478839, 12400478840],
             {'highway': 'footway', 'footway': 'sidewalk', 'lit': 'yes', 'surface': 'asphalt',
              'level': '-0.79;0.29', 'incline': 'down'}],
            ['way', [12400478840, 12400478841, 12400478836],
             {'highway': 'footway', 'footway': 'sidewalk', 'lit': 'yes', 'surface': 'asphalt',
              'level': '-1;-0.79', 'incline': 'down'}],
            # platform 1 stairs (way 116236423, 8.1 m: 0 down to -0.79 = 3.0 m) and landing link to sidewalk (trim
            # dead-end stub onto non-walked service road 720585012)
            ['tags', 'way', 116236423, {'level': '-0.79;0', 'incline': 'down'}],
            ['drop', 215800009],
            ['way', [25586606, 12400478840], {'highway': 'footway', 'surface': 'paved', 'level': '-0.79'}],
            # east cutting sidewalk way 720467072 trimmed at Arvenweg intersection 7077980587 (75.6, -37.9, 456.5 m =
            # -0.45): 55.5 m gentle ramp rising from -1 (454.4 m) to -0.45 (3.8 %), plus link onto Arvenweg
            ['drop', 720467072],
            ['way', [12400478835, 12400478842, 7077980591, 7077980590, 7077980589, 7077980588, 7077980587],
             {'highway': 'footway', 'footway': 'sidewalk', 'surface': 'asphalt', 'level': '-1;-0.45', 'incline': 'up'}],
            ['tags', 'way', 1340577976, {'level': '-0.45'}],
            ['tags', 'way', 1340577975, {'level': '-0.45'}],
            # Arvenweg/Eibenweg above the east tunnel roof (457.6 m at (16.3, -51.2) -> level 0, sloping gently down
            # to 456.5 m = -0.45 at 25586610)
            ['tags', 'way', 4264064, {'level': '-0.45;0', 'incline': 'down'}],
            ['tags', 'way', 4264065, {'level': '0'}],
            ['tags', 'way', 4264066, {'level': '0'}],
            # south-west step-free path from Guggenbühlstrasse zebra crossing onto platform 1 (64.8 m, 459.4 -> 458.1 m)
            ['tags', 'way', 700158703, {'level': '0;0.29', 'incline': 'down'}],
            # Guggenbühlstrasse west crossing loop at 459.3-459.4 m (+0.29)
            ['tags', 'way', 1340574541, {'level': '0.29'}],
            ['tags', 'way', 700158698, {'level': '0.29'}],
            ['tags', 'way', 1340574540, {'level': '0.29'}],
            ['tags', 'way', 1340574543, {'level': '0.29'}],
            ['tags', 'way', 700158701, {'level': '0.29'}],
            ['tags', 'way', 1340574544, {'level': '0.29'}],
            ['tags', 'way', 608630723, {'level': '0.29'}],
            ['tags', 'way', 1340574542, {'level': '0.29'}],
            ['tags', 'way', 1246782893, {'level': '0.29'}],
            # north-west step-free path way 4264047 onto platform 1 north (459.1-459.4 m -> level 0 with platform)
            ['tags', 'way', 4264047, {'level': '0'}],
            # drop duplicate Stofflerenweg service road ways (which carry sidewalk:right=separate)
            ['drop', 720585011],
            ['drop', 720585012],
            ['drop', 800153292],
            ['drop', 24956614],
            ['drop', 1246782896],
        ],
        # swisstopo terrain (as above), relative to 458.2 m: Guggenbühlstrasse sidewalks (+1.1 m)
        'spots': [
            [-68.0, -50.0, 1.1, 'ground'],
            [-69.0, -62.0, 1.1, 'ground'],
            [-75.0, 35.0, 1.0, 'ground'],
        ],
        'entrances': [
            ['Guggenbühlstrasse / Stofflerenweg (west)', -59.2, -63.5, 0.29],
            ['Guggenbühlstrasse (north-west)', -96.1, 120.7, 0],
            ['Stofflerenweg / Arvenweg (east underpass)', 75.0, -42.5, -0.45],
            ['Eibenweg / Arvenweg (east)', 16.3, -51.2, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'glattfelden': {
        'name': 'Glattfelden',
        'origin': (8.52394, 47.54890),
        'bbox': (47.5445, 8.5170, 47.5540, 8.5305),
        'extent': (-48, -158, 52, 160),
        # Cut out the steep 22 m drop into the Glatt gorge west of Stationsweg and residential/forestry slopes east
        # of Stationsstrasse.
        'extent_cut': [(-48, -60, -18, 160), (-48, -158, -44, -60)],
        # The station on the Bülach–Eglisau line (S9): one ~295 m island platform 1/2 (relation 13386626), bus stop
        # Glattfelden, Bahnhof (8575955) along Stationsstrasse east of the tracks, and one pedestrian underpass (way
        # 120829623 + short island stub 1428953333) opening directly onto Stationsweg in the west and onto an open
        # sunken forecourt with stairs and a ramp up to Stationsstrasse and the bus stop in the east, plus stairs and
        # a 35.6 m ramp up into the island platform. OSM maps no lift.
        'uics': ['8503401', '8575955'],
        # Level 0 is the surface of island platform 1/2 at the underpass, 410.1 m above sea level: swisstopo terrain
        # (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 410.0-410.1 m across the island's middle
        # (tracks 409.5 m; the far north and south tips dip gently to 409.2-409.4 m, drawn flat on level 0) and
        # 409.4-409.7 m along Stationsstrasse and bus platform way 718934225 (snapping to level 0).
        #   -1  -3.9  the underpass (406.2 m): OSM counts no steps on its two staircases (ways 26561021 and 639089001),
        #             and the island ramp/stairs lie under roof way 718934252, but BOTH ends of the underpass open clear
        #             of cover into swisstopo terrain (confirmed against AV Tunnel_Unterfuehrung_Galerie):
        #             - West open mouth (0.6-3.4 m outside portal node 99407994, along way 26561023 to node 1126934282
        #               at (-8.8, 31.0)): dead flat 406.00 m (-4.1 m), continuing north along Stationsweg (way 97597437),
        #               which climbs smoothly at 2.1 % to 409.1 m.
        #             - East open portal (1.8 m outside portal node 1353867342 at (13.0, 23.6)): 406.50 m (-3.6 m),
        #               rising gently along the 7.5 m open passage way 26561022 to 407.00 m (-3.1 m = level -0.79) at
        #               the open east landing node 99407993 (18.3, 21.8). From there, open south ramp way 743320107
        #               (29.7 m) climbs linearly in terrain to 409.70 m (9.1 % real / 10.4 % drawn) and east stairs way
        #               26561021 (11.5 m) climb to 409.70 m.
        #             - Taking level -1 = -3.9 m (406.2 m, within 0.2-0.3 m of both open portals), the 35.6 m island
        #               ramp way 639089002 is 11.0 % (step-free).
        'levels': {
            -1: (-3.9, 'Underpass'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 3.9,
        'osm_edits': [
            # main underpass tunnel (way 120829623), island tunnel stub (way 1428953333) and west open mouth stub
            # (way 26561023) at level -1 (406.2 m)
            ['tags', 'way', 120829623, {'level': '-1'}],
            ['tags', 'way', 1428953333, {'level': '-1'}],
            ['tags', 'way', 26561023, {'level': '-1'}],
            # island stairs (way 639089001, 11.1 m) and island ramp (way 639089002, 35.6 m, 11.0 %)
            ['tags', 'way', 639089001, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 639089002, {'level': '-1;0', 'incline': 'down'}],
            # east open passage (way 26561022, 7.5 m) rising gently from portal (-1, 406.5 m) to open east landing
            # node 99407993 (407.0 m = level -0.79); east stairs (way 26561021, OSM level=-1 -> fix to -0.79;0) and
            # east open ramp (way 743320107, 29.7 m, 9.1 % real / 10.4 % drawn) up to Stationsstrasse / bus stop (0)
            ['tags', 'way', 26561022, {'level': '-1;-0.79', 'incline': 'down'}],
            ['tags', 'way', 26561021, {'level': '-0.79;0', 'incline': 'down'}],
            ['tags', 'way', 743320107, {'level': '-0.79;0', 'incline': 'down'}],
            # Stationsstrasse sidewalk and forecourt paths at level 0 (409.5-409.7 m); link bus platform way 718934225
            # directly onto sidewalk way 896535033 (1.9 m across the kerb) so the bus stop has no gap
            ['tags', 'way', 11164928, {'level': '0'}],
            ['tags', 'way', 120829625, {'level': '0'}],
            ['tags', 'way', 896535033, {'level': '0'}],
            ['tags', 'way', 718934225, {'level': '0'}],
            ['way', [6750399077, 10316207495], {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            ['way', [6750399076, 10316207494], {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            # Stationsweg west of the tracks: rises smoothly along terrain from 406.0 m (-1) at node 1126934282 to
            # 408.7 m (-0.36) at (-13.7, 137.9); split its first gentle segment from -1 to -0.92 at (-8.6, 57.4) so it
            # leaves the west mouth cleanly at -1
            ['drop', 97597437],
            ['way', [1126934282, 10848240072], {'highway': 'footway', 'level': '-1;-0.92', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [10848240072, 99407995, 291165977, 99407996],
             {'highway': 'footway', 'level': '-0.92;-0.36', 'incline': 'up', 'surface': 'asphalt'}],
            # drop the 116-step Glatt gorge hiking trail (drops 22 m west of the station) and unrelated forest/field
            # tracks outside the station
            ['drop', 1232164481],
            ['drop', 1232164484],
            ['drop', 1232164485],
            ['drop', 286053304],
            ['drop', 1166303634],
            ['drop', 720969537],
            ['drop', 38478092],
        ],
        # swisstopo terrain (as above), relative to 410.1 m: Stationsstrasse flat at 409.3-409.6 m (snaps to level 0),
        # rising gently to 410.8 m (+0.7 m) at the north edge
        'ground': [[24.8, -20.2, 0], [27.3, -6.7, 0], [34.9, 37.8, 0]],
        'spots': [[6.8, -88.2, -0.8, 'ground'], [18.7, 126.3, 0.7, 'ground']],
        'entrances': [
            ['Stationsstrasse (bus stop)', 21.5, -6.6, 0],
            ['Stationsstrasse (east stairs)', 28.7, 37.0, 0],
            ['Stationsweg (west underpass)', -8.8, 31.0, -1],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'winterthur-hegi': {
        'name': 'Winterthur Hegi',
        'origin': (8.76914, 47.50155),
        'bbox': (47.4975, 8.7625, 47.5060, 8.7760),
        'extent': (-115, -62, 124, 70),
        # Cut out unrelated Neuhegi plaza/residential paths north-west of the cycleway and industrial yards south of
        # St. Gallerstrasse.
        'extent_cut': [(-115, 22, -25, 70), (-115, -62, -32, -40), (30, -62, 124, -18)],
        # The S-Bahn station on the Winterthur–St. Gallen line (S12/S35): two ~218 m side platforms 1 (south, way
        # 37378164) and 2 (north, way 37378174) carried on bridges over the Ohrbühlstrasse road and pedestrian/cycle
        # cutting (way 51723194, tunnel=yes), bus stop Winterthur Hegi, St. Gallerstr (8510965) on both sidewalks of
        # St. Gallerstrasse south of platform 1, stairs and long gentle step-free ramps from the underpass up to both
        # platforms, and the cycle/foot bridge (way 112317463) crossing the Ohrbühlstrasse cutting alongside platform
        # 2. OSM maps no lift.
        'uics': ['8516218', '8510965'],
        # Level 0 is the surface of side platforms 1 and 2 at the underpass, 461.4 m above sea level: swisstopo
        # terrain (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads both platforms rising gently
        # ~1.2 m eastwards from 460.8-461.2 m at the west ends through 461.1-461.5 m at the underpass to 462.3-462.4 m
        # at the east ends (drawn flat on level 0; BehiG P 55).
        #   -1  -4.4  Ohrbühlstrasse pedestrian/cycle underpass (way 51723194, 48.2 m, and open south cutting way
        #             777270314): dead flat 457.00 m all along its entire length in swisstopo terrain (the tracks cross
        #             on railway bridges stripped by swissALTI3D, confirmed by AV Bruecke_Passerelle), -4.4 m below
        #             the 461.4 m platforms.
        #             - North cutting exit (way 905006552, 42.1 m): flat 457.0 m to node 7041569826 (14.2, 32.6), then
        #               rising gently to 458.00 m (-3.4 m = level -0.77) at Ohrbühlstrasse/Hofackerstrasse node
        #               660139382 (18.3, 59.0). From there, open ramp way 261777482 (54.4 m) climbs linearly to 460.8 m
        #               (level 0, 5.1 % real / 6.2 % drawn) at node 4166770055 (-5.2, 10.5), reaching platform 2 step-free
        #               via ways 1244917515, 37378124 and 1244917516.
        #             - Platform 1 ramp (way 661963756, 47.3 m, + way 1460017834, 17.2 m = 64.5 m total): climbs from
        #               457.0 m (-1) to 460.3 m (-0.25, 7.0 %) at node 11868776924 (-40.0, -22.3, connecting onto St.
        #               Gallerstrasse north footpath way 638973738) and continues at 6.4 % onto platform 1 (level 0).
        #             - Platform 1 three-flight stairs (ways 1460017839, 1460017841, 1460017837, uncounted): lower two
        #               flights climb from 457.0 m (-1) via landing way 1460017838 (-0.45) to landing way 1460017840 at
        #               460.6 m (-0.18, linked via way 1280167713 to St. Gallerstrasse north footpath at 460.6 m), and
        #               upper flight way 1460017837 climbs 0.8 m (-0.18;0) onto platform 1.
        #             - Platform 2 two-flight stairs (ways 1244917517 and 1460017835, uncounted): open terrain reads
        #               457.1 m at foot node 11573032092, 458.1-458.2 m (-0.75) on mid-landing way 1460017836, and
        #               460.9 m (level 0) at top node 6197400421.
        #             - Measurement disagreement (>0.5 m): south stairs way 835336369 carry step_count=23 (23 x 0.17 =
        #               3.91 m) against 3.10 m in swisstopo terrain between its endpoints (457.30 m at bottom node
        #               7797184599 to 460.40 m at top node 11573032093; 3.50 m from Ohrbühlstrasse path 457.00 m to
        #               St. Gallerstrasse south sidewalk 460.50 m; 0.81 m endpoint disagreement). Terrain taken (-1 to
        #               -0.20 = 3.5 m).
        'levels': {
            -1: (-4.4, 'Underpass'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 4.4,
        'osm_edits': [
            # Ohrbühlstrasse foot/cycle underpass (way 51723194) and short tunnel stubs (ways 25489337 and 25489338)
            # converted from cycleway where needed and pinned at level -1 (457.0 m)
            ['tags', 'way', 51723194, {'highway': 'footway', 'level': '-1'}],
            ['tags', 'way', 25489337, {'level': '-1'}],
            ['tags', 'way', 25489338, {'level': '-1'}],
            ['tags', 'way', 777270314, {'highway': 'footway', 'oneway': None, 'level': '-1'}],
            ['tags', 'way', 25489336, {'level': '-1'}],
            # split north cutting cycleway (way 905006552): flat at -1 (457.0 m) to node 7041569826, then gentle 3.7 %
            # rise to Ohrbühlstrasse/Hofackerstrasse crossing node 660139382 (458.0 m = -0.77)
            ['drop', 905006552],
            ['way', [660139373, 7041569826], {'highway': 'footway', 'level': '-1', 'surface': 'asphalt'}],
            ['way', [7041569826, 660139389, 9331439135, 660139382],
             {'highway': 'footway', 'level': '-1;-0.77', 'incline': 'up', 'surface': 'asphalt'}],
            ['tags', 'way', 261777468, {'level': '-0.77'}],
            # platform 2 step-free north ramp (way 261777482, 54.4 m, 5.1 % real / 6.2 % drawn) from -0.77 up to
            # cycleway level 0 (460.8 m); cycleway bridge (way 112317463) and flanking cycleway segments converted to
            # footway on level 0
            ['tags', 'way', 261777482, {'highway': 'footway', 'level': '-0.77;0', 'incline': 'up'}],
            ['tags', 'way', 23243995, {'highway': 'footway', 'level': '0'}],
            ['tags', 'way', 23243996, {'highway': 'footway', 'level': '0'}],
            ['tags', 'way', 112317463, {'highway': 'footway', 'level': '0'}],
            ['tags', 'way', 23243997, {'highway': 'footway', 'level': '0'}],
            ['tags', 'way', 1244917515, {'level': '0'}],
            ['tags', 'way', 37378124, {'level': '0'}],
            ['tags', 'way', 1244917516, {'level': '0', 'incline': None}],
            # platform 2 two-flight stairs from underpass (-1) via open mid-landing (-0.75, 458.15 m) to level 0
            ['tags', 'way', 1244917517, {'level': '-1;-0.75', 'incline': 'up'}],
            ['tags', 'way', 1460017836, {'level': '-0.75'}],
            ['tags', 'way', 1460017835, {'level': '-0.75;0', 'incline': 'up'}],
            # platform 2 east steps (way 51723197, 0.7 m kerb steps) and east path down to Hofackerstrasse crossing
            # (460.2-460.3 m = -0.25), then Hofackerstrasse sidewalk (way 1011393176) descending gently at 3.2 % to
            # Ohrbühlstrasse crossing (-0.77)
            ['tags', 'way', 51723197, {'level': '0', 'incline': None}],
            ['tags', 'way', 51723198, {'level': '-0.25;0', 'incline': 'down'}],
            ['tags', 'way', 112460803, {'highway': 'footway', 'level': '-0.25;0', 'incline': 'down'}],
            ['tags', 'way', 112460802, {'level': '-0.25'}],
            ['tags', 'way', 1011393174, {'level': '-0.25'}],
            ['tags', 'way', 261777462, {'level': '-0.25'}],
            ['tags', 'way', 1011393176, {'level': '-0.77;-0.25', 'incline': 'down'}],
            # platform 1 step-free ramp: way 661963756 (47.3 m, -1 to -0.25 = 7.0 %) + way 1460017834 (17.2 m,
            # -0.25 to 0 = 6.4 %)
            ['tags', 'way', 661963756, {'level': '-1;-0.25', 'incline': 'up'}],
            ['tags', 'way', 1460017834, {'level': '-0.25;0', 'incline': 'up'}],
            # platform 1 three-flight stairs: -1 -> -0.45 -> -0.18 (St. Gallerstrasse landing) -> 0 (platform 1)
            ['tags', 'way', 1460017839, {'level': '-1;-0.45', 'incline': 'up'}],
            ['tags', 'way', 1460017838, {'level': '-0.45'}],
            ['tags', 'way', 1460017841, {'level': '-0.45;-0.18', 'incline': 'up'}],
            ['tags', 'way', 1460017840, {'level': '-0.18'}],
            ['tags', 'way', 1280167713, {'level': '-0.18'}],
            ['tags', 'way', 1460017837, {'level': '-0.18;0', 'incline': 'up'}],
            ['tags', 'way', 1460017842, {'level': '0'}],
            # south 23-step stairs (way 835336369, terrain 457.3->460.4 m vs 3.91 m from 23 steps; terrain taken:
            # -1 to -0.20) onto St. Gallerstrasse south sidewalk
            ['tags', 'way', 835336369, {'level': '-1;-0.20', 'incline': 'up'}],
            ['tags', 'way', 1244917518, {'level': '-0.20'}],
            # St. Gallerstrasse north footpath (way 638973738) and south sidewalk (way 695869589) + west crossing
            # (ways 261777463, 1349718505-1349718508): give the gently sloping western stretches their exact measured
            # fractional levels (-0.25 at (-40,-22) -> -0.18 at (-9,-16) -> 0 at (25,-6) on the north side, and -0.20
            # at (-25,-35) -> -0.18 at (-5,-29) -> 0 at (58,-9) on the south side) so they meet the ramps and stairs
            # with zero jumps, while keeping the eastern bus-stop stretches (carrying 8510965) untagged on level 0
            ['drop', 638973738],
            ['way', [11868776924, 6197400425, 2673952758, 2673952760],
             {'highway': 'footway', 'level': '-0.25;-0.18', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [2673952760, 6694686442],
             {'highway': 'footway', 'level': '-0.18;0', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [6694686442, 6694686443, 6021479029],
             {'highway': 'footway', 'surface': 'asphalt'}],
            ['drop', 695869589],
            ['way', [277744387, 2673952757],
             {'highway': 'footway', 'level': '-0.20;-0.18', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [2673952757, 6691387599],
             {'highway': 'footway', 'level': '-0.18;0', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [6691387599, 6691387598],
             {'highway': 'footway', 'surface': 'asphalt'}],
            ['tags', 'way', 261777463, {'level': '-0.18'}],
            ['tags', 'way', 1349718505, {'level': '-0.18'}],
            ['tags', 'way', 1349718506, {'level': '-0.18'}],
            ['tags', 'way', 1349718507, {'level': '-0.18'}],
            ['tags', 'way', 1349718508, {'level': '-0.18'}],
            # flatten small kerb steps (ways 637106958, 8363272, 51723196) to level 0
            ['tags', 'way', 637106958, {'level': '0', 'incline': None}],
            ['tags', 'way', 8363272, {'level': '0', 'incline': None}],
            ['tags', 'way', 51723196, {'level': '0', 'incline': None}],
            # drop unrelated roads/cycleways outside station access
            ['drop', 4249256],
            ['drop', 4249768],
            ['drop', 531018261],
            ['drop', 753661068],
            ['drop', 905006551],
            ['drop', 914332610],
            ['drop', 914332617],
            ['drop', 914332618],
            ['drop', 1011393173],
            ['drop', 1011393178],
            ['drop', 1460019018],
            ['drop', 1460019020],
            ['drop', 112317393],
            ['drop', 112317435],
            ['drop', 804578734],
            ['drop', 1419206568],
            ['drop', 1419206570],
            ['drop', 1460019019],
        ],
        # swisstopo terrain (as above), relative to 461.4 m: eastern bus-stop stretches of St. Gallerstrasse at grade
        # (460.9-461.4 m = level 0)
        'ground': [[25.2, -5.7, 0], [57.7, -9.2, 0], [107.5, 19.9, 0], [111.6, 7.5, 0]],
        'spots': [],
        'stop_names': [
            [100.0, 5.5, 'Winterthur Hegi, St. Gallerstr (eastbound)', 'bus'],
            [41.4, -2.2, 'Winterthur Hegi, St. Gallerstr (westbound)', 'bus'],
        ],
        'entrances': [
            ['St. Gallerstrasse (west crossing)', -8.6, -16.2, -0.18],
            ['St. Gallerstrasse (east bus stops)', 107.5, 19.9, 0],
            ['Ohrbühlstrasse (north underpass)', 18.3, 59.0, -0.77],
            ['Ohrbühlstrasse (south underpass)', -3.4, -37.3, -1],
            ['Neuhegi (cycleway west)', -65.4, -8.2, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'samstagern': {
        'name': 'Samstagern',
        'origin': (8.68640, 47.19127),
        'bbox': (47.1870, 8.6800, 47.1955, 8.6930),
        'extent': (-98, -56, 94, 92),
        # Cut out the SOB depot tracks/yard south of track 3 and uphill Stollenrainweg north-east of Stationsstrasse.
        'extent_cut': [(-98, -56, -20, -10), (10, 45, 94, 92)],
        # The SOB junction station (S13/S40): side platform 1 (drawn as a line in OSM, way 122024152, ~113 m) along the
        # station building, island platform 2/3 (ways 122024122 and 168289132, ~190 m), bus stops Samstagern, Bahnhof
        # (8576126: two bays on Stationsstrasse NW of the station and a turnaround bay SE of the station), and one
        # covered pedestrian underpass (way 153854453) linking the station forecourt (stairs way 153854450 and switch-
        # back ramp way 434579863) to island platform 2/3 (ramp way 153854447). South depot stairs way 153854446 carry
        # access=no. OSM maps no lift.
        'uics': ['8503286', '8576126'],
        # Level 0 is the surface of the platforms, 629.0 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads a flat 628.8-628.9 m along platform 1, 629.0-629.2 m along
        # island platform 2/3, 628.5-628.7 m across the station forecourt and 628.3-628.6 m at the NW bus bays on
        # Stationsstrasse (snapping to level 0). East of the forecourt, Stationsstrasse falls gently to 626.8 m at
        # (44.9, -6.0) and 626.0-626.1 m at the SE bus turnaround loop (way 30119094).
        #   -1  -3.5  the covered underpass (way 153854453, 625.5 m): all accesses lie under the canopies (OSM roof
        #             153854445 and AV Unterstand), measured by OSM's step_count=19 on north stairs way 153854450
        #             (from 628.7 m at node 1664844813 down 19 x 0.17 m = 3.23 m -> 625.47 m, -3.5 m below the 629.0 m
        #             island), corroborated by AV wichtige_Treppe (two 3.0 m flights ≈ 19 treads) and a 626.9 m terrain
        #             peek at d=6.8 m near the hairpin turn of north ramp way 434579863 (28.1 m: 11.4 % real / 12.5 %
        #             drawn; AV Mauer retaining walls trace 35.0 m -> ~9.2 % real).
        #             - Island ramp repair from AV Kanton Zürich: OSM draws island ramp way 153854447 truncated at
        #               11.1 m (ending at (-9.3, 3.6), which would be 31.5 % and not step-free). AV Kanton Zürich's two
        #               parallel concrete retaining walls (Mauer [-17.1, 9.1]->[11.0, -7.3] and [-18.2, 7.4]->[9.7, -9.3])
        #               measure the exact 32.5 m ramp slot (34.1 m from tunnel axis node 1664844774 to top (10.3, -8.4),
        #               10.3 % step-free); way 153854447 is extended to (10.3, -8.4) along that centerline.
        'levels': {
            -1: (-3.5, 'Underpass'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 3.5,
        'osm_edits': [
            # trim unused south depot-yard stub of underpass way 153854453 (south stairs way 153854446 carry access=no)
            # and pin the underpass at level -1 (625.5 m)
            ['drop', 153854453],
            ['way', [1664844798, 1664844774], {'highway': 'footway', 'tunnel': 'yes', 'level': '-1', 'surface': 'concrete'}],
            # north 19-step stairs (way 153854450) and north switchback ramp (way 434579863, 28.1 m, 11.4 % real /
            # 12.5 % drawn)
            ['tags', 'way', 153854450, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 434579863, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 153854452, {'level': '0'}],
            # extend truncated island ramp way 153854447 along AV Mauer centerline (34.1 m from tunnel axis to
            # (10.3, -8.4), 10.3 % step-free) and link right onto both halves of island platform 2/3 at the ramp top
            ['drop', 153854447],
            ['node', 'island_ramp_top', 10.3, -8.4],
            ['node', 'p2_ramp_top', 11.5, -8.0],
            ['way', [1664844774, 'island_ramp_top'],
             {'highway': 'footway', 'level': '-1;0', 'incline': 'up', 'surface': 'concrete'}],
            ['way', ['island_ramp_top', 'p2_ramp_top'],
             {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            # add walkable footway along bare-line platform 1 (way 122024152) and link 3.4 m onto forecourt node
            # 1664844813 at level 0
            ['node', 'p1_mid', -23.2, 24.8],
            ['way', [1364470372, 'p1_mid', 12132152245, 1364470263, 12132152244, 12132152243, 1364470232],
             {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            ['way', [1664844813, 'p1_mid'], {'highway': 'footway', 'level': '0', 'surface': 'concrete'}],
            # make Stationsstrasse (highway=tertiary, no separate mapped sidewalks) and SE bus turnaround loop
            # (way 30119094) walkable; link both NW bus platforms (ways 148450267 and 148450596) directly onto
            # Stationsstrasse at level 0
            ['tags', 'way', 853377522, {'highway': 'unclassified', 'level': '0'}],
            ['tags', 'way', 1086021516, {'highway': 'unclassified', 'level': '0'}],
            ['tags', 'way', 148450267, {'level': '0'}],
            ['tags', 'way', 148450596, {'level': '0'}],
            ['way', [1615514424, 7960282189], {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            ['way', [1615514422, 331906597], {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            ['way', [1615519166, 7960282189], {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            ['way', [1615519169, 331906597], {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            # split Stationsstrasse east of the forecourt (way 148450849): level 0 down to forecourt (-17.4, 40.8),
            # then untagged outdoor slope down to SE bus loop way 30119094 (made walkable, oneway cleared)
            ['drop', 148450849],
            ['way', [2254651639, 7960261761, 1664844844], {'highway': 'unclassified', 'level': '0', 'surface': 'asphalt'}],
            ['way', [1664844844, 7960261768, 75410205, 331893861], {'highway': 'unclassified', 'surface': 'asphalt'}],
            ['tags', 'way', 853377541, {'highway': 'unclassified'}],
            ['tags', 'way', 30119094, {'highway': 'footway', 'oneway': None}],
            # drop unrelated roads, parking aisles and depot service ways outside station access
            ['drop', 9647578],
            ['drop', 27456982],
            ['drop', 122666198],
            ['drop', 1286785967],
            ['drop', 30119137],
            ['drop', 153869918],
            ['drop', 153869920],
            ['drop', 164761224],
            ['drop', 164761225],
            ['drop', 88020298],
            ['drop', 122024120],
            ['drop', 504832734],
            ['drop', 550729214],
            ['drop', 1086021518],
            ['drop', 1086021519],
        ],
        # swisstopo terrain (as above), relative to 629.0 m: Stationsstrasse falling gently east from 628.2 m at the
        # forecourt (-17.4, 40.8 -> 0) to 626.8 m (-2.2 m) at (44.9, -6.0) and 626.0-626.1 m (-2.9 to -3.0 m) at the
        # SE bus turnaround loop
        'ground': [[-17.4, 40.8, 0]],
        'spots': [[44.9, -6.0, -2.2, 'ground'], [61.1, -3.7, -2.9, 'ground'], [80.0, -21.2, -3.0, 'ground']],
        'stop_names': [
            [-72.6, 78.5, 'Samstagern, Bahnhof (westbound)', 'bus'],
            [-68.8, 67.4, 'Samstagern, Bahnhof (eastbound)', 'bus'],
            [59.0, 0.0, 'Samstagern, Bahnhof (south-east bay)', 'bus'],
        ],
        'entrances': [
            ['Stationsstrasse (north-west bus stops)', -61.8, 67.3, 0],
            ['Stationsstrasse (station forecourt)', -17.4, 40.8, 0],
            ['Samstagernstrasse (south-east bus bay)', 61.1, -3.7, -0.83],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'feldbach': {
        'name': 'Feldbach',
        'origin': (8.78187, 47.23879),
        'bbox': (47.2345, 8.7755, 47.2430, 8.7885),
        'extent': (-158, -68, 165, 82),
        # Cut out hillside houses/paths north of platform 3 and downhill lake-side streets south-east of Bahnhofstrasse.
        'extent_cut': [(-158, 22, 20, 82), (20, 52, 95, 82), (105, -68, 165, -20)],
        # The station on the right-bank Zürichsee line (S7): two ~320 m side platforms 2 (south, bare line way
        # 114315574) and 3 (north, polygon way 114315576), bus stops Feldbach, Bahnhof (8575971: bus bay platform
        # way 760134371 beside platform 2 and two stops on Bahnhofstrasse), the east pedestrian underpass (way
        # 120187961) with ramps and stairs up to both platforms, and the Rütigass road bridge (way 1033948130) over
        # the middle of the platforms with open stairs down to both platforms. OSM maps no lift.
        'uics': ['8503109', '8575971'],
        # Level 0 is the surface of side platforms 2 and 3, 426.6 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads a flat 426.5-426.7 m along both platforms (BehiG P 55)
        # and 425.7-426.5 m across the bus bay and Bahnhofstrasse forecourt (snapping to level 0).
        #   -1  -4.0  the east underpass (way 120187961, 422.6 m): OSM counts no steps on either staircase (ways
        #             639073953 and 639073954, both mistagged level=-1 along with ramp way 120187971), but three
        #             independent swisstopo terrain profiles converge within 0.1-0.2 m on 422.6 m:
        #             - Platform 2 stairwell (way 639073953): direct ground returns drop from 426.7 m (top) through
        #               425.3 m and 423.5 m to 422.4-422.5 m at d=13.4-15.3 m right outside the AV tunnel portal.
        #             - Platform 2 open ramp (way 120187964, 34.5 m): falls linearly at 11.2 % from 426.5 m (d=0) to
        #               424.2 m (d=20.3 m, clear of canopy) and 423.1 m at d=30.5 m (0.8 m outside AV tunnel portal),
        #               projecting to 422.7 m at d=34.5 m (11.6 % drawn, step-free).
        #             - Platform 3 open ramp (way 120187971, 30.1 m from ramp start node 1348194181): falls linearly
        #               at 12.5 % from 426.5 m (d'=0) to 424.5 m (d'=16.0 m, clear of canopy), projecting to 422.7 m at
        #               d'=30.1 m (13.3 % drawn, step-free).
        #   +1  +6.0  Rütigass bridge over the tracks (way 1033948130, 432.6 m): swisstopo terrain measures both open
        #             abutments directly (south 432.70 m, north 432.50 m) and open north stairs way 114315577 climbing
        #             smoothly from 426.5 m (platform 3) to 432.6 m; south stairs way 1033948133 drop to 428.5 m
        #             (+1.9 m = +0.32), open path way 1033948128 slopes 5.8 % to 427.6 m (+0.17), and 4-step stairs
        #             way 493513478 (0.68 m vs 0.60 m terrain) reach platform 2 at level 0.
        'levels': {
            -1: (-4.0, 'Underpass'),
            0: (0.0, 'Platforms'),
            1: (6.0, 'Rütigass bridge'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # east underpass tunnel (way 120187961) at level -1 (422.6 m), both uncounted staircases (OSM level=-1 ->
            # fix to -1;0), platform 2 ramp (way 120187964, 34.5 m, 11.6 %) and split platform 3 ramp (way 120187971:
            # 7.1 m flat top on level 0 + 30.1 m ramp at 13.3 % down to -1)
            ['tags', 'way', 120187961, {'level': '-1'}],
            ['tags', 'way', 639073953, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 639073954, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 120187964, {'level': '-1;0', 'incline': 'down'}],
            ['drop', 120187971],
            ['way', [1348194156, 1348194181], {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            ['way', [1348194181, 1348194223], {'highway': 'footway', 'level': '-1;0', 'incline': 'down', 'surface': 'asphalt'}],
            ['tags', 'way', 642513440, {'level': '0'}],
            ['tags', 'way', 642513441, {'level': '0'}],
            ['tags', 'way', 642513442, {'level': '0'}],
            # add walkable footway along bare-line platform 2 (way 114315574) and link 2.8 m onto platform 2 east
            # stairs top node 6022336223 (104.1, 40.5) so platform 2 connects directly to the stairs and bus bay
            ['node', 'p2_stairs_join', 102.3, 43.1],
            ['way', [1348194048, 11415147854, 11415147855, 9525295838, 11415147856, 9525295831, 11415147857,
                     1348194062, 11415147858, 11415147853, 11415147859, 4854025937, 11415147860, 11415147852,
                     11415147851, 11415147850, 1348194137, 'p2_stairs_join', 7908375961, 1295222842],
             {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            ['way', ['p2_stairs_join', 6022336223], {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            # forecourt, bus bay and Bahnhofstrasse bus stops (8575971) at level 0 (425.7-426.5 m): make bus bay
            # service lane (way 760134369, clearing access=no/oneway), ways 760134368, 397470420 and parking link to
            # platform 2 ramp walkable, and add 3.6 m crossing from Bahnhofstrasse sidewalk node 11018695043 to bus
            # bay entry node 75563840
            ['tags', 'way', 120187982, {'level': '0'}],
            ['tags', 'way', 642513439, {'level': '0'}],
            ['tags', 'way', 1279666735, {'level': '0'}],
            ['tags', 'way', 760134371, {'level': '0'}],
            ['tags', 'way', 760134369, {'highway': 'footway', 'access': None, 'oneway': None, 'level': '0'}],
            ['tags', 'way', 760134368, {'highway': 'footway', 'level': '0'}],
            ['tags', 'way', 397470420, {'highway': 'footway', 'level': '0'}],
            ['drop', 323996925],
            ['way', [4002639837, 1033993638, 1348194128], {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            ['tags', 'way', 25148330, {'level': '0'}],
            ['tags', 'way', 38961195, {'level': '0'}],
            ['way', [11018695043, 75563840], {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            # split Bahnhofstrasse sidewalk (way 1186318382) so its station-level stretch carrying northbound bus stop
            # 8575971 (136.0, 27.6) stays untagged on level 0 and stops at (167.9, 43.5)
            ['drop', 1186318382],
            ['way', [11018695042, 11018695043, 11018695044, 11018695045, 11018695046, 11018695047, 11018695051,
                     11018695048, 11018695049, 11809815130], {'highway': 'footway', 'surface': 'asphalt'}],
            ['tags', 'way', 1271758426, {'level': '0'}],
            # Rütigass bridge (level 1, +6.0 m = 432.6 m) and its open stairs down to platform 3 (way 114315577) and
            # platform 2 (ways 1033948133, 1033948128, 493513478, 1033948136)
            ['tags', 'way', 1033948130, {'level': '1'}],
            ['tags', 'way', 114315577, {'level': '0;1', 'incline': 'up'}],
            ['tags', 'way', 1033948135, {'level': '1'}],
            ['drop', 120187955],
            ['way', [9525295846, 1348194095, 75563554], {'highway': 'unclassified', 'level': '1', 'surface': 'asphalt'}],
            ['tags', 'way', 493491445, {'level': '1'}],
            ['tags', 'way', 1033948133, {'level': '0.32;1', 'incline': 'down'}],
            ['tags', 'way', 1033948128, {'level': '0.17;0.32', 'incline': 'up'}],
            ['tags', 'way', 493513478, {'level': '0;0.17', 'incline': 'up'}],
            ['tags', 'way', 1033948136, {'level': '0'}],
            # Alte Rütigass (way 760134370, 83.4 m, 425.7 -> 430.6 m = 0 -> +0.67, 5.9 %) + Rütigass south (way
            # 9654167, 45.7 m, 430.6 -> 432.7 m = +0.67 -> +1, 4.6 %) linking Bahnhofstrasse step-free up to the bridge
            ['tags', 'way', 760134370, {'level': '0;0.67', 'incline': 'down'}],
            ['tags', 'way', 9654167, {'level': '0.67;1', 'incline': 'up'}],
            # drop unrelated hillside/downhill roads, private driveways and dead-end stubs outside station access
            ['drop', 9828827],
            ['drop', 9828826],
            ['drop', 1149199734],
            ['drop', 847269332],
            ['drop', 493515219],
            ['drop', 9654168],
            ['drop', 25727262],
            ['drop', 25752443],
            ['drop', 37955489],
            ['drop', 120187968],
            ['drop', 324013352],
            ['drop', 1033948129],
            ['drop', 1033948131],
            ['drop', 1033948132],
            ['drop', 1033948134],
            ['drop', 847271032],
            ['drop', 1148808012],
            ['drop', 1279666731],
        ],
        # swisstopo terrain (as above), relative to 426.6 m: Bahnhofstrasse & bus bay flat on level 0 (425.7-426.5 m)
        'ground': [[118.8, 19.3, 0], [105.6, 1.1, 0], [136.0, 25.5, 0]],
        'spots': [],
        'stop_names': [
            [94.5, 22.1, 'Feldbach, Bahnhof (bus bay)', 'bus'],
            [136.0, 27.6, 'Feldbach, Bahnhof (Bahnhofstrasse north-east)', 'bus'],
            [96.7, 1.1, 'Feldbach, Bahnhof (Bahnhofstrasse south)', 'bus'],
        ],
        'entrances': [
            ['Bus bay (Feldbach, Bahnhof)', 109.8, 25.6, 0],
            ['Bahnhofstrasse (south)', 98.3, -5.2, 0],
            ['Bahnhofstrasse (north-east bus stop)', 121.9, 17.5, 0],
            ['Rütigass bridge (north)', -25.3, 10.4, 1],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'au-zh': {
        'name': 'Au ZH',
        'origin': (8.64312, 47.24705),
        'bbox': (47.2425, 8.6365, 47.2515, 8.6495),
        'extent': (-165, -92, 165, 32),
        # Cut out industrial/commercial buildings west of Bahnhofplatz and south of Seestrasse, and houses east of the
        # southbound bus bay, while keeping the full 317 m island platform, Seeweg, Bahnhofplatz and south underpass.
        'extent_cut': [(-165, -92, 60, -42), (-165, -42, -45, -6), (135, -92, 165, -30)],
        # The station on the left-bank Zürichsee line (S2/S8): one ~317 m island platform 3/4 (way 100262331, BehiG
        # P 55) on the lake side, the 67.5 m pedestrian underpass (way 49991780) running under the tracks and
        # Seestrasse from the lake-side Seeweg ramp (way 49991788) past the island stairs (way 49991781, 26 steps) and
        # island lift (node 12157691817) and the Bahnhofplatz ramp (way 49991789) up to the south-of-Seestrasse stairs
        # (way 290448192) and ramp (way 290448187), plus bus stops Au ZH, Bahnhof (8590493) on Bahnhofplatz (north-
        # bound bay way 149140222) and on Seestrasse south (southbound bay way 149140224).
        'uics': ['8503205', '8590493'],
        # Level 0 is the surface of island platform 3/4, 410.5 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads a flat 410.2-410.6 m along the platform (410.5-410.6 m
        # across the central stairs, lift and canopy; tracks 3 and 4 at 409.8 m). Bahnhofplatz and the northbound bus
        # bay sit lower at 409.6-409.7 m (-0.8 m = -0.22); Seeweg on the lake side sits at 409.0-409.1 m (-1.5 m =
        # -0.42); Seestrasse rises eastwards from 409.7 m at Bahnhofplatz to 411.6-411.8 m (+1.2 m = +0.33) at the
        # pedestrian crossing, south sidewalk and southbound bus bay.
        #   -1  -3.6  the pedestrian underpass under the tracks and Bahnhofplatz (way 49991780 north/middle, 406.9 m):
        #             - Open north/lake portal (x=84.0..85.5, y=-2.5..+1.2, right outside AV Tunnel_Unterfuehrung_Galerie
        #               edge y=-2.6): swissALTI3D returns a flat 406.9 m (-3.6 m below level 0, 1.0 m above mean Lake
        #               Zürich water level 405.93 m), climbing smoothly along the 14.5 m open AV concrete ramp slot
        #               (Mauer [82.3,-3.8..99.4,1.1]) at 14.5 % real (12.0 % along OSM leg 17.5 m) to Seeweg 409.0 m.
        #             - Measurement disagreement (>0.5 m): covered island stairs way 49991781 carry step_count=26
        #               (410.55 - 26 x 0.17 = 406.13 m = -4.4 m, 0.77 m deeper than the open 406.9 m lake portal; AV
        #               wichtige_Treppe footprint is 11.1 m long). Direct open terrain 406.9 m (-3.6 m) is taken
        #               (~14 cm risers, or a gentle ~0.8 m indoor dip under the tracks); at 406.9 m the covered
        #               Bahnhofplatz ramp way 49991789 drops 2.8 m from 409.7 m (-0.22) over its 17.5 m AV Mauer slot
        #               (16.0 % real, matching OSM wheelchair:description "Rampe von Bahnhofplatz zur Unterführung
        #               sehr steil"; 12.4 % along OSM's 22.5 m way).
        #             - Under Seestrasse (way 49991780 south leg, 40.1 m), the underpass rises gently (4.0 %) from
        #               406.9 m (-1) to 408.5 m (-2.0 m = -0.56) at the open south portal (x=76.8..77.8, right outside
        #               AV tunnel edge x=75.85), confirmed by the open 19.9 m AV south ramp slot (linear 408.5 ->
        #               411.7 m = 16.1 % real, 12.1 % along OSM's 26.5 m way 290448187, steeper than OSM's incline=10%)
        #               and open south stairs way 290448192 (AV wichtige_Treppe 6.3 m, 408.5 -> 411.8 m).
        'levels': {
            -1: (-3.6, 'Underpass'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 3.6,
        'osm_edits': [
            # island lift node 12157691817 (87.0, -11.2): fix comma-separated layer='-1,0' and fee='yes' (OSM has no
            # level tag), and add the 4.6 m level -1 corridor from underpass junction node 635034160 into the lift shaft
            ['tags', 'node', 12157691817, {'level': '-1;0', 'layer': None, 'fee': None}],
            ['way', [635034160, 12157691817], {'highway': 'footway', 'level': '-1', 'tunnel': 'yes', 'surface': 'asphalt'}],
            # split underpass way 49991780 at Bahnhofplatz ramp junction node 635034164: flat -1 (406.9 m) north under
            # the tracks, then 4.0 % climb (-1;-0.56) under Seestrasse to the south mouth (408.5 m); south tunnel stub
            # way 1267531712 at -0.56
            ['drop', 49991780],
            ['way', [635034154, 635034160, 635034164],
             {'highway': 'footway', 'level': '-1', 'tunnel': 'yes', 'surface': 'asphalt'}],
            ['way', [635034164, 2939701157],
             {'highway': 'footway', 'level': '-1;-0.56', 'incline': 'up', 'tunnel': 'yes', 'surface': 'asphalt'}],
            ['tags', 'way', 1267531712, {'level': '-0.56', 'layer': None}],
            # split lake ramp way 49991788 (OSM level=-1): 2.3 m top turn on Seeweg (-0.42), 17.5 m open ramp down to
            # -1 (12.0 % drawn / 14.5 % real), and 2.3 m flat entry into the north portal (-1)
            ['drop', 49991788],
            ['way', [635034263, 1345694592], {'highway': 'footway', 'level': '-0.42', 'surface': 'asphalt'}],
            ['way', [1345694592, 1345694546],
             {'highway': 'footway', 'level': '-1;-0.42', 'incline': 'down', 'surface': 'asphalt'}],
            ['way', [1345694546, 635034154], {'highway': 'footway', 'level': '-1', 'surface': 'asphalt'}],
            # Seeweg north of tracks flat at 409.0-409.1 m (-0.42)
            ['tags', 'way', 382243585, {'level': '-0.42'}],
            ['tags', 'way', 382243588, {'level': '-0.42'}],
            ['tags', 'way', 1267390396, {'level': '-0.42'}],
            # Bahnhofplatz ramp (way 49991789, 22.5 m: 409.7 m = -0.22 down to -1 = 406.9 m, 12.4 % drawn / 16.0 % real
            # along the 17.5 m AV Mauer slot), Bahnhofplatz forecourt and northbound bus platform way 149140222 (-0.22)
            ['tags', 'way', 49991789, {'level': '-1;-0.22', 'incline': 'down'}],
            ['tags', 'way', 945295195, {'level': '-0.22'}],
            ['tags', 'way', 149140222, {'level': '-0.22'}],
            ['tags', 'way', 642096737, {'level': '-0.22'}],
            # split Seestrasse north sidewalk way 702437692 at crossing node 6596462394 (92.9, -57.1): 4.5 % rise from
            # Bahnhofplatz (-0.22, 409.7 m) to crossing (+0.33, 411.7 m), then flat eastwards (+0.33)
            ['drop', 702437692],
            ['way', [6596466815, 6596466816, 6596462388, 6596462390, 6596462392, 6596462394],
             {'highway': 'footway', 'footway': 'sidewalk', 'level': '-0.22;0.33', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [6596462394, 6596462393, 6596466814],
             {'highway': 'footway', 'footway': 'sidewalk', 'level': '0.33', 'surface': 'asphalt'}],
            ['drop', 984905162],
            # Seestrasse crossing (way 702437693), south sidewalk (way 702437694, trimmed east of the southbound bus
            # stop so it does not meet untagged sidewalks outside the box) and southbound bus platform (way 149140224,
            # linked 1.1 m onto south sidewalk node 6596462396) all flat at 411.6-411.8 m (+0.33)
            ['tags', 'way', 702437693, {'level': '0.33'}],
            ['drop', 702437694],
            ['way', [2939701152, 6596462395, 6596462398, 6596462397, 6596462396, 9152929379],
             {'highway': 'footway', 'footway': 'sidewalk', 'level': '0.33', 'surface': 'asphalt'}],
            ['tags', 'way', 149140224, {'level': '0.33'}],
            ['way', [6596462396, 1621622146], {'highway': 'footway', 'level': '0.33', 'surface': 'asphalt'}],
            # south underpass ramp (way 290448187: -0.56 to +0.33, 12.1 % drawn / 16.1 % real over 19.9 m AV slot),
            # 2 m top link to south sidewalk (way 1267531716, +0.33), open south stairs (way 290448192, OSM layer=-1 ->
            # fix to -0.56;0.33), and path south to Riedhofstrasse (way 1267531711: 411.7 -> 413.0 m = 0.33 -> 0.69)
            ['tags', 'way', 290448187, {'level': '-0.56;0.33', 'incline': 'up'}],
            ['tags', 'way', 1267531716, {'level': '0.33', 'incline': None}],
            ['tags', 'way', 290448192, {'level': '-0.56;0.33', 'incline': 'up', 'layer': None}],
            ['tags', 'way', 1267531711, {'level': '0.33;0.69', 'incline': 'up'}],
            # drop unrelated service driveways and distant roads outside station access
            ['drop', 984905163],
            ['drop', 990533391],
            ['drop', 22330575],
            ['drop', 24598424],
            ['drop', 22329153],
            ['drop', 933170330],
            ['drop', 933170331],
            ['drop', 1267531709],
            ['drop', 1267531715],
            ['drop', 148718178],
            ['drop', 881367368],
        ],
        'ground': [[56.2, -38.5, -0.22], [92.9, -57.1, 0.33], [101.9, -0.4, -0.42]],
        'spots': [],
        'stop_names': [
            [47.0, -38.0, 'Au ZH, Bahnhof (northbound)', 'bus'],
            [118.0, -74.0, 'Au ZH, Bahnhof (southbound)', 'bus'],
        ],
        'entrances': [
            ['Bahnhofplatz (northbound bus stop)', 56.2, -38.5, -0.22],
            ['Seeweg (lake side)', 101.9, -0.4, -0.42],
            ['Seestrasse (southbound bus stop)', 101.4, -71.6, 0.33],
            ['Riedhofstrasse', 92.8, -87.0, 0.69],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'sennhof-kyburg': {
        'name': 'Sennhof-Kyburg',
        'origin': (8.760445, 47.464685),
        'bbox': (47.46119, 8.75544, 47.46819, 8.76545),
        'extent': (-135, -95, 28, 132),
        # Cut out residential apartment paths and private bike sheds south-west of Oberzelgweg: not part of the station
        'extent_cut': [(-135, -95, -35, 18), (-135, 18, -58, 60)],
        # Tösstal line station (S11/S26): two ~170 m side platforms 1 (west, way 90278169) and 2 (east, way 662714181)
        # linked by one central pedestrian underpass (way 662714167, tunnel=yes, layer=-1) with an open 48 m ramp
        # (way 662714165) and 8.9 m stairs (way 785297597) up to platform 2, an open cutting path (way 662714169) and
        # 6.5 m stairs (way 785297601) on the west side, and direct level accesses onto platform 1 from the station
        # forecourt (ways 1304462216, 1236743780). Bus stop Sennhof-Kyburg, Bahnhof (8508011) sits 155 m NW on
        # Tösstalstrasse at the foot of the station approach alley (way 947204735). OSM maps no lift.
        'uics': ['8506003', '8508011'],
        # Level 0 is the surface of side platforms 1 and 2, 484.1 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads a flat 483.9-484.2 m along platform 1 (484.1 m from
        # y = 0 to y = 68.8) and 484.0-484.1 m along platform 2 at the stairhead (10.8, 32.9) and ramp top (5.2, -27.1;
        # tracks 483.4 m, BehiG P 55).
        #   -1  -4.4  the central underpass (479.7 m): open clear of any roof at both mouths (platform roofs ways
        #             785297595 and 785297596 start north at y = 30.6 and y = 44.4; OSM counts no steps on either
        #             platform staircase):
        #             - West open mouth (-6.2, 21.8): terrain reads 479.6 m, rising linearly out west through 479.8 m
        #               at (-10.2, 22.1), 480.0 m at (-13.3, 22.3), 480.7 m at (-26.5, 25.2, -0.77) and 480.8 m at
        #               (-29.5, 25.9, -0.75), then climbing north along way 662714169 at 7.6 % to 482.9-483.0 m at
        #               (-27.2, 53.5) and (-26.7, 60.2) (-0.27).
        #             - East open mouth (10.0, 20.7, 1.0 m outside AV Tunnel_Unterfuehrung_Galerie x=[-6.1, 9.0]):
        #               terrain reads 479.7 m, confirmed along the open 48.0 m east ramp way 662714165 rising dead
        #               linearly every 8 m (479.7 -> 480.2 -> 481.0 -> 481.8 -> 482.6 -> 483.4 -> 484.1 m, 9.2 % overall)
        #               and along the open 8.9 m east stairs way 785297597 (479.9 -> 481.9 -> 484.0 m).
        #             - Both open mouths agree within 0.1 m (taken at 479.7 m, -4.4 m).
        #             - West stairs way 785297601 (6.5 m) climb openly from 480.7 m (-0.77) to 483.9-484.0 m (level 0)
        #               on the station forecourt.
        #             - Oberzelgweg stairs way 947204736 (20.9 m): terrain climbs linearly 2.50 m (480.5 -> 483.0 m,
        #               -0.82 to -0.27) against OSM step_count=10 (1.70 m at 17 cm/step; 0.80 m disagreement; terrain
        #               taken).
        'levels': {
            -1: (-4.4, 'Underpass'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 4.4,
        'osm_edits': [
            # underpass tunnel and east open junction flat at level -1 (479.7 m)
            ['tags', 'way', 662714167, {'level': '-1'}],
            ['tags', 'way', 785297599, {'level': '-1'}],
            ['tags', 'way', 785297598, {'level': '-1'}],
            # east platform 2 stairs (8.9 m, 4.4 m rise) and split 48.0 m east ramp (9.2 %) + 1.7 m flat top on P2
            ['tags', 'way', 785297597, {'level': '-1;0', 'incline': 'up'}],
            ['drop', 662714165],
            ['way', [6204030194, 6204030193],
             {'highway': 'footway', 'level': '-1;0', 'incline': 'up', 'lit': 'yes', 'surface': 'concrete'}],
            ['way', [6204030193, 6204030192],
             {'highway': 'footway', 'level': '0', 'lit': 'yes', 'surface': 'concrete'}],
            # split west cutting path way 662714169 along measured terrain: -1 at mouth (-6.2, 21.8) -> -0.77 at
            # (-26.5, 25.2, 4.8 %) -> -0.75 at (-29.5, 25.9) -> -0.25 at (-27.2, 53.5, 7.9 %) -> untagged onto alley (-26.7, 60.2)
            ['drop', 662714169],
            ['way', [6204030195, 7706971000, 7339986166],
             {'highway': 'footway', 'level': '-1;-0.77', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [7339986166, 6204030196],
             {'highway': 'footway', 'level': '-0.77;-0.75', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [6204030196, 6204030197, 8767875105],
             {'highway': 'footway', 'level': '-0.75;-0.25', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [8767875105, 7339986167],
             {'highway': 'footway', 'surface': 'asphalt'}],
            # west stairs way 785297601 (-0.77 -> 0, 3.4 m rise in 6.5 m) and flat landings
            ['tags', 'way', 785297602, {'level': '-0.77'}],
            ['tags', 'way', 785297601, {'level': '-0.77;0', 'incline': 'up'}],
            ['tags', 'way', 785297600, {'level': '0'}],
            # Oberzelgweg stairs way 947204736 (-0.90 -> -0.25, 2.5 m terrain vs 10 steps = 1.7 m)
            ['tags', 'way', 947204736, {'level': '-0.90;-0.25', 'incline': 'up'}],
            # make northern Oberzelgweg service lane walkable from Tösstalstrasse alley (-73.2, 83.1) to (-45.3, 27.6)
            ['drop', 611018315],
            ['way', [5785979739, 5785979735, 5785979733, 5785979732, 11486358960, 5785979731, 9410568238],
             {'highway': 'footway', 'name': 'Oberzelgweg', 'surface': 'asphalt'}],
            # make station forecourt service alley way 587159034 and parking aisle way 28529073 walkable (untagged
            # outdoor ground following terrain spots so Tösstalstrasse alley and forecourt are normal walks, not ramps)
            ['tags', 'way', 587159034, {'highway': 'footway'}],
            ['tags', 'way', 28529073, {'highway': 'footway'}],
            # name the unnamed Tösstalstrasse sidewalks and zebra crossing (at level -1, 479.7 m) so bus routes say
            # "along Tösstalstrasse" instead of falling back to level -1 ("through the underpass")
            ['tags', 'way', 732860567, {'name': 'Tösstalstrasse'}],
            ['tags', 'way', 732860568, {'name': 'Tösstalstrasse'}],
            ['tags', 'way', 947204737, {'name': 'Tösstalstrasse'}],
            ['tags', 'way', 1552307331, {'name': 'Tösstalstrasse'}],
            ['tags', 'way', 1552307334, {'name': 'Tösstalstrasse'}],
            ['tags', 'way', 783374543, {'name': 'Tösstalstrasse'}],
            ['tags', 'way', 947204733, {'name': 'Tösstalstrasse'}],
            # drop unrelated west industrial/residential driveways and distant tracks
            ['drop', 1020311782],
            ['drop', 1020311783],
            ['drop', 1236872911],
            ['drop', 50887351],
            ['drop', 587159037],
        ],
        # swisstopo terrain (as above), relative to 484.1 m: Tösstalstrasse alley/sidewalks, Oberzelgweg and forecourt
        'spots': [
            [-117.1, 105.1, -4.4, 'ground'],
            [-106.8, 109.9, -4.5, 'ground'],
            [-111.8, 122.2, -4.4, 'ground'],
            [-123.0, 106.2, -4.1, 'ground'],
            [-126.7, 89.0, -4.0, 'ground'],
            [-99.3, 96.2, -4.2, 'ground'],
            [-73.2, 83.1, -3.3, 'ground'],
            [-37.4, 65.1, -1.7, 'ground'],
            [-24.6, 59.2, -1.1, 'ground'],
            [-48.1, 53.4, -3.6, 'ground'],
            [-45.3, 27.6, -3.5, 'ground'],
            [-16.9, 46.4, -0.5, 'ground'],
            [-18.3, 69.8, -0.6, 'ground'],
            [-9.0, 122.6, -0.6, 'ground'],
        ],
        'entrances': [
            ['Tösstalstrasse / Bus stop (north-west)', -106.8, 109.9, -1],
            ['Tösstalstrasse (west sidewalk)', -123.0, 106.2, -1],
            ['Station forecourt (Tösstalstrasse)', -24.6, 59.2, -0.14],
            ['North footpath (along tracks)', -9.0, 122.6, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'wiesendangen': {
        'name': 'Wiesendangen',
        'origin': (8.775590, 47.525065),
        'bbox': (47.52156, 8.77059, 47.52857, 8.78059),
        'extent': (-88, -140, 108, 150),
        # Winterthur-Frauenfeld line station (S24/S30): one ~232 m island platform 2/3 (multipolygon rel 9200350, outer
        # way 81043638 with inner ramp hole way 661793441 and stair hole way 661793442), crossed by one pedestrian and
        # cycle underpass (way 81043665, 48.5 m, tunnel=yes, layer=-1) opening at grade onto the bus station
        # (Wiesendangen, Bahnhof, 8576227, on Alte Frauenfelderstrasse) in the north-west and onto a footpath along the
        # tracks to Stationsstrasse in the south-east. From the underpass a 33.2 m ramp (ways 638256327 + 757798150) and
        # 10.0 m stairs (ways 81043648 + 757798151) climb into the island, and 9.2 m stairs (ways 757798149 + 757798148)
        # climb north-west to the P+R car park (way 81043674). OSM maps no lift.
        'uics': ['8506017', '8576227'],
        # Level 0 is the surface of island platform 2/3 at its ramp and stairs, 470.5 m above sea level: swisstopo
        # terrain (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 470.4 m at the ramp top
        # (15.7, 25.3) and 470.7 m at the stairhead (39.1, 64.9), rising gently north-east along the 232 m island from
        # 469.8 m at (-60, -100) to 471.0 m at (70, 120) (drawn flat; BehiG P 55 on tracks 2 and 3).
        #   -1  -4.3  the underpass (466.2 m, midpoint of its two open mouths 0.5 m apart; OSM counts no steps on
        #             either staircase, and the platform canopy way 1307918005 lies clear of both mouths):
        #             - NW open mouth (-1.8, 74.1): terrain reads 466.0 m (-4.5 m), continuing flat onto the east bus
        #               platform (465.8 m), Alte Frauenfelderstrasse (465.7 m) and west bus platform (465.4-465.6 m),
        #               then rising gently NE along Alte Frauenfelderstrasse to 467.4 m at (34.7, 146.9).
        #             - SE open mouth (40.0, 49.6, AV Tunnel_Unterfuehrung_Galerie ends at x = 40.9): terrain reads
        #               466.6 m at (41.7, 48.6) and 466.5 m at (45.0, 46.6) (-4.0 m), then falls gently NE along the SE
        #               footpath to 464.6 m at (67.8, 78.2) and 464.2 m at Stationsstrasse (100.1, 143.3).
        #             - Island ramp (ways 638256327 + 757798150, 10.3 + 22.9 = 33.2 m): 4.3 m rise = 13.0 % (step-free;
        #               phone-check).
        #             - NW parking stairs (ways 757798149 + 757798148, 1.7 + 7.5 = 9.2 m) climb to the P+R lot at
        #               469.9 m (-0.6 m, snapped to level 0; aisle way 81043674 falls gently to 467.4 m on Alte
        #               Frauenfelderstrasse).
        'levels': {
            -1: (-4.3, 'Underpass'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 4.3,
        'osm_edits': [
            # underpass tunnel and short stub approaches flat at level -1 (466.2 m)
            ['tags', 'way', 81043665, {'level': '-1'}],
            ['tags', 'way', 757798152, {'level': '-1'}],
            ['tags', 'way', 34869560, {'level': '-1'}],
            # combine split island ramp (10.3 m tunnel way 638256327 + 22.9 m open way 757798150 = 33.2 m, 13.0 %);
            # omit intermediate node 7077115807 which is shared with inner platform hole way 661793441 (would force level 0)
            ['drop', 638256327],
            ['drop', 757798150],
            ['way', [944674925, 6015594340],
             {'highway': 'footway', 'level': '-1;0', 'incline': 'up', 'surface': 'asphalt'}],
            # combine split island stairs (1.7 m tunnel way 81043648 + 8.3 m open way 757798151 = 10.0 m);
            # omit intermediate node 7077115809 shared with inner platform hole way 661793442 (would force level 0)
            ['drop', 81043648],
            ['drop', 757798151],
            ['way', [7077115808, 944674984],
             {'highway': 'steps', 'level': '-1;0', 'incline': 'up', 'ramp': 'no'}],
            # combine split NW parking stairs (1.7 m tunnel way 757798149 + 7.5 m open way 757798148 = 9.2 m)
            ['drop', 757798149],
            ['drop', 757798148],
            ['way', [7077115805, 944675068],
             {'highway': 'steps', 'level': '-1;0', 'incline': 'up'}],
            # make NW P+R parking aisle walkable from the stair path (21.8, 75.7) north to Alte Frauenfelderstrasse
            # (34.7, 146.9), leaving out its south dead-end stub
            ['drop', 81043674],
            ['way', [944674865, 1223047778, 11523635241, 11523635240, 11523635238, 11523635237, 11523635239,
                     11523635236, 11523635234, 1223048283, 11523635235, 11523635242, 11523635243, 11523635233,
                     11523635244, 7077115801, 11523635246, 11523635245, 11523635247, 944674900, 11523635248,
                     11523635250, 11523635251, 7077115800, 11523635249, 11523635252, 11523635253, 944675037],
             {'highway': 'footway', 'surface': 'asphalt'}],
            # name unnamed Alte Frauenfelderstrasse bus-area footpaths at level -1 so bus routes say "along Alte
            # Frauenfelderstrasse" rather than falling back to level -1 ("through the underpass")
            ['tags', 'way', 81043658, {'name': 'Alte Frauenfelderstrasse'}],
            ['tags', 'way', 687132262, {'name': 'Alte Frauenfelderstrasse'}],
            ['tags', 'way', 173343851, {'name': 'Alte Frauenfelderstrasse'}],
            ['tags', 'way', 173343859, {'name': 'Alte Frauenfelderstrasse'}],
            # drop surrounding agricultural/field tracks and spurs onto them
            ['drop', 34869562],
            ['drop', 81043651],
            ['drop', 173343862],
            ['drop', 81043672],
            ['drop', 106245496],
            ['drop', 133954069],
            ['drop', 137122150],
            ['drop', 1240309541],
            ['drop', 1240309542],
        ],
        # swisstopo terrain (as above), relative to 470.5 m: bus station on Alte Frauenfelderstrasse, NW P+R, SE path
        'spots': [
            [-1.8, 74.1, -4.5, 'ground'],
            [-8.0, 77.7, -4.7, 'ground'],
            [-1.7, 86.8, -4.7, 'ground'],
            [-15.9, 66.2, -4.9, 'ground'],
            [-14.9, 85.0, -4.9, 'ground'],
            [-27.7, 66.6, -5.1, 'ground'],
            [-22.9, 64.8, -5.0, 'ground'],
            [-11.7, 81.6, -4.8, 'ground'],
            [-7.3, 88.2, -4.7, 'ground'],
            [4.9, 100.0, -4.5, 'ground'],
            [15.0, 125.9, -4.1, 'ground'],
            [34.7, 146.9, -3.1, 'ground'],
            [11.5, 80.2, -0.6, 'ground'],
            [21.8, 75.7, -0.6, 'ground'],
            [32.0, 92.9, -0.5, 'ground'],
            [28.7, 113.6, -1.0, 'ground'],
            [38.4, 133.6, -2.3, 'ground'],
            [40.0, 49.6, -4.0, 'ground'],
            [45.0, 46.6, -4.0, 'ground'],
            [57.6, 62.9, -5.4, 'ground'],
            [67.8, 78.2, -5.9, 'ground'],
            [89.6, 125.1, -5.3, 'ground'],
            [100.1, 143.3, -6.3, 'ground'],
        ],
        'entrances': [
            ['Bus station / Alte Frauenfelderstrasse', -8.0, 77.7, -1],
            ['South-east underpass', 45.0, 46.6, -1],
            ['Stationsstrasse (south-east path)', 100.1, 143.3, -1.45],
            ['P+R car park (north-west)', 21.8, 75.7, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'niederweningen-dorf': {
        'name': 'Niederweningen Dorf',
        'origin': (8.381750, 47.505700),
        'bbox': (47.5022, 8.37675, 47.5092, 8.38675),
        'extent': (-168, -68, 162, 102),
        # Wehntal line station (S15): one ~318 m single side platform 1 on the north side of the single track (way
        # 118040024, untagged ref in OSM), reached flat from Alte Stationsstrasse (way 685318928) via six short
        # footpaths (ways 167015013, 405005070, 405005069, 405005068, 405005067, 240008921) and from Surbsteig (way
        # 167015037) at the east end. Just west of the platform, a pedestrian and cycle underpass (way 449131149,
        # 6.3 m, tunnel=yes, layer=-1) links Alte Dorfstrasse in the south to Alte Stationsstrasse in the north via
        # two concrete stair cuttings (ways 23218924 and 449131150). No bus stop lies within 250 m (8581673 is 281 m
        # NW). OSM maps no lift; platform 1 is step-free from Alte Stationsstrasse and Surbsteig on the north side,
        # stairs-only from Alte Dorfstrasse in the south.
        'uics': ['8503318'],
        # Level 0 is the surface of side platform 1, 452.9 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 453.0 m along the west and middle of platform 1 and 452.7 m
        # at its east end (BehiG P 55 on track 1), 452.1-452.6 m along Alte Stationsstrasse, 452.6-452.8 m on Alte
        # Dorfstrasse, and 451.8-452.2 m along Surbsteig.
        #   -1  -3.4  the west pedestrian and cycle underpass (449.5 m, ~3.0 m below rail bed 452.5 m): both 3.8 m wide
        #             open concrete cuttings directly outside AV Tunnel_Unterfuehrung_Galerie (x=[-153.7, -149.9],
        #             y=[52.6, 60.6]) were measured on a 0.5 m grid in swisstopo terrain:
        #             - South open portal (-152.5, 52.5): 449.50 m (linear cutting 452.6 -> 449.50 m over 14.8 m).
        #             - North open portal (-151.6, 60.5): 449.60 m (linear cutting 449.60 -> 452.30 m over 12.1 m).
        #             - Both open portals agree to 0.10 m (taken at 449.5 m, -3.4 m).
        #             - Disagreement (> 0.5 m; phone-check): OSM tags step_count=28 on BOTH ways 23218924 (south,
        #               14.8 m) and 449131150 (north, 12.1 m) = 4.76 m each vs 3.05 m south / 2.75 m north in terrain
        #               (1.71-2.01 m disagreement; likely 14 + 14 = 28 steps total copied onto both halves when the
        #               underpass was split in 2016; terrain floor 449.55 m taken). OSM also tags ramp:wheelchair=yes
        #               on both stair ways (20.6 % / 22.7 %: bicycle/stroller runnels, not wheelchair ramps; kept as
        #               stairs, phone-check).
        'levels': {
            -1: (-3.4, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 3.4,
        'osm_edits': [
            # platform 1 and its platform_edge lack ref in OSM (only one track/platform, BehiG track 1)
            ['tags', 'way', 118040024, {'ref': '1'}],
            ['tags', 'way', 1190185359, {'ref': '1'}],
            # west underpass tunnel at level -1 (449.5 m) and both stair cuttings (-1 <-> 0; clear duplicated
            # step_count=28 and bogus ramp:wheelchair=yes)
            ['tags', 'way', 449131149, {'level': '-1'}],
            ['tags', 'way', 23218924, {'level': '0;-1', 'incline': 'down', 'step_count': None, 'ramp:wheelchair': None}],
            ['tags', 'way', 449131150, {'level': '-1;0', 'incline': 'up', 'step_count': None, 'ramp:wheelchair': None}],
            # drop unrelated surrounding paths and field tracks away from the station
            ['drop', 1055429037],
            ['drop', 239360464],
            ['drop', 406842238],
            ['drop', 1047212521],
            ['drop', 1050091424],
            ['drop', 406842239],
            ['drop', 167015011],
            ['drop', 673839554],
            ['drop', 695937479],
            ['drop', 673837401],
            ['drop', 32210272],
            ['drop', 1084618891],
            ['drop', 1084618892],
            ['drop', 1084618893],
        ],
        'entrances': [
            ['Alte Stationsstrasse (north)', -108.3, 55.5, 0],
            ['Alte Dorfstrasse (south underpass)', -153.3, 35.7, 0],
            ['Alte Stationsstrasse (west underpass)', -149.5, 80.5, 0],
            ['Surbsteig (east)', 150.2, -51.8, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'rikon': {
        'name': 'Rikon',
        'origin': (8.796815, 47.444700),
        'bbox': (47.4412, 8.79181, 47.4482, 8.80182),
        'extent': (-105, -82, 112, 82),
        # Tösstal line station (S11/S26): two ~170 m side platforms 1 (north, way 104640748) and 2 (south, way
        # 236590471) linked by a covered central pedestrian underpass (way 662842830, 15.4 m, tunnel=yes, layer=-1)
        # with two counted 27-step staircases (ways 639112540 north and 639112536 south), and step-free at both ends
        # by barrier-controlled level crossings (NW cycleway/footway way 230516308 and SE Neschwilerstrasse way
        # 921628282) linked along the south side by track way 662842757. Bus stop Rikon im Tösstal, Bahnhof (8580793)
        # sits on Tösstalstrasse north of platform 1, reached via the repaired forecourt footpath (way 639112534) and
        # the existing zebra crossing (ways 1321676867-1321676870) west of the station. OSM maps no lift.
        'uics': ['8506005', '8580793'],
        # Level 0 is the surface of side platforms 1 and 2 at the stairheads, 513.2 m above sea level: swisstopo
        # terrain (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 513.2 m at P1 stairhead
        # (-7.3, 11.6) and 513.1 m at P2 stairhead (-40.9, 17.2), rising gently SE along the 170 m platforms
        # (513.0 -> 514.3 m on P1, 512.9 -> 513.6 m on P2; drawn flat; BehiG P 55 on tracks 1 and 2). Tösstalstrasse
        # lies 1.2-1.4 m below platform 1 (511.8-512.1 m), reached down the gentle 5.4 % forecourt path (513.0 ->
        # 512.5 -> 512.1 m).
        #   -1  -4.6  the covered central underpass (508.6 m): measured independently by BOTH counted 27-step
        #             staircases in OSM (17 cm a step, agreeing to 0.10 m):
        #             - South stairs way 639112536 (step_count=27, 14.9 m, covered=yes): 513.1 - 27*0.17 = 508.51 m.
        #             - North stairs way 639112540 (step_count=27, 18.3 m): 513.2 - 27*0.17 = 508.61 m.
        'levels': {
            -1: (-4.6, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.6,
        'osm_edits': [
            # central underpass tunnel flat at level -1 (508.6 m) and both 27-step staircases (-1 -> 0)
            ['tags', 'way', 662842830, {'level': '-1'}],
            ['tags', 'way', 639112536, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 639112540, {'level': '-1;0', 'incline': 'up'}],
            # OSM topology fix (phone-check): way 639112534 is the ground-level station forecourt footpath beside the
            # station building out to Tösstalstrasse sidewalk (terrain 513.0 -> 512.5 -> 512.1 m, 5.4 %, clear of AV
            # tunnel and stairs), but OSM snapped its south end to underpass node 6022652322 (-19.9, 22.1) instead of
            # platform 1 corner node 6204993005 (-18.9, 21.1), 1.4 m away. Re-anchor to 6204993005 on level 0.
            ['drop', 639112534],
            ['way', [6204993005, 6022652323, 7114575120],
             {'highway': 'footway', 'surface': 'asphalt'}],
            # NW barrier-controlled level crossing (way 230516308, highway=cycleway + foot=yes): make walkable
            ['tags', 'way', 230516308, {'highway': 'footway'}],
            # SE barrier-controlled level crossing on Neschwilerstrasse (way 921628282, highway=tertiary, sidewalk=right):
            # make walkable between platform 1's SE approach (106.1, -65.3) and south track way 168649251 (97.2, -76.7)
            ['drop', 921628282],
            ['way', [1218761709, 307817573, 427963926, 259795332],
             {'highway': 'footway', 'name': 'Neschwilerstrasse', 'surface': 'asphalt'}],
            # Tösstalstrasse north sidewalk: OSM maps it only west of (-59.5, 65.6) (way 715189614), leaving the
            # northbound bus edge of 8580793 at (-1.9, 45.3) with no north-side path (it would otherwise tie across the
            # primary road to the south sidewalk). Continue the north sidewalk parallel to Tösstalstrasse from
            # 6721954269 (-59.5, 65.6) to (-1.9, 45.3), and add a short south bus-bay stub from south sidewalk node
            # 7114575117 (-4.7, 33.5) to (-4.9, 37.8) so the south-east bus edge (-4.9, 39.8) ties on the south side
            # rather than across the road (phone-check; OSM node 7114575116 also carries a fixme).
            ['node', 'toss_n1', -26.5, 54.4],
            ['node', 'toss_n2', -10.8, 49.0],
            ['node', 'toss_n_bus', -1.9, 45.3],
            ['way', [6721954269, 'toss_n1', 'toss_n2', 'toss_n_bus'],
             {'highway': 'footway', 'footway': 'sidewalk', 'name': 'Tösstalstrasse', 'surface': 'asphalt'}],
            ['node', 'toss_s_bus', -4.9, 37.8],
            ['way', [7114575117, 'toss_s_bus'],
             {'highway': 'footway', 'footway': 'sidewalk', 'name': 'Tösstalstrasse', 'surface': 'asphalt'}],
            # name the Tösstalstrasse south sidewalk and zebra crossing
            ['tags', 'way', 761479754, {'name': 'Tösstalstrasse'}],
            ['tags', 'way', 715189614, {'name': 'Tösstalstrasse'}],
            # drop unrelated surrounding side streets/tracks outside the station
            ['drop', 34546050],
            ['drop', 34755282],
            ['drop', 35726713],
            ['drop', 35735207],
            ['drop', 100495145],
            ['drop', 103635425],
        ],
        # swisstopo terrain (as above), relative to 513.2 m: Tösstalstrasse sidewalks, forecourt and NW/SE crossings
        'spots': [
            [-13.7, 30.6, -0.7, 'ground'],
            [-10.4, 35.7, -1.1, 'ground'],
            [-4.7, 33.5, -1.3, 'ground'],
            [-1.9, 45.3, -1.2, 'ground'],
            [-26.5, 54.4, -1.3, 'ground'],
            [-59.5, 65.6, -1.2, 'ground'],
            [-71.3, 63.7, -1.2, 'ground'],
            [-81.7, 58.8, -1.0, 'ground'],
            [-89.5, 46.7, -0.9, 'ground'],
            [-43.1, 12.3, -0.5, 'ground'],
            [4.6, -12.8, -0.2, 'ground'],
            [71.6, -57.6, 0.4, 'ground'],
            [106.1, -65.3, 0.9, 'ground'],
            [97.2, -76.7, 1.2, 'ground'],
        ],
        'entrances': [
            ['Tösstalstrasse / Bus stop (forecourt)', -10.4, 35.7, -0.13],
            ['Tösstalstrasse (north sidewalk)', -1.9, 45.3, -0.16],
            ['South side (along tracks)', -43.1, 12.3, 0],
            ['Neschwilerstrasse (south-east crossing)', 106.1, -65.3, 0.07],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'dachsen': {
        'name': 'Dachsen',
        'origin': (8.613675, 47.667050),
        'bbox': (47.66355, 8.60867, 47.67055, 8.61868),
        'extent': (-75, -100, 96, 102),
        # Winterthur-Schaffhausen line station (S12/S24/S33): two ~220 m side platforms 1 (east, way 116950941) and 2
        # (west, way 116950942) running NW-SE, crossed beneath by the Hindergartenstrasse road-and-sidewalk underpass
        # (way 86300409, 35.4 m, tunnel=yes, layer=-1, maxheight=2.9, sidewalk=right). On the east side, Bahnhofstrasse
        # and the station forecourt meet platform 1 at grade (with 16 steps way 639052281 shortcutting from
        # Hindergartenstrasse up to the forecourt), and bus stop Dachsen, Bahnhof (8573455) has two edges on
        # Bahnhofstrasse / forecourt plus a third edge on Dorfstrasse (way 40122803). On the west side, Püntenweg
        # (way 40123594) and path way 386068479 climb step-free from the west mouth to platform 2, with 15 steps
        # (way 481381339) as a shortcut. OSM maps no lift.
        'uics': ['8506049', '8573455'],
        # Level 0 is the surface of side platforms 1 and 2, 394.6 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads a flat 394.4-394.6 m along both 220 m platforms
        # (BehiG P 55 on tracks 1 and 2).
        #   -1  -6.2  Hindergartenstrasse west underpass mouth (388.4 m): open terrain reads 388.4 m at (-14.0, 4.4),
        #             388.3 m at (-16.0, 2.9) and 388.3 m at the Püntenweg junction (-19.5, 0.3).
        #             - Underpass tunnel way 86300409 (35.4 m) climbs eastwards at 7.1 % from 388.4 m (-1) to 390.9 m
        #               (-0.60) at east portal (14.3, 25.6), projected along the dead-linear 9.1 % open east cutting of
        #               way 86300411 (391.2 m at (17.0, 27.6) -> 391.8 m at (23.3, 31.9) -> 392.5 m at (29.2, 35.8) ->
        #               393.4 m at Bahnhofstrasse (36.7, 41.5)).
        #             - Both counted staircases agree with swisstopo terrain to 0.08-0.15 m:
        #               * East 16-step stairs way 639052281 (13.2 m): terrain 391.8 -> 394.6 m = 2.80 m (-0.45 -> 0) vs
        #                 16 * 0.17 = 2.72 m (0.08 m agreement).
        #               * West 15-step stairs way 481381339 (7.6 m): terrain 392.2 -> 394.6 m = 2.40 m (-0.39 -> 0) vs
        #                 15 * 0.17 = 2.55 m (0.15 m agreement).
        #             - West step-free ramp: Püntenweg climbs linearly 388.3 -> 392.2 m over 42.2 m (9.2 %), then path
        #               way 386068479 climbs 392.3 -> 394.5 m over 38.9 m (5.9 %) onto platform 2.
        'levels': {
            -1: (-6.2, 'Underpass'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 6.2,
        'osm_edits': [
            # make platform 1 explicitly area=yes
            ['tags', 'way', 116950941, {'area': 'yes'}],
            # Hindergartenstrasse underpass tunnel (highway=residential, tunnel=yes, sidewalk=right): the builder skips
            # ROAD_HIGHWAYS in tunnels, so mark as footway; climbs 7.1 % eastwards from west mouth (-1, 388.4 m) to
            # east portal (-0.60, 390.9 m)
            ['tags', 'way', 86300409, {'highway': 'footway', 'level': '-1;-0.60', 'incline': 'up'}],
            # East open approach of Hindergartenstrasse (way 86300411, 27.5 m, real 9.1 % in terrain): split at stair
            # foot node 6022105882 (-0.45, 391.8 m) so it does not snap Bahnhofstrasse (36.7, 41.5, 393.4 m = -0.19)
            # up to 0 and distort the slope to 14 %
            ['drop', 86300411],
            ['way', [1001983354, 6022105882],
             {'highway': 'footway', 'name': 'Hindergartenstrasse', 'level': '-0.60;-0.45', 'incline': 'up',
              'surface': 'asphalt'}],
            ['way', [6022105882, 6504346601, 482849286],
             {'highway': 'footway', 'name': 'Hindergartenstrasse', 'level': '-0.45;-0.19', 'incline': 'up',
              'surface': 'asphalt'}],
            # Pin Bahnhofstrasse approaches to the east cutting junction (482849286 at 393.4 m = -0.19): way 952034076
            # (31.3 m south to forecourt, 3.8 %) and way 40122773 (50.6 m north-east to Dorfstrasse, 2.3 %)
            ['tags', 'way', 952034076, {'level': '-0.19;0', 'incline': 'up'}],
            ['tags', 'way', 40122773, {'level': '0;-0.19', 'incline': 'down'}],
            # East 16-step stairs (-0.45 -> 0, 2.80 m terrain vs 2.72 m step count)
            ['tags', 'way', 639052281, {'level': '-0.45;0', 'incline': 'up'}],
            # West 15-step stairs: OSM tags incline=down and level=-1 backwards; nodes go UP from Püntenweg (392.2 m,
            # -0.39) to platform 2 (394.6 m, 0; 2.40 m terrain vs 2.55 m step count)
            ['tags', 'way', 481381339, {'level': '-0.39;0', 'incline': 'up'}],
            # Kerb steps on platform 1 (ways 642485731, 642485732) and the flat station forecourt ways beside them
            # (394.3-394.6 m = level 0): pin forecourt at level 0 so the cutting down on Hindergartenstrasse never
            # pulls it down; give kerb steps step_count=2 (0.34 m) and drop dangling stub way 642485734
            ['tags', 'way', 642485731, {'level': '0', 'step_count': '2'}],
            ['tags', 'way', 642485732, {'level': '0', 'step_count': '2'}],
            ['tags', 'way', 481381342, {'level': '0'}],
            ['tags', 'way', 952034079, {'level': '0'}],
            ['tags', 'way', 642485729, {'level': '0'}],
            ['tags', 'way', 642485730, {'level': '0'}],
            ['drop', 642485734],
            # Clip Püntenweg (way 40123594) to the station stretch: -1 at west mouth (-19.5, 0.3, 388.4 m) rising
            # linearly 9.0 % to -0.39 at stair foot (6.1, -33.3, 392.2 m) and flat 0.9 m to ramp junction (6.7, -33.9)
            ['drop', 40123594],
            ['way', [482874384, 4743199623],
             {'highway': 'footway', 'name': 'Püntenweg', 'level': '-1;-0.39', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [4743199623, 3894131966],
             {'highway': 'footway', 'name': 'Püntenweg', 'level': '-0.39', 'surface': 'asphalt'}],
            # Clip platform 2 ramp path (way 386068479) cleanly onto platform 2: -0.39 -> 0 over 38.9 m (6.2 %)
            ['drop', 386068479],
            ['way', [3894131966, 11266785156, 3894131965, 11266785155],
             {'highway': 'footway', 'level': '-0.39;0', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [11266785155, 3894131964],
             {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            # Make station forecourt turnaround service roads walkable (connect Bahnhofstrasse & bus edges to P1)
            ['tags', 'way', 944545926, {'highway': 'footway', 'name': 'Bahnhofstrasse'}],
            ['tags', 'way', 944545927, {'highway': 'footway', 'name': 'Bahnhofstrasse'}],
            ['tags', 'way', 952007234, {'highway': 'footway', 'name': 'Bahnhofstrasse'}],
            # Make short Dorfstrasse stretch walkable so the third ATLAS bus edge of 8573455 at (84.3, 61.9) connects
            # cleanly to Bahnhofstrasse (79.3, 68.2)
            ['tags', 'way', 40122803, {'highway': 'footway'}],
            # Clip Bahnhofstrasse SE (way 857934628) at the station forecourt south entrance (43.0, -14.9) and clip
            # north footpath (way 952034078) at the platform 1 ramp link (0.7, 25.0)
            ['drop', 857934628],
            ['way', [984030943, 8744888263, 8798273767, 4743199627],
             {'highway': 'residential', 'name': 'Bahnhofstrasse', 'surface': 'asphalt'}],
            ['drop', 952034078],
            ['way', [8811963125, 10125043229],
             {'highway': 'footway', 'surface': 'asphalt'}],
            # Drop surrounding residential streets and park paths outside the station
            ['drop', 24584821],
            ['drop', 78223776],
            ['drop', 969562573],
            ['drop', 1489193478],
            ['drop', 952034077],
            ['drop', 916149071],
            ['drop', 916149081],
            ['drop', 969562572],
            ['drop', 1382926808],
            ['drop', 1574164550],
            ['drop', 116950940],
        ],
        # swisstopo terrain (as above), relative to 394.6 m: west Hindergartenstrasse, Bahnhofstrasse & Dorfstrasse
        # (the east Hindergartenstrasse cutting and Püntenweg/P2 ramp are pinned explicitly by level tags above)
        'spots': [
            [-67.5, -36.0, -5.8, 'ground'],
            [-19.5, 0.3, -6.3, 'ground'],
            [36.7, 41.5, -1.2, 'ground'],
            [35.1, 23.9, -1.5, 'ground'],
            [36.2, 10.4, -1.0, 'ground'],
            [38.7, -0.6, -0.8, 'ground'],
            [43.0, -14.9, -0.4, 'ground'],
            [28.2, 4.6, -0.7, 'ground'],
            [61.3, 59.3, 0.5, 'ground'],
            [79.3, 68.2, 0.5, 'ground'],
            [83.8, 58.4, 0.5, 'ground'],
        ],
        'entrances': [
            ['Bahnhofstrasse / Bus stop', 34.7, -3.7, 0],
            ['Hindergartenstrasse (west underpass)', -19.5, 0.3, -1],
            ['Hindergartenstrasse / Bahnhofstrasse (east)', 36.7, 41.5, -0.19],
            ['Dorfstrasse (north-east bus stop)', 83.8, 58.4, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'burghalden': {
        'name': 'Burghalden',
        'origin': (8.692600, 47.208670),
        'bbox': (47.20517, 8.6876, 47.21217, 8.6976),
        'extent': (-72, -76, 88, 78),
        # SOB Wädenswil-Einsiedeln line station (S13): two side platforms 1 (SE, 202 m, OSM line way 121900468) and 2
        # (NW, 119 m, OSM line way 121900465) whose outlines come from AV Kanton Zürich (Art "Bahnsteig", named from
        # SBB BehiG kerbs via station3d_av.py --platforms). One pedestrian underpass (way 44786587, 32.1 m, tunnel=yes,
        # layer=-1) runs beneath both tracks from Haberächerliweg (SE) to Feldstrasse stairs (NW, way 153663761),
        # serving platform 1 by a lift (node 12233585108), 9.9 m stairs (way 153663767) and a 31.9 m ramp (ways
        # 153663758 + 44786588), and platform 2 by 10.2 m stairs (way 25798232) and a 45.4 m ramp (ways 153955587 +
        # 153663764). Burghaldenstrasse (living_street) runs flat beside platform 1; no bus stop lies within 200 m.
        'uics': ['8503287'],
        # Level 0 is the surface of side platforms 1 and 2 at the underpass, 529.8 m above sea level: swisstopo terrain
        # (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 529.7-529.9 m along platform 1 (531.2 m
        # far SW) and 529.8-530.1 m along platform 2 (529.2 m far NE; drawn flat; BehiG P 55 on tracks 1 and 2).
        # Burghaldenstrasse sits flat at 529.2-529.4 m (-0.4 to -0.6 m) and Feldstrasse at 530.1-530.3 m (+0.3 to
        # +0.5 m).
        #   -1  -4.9  the underpass at the lift and platform 1 junctions (524.9 m; OSM counts no steps on any
        #             staircase): four independent open terrain profiles agree to 0.1-0.2 m:
        #             - SE open mouth (6.9, -23.3): 524.6 m, flat across way 44786589 to Haberächerliweg (13.5, -31.1)
        #               at 524.4 m (-5.4 m); west Haberächerliweg rises linearly 524.4 -> 527.0 -> 529.3 m over 37.9 m
        #               (12.9 %) up to Burghaldenstrasse (-22.9, -41.5).
        #             - NW open mouth (-14.5, 0.5): 526.1 m (-3.7 m = -0.76), climbing NW stairs way 153663761 (22.9 m,
        #               3 AV flights) to Feldstrasse (530.3 m).
        #             - Underpass way 44786587 rises gently NW at 5.0 % (524.6 -> 526.1 m over 32.1 m), giving
        #               524.9-525.0 m (-1) at the lift (1.0, -16.7) and P1 (-0.4, -15.2) junctions, and 526.0 m (-0.78)
        #               at the P2 junction (-12.7, -1.6).
        #             - P1 open ramp trough (cross-section +1.5 m NW): dead linear 526.4 -> 527.0 -> 527.7 -> 528.3 ->
        #               529.0 -> 529.5 m; combined with the 9.6 m tunnel leg (31.9 m total) gives 4.9 m / 31.9 m =
        #               15.4 % (14.1 % to 529.5 m; step-free under RAMP_MAX_MAPPED=0.16; phone-check, lift beside it).
        #             - P2 open ramp trough (cross-section +1.5 m NW): dead linear 526.8 -> 527.0 -> 527.7 -> 528.4 ->
        #               529.2 -> 529.8 -> 530.2 m; combined with the 7.1 m tunnel leg (45.4 m total) gives 3.82 m /
        #               45.4 m = 8.4 % (step-free).
        'levels': {
            -1: (-4.9, 'Underpass'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 4.9,
        'osm_edits': [
            # Convert OSM's line-only platform ways to level-0 footways so survey_platforms() supplies the real AV
            # Kanton Zürich Bahnsteig polygons while every platform access stays connected along the platform
            ['tags', 'way', 121900468, {'railway': None, 'public_transport': None, 'highway': 'footway', 'level': '0'}],
            ['tags', 'way', 121900465, {'railway': None, 'public_transport': None, 'highway': 'footway', 'level': '0'}],
            # Split underpass tunnel way 44786587 into flat SE/lift/P1 stretch (-1, 524.6-525.0 m) and gentle 5.2 % NW
            # slope (-1 -> -0.78 at P2 junction -> -0.76 at NW mouth 526.1 m)
            ['drop', 44786587],
            ['way', [567943663, 12233585106, 567943661],
             {'highway': 'footway', 'layer': '-1', 'tunnel': 'yes', 'level': '-1'}],
            ['way', [567943661, 281395197],
             {'highway': 'footway', 'layer': '-1', 'tunnel': 'yes', 'level': '-1;-0.78', 'incline': 'up'}],
            ['way', [281395197, 1663025162],
             {'highway': 'footway', 'layer': '-1', 'tunnel': 'yes', 'level': '-0.78;-0.76', 'incline': 'up'}],
            # Lift node 12233585108 serves levels -1 and 0, with lower tunnel approach at -1 and upper approach at 0
            ['tags', 'node', 12233585108, {'level': '-1;0'}],
            ['tags', 'way', 1321992630, {'level': '-1'}],
            ['tags', 'way', 1321992629, {'level': '0'}],
            # Combine P1 ramp (9.6 m tunnel way 153663758 + 22.3 m open way 44786588 = 31.9 m, 15.4 %) and tag P1
            # stairs (way 153663767, 9.9 m)
            ['drop', 153663758],
            ['drop', 44786588],
            ['way', [567943661, 1663025153, 1663025143],
             {'highway': 'footway', 'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 153663767, {'level': '-1;0', 'incline': 'up'}],
            # Combine P2 ramp (7.1 m tunnel way 153955587 + 38.3 m open way 153663764 = 45.4 m, 8.4 %) and tag P2
            # stairs (way 25798232, 10.2 m) and NW Feldstrasse stairs (way 153663761, 22.9 m)
            ['drop', 153955587],
            ['drop', 153663764],
            ['way', [281395197, 281395094, 1663025148],
             {'highway': 'footway', 'level': '-0.78;0', 'incline': 'up'}],
            ['tags', 'way', 25798232, {'level': '-0.78;0', 'incline': 'up'}],
            ['tags', 'way', 153663761, {'level': '-0.76;0', 'incline': 'up'}],
            # SE underpass exit path (way 44786589, flat at -1) and west Haberächerliweg ramp (way 25797387, 37.9 m
            # climbing 12.9 % from 524.4 m at (13.5, -31.1) up to Burghaldenstrasse at (-22.9, -41.5)); drop the steep
            # east hillside branch down to Glärnischstrasse
            ['tags', 'way', 44786589, {'level': '-1'}],
            ['drop', 25797387],
            ['way', [281386136, 281386135],
             {'highway': 'footway', 'name': 'Haberächerliweg', 'level': '-1;0', 'incline': 'up'}],
            # Short 0.4 m kerb steps onto P1 NE (way 1321992627, 1.8 m)
            ['tags', 'way', 1321992627, {'level': '0', 'step_count': '2'}],
            # Clip P2 SW footpath way 68696827 at (-60.8, -47.0)
            ['drop', 68696827],
            ['way', [1663025148, 281395097],
             {'highway': 'footway', 'level': '0'}],
            # Drop unrelated steep hillside streets and distant stairs
            ['drop', 8081554],
            ['drop', 44695948],
            ['drop', 44786586],
            ['drop', 1272749826],
            ['drop', 25557488],
            ['drop', 25630438],
            ['drop', 25796924],
            ['drop', 25810026],
            ['drop', 1277867789],
            ['drop', 20001497],
            ['drop', 1277867788],
            ['drop', 1403056290],
            ['drop', 1408439629],
        ],
        'entrances': [
            ['Burghaldenstrasse (lift & stairs)', 11.4, -13.0, 0],
            ['Haberächerliweg (south-east underpass)', 13.5, -31.1, -1],
            ['Feldstrasse (north-west stairs)', -30.5, 16.9, 0],
            ['Platform 2 south-west footpath', -60.8, -47.0, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson',
                   'platform_outlines.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'kemptthal': {
        'name': 'Kemptthal',
        'origin': (8.70577, 47.45275),
        'bbox': (47.4483, 8.6993, 47.4573, 8.7123),
        'extent': (-60, -165, 42, 165),
        # Cut out industrial/Motorworld buildings west of the forecourt and north-west of Winterthurerstrasse while
        # keeping the full 317 m island platform 2/3, both station buildings, bus stops and both underpasses.
        'extent_cut': [(-60, -165, -42, 10), (-60, 62, -18, 165)],
        # The S-Bahn station in the Kempt valley (S7/S8, rebuilt 2023-2024 for BehiG P 55 access): one ~317 m island
        # platform 2/3 (relation 9082750: outer way 75137952, inner stair hole 653034383 and ramp hole 1366696484), a
        # new pedestrian underpass (ways 172560910, 1477866001, 1366696488) with stairs and long ramps up to the island
        # and the west bus forecourt (Kemptthal, Bahnhof, 8575944) plus an east cutting up to Chämtweg, and the
        # Winterthurerstrasse pedestrian underpass (way 878117143) linking the west side of the highway.
        'uics': ['8503304', '8575944'],
        # Level 0 is the surface of island platform 2/3, 469.9 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads a flat 469.9-470.0 m across the platform from y=-140
        # to +63 (the far north tip dips to 468.9 m and the far south tip rises to 470.9 m; drawn flat). The west bus
        # forecourt (ways 212684537, 1473001855, 1366696490, 1366696491) sits at 468.9-469.3 m (-0.6 to -1.0 m, snapped
        # to level 0 so bus stops 8575944 tie cleanly). Note: both swissALTI3D and AV Kanton Zürich predate SBB's
        # 2023-2024 BehiG underpass rebuild (terrain still reads flat 468.9-469.9 m across the new ramp cuts).
        #   -1  -4.7  the pedestrian underpass (ways 172560910, 1477866001, north leg of 1366696488; 465.2 m), measured
        #             by two independent OSM step counts that agree within 0.36 m:
        #             - Island stairs way 75919622 (step_count=27, 7.7 m, OSM level=-1 fixed to -1;0):
        #               469.9 - 27 x 0.17 = 465.31 m (-4.59 m).
        #             - West stairs way 1366696485 (step_count=25, 9.4 m, top 1398911371 at 469.2 m):
        #               469.2 - 25 x 0.17 = 464.95 m (-4.95 m below level 0, -4.25 m below forecourt).
        #             Midpoint 465.2 m (-4.7 m) lies within 0.11-0.25 m of both. From it, the 48.8 m island ramp
        #             (covered south leg of way 1366696488, 20.0 m, -1 -> -0.59, plus open cutting way 1366696489,
        #             28.8 m, -0.59 -> 0) climbs continuously at 9.6 % (2.8 m headroom under the slab at portal
        #             12657452248); the 45.0 m west ramp (way 1366696486) climbs at 8.2 % real / 10.4 % drawn; and the
        #             28.4 m east cutting (way 746716675) climbs at 7.4 % to open Chämtweg terrain at 467.3 m (-2.6 m =
        #             level -0.55).
        #   -0.36     Winterthurerstrasse road underpass (way 878117143, 12.0 m): both portals open in terrain at dead-
        #             flat 468.20 m (-1.7 m = -0.36; east steps way 910348091 down from level 0, west steps way 212684540
        #             up to west sidewalk 470.60 m = +0.15). South sidewalk steps way 910348093 (step_count=12 = 2.04 m
        #             at 17 cm/step) climb from the 469.2 m bus forecourt (terrain 469.6 m right at the wall base, 0.54 m
        #             difference vs steps, 0.14 m vs flat forecourt) to Winterthurerstrasse south sidewalk 471.10 m
        #             (+0.26).
        'levels': {
            -1: (-4.7, 'Underpass'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 4.7,
        'osm_edits': [
            # clear stale pre-rebuild wheelchair=no on island platform relation 9082750 (rebuilt 2023-2024 with ramps)
            ['tags', 'relation', 9082750, {'wheelchair': None}],
            # underpass main corridor (ways 172560910, 1477866001) at level -1 (465.2 m)
            ['tags', 'way', 172560910, {'level': '-1'}],
            ['tags', 'way', 1477866001, {'level': '-1', 'tunnel': 'yes'}],
            # split way 1366696488 at main underpass junction 12657452257: flat -1 north leg to island stairs foot
            # 896349699, and 20.0 m covered ramp south leg (-1;-0.59, 9.6 %) continuing up open cutting way 1366696489
            # (-0.59;0, 28.8 m, 9.6 %) onto island platform 2/3
            ['drop', 1366696488],
            ['way', [896349699, 12657452257], {'highway': 'footway', 'level': '-1', 'tunnel': 'yes', 'surface': 'asphalt'}],
            ['way', [12657452257, 12657452248],
             {'highway': 'footway', 'level': '-1;-0.59', 'incline': 'up', 'tunnel': 'yes', 'surface': 'concrete'}],
            ['tags', 'way', 1366696489, {'level': '-0.59;0', 'incline': 'up'}],
            # island stairs (way 75919622, 27 steps, OSM single-level -1 fixed to -1;0) and west stairs (way 1366696485,
            # 25 steps, -1;0) plus west ramp (way 1366696486, 45.0 m, -1;0, 8.2 % real / 10.4 % drawn)
            ['tags', 'way', 75919622, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 1366696485, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 1366696486, {'level': '-1;0', 'incline': 'up'}],
            # east cutting ramp (way 746716675, 28.4 m: open Chämtweg 467.3 m = -0.55 down to -1 = 465.2 m, 7.4 %)
            ['tags', 'way', 746716675, {'level': '-1;-0.55', 'incline': 'down'}],
            # west bus forecourt & paths snapped to level 0 (468.9-469.3 m) so bus stops 8575944 tie cleanly
            ['tags', 'way', 212684537, {'level': '0'}],
            ['tags', 'way', 1473001855, {'level': '0'}],
            ['tags', 'way', 1366696491, {'level': '0'}],
            ['tags', 'way', 1366696490, {'level': '0'}],
            ['tags', 'way', 213137775, {'level': '0'}],
            ['tags', 'way', 910348092, {'level': '0'}],
            # Winterthurerstrasse road underpass (way 878117143, 468.20 m = -0.36), east steps (way 910348091, 0 -> -0.36),
            # west steps (way 212684540, -0.36 -> +0.15 = 470.60 m), west sidewalk (way 746716676, +0.15 -> +0.09)
            ['tags', 'way', 910348091, {'level': '-0.36;0', 'incline': 'down'}],
            ['tags', 'way', 212684533, {'level': '-0.36'}],
            ['tags', 'way', 878117143, {'level': '-0.36'}],
            ['tags', 'way', 878117157, {'level': '-0.36'}],
            ['tags', 'way', 212684540, {'level': '-0.36;0.15', 'incline': 'up'}],
            ['tags', 'way', 746716676, {'level': '0.09;0.15', 'incline': 'down'}],
            # south sidewalk steps (way 910348093, 12 steps: 0 -> +0.26 = 471.10 m) and trimmed south sidewalk of
            # Winterthurerstrasse (way 821524427: +0.34 at (-54.7, 15.5) down to +0.26 at stair top)
            ['tags', 'way', 910348093, {'level': '0;0.26', 'incline': 'up'}],
            ['drop', 821524427],
            ['way', [7671078515, 8452071023],
             {'highway': 'footway', 'footway': 'sidewalk', 'level': '0.26;0.34', 'incline': 'down', 'surface': 'asphalt'}],
            # drop distant forest/field tracks east of Chämtweg, Hammermühle courtyard north-west, Motorworld private
            # paths south-west, and long highway sidewalks outside station access
            ['drop', 1477866002],
            ['drop', 119160511],
            ['drop', 152132872],
            ['drop', 10975072],
            ['drop', 108132412],
            ['drop', 10974062],
            ['drop', 1131599894],
            ['drop', 801375663],
            ['drop', 119160512],
            ['drop', 1200999017],
            ['drop', 746716673],
            ['drop', 1131558866],
            ['drop', 1131558860],
            ['drop', 1131558859],
            ['drop', 1443018102],
            ['drop', 1443018103],
            ['drop', 1443018104],
            ['drop', 1443028880],
            ['drop', 1443028881],
            ['drop', 1443028882],
            ['drop', 1443028883],
            ['drop', 1443028884],
            ['drop', 1443028885],
            ['drop', 1443028886],
            ['drop', 1443028887],
            ['drop', 1443028888],
            ['drop', 1443028889],
            ['drop', 1443028890],
            ['drop', 1443028891],
            ['drop', 1278938887],
        ],
        'ground': [[-25.0, 28.5, 0], [30.2, 38.7, -0.55], [-47.4, 48.2, 0.15]],
        'spots': [],
        'stop_names': [
            [-15.0, 28.7, 'Kemptthal, Bahnhof (east bay)', 'bus'],
            [-35.0, 28.7, 'Kemptthal, Bahnhof (west bay)', 'bus'],
        ],
        'entrances': [
            ['Bus station (Kemptthal, Bahnhof)', -29.2, 28.6, 0],
            ['Chämtweg (east)', 30.2, 38.7, -0.55],
            ['Winterthurerstrasse (west)', -42.1, 53.8, 0.09],
            ['Winterthurerstrasse (south)', -54.7, 15.5, 0.34],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'aathal': {
        'name': 'Aathal',
        'origin': (8.76566, 47.33592),
        'bbox': (47.3314, 8.7592, 47.3404, 8.7722),
        'extent': (-120, -118, 145, 115),
        # Cut out empty farmland/hillside corners off the diagonal NW-SE platform while keeping the full ~310 m island
        # platform 1/2, the east forecourt/parking loop, and Gstalderstrasse up to the bridge.
        'extent_cut': [(-120, -118, 15, -48), (-120, -48, -45, 15), (75, 15, 145, 115)],
        # The Glattal S-Bahn station (S14): one ~310 m island platform 1/2 (relation 9307175: outer way 97239167,
        # inner holes 669088625 stairs, 669088627 ramp, 669088628 SE bridge stairs; BehiG P 55), a pedestrian
        # underpass (way 638252430) with stairs and long ramps up to the island and the east station forecourt, and
        # three-flight stairs (way 641885746) from the platform's SE end up onto the Gstalderstrasse road bridge.
        # Note: bus stop 8595395 (Aathal, Bahnhof) is omitted because ATLAS puts its edges 200-229 m east on
        # Zürichstrasse (near 8510933 Aathal, Zürichstrasse), whereas OSM maps node 6552800087 on the station forecourt.
        'uics': ['8503124'],
        # Level 0 is the surface of island platform 1/2 at the underpass, 506.4 m above sea level: swisstopo terrain
        # (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) climbs gently NW -> SE along the platform from
        # 505.4 m (-82, 82) through 506.2 m at the ramp top, 506.5 m at the underpass stairs and 506.6 m at the SE
        # stairs to 507.1 m at the SE tip (drawn flat on level 0). The east forecourt/parking loop sits at 505.5-506.4 m
        # (snapped to level 0).
        #   -1  -4.7  the pedestrian underpass (way 638252430, 9.7 m; 501.7 m), where BOTH independent OSM step counts
        #             agree to 0.00 m:
        #             - Island stairs way 638252428 (step_count=28, 14.2 m): 506.45 - 28 x 0.17 = 501.69 m (-4.71 m).
        #             - East stairs way 638252429 (step_count=23, 12.8 m, top 6015567346 at 505.6 m):
        #               505.60 - 23 x 0.17 = 501.69 m (-4.71 m).
        #             From it, the 36.3 m island ramp (way 638252427) climbs at 12.9 % (-1;0, step-free) and the
        #             34.8 m covered east ramp (way 638252431) climbs at 11.8 % real (501.7 -> 505.8 m) / 13.5 % drawn
        #             (-1;0, step-free).
        #   +1  +8.2  the Gstalderstrasse road bridge at the SE stairhead (node 658248390; 514.6 m), measured by linear
        #             interpolation between both open bridge abutments in swisstopo terrain: NE abutment 1410625365
        #             (100.9, -71.9) at 512.0 m (+5.6 m = +0.68, confirmed by the linear 10.5 % approach climb along
        #             Gstalderstrasse NE from 507.7 m at 137.6, -53.7) and SW abutment 259788948 (60.1, -89.3) at
        #             518.2 m (+11.8 m, continuing up at 15.9 % to 520.9 m). At 42.2 % along the 44.4 m span, the deck
        #             sits at 514.6 m (+8.2 m), corroborated within 0.2 m by the three-flight AV wichtige_Treppe
        #             footprint (~15 m of steps x 0.55 = 8.25 m -> 514.85 m).
        'levels': {
            -1: (-4.7, 'Underpass'),
            0: (0.0, 'Platforms'),
            1: (8.2, 'Gstalderstrasse bridge'),
        },
        'level_height': 4.7,
        'osm_edits': [
            # underpass corridor (way 638252430) at level -1 (501.7 m), stairs (ways 638252428, 638252429) and ramps
            # (ways 638252427 island 12.9 %, 638252431 covered east 11.8 % real / 13.5 % drawn) at -1;0
            ['tags', 'way', 638252430, {'level': '-1'}],
            ['tags', 'way', 638252428, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 638252429, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 638252427, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 638252431, {'level': '-1;0', 'incline': 'down'}],
            # east station forecourt footways (ways 642088427, 51497647) and walkable station parking loop (ways
            # 127578785, 127578787, 28144285, 28954440, clearing oneway=yes on parking aisles) on level 0 (505.5-506.4 m)
            ['tags', 'way', 642088427, {'level': '0'}],
            ['tags', 'way', 51497647, {'level': '0'}],
            ['tags', 'way', 127578785, {'highway': 'footway', 'oneway': None, 'level': '0'}],
            ['tags', 'way', 127578787, {'highway': 'footway', 'oneway': None, 'level': '0'}],
            ['tags', 'way', 28144285, {'highway': 'footway', 'oneway': None, 'level': '0'}],
            ['tags', 'way', 28954440, {'highway': 'footway', 'level': '0'}],
            # station access road from parking loop (318350234, 506.4 m = 0) up to Gstalderstrasse (2586317108, 507.3 m
            # = +0.11; 2586317109, 507.7 m = +0.16)
            ['tags', 'way', 1188079337, {'highway': 'footway', 'level': '0;0.11', 'incline': 'down'}],
            ['tags', 'way', 252581189, {'highway': 'footway', 'level': '0.11;0.16', 'incline': 'down'}],
            # SE platform stairs up to Gstalderstrasse bridge (way 641885746: fix OSM single-level 1 -> 0;1) and
            # Gstalderstrasse NE sidewalk (sidewalk=right in OSM: ways 748937122 +0.16->+0.33, 24306277 +0.33->+0.68,
            # and NE half of bridge way 127456460 +0.68->1 at 13.9 %; SW half without sidewalk left out)
            ['tags', 'way', 641885746, {'level': '0;1', 'incline': 'up'}],
            ['tags', 'way', 748937122, {'highway': 'footway', 'level': '0.16;0.33', 'incline': 'up'}],
            ['tags', 'way', 24306277, {'highway': 'footway', 'level': '0.33;0.68', 'incline': 'up'}],
            ['drop', 127456460],
            ['way', [1410625365, 658248390],
             {'highway': 'footway', 'bridge': 'yes', 'level': '0.68;1', 'incline': 'up', 'surface': 'asphalt'}],
            # drop unrelated dirt paths, distant rural tracks and sidewalks east of station access
            ['drop', 1565156074],
            ['drop', 1565156075],
            ['drop', 1565156076],
            ['drop', 51497639],
            ['drop', 1070718415],
            ['drop', 127578786],
            ['drop', 127583808],
            ['drop', 127795235],
            ['drop', 27071970],
            ['drop', 27072108],
            ['drop', 127456472],
            ['drop', 740814581],
            ['drop', 748937121],
            ['drop', 748937127],
            ['drop', 1062941485],
            ['drop', 1062941486],
            ['drop', 1062941484],
            ['drop', 1062941483],
            ['drop', 1188079338],
            ['drop', 51497663],
            ['drop', 1188079347],
        ],
        'ground': [[60.4, -34.9, 0], [137.6, -53.7, 0.16]],
        'spots': [],
        'entrances': [
            ['Station forecourt (parking)', 60.4, -29.2, 0],
            ['Gstalderstrasse (station access)', 137.6, -53.7, 0.16],
            ['Gstalderstrasse bridge (south-east)', 83.7, -79.3, 1],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'otelfingen-golfpark': {
        'name': 'Otelfingen Golfpark',
        'origin': (8.40158, 47.45584),
        'bbox': (47.4513, 8.3951, 47.4603, 8.4081),
        'extent': (-112, -36, 222, 38),
        # Cut out industrial halls north of the freight spur (Bosch NW, Globus/Industriestrasse NE) while keeping the
        # full 320 m platform 1, both underpasses, the Golfpark parking edge on the north and the south Golfpark path.
        'extent_cut': [(-112, 22, 24, 38), (72, 6, 222, 38)],
        # The Furttal S-Bahn halt (S6): one ~320 m side platform 1 (way 114388465, BehiG P 55) separated from the north
        # Golfpark parking lot (way 96332849) by an elevated industrial freight embankment, reached through two open-
        # portal underpasses — the platform access underpass (way 96332836 under the freight spur up onto platform 1's
        # back landing, then 16.0 m ramp way 1446855396 or 2.1 m steps way 1446855394 up onto platform 1) and the main
        # underpass (way 383749621 beneath both the freight spur and track 1 to the south Golfpark). Bus stop 8510954
        # (Otelfingen, Industrie/Golfpark) lies 167 m north on Industriestrasse across the parking lot and is left out.
        'uics': ['8503525'],
        # Level 0 is the surface of platform 1 at the station centre, 422.4 m above sea level: swisstopo terrain
        # (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 422.3-422.6 m across the central
        # platform (rising to 423.1 m at the west tip and falling to 421.0 m at the east tip; drawn flat on level 0).
        # Every vertical height is measured directly in open swisstopo terrain:
        #   -0.12     Platform 1 back access landing (421.9 m, 0.5 m below the P 55 platform surface; nodes 13275217995-
        #             13275217997, terrain 421.8-422.1 m), connected to platform 1 by 16.0 m BehiG ramp way 1446855396
        #             (3.2 %) and 2.1 m kerb steps way 1446855394.
        #   -0.58     North Golfpark parking lot edge (419.9 m, dead flat at nodes 9308315228 and 9308315229). From it,
        #             the platform access underpass climbs smoothly all the way to the landing: north approach way
        #             96332853 (10.7 m, 419.9 -> 420.7 m = -0.58 -> -0.40, 7.5 %), freight-spur underpass way 96332836
        #             (11.1 m, open DTM reads linear 420.7 -> 421.4 m = -0.40 -> -0.23, 6.3 %), and south open ramp way
        #             96332854 (8.5 m to landing, 421.4 -> 421.9 m = -0.23 -> -0.12, 5.9 %).
        #   -1  -4.3  South portal of main underpass way 383749621 (418.10 m, dead flat outside AV Tunnel_Unterfuehrung_
        #             Galerie edge y=-12.4 across y=-11.7..-15.7; north portal right outside AV edge y=21.2 reads
        #             419.70 m = -0.63). Way 383749621 (32.1 m) descends gently at 5.0 % (-0.63 -> -1) beneath both the
        #             freight embankment and track 1 onto the south Golfpark path (way 96332838, 418.1-418.4 m).
        'levels': {
            -1: (-4.3, 'Underpass'),
            0: (0.0, 'Platform'),
        },
        'level_height': 4.3,
        'osm_edits': [
            # platform 1 back access landing (-0.12 = 421.9 m), 16.0 m kerb ramp (way 1446855396, 3.2 %) and 2.1 m kerb
            # steps (way 1446855394) up onto platform 1 (level 0)
            ['tags', 'way', 1446855396, {'level': '-0.12;0', 'incline': 'down'}],
            ['tags', 'way', 1446855394, {'level': '-0.12;0', 'incline': 'down'}],
            ['tags', 'way', 1446855395, {'level': '-0.12'}],
            # split way 96332854 at landing node 13275217996: open ramp (-0.23;-0.12, 5.9 %) from south portal
            # 1116490914 to landing, then flat landing (-0.12) west to kerb steps 13275217995
            ['drop', 96332854],
            ['way', [1116490914, 1116491075, 13275217996],
             {'highway': 'footway', 'level': '-0.23;-0.12', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [13275217996, 13275217995],
             {'highway': 'footway', 'level': '-0.12', 'surface': 'asphalt'}],
            # platform access underpass (way 96332836, 11.1 m: -0.40 -> -0.23, 6.3 %) and north approach (way 96332853,
            # 10.7 m: -0.58 -> -0.40, 7.5 %)
            ['tags', 'way', 96332836, {'level': '-0.40;-0.23', 'incline': 'up'}],
            ['tags', 'way', 96332853, {'level': '-0.58;-0.40', 'incline': 'up'}],
            # link both underpass north approaches across the dead-flat 419.9 m (-0.58) Golfpark parking lot edge
            # (following service way 1008838275 between nodes 9308315228, 9308315222 and 9308315229, 11.9 m)
            ['way', [9308315228, 9308315222, 9308315229],
             {'highway': 'footway', 'level': '-0.58', 'surface': 'asphalt'}],
            # main underpass north approach (way 96332862, 9.2 m: -0.58 -> -0.63, 2.2 %), main underpass tunnel (way
            # 383749621, 32.1 m: -0.63 -> -1, 5.0 %), and trimmed south Golfpark path (way 96332838) at level -1
            ['tags', 'way', 96332862, {'level': '-0.63;-0.58', 'incline': 'down', 'layer': None}],
            ['tags', 'way', 383749621, {'level': '-1;-0.63', 'incline': 'down'}],
            ['drop', 96332838],
            ['node', 'golfpark_s', 42.0, -30.0],
            ['way', [1116490961, 'golfpark_s'], {'highway': 'footway', 'level': '-1', 'surface': 'asphalt'}],
        ],
        'ground': [[43.0, 30.0, -0.58], [44.0, -18.0, -1]],
        'spots': [],
        'entrances': [
            ['Golfpark parking (north)', 47.7, 29.6, -0.58],
            ['Golfpark (south underpass)', 42.0, -30.0, -1],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'winterthur-toess': {
        'name': 'Winterthur Töss',
        'origin': (8.70936, 47.48965),
        'bbox': (47.4851, 8.7029, 47.4941, 8.7159),
        'extent': (-62, -26, 148, 64),
        # Cut out surrounding residential apartment blocks outside the station corridor while keeping platforms 2-4,
        # the historic station buildings, the cross-track underpass, Stationsstrasse and Freiestrasse to its east stop.
        'extent_cut': [(88, 18, 148, 64), (-62, 42, -38, 64), (58, -26, 148, -17), (-62, -26, 20, -18)],
        # The Tösstal S-Bahn station (S11/S26/S41): three low-kerb platforms 2, 3 and 4 (ways 118302643, 118302644,
        # 118302646; BehiG P 20-P 35) reached at grade from Stationsstrasse (north) via two unbarriered pedestrian
        # track crossings (ways 135081948, 135081949 and 652916624-652916627), plus a stairs-only cross-track
        # pedestrian underpass (way 73502202) linking Stationsstrasse to Freiestrasse (south) and bus stop 8590920
        # (Winterthur Töss, Bahnhof: three ATLAS edges on Stationsstrasse north, Freiestrasse south and Freiestrasse
        # east). ATLAS edge 1 (-37.6, 0.0) lies on unelectrified yard siding way 79581998 and is skipped.
        'uics': ['8506044', '8590920'],
        'skip_edges': [['8506044', -37.6, 0.0,
                        'edge 1 lies on unelectrified yard siding way 79581998 with no OSM platform and no SBB BehiG '
                        'kerb (tracks 2, 3 and 4 only)']],
        # Level 0 is the surface of platforms 2, 3 and 4, 435.1 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads a dead-flat 435.0-435.3 m across all three platforms
        # and Stationsstrasse on the north side (434.9-435.3 m). South of the railway, Freiestrasse climbs gently
        # eastwards from 436.9-437.1 m (+0.53..+0.59) at the underpass exit/Querstrasse through 437.3 m (+0.65) at
        # Kernstrasse and 438.2 m (+0.91) at Rosenaustrasse to 438.5 m (+3.4 m = level 1) at Feldeggstrasse (1.4 %).
        #   -1  -3.8  the cross-track pedestrian underpass (way 73502202, 31.5 m; 431.3 m), measured by OSM's two
        #             south staircases corroborated to 0.02 m by open mid-landing terrain:
        #             - South entrance (node 871001399, 27.4, -12.3): open terrain 436.90 m (+1.8 m = +0.53 of +3.4 m).
        #             - Upper south stairs way 1126773540 (step_count=6, 2.0 m): 436.90 - 6 x 0.17 = 435.88 m, matching
        #               open mid-landing way 1126773541 terrain 435.90 m (+0.8 m = +0.24) to 0.02 m.
        #             - Lower south stairs way 73502083 (step_count=27, 11.9 m): 435.90 - 27 x 0.17 = 431.31 m (-3.8 m
        #               below level 0, -5.6 m below Freiestrasse; 33 total steps = 431.29 m).
        #             - Uncounted north stairs way 73502107 (8.3 m, AV wichtige_Treppe 7.8 m) climb 4.0 m from 431.3 m
        #               up to 435.3 m (level 0). Both narrow 2.8 m stairwells are averaged with adjacent walls in
        #               swissALTI3D (432.9-433.5 m), so the corroborated south step counts govern.
        #   +1  +3.4  Freiestrasse east (438.5 m at Feldeggstrasse / east bus stop 8590920).
        'levels': {
            -1: (-3.8, 'Underpass'),
            0: (0.0, 'Platforms'),
            1: (3.4, 'Freiestrasse east'),
        },
        'level_height': 3.8,
        'osm_edits': [
            # cross-track underpass (way 73502202) at level -1 (431.3 m); north stairs (way 73502107, -1;0); south
            # lower 27-step stairs (way 73502083, -1;0.24), flat mid-landing (way 1126773541, +0.24, clearing
            # incline=up), upper 6-step stairs (way 1126773540, 0.24;0.53) and short Freiestrasse link (way 73502182)
            ['tags', 'way', 73502202, {'level': '-1'}],
            ['tags', 'way', 73502107, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 73502083, {'level': '-1;0.24', 'incline': 'up'}],
            ['tags', 'way', 1126773541, {'level': '0.24', 'incline': None}],
            ['tags', 'way', 1126773540, {'level': '0.24;0.53', 'incline': 'up'}],
            ['tags', 'way', 73502182, {'level': '0.53;0.60', 'incline': 'up'}],
            # north station access: make Stationsstrasse service alleys (ways 1227971841, 4249676) walkable on level 0
            # so north track crossing 135081948 joins 73502232 and Stationsstrasse; leave Stationsstrasse way 750218837
            # untagged on level 0 so north bus stop 8590920 (-30.8, 56.4) ties cleanly onto node 25428663
            ['tags', 'way', 1227971841, {'highway': 'footway', 'level': '0'}],
            ['tags', 'way', 4249676, {'highway': 'footway', 'level': '0'}],
            ['tags', 'way', 73502232, {'level': '0'}],
            ['tags', 'way', 135081948, {'level': '0'}],
            ['tags', 'way', 135081949, {'level': '0'}],
            ['tags', 'way', 652916624, {'level': '0'}],
            ['tags', 'way', 652916625, {'level': '0'}],
            ['tags', 'way', 652916626, {'level': '0'}],
            ['tags', 'way', 652916627, {'level': '0'}],
            # trim trackside footpath way 118302642 at node 1330704275 (81.0, 22.6) and keep flat on level 0
            ['drop', 118302642],
            ['way', [25426991, 1330704271, 1483901711, 1483901729, 1330704275],
             {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            # Freiestrasse (south): trim west of Querstrasse 25427772 and east of Feldeggstrasse 25428727, add node
            # freiestr_bus_s at (39.1, -14.8) beside ATLAS south bus edge (39.1, -9.9); give middle stretch way
            # 218868054 (65.7 m, 437.3 -> 438.2 m, 1.4 % real / 2.1 % drawn) its own sloping level 0.60;1 so the south
            # and east bus-stop stretches stay untagged in their own components (0.60 and 1) and tie both stops cleanly
            ['drop', 4248935],
            ['node', 'freiestr_bus_s', 39.1, -14.8],
            ['way', [25427772, 'freiestr_bus_s', 25427834],
             {'highway': 'residential', 'name': 'Freiestrasse', 'surface': 'asphalt'}],
            ['tags', 'way', 218868054, {'level': '0.60;1', 'incline': 'up'}],
            ['drop', 24772722],
            ['way', [25426993, 13655066826, 25428727],
             {'highway': 'residential', 'name': 'Freiestrasse', 'surface': 'asphalt'}],
            # drop surrounding neighborhood streets, dead-end alleys and elevated footways outside station access
            ['drop', 4249778],
            ['drop', 934786132],
            ['drop', 750218168],
            ['drop', 750218169],
            ['drop', 750218170],
            ['drop', 891558513],
            ['drop', 82691382],
            ['drop', 82691387],
            ['drop', 4249239],
            ['drop', 4249707],
            ['drop', 4249864],
            ['drop', 4249517],
            ['drop', 4249048],
            ['drop', 4249305],
            ['drop', 82742607],
            ['drop', 1089480802],
            ['drop', 1089480803],
            ['drop', 1089480806],
            ['drop', 1089480807],
            ['drop', 1227971838],
            ['drop', 1227971848],
            ['drop', 4248885],
            ['drop', 4249308],
            ['drop', 4249476],
            ['drop', 4249621],
            ['drop', 783282141],
            ['drop', 4249083],
            ['drop', 4249182],
            ['drop', 4248977],
        ],
        'ground': [[-28.5, 55.0, 0], [5.8, 34.6, 0], [39.1, -14.8, 0.60], [138.8, 2.0, 1.0]],
        'spots': [],
        'stop_names': [
            [-30.8, 56.4, 'Winterthur Töss, Bahnhof (Stationsstrasse north)', 'bus'],
            [39.1, -9.9, 'Winterthur Töss, Bahnhof (Freiestrasse south)', 'bus'],
            [139.2, 1.1, 'Winterthur Töss, Bahnhof (Freiestrasse east)', 'bus'],
        ],
        'entrances': [
            ['Stationsstrasse (north bus stop)', -28.5, 55.0, 0],
            ['Stationsstrasse (station forecourt)', 5.8, 34.6, 0],
            ['Freiestrasse / Querstrasse (south)', 29.0, -15.9, 0.60],
            ['Freiestrasse / Feldeggstrasse (east bus stop)', 138.8, 2.0, 1],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'raeterschen': {
        'name': 'Räterschen',
        'origin': (8.794945, 47.498825),
        'bbox': (47.49533, 8.78995, 47.50233, 8.79995),
        'extent': (-122, -62, 122, 62),
        # Winterthur-St. Gallen line station (S12/S35): two ~220 m side platforms 1 (south, way 120595009) and 2
        # (north, way 120595010) linked by a central pedestrian underpass (ways 51682527 and 126109732, tunnel=yes,
        # layer=-1). On the south side, stairs (way 51682526) rise directly to St. Gallerstrasse's north sidewalk and
        # zebra crossing (way 51682525), and an open east ramp (way 706624500, 29.9 m) climbs out east to the
        # St. Gallerstrasse sidewalk. On the north side, an open ramp (way 126109734, 32.1 m) climbs onto platform 2
        # with a branch (way 685288582) onto Im Heidenloch, and two stair flights (ways 685288584 and 685288586) climb
        # onto platform 2 via a mid-landing linked to Stationsstrasse (way 685288583). Bus stop Räterschen, Bahnhof
        # (8595913) sits on both sidewalks of St. Gallerstrasse just south of platform 1 (8505283 Bhf. Abstellplatz is
        # an unnumbered service yard staging point, left out). OSM maps no lift.
        'uics': ['8506015', '8595913'],
        # Level 0 is the surface of side platforms 1 and 2, 476.0 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads 475.9-476.0 m along platform 1 (475.7 m far west) and
        # 475.7-476.0 m along platform 2 (tracks 475.5-475.6 m, BehiG P 55 on tracks 1 and 2). St. Gallerstrasse
        # sidewalks sit flat at 475.6-476.2 m (level 0); Im Heidenloch and Stationsstrasse on the north side run
        # 0.8-1.2 m lower (474.8-475.5 m).
        #   -1  -3.1  the central pedestrian underpass (472.9 m; OSM counts no steps on any staircase): measured
        #             independently at three open mouths/cuttings clear of roofs (agreeing within 0.2-0.3 m):
        #             - North open mouth (21.5..26.0, 0.5..2.0, wide concrete floor slab directly outside AV
        #               Tunnel_Unterfuehrung_Galerie): dead-flat 472.90 m on a 0.5 m grid.
        #             - North open ramp way 126109734 (32.1 m): dead-linear climb in terrain 472.90 m -> 475.10 m
        #               at Im Heidenloch branch node 6421628258 (18.9 m, 11.6 %, level -0.29) -> 476.00 m onto
        #               platform 2 (13.2 m, 6.8 %).
        #             - North stairs: lower flight way 685288584 (4.7 m; AV 3.98 m) climbs 472.9 -> 475.0 m (-0.32)
        #               to the mid-landing linked to Stationsstrasse (474.8 m), upper flight way 685288586 (2.5 m;
        #               AV 2.43 m) climbs 475.0 -> 475.9 m (total AV stair length 6.41 m, matching ~18 steps).
        #             - South open stairwell way 51682526 (6.5 m; AV 6.33 m): falls openly 475.9 -> 473.20 m right
        #               outside AV tunnel edge (y=-18..-19), continuing 0.3 m into tunnel at 472.9 m.
        #             - East open ramp way 706624500 (29.9 m; AV Mauer 29.44 m): falls linearly in the open 20 m
        #               trough from 476.00 m (d=2 m) to 473.10 m (d=22 m, 14.5 % real) before entering cover 7 m east
        #               of AV tunnel end (10.4 % over the full 29.9 m way; phone-check).
        #             - Note (phone-check): 472.9 m lies 2.65 m below track level (475.55 m, similar to Fehraltorf's
        #               2.4 m under rails; check on site whether the underpass floor dips slightly under the tracks).
        'levels': {
            -1: (-3.1, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 3.1,
        'osm_edits': [
            # make platform 2 explicitly area=yes (OSM omits area=yes on closed way 120595010)
            ['tags', 'way', 120595010, {'area': 'yes'}],
            # underpass tunnels and short flat approaches at level -1 (472.9 m)
            ['tags', 'way', 51682527, {'level': '-1'}],
            ['tags', 'way', 126109732, {'level': '-1'}],
            ['tags', 'way', 685288580, {'level': '-1'}],
            ['tags', 'way', 685288588, {'level': '-1'}],
            # south stairs (0 -> -1) and east open ramp (0 -> -1, 10.4 % drawn / 14.5 % in open trough)
            ['tags', 'way', 51682526, {'level': '0;-1', 'incline': 'down'}],
            ['tags', 'way', 706624500, {'level': '0;-1', 'incline': 'down'}],
            # split north open ramp way 126109734 at Im Heidenloch branch node 6421628258 (5.7, 6.8, 475.1 m ~ -0.32):
            # lower leg 18.9 m (11.1 %), upper leg 13.2 m (7.6 %); branch way 685288582 flat at -0.32
            ['drop', 126109734],
            ['way', [659775637, 6421628258],
             {'highway': 'footway', 'level': '-1;-0.32', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [6421628258, 1398911405, 1398911404],
             {'highway': 'footway', 'level': '-0.32;0', 'incline': 'up', 'surface': 'asphalt'}],
            ['tags', 'way', 685288582, {'level': '-0.32', 'name': 'Im Heidenloch'}],
            # north stairs and mid-landing (-0.32 = 475.0 m): clear bogus incline=down on flat landing ways 685288589
            # and 1478747741, and link mid-landing flat to Stationsstrasse (474.8-475.0 m = -0.32)
            ['tags', 'way', 685288584, {'level': '-0.32;-1', 'incline': 'down'}],
            ['tags', 'way', 1478747741, {'level': '-0.32', 'incline': None}],
            ['tags', 'way', 685288589, {'level': '-0.32', 'incline': None}],
            ['tags', 'way', 685288586, {'level': '0;-0.32', 'incline': 'down'}],
            ['tags', 'way', 685288583, {'level': '-0.32', 'name': 'Stationsstrasse'}],
            ['tags', 'way', 126109740, {'level': '0'}],
            # Im Heidenloch (cycleway + foot=yes): make walkable from the P2 west link 6024280339 (-30.1, 23.4) to
            # Stationsstrasse (22.6, 5.6) at uniform -0.32 (474.9-475.2 m), and grade east Stationsstrasse smoothly up
            # to platform 2's east approach (-0.16 = 475.5 m)
            ['drop', 25487876],
            ['way', [6024280339, 6421628257, 277729493],
             {'highway': 'footway', 'name': 'Im Heidenloch', 'level': '-0.32', 'surface': 'asphalt'}],
            ['tags', 'way', 8505908, {'level': '-0.32'}],
            ['tags', 'way', 639303895, {'level': '-0.32;0', 'incline': 'up'}],
            ['drop', 1478747742],
            ['way', [6421628259, 7042409274, 1351839120, 1398911399],
             {'highway': 'residential', 'name': 'Stationsstrasse', 'level': '-0.32;-0.16', 'incline': 'up',
              'surface': 'asphalt'}],
            ['tags', 'way', 126109727, {'level': '-0.16;0', 'incline': 'up'}],
            # platform 1 short kerb steps (1.1-2.0 m, 0.1-0.4 m rise): keep on level 0 with step_count=2
            ['tags', 'way', 1279719900, {'level': '0', 'step_count': '2'}],
            ['tags', 'way', 1279719886, {'level': '0', 'step_count': '2'}],
            ['tags', 'way', 1279719884, {'level': '0', 'step_count': '2'}],
            ['tags', 'way', 1279719890, {'level': '0', 'step_count': '2'}],
            # make station forecourt / P+R access road walkable between St. Gallerstrasse north sidewalk and west P1
            # accesses (475.6-475.7 m = level 0)
            ['drop', 37960661],
            ['way', [6640110987, 4879769064, 4879769062, 4879769057, 11879514684, 11879514685],
             {'highway': 'footway', 'name': 'Bahnhofplatz', 'level': '0', 'surface': 'asphalt'}],
            # name St. Gallerstrasse sidewalks and zebra crossing carrying bus stop 8595913 (clip cleanly in extent)
            ['tags', 'way', 51682525, {'name': 'St. Gallerstrasse', 'level': '0'}],
            ['tags', 'way', 706624501, {'name': 'St. Gallerstrasse', 'level': '0'}],
            ['drop', 1011435285],
            ['way', [6640098175, 6640098176, 6640098177, 6640098178, 6640098182],
             {'highway': 'footway', 'name': 'St. Gallerstrasse', 'level': '0', 'surface': 'asphalt'}],
            ['drop', 918597734],
            ['way', [6640098175, 6640110987, 6694685356, 6694685357],
             {'highway': 'footway', 'name': 'St. Gallerstrasse', 'level': '0', 'surface': 'asphalt'}],
            ['drop', 918219703],
            ['way', [6640110986, 6640098184, 6640110988],
             {'highway': 'footway', 'name': 'St. Gallerstrasse', 'level': '0', 'surface': 'asphalt'}],
            ['drop', 918219705],
            ['way', [6640110991, 6640110990, 9331886796, 6640110985, 6640110986],
             {'highway': 'footway', 'name': 'St. Gallerstrasse', 'level': '0', 'surface': 'asphalt'}],
            # drop unrelated hillside streets, footbridges and agricultural tracks away from the station
            ['drop', 25487888],
            ['drop', 25487887],
            ['drop', 25487889],
            ['drop', 25487890],
            ['drop', 25487891],
            ['drop', 25487892],
            ['drop', 25487893],
            ['drop', 25487894],
            ['drop', 685284606],
            ['drop', 685284607],
            ['drop', 685284608],
            ['drop', 685284609],
            ['drop', 685284610],
            ['drop', 685284611],
            ['drop', 685284612],
            ['drop', 753762572],
            ['drop', 753762573],
            ['drop', 328865364],
            ['drop', 328865386],
            ['drop', 37392039],
            ['drop', 37376207],
            ['drop', 37376208],
            ['drop', 8505916],
            ['drop', 25487882],
            ['drop', 8505907],
            ['drop', 1011998376],
            ['drop', 1011998375],
            ['drop', 135869455],
            ['drop', 1011435290],
            ['drop', 135869456],
            ['drop', 715189034],
        ],
        'entrances': [
            ['St. Gallerstrasse / Bus stop (north)', 12.1, -31.0, 0],
            ['St. Gallerstrasse / Bus stop (south)', 10.9, -42.0, 0],
            ['St. Gallerstrasse (east underpass ramp)', 63.4, -33.3, 0],
            ['Stationsstrasse (north stairs)', 32.7, 2.0, -0.32],
            ['Im Heidenloch (north ramp)', 6.9, 10.2, -0.32],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'raemismuehle-zell': {
        'name': 'Rämismühle-Zell',
        'origin': (8.819350, 47.441510),
        'bbox': (47.43801, 8.81435, 47.44501, 8.82435),
        'extent': (-78, -64, 78, 68),
        # Tösstal line halt (S11/S26): single ~170 m side platform 1 (way 236579471) on the SW side of the single
        # track beside the station building (way 236579470), Bahnhofplatz and bus stop Rämismühle-Zell, Bahnhof
        # (8580531). A 48.6 m pedestrian underpass (way 34964293, tunnel=yes, layer=-1) runs beneath both the railway
        # and primary road Tösstalstrasse, reached step-free on the SW side by a 42.7 m open switchback cutting ramp
        # (way 34964324) beside platform 1's main approach (way 252158376), and on the NE side by a 28.8 m open ramp
        # (way 197046000) and 12.5 m open stairs (way 34964289) up to the Tösstalstrasse north sidewalk (way 34964286).
        # OSM maps no lift.
        'uics': ['8506006', '8580531'],
        # Level 0 is the surface of side platform 1, 530.4 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads a flat 530.2-530.6 m along the 170 m platform (530.4 m along
        # middle and SE; track bed 529.8 m, BehiG P 55). Bahnhofplatz and bus stop 8580531 lie 0.6-0.9 m below the
        # platform (529.5-529.8 m), reached via three gentle open footpaths (ways 252158375, 252158376+923258902,
        # 252158377).
        #   -1  -3.8  the 48.6 m pedestrian underpass (526.6 m; OSM counts no steps on the NE stairs): measured
        #             independently at BOTH open ends clear of roofs (0.10 m agreement):
        #             - NE open mouth (21..24, 28..32, directly outside AV Tunnel_Unterfuehrung_Galerie): dead-flat
        #               526.50-526.60 m on a 1 m grid.
        #             - NE open stairs way 34964289 (12.5 m; AV wichtige_Treppe 6.2 m): climbs openly
        #               526.60 -> 529.60 -> 529.80 m (-0.16) to the Tösstalstrasse north sidewalk.
        #             - NE open ramp way 197046000 (28.8 m between AV Mauer retaining walls): climbs linearly
        #               526.60 -> 528.30 -> 528.60 m (-0.47, 6.9 %, step-free) to the north sidewalk (way 34964286).
        #             - SW open switchback ramp way 34964324 (42.7 m, cutting=yes, inside AV Mauer hairpin trough):
        #               emerges from the tunnel roof ~3.7-5.1 m SE of OSM portal node 410316904 (-8.4, -8.0) at
        #               (-4.5, -11.3) reading 527.10 m, climbs dead linearly around the hairpin turn
        #               (527.1 -> 527.4 -> 527.7 -> 527.9 -> 528.1 -> 528.6 -> 528.7 m at (5.9, -20.2); 11.7 %,
        #               projecting back to 526.6-526.7 m at the tunnel axis) and back up to 530.10 m at (-12.1, -9.2)
        #               (3.8 m / 42.7 m = 8.9 % overall, step-free).
        'levels': {
            -1: (-3.8, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 3.8,
        'osm_edits': [
            # underpass tunnel flat at level -1 (526.6 m)
            ['tags', 'way', 34964293, {'level': '-1'}],
            # SW open switchback cutting ramp (-1 -> 0 over 42.7 m = 8.9 %, step-free)
            ['tags', 'way', 34964324, {'level': '-1;0', 'incline': 'up'}],
            # NE open stairs (529.8 m = -0.16 -> -1, incline=down) and NE open ramp (528.6 m = -0.47 -> -1, 6.9 %)
            ['tags', 'way', 34964289, {'level': '-0.16;-1', 'incline': 'down'}],
            ['tags', 'way', 197046000, {'level': '-0.47;-1', 'incline': 'down'}],
            # clip and grade Tösstalstrasse north sidewalk (way 34964286) cleanly between the NE ramp top (9.2, 54.3,
            # 528.6 m = -0.47) and NE stairhead (28.4, 21.2, 529.8 m = -0.16): gentle 3.0 % slope, zero dead ends
            ['drop', 34964286],
            ['way', [2073351613, 2073351609, 410316547],
             {'highway': 'footway', 'name': 'Tösstalstrasse', 'level': '-0.47;-0.16', 'incline': 'up',
              'surface': 'asphalt'}],
            # clip Bahnhofplatz cleanly between NW access (400776778, -49.2, 7.1) and SE access (2582596423, 11.0,
            # -40.7), keeping it and its three gentle open-air approach paths (252158375, 923258902, 252158377)
            # untagged so terrain spots slope them smoothly (3-4 %) without steep edge bumps and bus 8580531 ties
            ['drop', 923258901],
            ['way', [400776778, 11447816387, 11447816383, 410317547],
             {'highway': 'residential', 'name': 'Bahnhofplatz', 'surface': 'asphalt'}],
            ['drop', 34546550],
            ['way', [410317547, 2582596483, 2582596423],
             {'highway': 'residential', 'name': 'Bahnhofplatz', 'surface': 'asphalt'}],
            # pin only the short flat path between SW ramp top (-12.1, -9.2, 530.1 m) and platform 1 (-4.8, 0.2)
            ['tags', 'way', 252158376, {'level': '0'}],
            ['tags', 'way', 923258902, {'name': 'Bahnhofplatz'}],
            # drop unrelated surrounding paths, residential streets and hillside stairs outside the station
            ['drop', 254710223],
            ['drop', 254710221],
            ['drop', 254710210],
            ['drop', 283533181],
            ['drop', 419356375],
            ['drop', 283533215],
            ['drop', 40546368],
            ['drop', 196767059],
            ['drop', 254710206],
            ['drop', 419356348],
            ['drop', 419356347],
            ['drop', 32973215],
            ['drop', 34546570],
            ['drop', 923258900],
            ['drop', 252158380],
            ['drop', 252158391],
            ['drop', 252158371],
        ],
        # swisstopo terrain (as above), relative to 530.4 m: Bahnhofplatz
        'spots': [
            [-49.2, 7.1, -0.9, 'ground'],
            [-45.0, 5.3, -0.9, 'ground'],
            [-21.4, -14.0, -0.6, 'ground'],
            [0.7, -32.4, -0.6, 'ground'],
            [11.0, -40.7, -0.6, 'ground'],
        ],
        'entrances': [
            ['Bahnhofplatz / Bus stop', -21.4, -14.0, 0],
            ['Tösstalstrasse (north-east stairs)', 28.4, 21.2, -0.16],
            ['Tösstalstrasse (north-east ramp)', 9.2, 54.3, -0.47],
            ['Bahnhofplatz (north-west)', -49.2, 7.1, -0.12],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'stammheim': {
        'name': 'Stammheim',
        'origin': (8.788440, 47.635525),
        'bbox': (47.63203, 8.78344, 47.63903, 8.79344),
        'extent': (-32, -96, 56, 94),
        # Winterthur-Etzwilen line station (S29): two ~170 m side platforms 1 (east, way 237728308) and 2 (west, way
        # 237728307) linked by a pedestrian underpass (way 639068568, 23.7 m, tunnel=yes, layer=-1). On the west side,
        # 24-step stairs (way 639068573) and an open 50.2 m ramp (way 639068571) climb directly onto platform 2. On the
        # east side, under the canopy, 12-step stairs (way 639068578) and a 34.0 m switchback ramp (way 639068581)
        # climb to the station forecourt, platform 1 approaches (ways 639068576 and 709818618) and bus platform
        # Stammheim, Bahnhof (8573203, way 709818627). OSM maps no lift.
        'uics': ['8506024', '8573203'],
        # Level 0 is the surface of side platforms 1 and 2, 433.9 m above sea level: swisstopo terrain (swissALTI3D,
        # height service of api3.geo.admin.ch, 10.12.2026) reads a dead-flat 433.8-433.9 m along both 170 m platform
        # centerlines (track 1 bed 433.2 m, BehiG P 55 on tracks 1 and 2). The east station forecourt, bus platform
        # way 709818627 and Bahnhofstrasse sit flat 0.6 m lower at 433.3 m (-0.15; ways 639068576 and 709818618 rise
        # gently onto platform 1).
        #   -1  -4.2  the west mouth of the pedestrian underpass (429.7 m): measured independently by both swisstopo
        #             terrain and OSM's counted 24-step west staircase (0.12 m agreement):
        #             - West open mouth (-2.5, -49.8 and -3.5, -49.8): 429.70 m.
        #             - West 24-step stairs way 639068573 (13.6 m; two AV wichtige_Treppe flights): terrain 429.70 ->
        #               433.90 m = 4.20 m vs 24 * 0.17 = 4.08 m (0.12 m agreement).
        #             - West open ramp way 639068571 (50.2 m between AV Mauer walls): climbs dead linearly in terrain
        #               429.7 -> 433.8 m (8.4 %, step-free).
        #             - Underpass way 639068568 (23.7 m) + east stub (4.1 m to 6022273462) rises gently eastwards at
        #               5.4 % from 429.7 m (-1) to 431.0 m (-0.69) at east portal (21.1, -47.3) and 431.2 m (-0.64) at
        #               the east stair foot (25.2, -46.9), confirmed independently to 0.06 m by both terrain and OSM's
        #               counted 12-step east staircase way 639068578 (433.30 -> 431.20 m = 2.10 m vs 12 * 0.17 = 2.04 m).
        #             - East switchback ramp (34.0 m of way 639068581 from 6022273462 around the two hairpins up to
        #               forecourt 6672783332 at 433.3 m = -0.15): 2.1 m / 34.0 m = 6.2 % (step-free).
        'levels': {
            -1: (-4.2, 'Underpass'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 4.2,
        'osm_edits': [
            # underpass tunnel rises gently eastwards from west mouth (-1, 429.7 m) to east portal (-0.69, 431.0 m);
            # OSM draws way 639068568 east-to-west, so incline=down
            ['tags', 'way', 639068568, {'level': '-0.69;-1', 'incline': 'down'}],
            # west 24-step stairs (-1 -> 0) and 50.2 m open west ramp (-1 -> 0, 8.4 %)
            ['tags', 'way', 639068573, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 639068571, {'level': '-1;0', 'incline': 'up'}],
            # platform 2 and platform 1 longitudinal footways at level 0
            ['tags', 'way', 642195360, {'level': '0'}],
            ['tags', 'way', 709818614, {'level': '0'}],
            ['tags', 'way', 709818615, {'level': '0'}],
            ['tags', 'way', 709818617, {'level': '0'}],
            # split east switchback ramp way 639068581 at the 12-step stair foot 6022273462 (25.2, -46.9, 431.2 m =
            # -0.64): 4.1 m stub rises -0.69 -> -0.64 (4.9 %), then 34.0 m switchback rises -0.64 -> -0.15 (6.2 %)
            ['drop', 639068581],
            ['way', [6022273456, 6022273462],
             {'highway': 'footway', 'level': '-0.69;-0.64', 'incline': 'up', 'surface': 'concrete'}],
            ['way', [6022273462, 6022273463, 6022273464, 6022273465, 6022273466, 6672783332],
             {'highway': 'footway', 'level': '-0.64;-0.15', 'incline': 'up', 'surface': 'concrete'}],
            # east 12-step stairs (-0.15 -> -0.64, 2.10 m terrain vs 2.04 m step count)
            ['tags', 'way', 639068578, {'level': '-0.15;-0.64', 'incline': 'down'}],
            # split east forecourt link way 639068576 at stairhead 6022273461 (25.8, -52.7, 433.3 m = -0.15):
            # flat 4.8 m from bus sidewalk 6672783331 to stairhead, then 14.0 m gentle 4.3 % rise up onto platform 1
            ['drop', 639068576],
            ['way', [6672783331, 6022273461],
             {'highway': 'footway', 'name': 'Bahnhofstrasse', 'level': '-0.15', 'surface': 'asphalt'}],
            ['way', [6022273461, 6672783320],
             {'highway': 'footway', 'level': '-0.15;0', 'incline': 'up', 'surface': 'asphalt'}],
            # south platform 1 approach way 709818618 rises gently 3.0 % from forecourt (-0.15) onto platform 1 (0)
            ['tags', 'way', 709818618, {'level': '-0.15;0', 'incline': 'up'}],
            # east forecourt sidewalk, bus platform 709818627 and Bahnhofstrasse/Bahnhofweg at uniform -0.15 (433.3 m)
            ['tags', 'way', 709818626, {'name': 'Bahnhofstrasse', 'level': '-0.15'}],
            ['tags', 'way', 709818627, {'level': '-0.15'}],
            ['tags', 'way', 709818624, {'name': 'Bahnhofstrasse', 'level': '-0.15'}],
            ['tags', 'way', 709818625, {'name': 'Bahnhofstrasse', 'level': '-0.15'}],
            ['tags', 'way', 709818619, {'name': 'Bahnhofstrasse', 'level': '-0.15'}],
            ['tags', 'way', 872066072, {'level': '-0.15'}],
            ['tags', 'way', 495493238, {'level': '-0.15'}],
            # drop unrelated roads/tracks away from the station
            ['drop', 495493237],
            ['drop', 495493239],
            ['drop', 195962850],
            ['drop', 477943041],
            ['drop', 709818628],
            ['drop', 709818616],
            ['drop', 1462810715],
            ['drop', 43649801],
            ['drop', 579285819],
            ['drop', 1462810713],
            ['drop', 1462810712],
            ['drop', 1462810714],
            ['drop', 1462810711],
        ],
        'entrances': [
            ['Bahnhofstrasse / Bus stop (north)', 32.2, -20.8, -0.15],
            ['Bahnhofstrasse / Bahnhofweg (south)', 41.9, -68.5, -0.15],
            ['Platform 1 (south-east forecourt)', 35.2, -80.1, -0.15],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'schottikon': {
        'name': 'Schottikon',
        'origin': (8.810235, 47.500210),
        'bbox': (47.49671, 8.80523, 47.50371, 8.81524),
        'extent': (-120, -52, 178, 36),
        # Winterthur-St. Gallen line station (S35): two ~220 m side platforms 1 (south, way 120600874) and 2 (north,
        # way 135330640) linked at their east end both at grade by the barrier-controlled Stegackerstrasse pedestrian
        # level crossing (way 824986075, nodes 9557560736-9557560737) and by the stairs-only pedestrian underpass
        # (way 497957622, 10.9 m, tunnel=yes, layer=-1) immediately east of Stegackerstrasse. South of the tracks,
        # Stegackerstrasse crosses the stream bridge (way 37386288, flat at street level) to St. Gallerstrasse and
        # bus stop Schottikon, Bahnhof (8595914), with a refuge-island zebra crossing (way 51682531). OSM maps no lift.
        'uics': ['8506035', '8595914'],
        # Level 0 is the east end of side platforms 1 and 2, the level crossing and the surrounding streets, 486.0 m
        # above sea level: swisstopo terrain (swissALTI3D via api3.geo.admin.ch, 10.12.2026) reads 486.0-486.5 m at the
        # east ends of platforms 1 and 2 (falling gently westwards to 484.3-484.8 m over ~220 m, drawn flat),
        # 485.8-486.2 m at the level crossing and tracks, 485.9-486.0 m at the north stairhead (7703368137/13205818174),
        # 485.6-485.8 m at the south stairhead (13205818175/7703368136), 485.6 m on both ends of the Stegackerstrasse
        # stream bridge (way 37386288), and 485.7-486.2 m at bus stop 8595914 on St. Gallerstrasse.
        #   -1  -3.5  the floor of pedestrian underpass way 497957622 (482.5 m), measured independently at both open
        #             lower landings clear of AV Tunnel_Unterfuehrung_Galerie (y=-4.4..+8.3) plus the 3 covered portal
        #             steps on each side:
        #             - North open lower landing (way 1436798963, y=8.5..10.0, x=138..141): dead-flat 482.90-483.00 m
        #               (-0.86); open mid-landing (way 1433538303) reads 484.40 m (-0.46; 11 steps down 1.60 m, 10 steps
        #               down 1.40 m -> 14.0-14.5 cm/step); 3 covered portal steps (way 1436798962, incline=down) drop
        #               ~0.5 m to 482.45-482.50 m.
        #             - South open lower landing (way 1436798960, y=-5.5..-4.0, x=140..143): dead-flat 483.00-483.10 m
        #               (-0.86); open mid-landing (way 497957624) reads 484.70 m (-0.37; 7 steps down 0.90 m, 12 steps
        #               down 1.65 m -> 12.9-13.8 cm/step); 3 covered portal steps (way 1436798961, incline=up) drop
        #               ~0.5 m to 482.50 m.
        #             Note: pure OSM step counts at 17 cm/step give 24 * 0.17 = 4.08 m north (-> 481.92 m) and 22 *
        #             0.17 = 3.74 m south from 485.6 m (-> 481.86 m), agreeing with each other to 0.06 m but 0.52-0.63 m
        #             deeper than open-landing terrain minus 3 steps (482.45-482.50 m). Open terrain floor taken;
        #             0.52-0.63 m disagreement noted on the phone-check list.
        'levels': {
            -1: (-3.5, 'Underpass'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 3.5,
        'osm_edits': [
            # pedestrian underpass floor (-1, 482.5 m)
            ['tags', 'way', 497957622, {'level': '-1'}],
            # north staircase: 3 covered portal steps (-0.86 -> -1, incline=down), open lower landing (-0.86, 483.0 m),
            # 10 open steps (-0.86 -> -0.46), open mid-landing (-0.46, 484.4 m), 11 open steps (-0.46 -> 0), top (0)
            ['tags', 'way', 1436798962, {'level': '-0.86;-1', 'incline': 'down'}],
            ['tags', 'way', 1436798963, {'level': '-0.86'}],
            ['tags', 'way', 497957625, {'level': '-0.86;-0.46', 'incline': 'up'}],
            ['tags', 'way', 1433538303, {'level': '-0.46'}],
            ['tags', 'way', 1433538302, {'level': '-0.46;0', 'incline': 'up'}],
            ['tags', 'way', 1436798964, {'level': '0'}],
            # south staircase: 3 covered portal steps (-1 -> -0.86, incline=up), open lower landing (-0.86, 483.0 m),
            # 12 open steps (-0.86 -> -0.37), open mid-landing (-0.37, 484.7 m), 7 open steps (-0.37 -> 0), top (0)
            ['tags', 'way', 1436798961, {'level': '-1;-0.86', 'incline': 'up'}],
            ['tags', 'way', 1436798960, {'level': '-0.86'}],
            ['tags', 'way', 1433538304, {'level': '-0.86;-0.37', 'incline': 'up'}],
            ['tags', 'way', 497957624, {'level': '-0.37'}],
            ['tags', 'way', 1433538305, {'level': '-0.37;0', 'incline': 'up'}],
            ['tags', 'way', 497957623, {'level': '0'}],
            # Stegackerstrasse stream bridge way 37386288 sits flat at 485.6 m (level 0); clear layer=1 so it does not
            # lift to level +1
            ['tags', 'way', 37386288, {'layer': None, 'level': '0'}],
            # St. Gallerstrasse north foot/cycle path (way 1011489476) and east continuation (way 1011489468, cycleway
            # with foot=yes): clear oneway=yes (cycle direction) so pedestrians walk both ways to bus stop 8595914
            ['tags', 'way', 1011489476, {'oneway': None, 'name': 'St. Gallerstrasse'}],
            ['tags', 'way', 1011489468, {'highway': 'footway', 'oneway': None, 'name': 'St. Gallerstrasse'}],
            ['tags', 'way', 712003920, {'name': 'St. Gallerstrasse'}],
            # south bus bay of Schottikon, Bahnhof (8595914, eastbound edge 161.3, -36.5 along AV Mauer x=150.3..177.3)
            # has no mapped sidewalk east of marked zebra crossing way 51682531 landing node 2089430350 (153.1, -39.7):
            # add the 8.8 m sidewalk stub so eastbound buses tie on the south side via the zebra crossing
            ['way', [2089430350, [161.3, -36.5]],
             {'highway': 'footway', 'footway': 'sidewalk', 'name': 'St. Gallerstrasse', 'surface': 'asphalt'}],
        ],
        'entrances': [
            ['Stegackerstrasse (north)', 124.9, 14.4, 0],
            ['Haldenstrasse', 164.0, 25.8, 0],
            ['St. Gallerstrasse / Bus stop', 150.5, -28.7, 0],
            ['Schottikerstrasse (platform 2)', 39.0, 8.0, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'tann-duernten': {
        'name': 'Tann-Dürnten',
        'origin': (8.853165, 47.268215),
        'bbox': (47.26421, 8.84766, 47.27222, 8.85867),
        'extent': (-110, -48, 92, 58),
        # Tösstallinie station (S26): two elevated ~160 m side platforms 1 (north, way 687313981) and 2 (south,
        # way 687313984; both tagged layer=1 in OSM) crossing over Hauptstrasse (secondary road) on railway bridges
        # (ways 687313969 and 25112755) in the middle of the platforms. Three multi-flight open concrete staircases
        # (ways 1020597472, 1020597477 and 1020634757) climb from Hauptstrasse's sidewalks up to both platforms. At
        # the west end, a pedestrian underpass (way 118337012, 19.8 m) with a west ramp branch (ways 1020318781 and
        # 1020318780, 32.0 m) passes under the tracks and connects step-free via paved access roads (ways 603756875,
        # 34430859 and 31367779) to both platforms. Nearest bus stop Tann, Sonnenberg (8503171) lies 209 m south on
        # Hauptstrasse and is left out. OSM maps no lift.
        'uics': ['8503139'],
        # Level 0 is the surface of elevated side platforms 1 and 2 at the middle railway bridges over Hauptstrasse,
        # 516.7 m above sea level: swisstopo terrain (swissALTI3D via api3.geo.admin.ch, 10.12.2026) reads 516.6-517.0 m
        # on platform 1 and 516.5-517.2 m on platform 2 flanking the bridges (track 1 reads 516.9 m west and 516.7 m
        # east of bridge way 687313969). Both platforms climb ~3.5-4.0 m W -> E from 514.8-515.3 m at their west ends
        # (x=-75) to 518.7-518.9 m at their east ends (x=+75) and are drawn flat at 516.7 m.
        #   -1  -5.2  Hauptstrasse directly beneath the railway bridges (511.5 m): swisstopo terrain strips the bridges
        #             and reads dead-flat 511.40-511.50 m beneath both tracks (511.0-511.3 m south at Abernstrasse and
        #             platform 2's stair foot; 511.7-511.9 m north at platform 1's stair feet and zebra crossing
        #             way 1344078316). AV Kanton Zürich maps dedicated 2.4 m wide east (x=4.0..6.4, y=-9.5..+5.4) and
        #             west (x=-4.4..-2.0, y=-6.5..+8.4) sidewalk portals beneath the bridges.
        #   West pedestrian underpass (ways 118337012 and 1020318781/1020318780): every mouth is open in terrain:
        #   - South open mouth 349336335 (-75.3, 17.4): 512.10 m (-4.6 m = -0.88; 511.80 m 1 m inside the 3.9 m wide
        #     AV mouth), climbing smoothly south along open ramp way 31367766 (16.2 m between AV Mauer walls) to
        #     513.90 m (-0.54, 11.1 %, step-free) and flat 4.0 m way 1187869479 to Alte Tannerstrasse 338134337
        #     (-81.0, -1.8, 513.80 m = -0.56).
        #   - North open mouth 11030294930 (-71.6, 36.9): 512.80 m (-3.9 m = -0.75), climbing up two open AV
        #     wichtige_Treppe stair flights (way 1187869480, 7.0 m) to Alte Tannerstrasse north at 515.10 m (-0.31).
        #   - Tunnel junction 9410631452 (-72.5, 31.9): 512.50 m (-0.81), branching west via covered ramp way 1020318781
        #     (8.5 m, -0.81 -> -0.75) and 2.4 m wide AV Mauer concrete ramp cutting way 1020318780 (23.5 m, -0.75 ->
        #     -0.60; 3.4 % overall) out to open service lane way 34430859 at node 9410631449 (-100.4, 44.8, 513.60 m =
        #     -0.60), which climbs gently (5.5 %) to 341570054 (-79.1, 40.5, 514.90 m = -0.35).
        #   - Eichholzstrasse stairs way 1020597479 (18.5 m, step_count=15): terrain climbs 512.0 -> 516.8 m (4.80 m vs
        #     15 * 0.17 = 2.55 m, because AV maps two short stair flights separated by a sloping path; terrain taken).
        'levels': {
            -1: (-5.2, 'Underpass / Hauptstrasse'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 5.2,
        'osm_edits': [
            # clear layer=1 on the two elevated platforms so they sit at level 0
            ['tags', 'way', 687313981, {'layer': None, 'level': '0'}],
            ['tags', 'way', 687313984, {'layer': None, 'level': '0'}],
            # Hauptstrasse north sidewalks, crossing and stair approaches at level -1 (511.5-512.0 m)
            ['tags', 'way', 1020597473, {'name': 'Hauptstrasse', 'level': '-1'}],
            ['tags', 'way', 1344078313, {'name': 'Hauptstrasse', 'level': '-1'}],
            ['tags', 'way', 31367768, {'name': 'Hauptstrasse', 'level': '-1'}],
            ['tags', 'way', 1344078312, {'name': 'Hauptstrasse', 'level': '-1'}],
            ['tags', 'way', 1344078316, {'name': 'Hauptstrasse', 'level': '-1'}],
            ['tags', 'way', 1344078315, {'name': 'Hauptstrasse', 'level': '-1'}],
            ['tags', 'way', 1344078314, {'name': 'Hauptstrasse', 'level': '-1'}],
            # add AV-confirmed dedicated east and west sidewalk tunnels under the railway bridges (AV
            # Tunnel_Unterfuehrung_Galerie x=4.0..6.4 and x=-4.4..-2.0; OSM maps only the secondary carriageway
            # way 34570434 under the bridges) and drop carriageway stub way 1020634758
            ['drop', 1020634758],
            ['node', 'hs_e_s', 5.2, -9.5],
            ['node', 'hs_e_n', 5.2, 5.4],
            ['way', [9413518749, 'hs_e_s'],
             {'highway': 'footway', 'footway': 'sidewalk', 'name': 'Hauptstrasse', 'level': '-1', 'surface': 'asphalt'}],
            ['way', ['hs_e_s', 'hs_e_n'],
             {'highway': 'footway', 'footway': 'sidewalk', 'name': 'Hauptstrasse', 'level': '-1', 'tunnel': 'yes',
              'surface': 'asphalt'}],
            ['way', ['hs_e_n', 9413122917],
             {'highway': 'footway', 'footway': 'sidewalk', 'name': 'Hauptstrasse', 'level': '-1', 'surface': 'asphalt'}],
            ['node', 'hs_w_s', -3.2, -6.5],
            ['node', 'hs_w_n', -3.2, 8.4],
            ['way', [39562744, 'hs_w_s'],
             {'highway': 'footway', 'footway': 'sidewalk', 'name': 'Hauptstrasse', 'level': '-1', 'surface': 'asphalt'}],
            ['way', ['hs_w_s', 'hs_w_n'],
             {'highway': 'footway', 'footway': 'sidewalk', 'name': 'Hauptstrasse', 'level': '-1', 'tunnel': 'yes',
              'surface': 'asphalt'}],
            ['way', ['hs_w_n', 9413122934],
             {'highway': 'footway', 'footway': 'sidewalk', 'name': 'Hauptstrasse', 'level': '-1', 'surface': 'asphalt'}],
            # three multi-flight concrete staircases from Hauptstrasse (-1) up to platforms 1 and 2 (0)
            ['tags', 'way', 1020597472, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 1020597471, {'level': '0'}],
            ['tags', 'way', 1020597477, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 1020597478, {'level': '0'}],
            ['tags', 'way', 668859070, {'level': '0'}],
            ['tags', 'way', 1020634757, {'level': '-1;0', 'incline': 'up'}],
            # Eichholzstrasse stairs (18.5 m, -1 -> 0, 512.0 -> 516.8 m; two AV flights + sloped path)
            ['tags', 'way', 1020597479, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 34430858, {'level': '0'}],
            ['tags', 'way', 30810362, {'level': '0'}],
            # west pedestrian underpass way 118337012 split at junction 9410631452 (-0.81 = 512.5 m): north leg
            # -0.75 (512.8 m) -> -0.81, south leg -0.81 -> -0.88 (512.1 m)
            ['drop', 118337012],
            ['way', [11030294930, 9410631452],
             {'highway': 'footway', 'tunnel': 'yes', 'layer': '-1', 'level': '-0.75;-0.81', 'incline': 'down',
              'surface': 'concrete'}],
            ['way', [9410631452, 349336335],
             {'highway': 'footway', 'tunnel': 'yes', 'layer': '-1', 'level': '-0.81;-0.88', 'incline': 'down',
              'surface': 'concrete'}],
            # north stairs way 1187869480 (-0.31 -> -0.75) and flat Alte Tannerstrasse north top (-0.31, 515.1 m)
            ['tags', 'way', 1187869480, {'level': '-0.31;-0.75', 'incline': 'down'}],
            ['tags', 'way', 31367765, {'level': '-0.31'}],
            ['drop', 1254103120],
            ['tags', 'way', 261986815, {'level': '-0.31;-0.35', 'incline': 'down'}],
            # west ramp branch: covered way 1020318781 (-0.81 -> -0.75) + open Mauer trough way 1020318780
            # (-0.75 -> -0.60, 513.6 m at 9410631449) + walkable service road way 34430859 (-0.60 -> -0.35, 5.5 %)
            ['tags', 'way', 1020318781, {'level': '-0.81;-0.75', 'incline': 'up'}],
            ['tags', 'way', 1020318780, {'level': '-0.75;-0.60', 'incline': 'up'}],
            ['drop', 34430859],
            ['way', [341570054, 9410631447, 10916603899, 9410631449],
             {'highway': 'footway', 'name': 'Alte Tannerstrasse', 'level': '-0.35;-0.60', 'incline': 'down',
              'surface': 'asphalt'}],
            # paved north service lane way 31367779 made walkable (-0.35 -> -0.29 at kerb steps 349336332 -> 0 at
            # platform 1 west ramp approach) + ways 1020597474-1020597475 at level 0
            ['drop', 31367779],
            ['way', [341570054, 349336332],
             {'highway': 'footway', 'level': '-0.35;-0.29', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [349336332, 1330944038, 2414238711, 9413122918, 349336337],
             {'highway': 'footway', 'level': '-0.29;0', 'incline': 'up', 'surface': 'asphalt'}],
            ['tags', 'way', 1020597474, {'level': '0'}],
            ['tags', 'way', 1020597475, {'level': '0'}],
            ['tags', 'way', 1020318779, {'level': '0;-0.29', 'incline': 'down'}],
            # south open ramp way 31367766 (-0.88 -> -0.54, 11.1 % step-free) and flat stub way 1187869479 (-0.54)
            ['tags', 'way', 31367766, {'level': '-0.88;-0.54', 'incline': 'up'}],
            ['tags', 'way', 1187869479, {'level': '-0.54'}],
            # platform 2 west approach way 603756875 (Alte Tannerstrasse, 23.4 m, 0 -> -0.54: 12.0 % drawn vs 4.3 %
            # real from 514.8 m west end of platform 2); drop unpaved back track Bahnweg (way 30810397) and its stub
            # steps way 1020318778
            ['drop', 603756875],
            ['way', [9410631445, 9410631441, 338134337],
             {'highway': 'footway', 'name': 'Alte Tannerstrasse', 'level': '0;-0.54', 'incline': 'down',
              'surface': 'asphalt'}],
            ['drop', 1020318778],
            ['drop', 30810397],
            # south street loop: Abernstrasse (511.0 -> 512.7 -> 512.2 m) and Alte Tannerstrasse south (512.2 ->
            # 513.8 m = -0.54)
            ['tags', 'way', 30592640, {'name': 'Abernstrasse', 'level': '-1;-0.77', 'incline': 'down'}],
            ['tags', 'way', 30592664, {'level': '-0.87;-0.77', 'incline': 'up'}],
            ['tags', 'way', 30592687, {'level': '-0.54;-0.87', 'incline': 'down'}],
            # drop unrelated hillside/side paths and private driveways
            ['drop', 1174845571],
            ['drop', 1175744493],
            ['drop', 1187869476],
            ['drop', 30592652],
            ['drop', 34430860],
            ['drop', 34570433],
            ['drop', 1174707484],
            ['drop', 1175156992],
        ],
        'entrances': [
            ['Hauptstrasse (north)', 5.4, 31.1, -1],
            ['Hauptstrasse / Abernstrasse (south)', 0.2, -32.8, -1],
            ['Alte Tannerstrasse (north-west)', -73.5, 47.0, -0.31],
            ['Alte Tannerstrasse (south-west)', -81.0, -1.8, -0.54],
            ['Eichholzstrasse (north-east)', 25.5, 45.3, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'reutlingen': {
        'name': 'Reutlingen',
        'origin': (8.753120, 47.529010),
        'bbox': (47.52521, 8.74762, 47.53281, 8.75862),
        'extent': (-140, -108, 134, 120),
        # Winterthur-Etzwilen line halt (S29): single ~300 m side platform 1 (north-east of the single track, way
        # 96321297) separated from Reutlingen village on the south-west side by the railway. Randbühlstrasse passes
        # underneath the track in a road-and-sidewalk underpass (way 37135030, 30.8 m, tunnel=yes, layer=-1,
        # sidewalk=left) right in the middle of platform 1. On the platform (NE) side, a dead-linear 58.5 m asphalt
        # ramp (way 96321318, 10.1 %) climbs straight from the NE underpass portal onto platform 1, while Randbühlstrasse
        # NE (way 37135029) loops up at 7.1 % to the flat NW platform approach (way 96321343). On the village (SW) side,
        # 23.0 m concrete stairs (way 56305102) and the gentle 4.6-6.0 % Randbühlstrasse SW sidewalk (way 96413109) +
        # footway way 50336308 climb to the SW footpath network (way 1246005561 and 7-step metal stairs way 96413434
        # down to Reutlingerstrasse). Nearest bus stop Winterthur, Reutlingen (8590987) lies 194 m SW in the village
        # and is omitted. OSM maps no lift.
        'uics': ['8506036'],
        # Level 0 is the surface of side platform 1 at the middle above the underpass, 454.7 m above sea level:
        # swisstopo terrain (swissALTI3D via api3.geo.admin.ch, 10.12.2026) reads 454.5 m (NW) -> 454.2 m -> 454.7 m
        # (middle) -> 455.0 m -> 455.6 m (SE) along the ~300 m platform (gently sloping ~1.1 m NW -> SE, drawn flat),
        # 454.0-454.6 m along flat NW approach way 96321343 and NE Randbühlstrasse top, and 454.0-454.7 m along flat
        # SW sidewalk way 1246005561.
        #   -1  -6.0  Randbühlstrasse underpass floor (way 37135030, 448.75 m): BOTH open portals are measured directly
        #             in swisstopo terrain and agree to 0.10 m:
        #             - SW open portal 432490267 (-23.0, -12.7): 448.80 m (-5.90 m).
        #             - NE open portal 432490268 (-2.5, 10.3) and junction 8383220186 (-0.9, 12.3): 448.70 m (-6.00 m).
        #             - NE platform ramp way 96321318 (58.5 m): dead-linear in terrain from 448.70 m (-1) through
        #               449.70 -> 450.70 -> 452.00 -> 453.20 m up to 454.60 m (0) on platform 1 (10.1 %, step-free).
        #             - SW stairs way 56305102 (23.0 m, AV wichtige_Treppe): 448.80 m (-1) -> 454.40 m (0) (+5.60 m).
        #             - SW Randbühlstrasse way 96413109 (62.1 m to footway junction 639544014 at 452.50 m = -0.37,
        #               6.0 %, then 27.2 m to 1117289719 at 452.90 m = -0.30, 1.5 %; step-free) and SW footway
        #               way 50336308 (53.3 m from 639544014 at -0.37 to stairhead 1117286628 at 454.40 m = 0, 4.1 %).
        #             - NW Reutlingerstrasse metal stairs way 96413434 (step_count=7, 3.0 m): terrain climbs 453.00 ->
        #               454.30 m across stairs + 1.4 m stub way 1246005564 (1.30 m vs 7 * 0.17 = 1.19 m, 0.11 m
        #               agreement; set -0.21 = -1.26 m below level 0 so the 7 steps keep their real 1.26 m rise).
        'levels': {
            -1: (-6.0, 'Underpass'),
            0: (0.0, 'Platform'),
        },
        'level_height': 6.0,
        'osm_edits': [
            # Randbühlstrasse road-and-sidewalk underpass (way 37135030, sidewalk=left; ROAD_HIGHWAYS in tunnels are
            # skipped, so make it a walkable footway at level -1) and its 2.5 m NE portal stub way 902581779
            ['tags', 'way', 37135030, {'highway': 'footway', 'level': '-1'}],
            ['tags', 'way', 902581779, {'highway': 'footway', 'level': '-1'}],
            # NE platform ramp way 96321318 (58.5 m, 0 -> -1, 10.2 % step-free) and flat NW approach way 96321343 (0)
            ['tags', 'way', 96321318, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 96321343, {'level': '0'}],
            # split NE Randbühlstrasse way 37135029 at crest node 432490270 (35.4, 82.3, 454.5 m = 0): 81.2 m climb
            # (-1 -> 0, 7.3 % step-free) then flat level 0 back to NW approach 432490265
            ['drop', 37135029],
            ['way', [8383220186, 641263432, 1116370968, 432490269, 432490270],
             {'highway': 'residential', 'name': 'Randbühlstrasse', 'level': '-1;0', 'incline': 'up',
              'surface': 'asphalt'}],
            ['way', [432490270, 1116372586, 432490271, 641891497, 432490272, 432490265],
             {'highway': 'residential', 'name': 'Randbühlstrasse', 'level': '0', 'surface': 'asphalt'}],
            # SW concrete stairs way 56305102 (23.0 m, -1 -> 0)
            ['tags', 'way', 56305102, {'level': '-1;0', 'incline': 'up'}],
            # split SW Randbühlstrasse way 96413109 at footway junction 639544014 (-68.3, -54.4, 452.5 m = -0.37)
            ['drop', 96413109],
            ['way', [1117289719, 11583758352, 639544014],
             {'highway': 'residential', 'name': 'Randbühlstrasse', 'level': '-0.30;-0.37', 'incline': 'down',
              'surface': 'asphalt'}],
            ['way', [639544014, 1117290756, 432490266, 11583758360, 1117287297, 432490267],
             {'highway': 'residential', 'name': 'Randbühlstrasse', 'level': '-0.37;-1', 'incline': 'down',
              'surface': 'asphalt'}],
            # split SW footway way 50336308 at stairhead 1117286628 (-40.0, -12.3, 454.4 m = 0): 53.3 m gentle 4.1 %
            # climb (-0.37 -> 0) then 11.1 m flat level 0 to Etzwilerstrasse SW sidewalk 639544015
            ['drop', 50336308],
            ['way', [639544014, 11583758353, 1117289202, 1117286628],
             {'highway': 'footway', 'level': '-0.37;0', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [1117286628, 1117289038, 639544015],
             {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            # SW sidewalk way 1246005561 (454.0-454.7 m = level 0) + 7-step metal stairs way 96413434 (-0.21 -> 0)
            ['tags', 'way', 1246005561, {'name': 'Etzwilerstrasse', 'level': '0'}],
            ['tags', 'way', 1246005564, {'level': '0'}],
            ['tags', 'way', 96413434, {'level': '-0.21;0', 'incline': 'up'}],
            ['drop', 37140513],
            # drop Randbühlstrasse motorway bridge (outside station), dead-end driveway path way 96413014, and
            # surrounding agricultural tracks / distant streets
            ['drop', 1230292217],
            ['drop', 37135026],
            ['drop', 96413014],
            ['drop', 96412943],
            ['drop', 96413199],
            ['drop', 1246002821],
            ['drop', 50436292],
            ['drop', 50436328],
            ['drop', 50436329],
            ['drop', 37135027],
            ['drop', 37135241],
            ['drop', 650568045],
        ],
        'entrances': [
            ['Randbühlstrasse (south-west)', -91.6, -68.4, -0.30],
            ['Randbühlstrasse (north-west)', -116.7, 110.8, 0],
            ['Randbühlstrasse (north-east)', 35.4, 82.3, 0],
            ['Reutlingerstrasse (west stairs)', -133.1, 71.6, -0.21],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'langwiesen': {
        'name': 'Langwiesen',
        'origin': (8.661900, 47.683470),
        'bbox': (47.68067, 8.65790, 47.68627, 8.66590),
        'extent': (-62, -30, 118, 66),
        # Schaffhausen-Stein am Rhein line halt (S1/S29): single ~118 m side platform 1 (way 236831893, BehiG P 55) on
        # the north side of single track 820, elevated 4.6 m above Hauptstrasse and bus stop Langwiesen,
        # Hauptstrasse/Bhf (8510037). South of the railway, Bahnstrasse reaches the north side and platform 1 only
        # through pedestrian/cycle underpass way 25336898 (beneath railway bridge way 1190202861) and the open 30.8 m
        # ramp along the embankment (first segment of way 79388175). From Hauptstrasse and the bus stop, passengers
        # climb step-free via 50.2 m footpath way 79388177 (6.6 % real) or via 51.7 m footpath way 25336073 and the
        # embankment ramp. OSM maps no lift.
        'uics': ['8503426', '8510037'],
        # Level 0 is the surface of side platform 1, 409.0 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads a flat 408.8-409.1 m along the 118 m platform (409.0 m at the
        # east accesses, 409.1 m at the middle, 408.8 m at the west tip; BehiG P 55 kerb). Upper footpath way 79388175
        # along the platform sits at 408.5-409.0 m (level 0).
        #   -1  -3.7  the pedestrian/cycle underpass beneath railway bridge way 1190202861 (405.3 m; OSM maps no stairs
        #             here): measured directly on a 1.5 m swisstopo terrain profile right through the open tunnel
        #             beneath the railway bridge (swissALTI3D strips bridges):
        #             - AV south portal (92.9, -14.5): 405.40 m, under bridge (93.3, -11.2): 405.30 m, AV north portal
        #               (93.8, -8.2): 405.10 m, north mouth (94.2, -5.2): 405.20 m (flat at 405.3 m = level -1).
        #             - South approach (7.1 m direct from Bahnstrasse junction 276062972 at 406.30 m down to AV south
        #               portal at 405.40 m, omitting intermediate node 276062987 so snap() does not bunch the drop onto
        #               the upper 4.4 m): 0.9 m real / 12.7 % real, 8.9 % drawn (step-free).
        #             - Open 30.8 m embankment ramp (way 79388175, (94.2, -5.2) -> (63.6, -8.6)): climbs dead linearly
        #               in terrain 405.20 -> 406.00 -> 407.10 -> 407.60 -> 408.40 -> 408.70 m (3.5 m / 30.8 m = 11.4 %
        #               real / 12.0 % drawn to level 0, step-free).
        #   -1.13     Hauptstrasse sidewalks and bus stop 8510037 (Langwiesen, Hauptstrasse/Bhf): dead-flat 404.2-404.4 m
        #             (-4.6 m real -> snapped -1.13), kept untagged with terrain spots so open_air=True lets tie_stops
        #             bind both bus edges onto Hauptstrasse's south sidewalk. Reached gently via 50.2 m footpath way
        #             79388177 (407.7 -> 406.8 -> 404.4 m, 6.6 % real) and 51.7 m footpath way 25336073 (405.2 ->
        #             404.3 m, 1.7 % real).
        'levels': {
            -1: (-3.7, 'Underpass'),
            0: (0.0, 'Platform'),
        },
        'level_height': 3.7,
        'osm_edits': [
            # make platform 1 explicitly area=yes (OSM omits area=yes on closed way 236831893)
            ['tags', 'way', 236831893, {'area': 'yes'}],
            # split underpass way 25336898 at the AV south portal (92.9, -14.5, 405.4 m = -1): 9.4 m flat level -1
            # tunnel through the railway bridge to north mouth 276062998 (405.2 m), and 7.1 m direct south approach
            # from Bahnstrasse 276062972 (406.3 m -> snapped -0.83) to -1 (12.7 % real / 8.9 % drawn)
            ['node', 'up_s', 92.9, -14.5],
            ['drop', 25336898],
            ['drop', 253257570],
            ['way', ['up_s', 276062998],
             {'highway': 'footway', 'tunnel': 'yes', 'layer': '-1', 'level': '-1', 'surface': 'asphalt'}],
            ['way', [276062972, 'up_s'],
             {'highway': 'footway', 'name': 'Bahnstrasse', 'surface': 'asphalt'}],
            # split way 79388175 into: (a) 30.8 m open embankment ramp (-1 -> 0, 12.0 % drawn / 11.4 % real),
            # (b) flat platform-side footpath along level 0 to middle access 926884629 (14.5, 11.8), and
            # (c) untagged gentle open-air north descent (18.1 m, 408.5 -> 407.7 m) to the fork with way 79388177;
            # drop northern apartment-building passage leg (926884731 -> 13100491351)
            ['drop', 79388175],
            ['way', [276062998, 1642030130],
             {'highway': 'footway', 'level': '-1;0', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [1642030130, 11051316855, 11051316854, 2447999423, 11051316853, 2447999425, 13334959387,
                     926884668, 11051316852, 11051316851, 926884629],
             {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            ['way', [926884629, 11051316850, 2447999429, 11051316849, 926884731],
             {'highway': 'footway', 'surface': 'asphalt'}],
            # platform 1 access links at level 0
            ['tags', 'way', 236831891, {'level': '0'}],
            ['tags', 'way', 1454032950, {'level': '0'}],
            ['tags', 'way', 1454032951, {'level': '0'}],
            ['tags', 'way', 236831890, {'level': '0'}],
            # keep open footpaths way 79388177 (50.2 m, 407.7 -> 404.4 m, 6.6 % real) and way 25336073 (51.7 m,
            # 405.2 -> 404.3 m, 1.7 % real) plus Hauptstrasse sidewalks untagged with terrain spots so ground slopes
            # smoothly and open_air=True lets tie_stops bind both bus edges of 8510037 cleanly; name both outdoor
            # footpaths so their level ~-1 stretch does not inherit "the underpass"
            ['tags', 'way', 79388177, {'name': 'the footpath'}],
            ['tags', 'way', 25336073, {'name': 'the footpath'}],
            ['tags', 'way', 1354149267, {'name': 'Hauptstrasse'}],
            ['tags', 'way', 1354149254, {'name': 'Hauptstrasse'}],
            ['drop', 1354149268],
            ['drop', 1354149266],
            ['way', [8004721787, [108.0, 45.2]],
             {'highway': 'footway', 'footway': 'sidewalk', 'name': 'Hauptstrasse', 'surface': 'asphalt'}],
            ['drop', 1354149242],
            # clip Bahnstrasse south of the tracks cleanly between west access (-19.8, -4.2, level 0) and south
            # underpass junction 276062972 (90.3, -21.0, 406.3 m -> snapped -0.83)
            ['drop', 27589800],
            ['way', [926884558, 276062974, 11051316835, 11051316836, 276062973, 276062972],
             {'highway': 'residential', 'name': 'Bahnstrasse', 'surface': 'asphalt'}],
            # drop unrelated side streets, driveways, apartment building passages and dead-end stubs
            ['drop', 1425287958],
            ['drop', 1425287957],
            ['drop', 1354149264],
            ['drop', 1354149255],
            ['drop', 1354149969],
            ['drop', 25728213],
            ['drop', 25728215],
            ['drop', 79388166],
            ['drop', 80061170],
            ['drop', 79388170],
            ['drop', 79388183],
        ],
        # swisstopo terrain (as above), relative to 409.0 m: footpath fork, Hauptstrasse sidewalks (-4.6 m -> snapped
        # -1.13) and Bahnstrasse (-0.1 m west -> snapped 0; -2.7 m at south underpass junction -> snapped -0.83)
        'spots': [
            [24.8, 26.0, -1.3, 'ground'],
            [67.1, 52.9, -4.6, 'ground'],
            [84.1, 48.3, -4.6, 'ground'],
            [100.3, 46.1, -4.7, 'ground'],
            [108.0, 45.2, -4.7, 'ground'],
            [86.3, 59.8, -4.8, 'ground'],
            [-19.8, -4.2, -0.1, 'ground'],
            [30.4, -15.6, -1.0, 'ground'],
            [67.7, -19.8, -1.6, 'ground'],
            [90.3, -21.0, -2.7, 'ground'],
        ],
        'area_names': [
            [93.5, -10.0, -1, ''],
        ],
        'stop_names': [
            [68.2, 53.1, 'Langwiesen, Hauptstrasse/Bhf (towards east)', 'bus'],
            [106.4, 40.9, 'Langwiesen, Hauptstrasse/Bhf (east stop)', 'bus'],
        ],
        'entrances': [
            ['Hauptstrasse / Bus stop (west)', 67.1, 52.9, -1.13],
            ['Hauptstrasse / Bus stop (east)', 108.0, 45.2, -1.17],
            ['Hauptstrasse (north crossing)', 86.3, 59.8, -1.21],
            ['Bahnstrasse (south underpass)', 90.3, -21.0, -0.83],
            ['Bahnstrasse (west)', -19.8, -4.2, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'saland': {
        'name': 'Saland',
        'origin': (8.853865, 47.394590),
        'bbox': (47.39179, 8.84987, 47.39739, 8.85787),
        'extent': (-40, -145, 72, 108),
        # Tösstal line crossing station (S26): two ~169 m side platforms 1 (east, way 236297572, BehiG P 55) and 2
        # (west, way 662914821, BehiG P 55) linked by stairs-only pedestrian underpass way 662914819 (16.8 m) with two
        # counted staircases (east 24 steps way 662914818, west 26 steps way 662914820), plus a barrier-controlled
        # Tösstalstrasse level crossing at the south end (nodes 305987181 / 2909983040) providing step-free access
        # between platform 1, both bus stops of Saland, Bahnhof (8583693) on Tösstalstrasse, and platform 2 via paved
        # access way 659910570 (matching OSM wheelchair=limited on station node 2443368760). OSM maps no lift.
        'uics': ['8506009', '8583693'],
        # Level 0 is the surface of side platforms 1 and 2 at the underpass, 601.2 m above sea level: swisstopo terrain
        # (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 601.3 m at platform 1's south access,
        # 601.3-601.4 m at platform 2's south stairhead and 601.1-601.2 m at the south Tösstalstrasse level crossing
        # (both ~169 m platforms fall gently ~0.9 m northwards to 600.4 m, drawn flat; BehiG P 55 kerbs).
        #   -1  -4.4  the central pedestrian underpass (596.8 m): four independent measurements agree within 0.12 m:
        #             - East stairs way 662914818 (24 steps from 600.80 m east stairhead): 600.80 - 24 * 0.17 = 596.72 m,
        #               matching open stairwell foot terrain 596.60 m (0.12 m agreement).
        #             - West stairs way 662914820 (26 steps from 601.30 m west stairhead): 601.30 - 26 * 0.17 = 596.88 m,
        #               matching open stairwell foot terrain 596.90 m (0.02 m agreement).
        #   ground    station forecourt (600.4-600.5 m) and Tösstalstrasse sidewalks (599.7-600.0 m at the zebra
        #             crossing, 600.2 m at northbound bus edge (56.9, -73.0), 600.7 m at southbound bus edge
        #             (51.6, -105.0), rising gently to 601.1-601.2 m at the south level crossing): kept untagged with
        #             terrain spots so open_air=True lets tie_stops bind both bus edges of 8583693 cleanly on their own
        #             sides of primary road Tösstalstrasse.
        'levels': {
            -1: (-4.4, 'Underpass'),
            0: (0.0, 'Platforms'),
        },
        'level_height': 4.4,
        'osm_edits': [
            # underpass at level -1 and both counted staircases -1;0
            ['tags', 'way', 662914819, {'level': '-1'}],
            ['tags', 'way', 662914818, {'level': '-1;0'}],
            ['tags', 'way', 662914820, {'level': '-1;0'}],
            # platform 1 and platform 2 direct access links at level 0
            ['tags', 'way', 1408243695, {'level': '0'}],
            ['tags', 'way', 1477729205, {'level': '0'}],
            ['tags', 'way', 733960587, {'level': '0'}],
            # make paved platform 2 access road (ways 659910570 and 1408243696, flat 601.2-601.3 m) walkable
            ['tags', 'way', 659910570, {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            ['tags', 'way', 1408243696, {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            # make station forecourt service ways walkable (connecting platform 1 / east stairs to Tösstalstrasse's
            # zebra crossing and west sidewalk, plus north access road along the station building to cycle/foot path
            # way 868741792); drop driveway tail onto primary carriageway node 506092339
            ['tags', 'way', 1408243703, {'highway': 'footway', 'surface': 'asphalt'}],
            ['tags', 'way', 1408243694, {'highway': 'footway', 'surface': 'asphalt'}],
            ['tags', 'way', 927530698, {'highway': 'footway', 'surface': 'asphalt'}],
            ['drop', 919725005],
            ['way', [6022532000, 6178457136, 12942201103, 14122869939],
             {'highway': 'footway', 'surface': 'asphalt'}],
            # name Tösstalstrasse sidewalks and zebra crossing
            ['tags', 'way', 1408243704, {'name': 'Tösstalstrasse'}],
            ['tags', 'way', 1552310913, {'name': 'Tösstalstrasse'}],
            ['tags', 'way', 1408243698, {'name': 'Tösstalstrasse'}],
            ['tags', 'way', 1408243700, {'name': 'Tösstalstrasse'}],
            ['tags', 'way', 1408243701, {'name': 'Tösstalstrasse'}],
            ['tags', 'way', 37882537, {'name': 'Tösstalstrasse'}],
            # clip east sidewalk way 1408243699 at its bend and extend 13.4 m south along Tösstalstrasse's east edge
            # to northbound bus stop 8583693 (56.9, -73.0) so bus transfers use the zebra crossing rather than crossing
            # primary road Tösstalstrasse
            ['drop', 1408243699],
            ['way', [12942177390, 12942177391, 12942177392, [57.2, -73.0]],
             {'highway': 'footway', 'footway': 'sidewalk', 'name': 'Tösstalstrasse', 'surface': 'asphalt'}],
            # continue west sidewalk south from 14122869939 along Tösstalstrasse (way 941457102 tags sidewalk=left)
            # past southbound bus stop 8583693 (51.6, -105.0) and across the barrier-controlled south level crossing
            # (nodes 305987181 / 2909983040) to south west-sidewalk node 6178457137 (41.5, -137.2)
            ['way', [14122869939, [51.6, -105.0], [47.9, -120.5], [46.2, -129.0], [44.8, -135.2], 6178457137],
             {'highway': 'footway', 'footway': 'sidewalk', 'name': 'Tösstalstrasse', 'surface': 'asphalt'}],
            # drop unrelated industrial-siding factory path, south side-footpath and far residential/farm ways
            ['drop', 1362062295],
            ['drop', 1362062294],
            ['drop', 1408243702],
            ['drop', 941457110],
            ['drop', 37881563],
            ['drop', 31055293],
            ['drop', 927530695],
        ],
        # swisstopo terrain (as above), relative to 601.2 m: forecourt (-0.7 to -0.8 m), Tösstalstrasse zebra crossing
        # (-1.4 to -1.5 m), east bus stop (-1.0 m), west bus stop (-0.5 m) and south level crossing (0.0 m)
        'spots': [
            [42.0, -55.0, -0.7, 'ground'],
            [40.8, -50.3, -0.8, 'ground'],
            [47.6, -52.6, -1.5, 'ground'],
            [57.1, -50.0, -1.4, 'ground'],
            [57.2, -73.0, -1.0, 'ground'],
            [50.7, -95.2, -0.7, 'ground'],
            [51.6, -105.0, -0.5, 'ground'],
            [41.5, -137.2, 0.0, 'ground'],
            [14.1, 22.8, -0.6, 'ground'],
        ],
        'stop_names': [
            [51.6, -105.0, 'Saland, Bahnhof (towards south)', 'bus'],
            [56.9, -73.0, 'Saland, Bahnhof (towards north)', 'bus'],
        ],
        'entrances': [
            ['Tösstalstrasse / Bus stop (northbound)', 57.2, -73.0, -0.11],
            ['Tösstalstrasse / Bus stop (southbound)', 51.6, -105.0, 0],
            ['Tösstalstrasse (south crossing)', 41.5, -137.2, 0],
            ['Tösstalstrasse (north path)', 14.1, 22.8, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'grueenfeld': {
        'name': 'Grüenfeld',
        'origin': (8.687360, 47.198310),
        'bbox': (47.19551, 8.68336, 47.20111, 8.69136),
        'extent': (-58, -32, 112, 62),
        # SOB Wädenswil-Einsiedeln line halt (S13): single ~167 m side platform 1 (way 121993288, BehiG P 55) on the
        # NW side of single track 670, reached step-free at grade from Frohbergstrasse / Eselweidweg (way 816252288)
        # and from the SE side (Reesstrasse / Reesweg) via stairs-only pedestrian underpass way 25767965 beneath the
        # track with open staircases on both sides (NW way 816252287 + stub way 25767963; SE L-shaped way 25767962).
        # Bus stop 8576118 (Samstagern, Frohberg) lies 113-123 m north on Bergstrasse across a residential quarter
        # under a different stop/locality name and is omitted. OSM maps no lift.
        'uics': ['8503293'],
        # Level 0 is the surface of side platform 1 at the underpass stairhead and Frohbergstrasse access (node
        # 4575686444), 592.0 m above sea level: swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch,
        # 10.12.2026) reads 592.8 m SW -> 592.6 m mid -> 592.0 m at node 4575686444 -> 589.0 m far NE along the ~2.2 %
        # SOB hill grade (drawn flat at 592.0 m; BehiG P 55 kerb).
        #   -1  -4.3  the pedestrian underpass beneath SOB track 670 (way 25767965, 5.5 m; 587.7 m): no roofs or
        #             canopies sit near the underpass (confirmed by OSM and AV Kanton Zürich), and both open mouths
        #             read dead flat in a 1 m swisstopo DTM grid, agreeing within 0.20 m:
        #             - NW open mouth (nodes 7623385832 / 281042887): flat 587.60 m (-4.40 m); open NW stairs way
        #               816252287 falls linearly 592.00 -> 590.50 -> 589.30 -> 587.60 m.
        #             - SE open mouth (node 281042884): flat 587.80 m (-4.20 m); open L-shaped SE stairs way 25767962
        #               climbs linearly 587.80 -> 589.70 (mid-bend 1364178171) -> 591.70 m (Reesstrasse node
        #               281042633).
        #             Track bed over the tunnel reads 590.80 m (3.1 m above the underpass floor).
        'levels': {
            -1: (-4.3, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.3,
        'osm_edits': [
            # NW stairs (platform 1 down to underpass), flat NW stair-foot stub on level -1, and SE L-shaped stairs
            # (underpass up to Reesstrasse); leave 5.7 m Frohbergstrasse access way 816252288 untagged so it slopes
            # smoothly from Frohbergstrasse (591.5 m) onto platform 1 (592.0 m, level 0)
            ['tags', 'way', 816252287, {'level': '-1;0', 'incline': 'down'}],
            ['tags', 'way', 25767963, {'level': '-1'}],
            ['tags', 'way', 25767962, {'level': '-1;0', 'incline': 'up'}],
            # clip Frohbergstrasse cleanly beside platform 1 (593.4 m SW -> 591.5 m at station access -> 590.3 m NE)
            ['drop', 19979504],
            ['way', [1062582699, 210359178, 1645046245, 210359179, 7623385889, 1645046244, 7623385888, 7623385887,
                     7623385886, 210359180],
             {'highway': 'residential', 'name': 'Frohbergstrasse', 'sidewalk': 'right', 'surface': 'asphalt'}],
            # make first leg of Eselweidweg walkable north from Frohbergstrasse junction 210359178
            ['drop', 45135935],
            ['way', [210359178, 1016563155],
             {'highway': 'footway', 'name': 'Eselweidweg', 'surface': 'asphalt'}],
            # clip Reesstrasse cleanly east from SE stairhead 281042633 (591.7 m) to 281041932 (591.2 m, 2.0 %, level 0)
            ['drop', 34905506],
            ['way', [281042633, 281041932],
             {'highway': 'residential', 'level': '0', 'name': 'Reesstrasse', 'surface': 'asphalt'}],
            # make flat 6.4 m Reesweg entry onto SE stairhead walkable; drop steep uphill farm track way 54685004
            ['tags', 'way', 25767904, {'highway': 'footway', 'level': '0', 'name': 'Reesweg', 'surface': 'asphalt'}],
            ['drop', 54685004],
            # drop residential footpaths outside the station neighbourhood
            ['drop', 151665323],
            ['drop', 151665321],
            ['drop', 151665322],
            ['drop', 525030549],
            ['drop', 525030550],
        ],
        # swisstopo terrain (as above), relative to 592.0 m: Frohbergstrasse (-1.7 m NE to +1.4 m SW) and Eselweidweg
        # (-1.2 m)
        'spots': [
            [98.1, 53.5, -1.7, 'ground'],
            [36.1, 24.1, -0.5, 'ground'],
            [2.8, 9.2, 0.3, 'ground'],
            [-46.4, -0.2, 1.4, 'ground'],
            [33.2, 43.2, -1.2, 'ground'],
        ],
        'entrances': [
            ['Frohbergstrasse / Eselweidweg', 36.1, 24.1, 0],
            ['Eselweidweg (north)', 33.2, 43.2, -0.18],
            ['Frohbergstrasse (south-west)', -46.4, -0.2, 0.25],
            ['Frohbergstrasse (north-east)', 98.1, 53.5, -0.35],
            ['Reesstrasse / Reesweg (south-east stairs)', 46.8, 8.5, 0],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'adliswil': {
        'name': 'Adliswil',
        'origin': (8.524075, 47.312300),
        'bbox': (47.3078, 8.5176, 47.3168, 8.5306),
        'extent': (-22, -122, 56, 66),
        # SZU Sihltal line station (S4): 131 m island platform 2/3 (multipolygon relation 11679512, outer way 110954707
        # with stair openings 852061995 and 852061994) served by an underpass beneath tracks 1-3 (ways 120714028,
        # 111425518, 111425567, 950312600). Two 26-step stairs (ways 120714029 north, 120714030 south) and a lift
        # (node 1265111143) serve the island platform. West of the tracks, 33 steps (way 849735835) climb to Zipfelweg
        # (way 847718259) and Sonnenbergfussweg (way 104129127, 41.0 m) climbs south-west out of the cutting. East of
        # the tracks, the station building (way 36889226) and its upper footbridge/lift routes carry access=no inside
        # landuse=construction (way 1499016823), leaving the east underpass corridor (way 950312600) and open ramp
        # (way 1216837705) up to Bahnhofplatz (way 36889224), Florastrasse and the covered bus station Adliswil,
        # Bahnhof (8590464, bays A-D on way 1037072909).
        'uics': ['8503096', '8590464'],
        'skip_edges': [
            ['8590464', 118.1, -291.8, 'unlettered ATLAS edge 290 m SE beside disused stop Adliswil, Baumgartenweg (8590465) on Albisstrasse'],
            ['8590464', 175.5, -200.1, 'unlettered ATLAS edge 266 m SE with no bus stop in OSM'],
        ],
        # Level 0 is the surface of island platform 2/3, 452.0 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads a dead-flat 451.9-452.1 m along the 131 m island (tracks 1-3
        # bed 451.5 m). Bahnhofplatz, Florastrasse sidewalk and the covered bus platform (bays A-D, way 1037072909)
        # sit at 450.8-451.6 m (-0.19 = 451.2 m). West of the tracks, Zipfelweg sits at 453.3-454.1 m (+0.30 = 453.3 m).
        #   -1  -4.3  the underpass beneath tracks 2-3 (447.7 m): measured by three independent OSM step counts agreeing
        #             within 0.26 m:
        #             - North & south island staircases (ways 120714029, 120714030, 26 steps each): 452.05 - 26 * 0.17
        #               = 447.63 m (-4.42 m).
        #             - West staircase (way 849735835, 33 steps, three AV wichtige_Treppe flights) from Zipfelweg
        #               (node 7927808051 at 453.50 m): 453.50 - 33 * 0.17 = 447.89 m (-4.11 m).
        #             - East underpass leg: from the island lift (-0.2, 2.7; 447.7 m) through track 1 (way 120714028
        #               east half, 12.9 m) and way 950312600 (10.4 m) = 23.3 m to the open east courtyard at node
        #               7935625885 (21.6, 7.8), which reads a flat 449.40 m (-2.60 m = -0.60) in swisstopo terrain
        #               (corroborated to 0.03 m by the 11-step stair way 1216837710 beside it: 450.0 -> 451.9 m = 1.90 m
        #               vs 11 * 0.17 = 1.87 m). Modelled as a smooth 7.4 % rise from -1 to -0.60 (through -0.78 at
        #               node 417123653), followed by the open 14.0 m ramp way 1216837705 climbing 449.40 -> 451.2 m
        #               (-0.60 -> -0.19, 12.6 %) onto Bahnhofplatz.
        #             - West Sonnenbergfussweg cutting (way 104129127, 41.0 m between AV Mauer retaining walls): climbs
        #               from 447.7 m (-1) to 453.3 m (+0.30) at 13.6 %.
        'levels': {
            -1: (-4.3, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 4.3,
        'osm_edits': [
            # island platform lift serves underpass (-1) and island platform (0)
            ['tags', 'node', 1265111143, {'level': '-1;0'}],
            # split underpass way 120714028 at island lift 1265111143: west half flat at -1 (447.7 m), east half rises
            # smoothly at 7.4 % (-1 -> -0.78 = 448.65 m) into way 950312600 (-0.78 -> -0.60 = 449.40 m)
            ['drop', 120714028],
            ['way', [1352778020, 1265111143],
             {'highway': 'footway', 'layer': '-1', 'tunnel': 'yes', 'level': '-1', 'lit': 'yes', 'surface': 'asphalt'}],
            ['way', [1265111143, 417123653],
             {'highway': 'footway', 'layer': '-1', 'tunnel': 'yes', 'level': '-1;-0.78', 'incline': 'up',
              'lit': 'yes', 'surface': 'asphalt'}],
            ['tags', 'way', 111425518, {'level': '-1'}],
            ['tags', 'way', 111425567, {'level': '-1'}],
            ['tags', 'way', 950312600, {'level': '-0.78;-0.60', 'incline': 'up'}],
            # island staircases (26 steps each) and cross-platform walkways at their tops
            ['tags', 'way', 120714029, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 120714030, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 111425516, {'level': '0'}],
            ['tags', 'way', 111425572, {'level': '0'}],
            # open east courtyard ramp (14.0 m) from east portal (-0.60, 449.4 m) to Bahnhofplatz (-0.19, 451.2 m)
            ['tags', 'way', 1216837705, {'level': '-0.60;-0.19', 'incline': 'up'}],
            # Bahnhofplatz, Florastrasse sidewalk and covered bus platform (bays A-D) at uniform -0.19 (451.2 m,
            # within 0.3 m of terrain 450.9-451.5 m); drop plaza polygon 36889224 which wraps 105 m east round blocks
            ['drop', 36889224],
            ['drop', 121527851],
            ['way', [13727740359, 1360256670, 13727740360, 10929249607, 1360256666],
             {'highway': 'footway', 'name': 'Bahnhofplatz', 'level': '-0.19', 'lit': 'yes',
              'surface': 'paving_stones'}],
            ['drop', 121597182],
            ['tags', 'way', 1499063923, {'level': '-0.19'}],
            ['drop', 1199355866],
            ['way', [10311535676, 9349125070, 9553744222],
             {'highway': 'footway', 'footway': 'sidewalk', 'name': 'Florastrasse', 'level': '-0.19',
              'lit': 'yes', 'surface': 'asphalt'}],
            # clip way 1424994881 to the 3.6 m bus-approach link, dropping the stub to underground parking lift 13098278657
            ['drop', 1424994881],
            ['way', [9553744222, 9553744221],
             {'highway': 'footway', 'level': '-0.19', 'surface': 'concrete'}],
            ['tags', 'way', 813070154, {'level': '-0.19'}],
            ['tags', 'way', 1037072909, {'level': '-0.19'}],
            ['tags', 'way', 1127851979, {'level': '-0.19'}],
            # west side: 33-step staircase to Zipfelweg (+0.30 = 453.3 m) and Sonnenbergfussweg ramp (+0.30 -> -1, 13.6 %)
            ['tags', 'way', 849735835, {'level': '-1;0.30', 'incline': 'up'}],
            ['tags', 'way', 849735836, {'level': '0.30'}],
            ['drop', 847718259],
            ['way', [7927808052, 1188083690],
             {'highway': 'footway', 'name': 'Zipfelweg', 'level': '0.30', 'lit': 'yes', 'surface': 'asphalt'}],
            ['drop', 1373488002],
            ['tags', 'way', 104129127, {'level': '0.30;-1', 'incline': 'down'}],
            # drop closed construction-zone east lift stubs (upper exits all access=no inside way 1499016823)
            ['drop', 1216837707],
            ['drop', 1216837708],
            ['drop', 1216837713],
            ['drop', 1216837701],
            ['drop', 850638864],
            ['drop', 1216837711],
            # drop underground parking stairs (access=no node 9553744218) and neighbouring shopping-centre passages
            ['drop', 1037072910],
            ['drop', 1423124155],
            ['drop', 1423124154],
            ['drop', 1013355033],
            ['drop', 1423124153],
            ['drop', 1423124152],
            ['drop', 1055667902],
            ['drop', 1055667901],
            # drop unrelated roads/sidewalks beyond the station
            ['drop', 35936085],
            ['drop', 751512620],
            ['drop', 1012860026],
            ['drop', 104129124],
            ['drop', 104129133],
            ['drop', 1192347265],
        ],
        'entrances': [
            ['Bahnhofplatz (east)', 35.4, 10.1, -0.19],
            ['Bus station (Florastrasse)', 20.5, -60.8, -0.19],
            ['Bus station (south / Albisstrasse)', 32.3, -117.1, -0.19],
            ['Zipfelweg (west stairs)', -10.2, 22.7, 0.30],
            ['Sonnenbergfussweg (west ramp)', -11.8, -36.5, 0.30],
        ],
        'area_names': [[0, 2.7, -1, 'Underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'langnau-gattikon': {
        'name': 'Langnau-Gattikon',
        'origin': (8.543963, 47.287380),
        'bbox': (47.2829, 8.5375, 47.2919, 8.5505),
        'extent': (-82, -92, 42, 92),
        # SZU Sihltal line station (S4): 121 m side platform 1 (bare line way 110980711) on the west side alongside
        # the covered bus platform Langnau-Gattikon, Bahnhof (8573161, way 157114276) and station forecourt, and 136 m
        # island platform 2/3 (way 110980715), connected by two pedestrian underpasses:
        # - South underpass (way 38376426): 23-step stairs (way 111425558) from platform 1, stairs (way 111425529) up
        #   to island 2/3, and on the open east side 18-step stairs (way 1156533981) plus an open 22.5 m ramp
        #   (way 1156533983) up to the east footpath.
        # - North underpass (way 38376430): open east ramp (way 1382772078, 20.5 m) and stairs (way 26526218), an
        #   island ramp up into island 2/3 (OSM truncates way 110980719 at 14.5 m; extended along AV Kanton Zürich's
        #   parallel Mauer retaining walls to (+0.62, +39.62), 25.8 m = 13.4 %, step-free), a 24.0 m open ramp
        #   (way 38376432) up to platform 1, stairs (way 1226607397) to Sihltalstrasse, and the Sihltalstrasse road
        #   underpass (way 38376431) emerging west to 25-step stairs (way 26526216) and a 62.2 m switchback ramp
        #   (way 27205723) up towards Langnau village. OSM maps no lift.
        'uics': ['8503097', '8573161'],
        # Level 0 is the surface of platform 1 and island platform 2/3, 468.6 m above sea level: swisstopo terrain
        # (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads a dead-flat 468.6-468.7 m along
        # platform 1 and island 2/3's centreline, and 468.2-468.7 m along bus platform 157114276 and the west forecourt.
        #   -1  -3.8  south underpass floor (464.8 m) and north underpass east mouth (464.9 m): measured independently
        #             by swisstopo terrain at open mouths and OSM step counts:
        #             - South west 23-step stairs way 111425558: terrain 468.70 -> 464.80 m = 3.90 m vs 23 * 0.17 =
        #               3.91 m (0.01 m agreement).
        #             - South open east mouth (16.7, -64.1): 464.90 m; east 18-step stairs way 1156533981 climb
        #               464.9 -> 467.6 m (-0.26; 2.7 m terrain vs 18 * 0.17 = 3.06 m, 0.36 m agreement); east open
        #               ramp way 1156533983 (22.5 m) climbs linearly 464.9 -> 467.6 m (12.4 %, step-free).
        #             - North open east mouth (6.9, 66.8): 464.90 m (-1); east open ramp way 1382772078 (20.5 m) climbs
        #               linearly 464.9 -> 467.3 m (-0.32, 12.6 %, step-free); east stairs way 26526218 climb
        #               464.9 -> 467.4 m (-0.32).
        #             - North underpass way 38376430 rises gently westward from east portal (464.90 m = -1) through the
        #               island ramp junction 1265471966 (-1.8, 65.3; 465.15 m = -0.91) to its open west mouth 453455737
        #               (-13.7, 63.3; 465.45 m = -0.83), then open approach way 38376429 rises linearly to junction
        #               290739136 (-24.0, 60.9; 466.20 m = -0.63).
        #             - Island north ramp (AV Mauer concrete walls from y=67.1 to y=39.6, centerline (-1.8, 65.3) ->
        #               (+0.62, +39.62), 25.8 m): climbs 465.15 -> 468.60 m (-0.91 -> 0, 13.4 %, step-free).
        #             - Platform 1 north ramp (way 38376432, 24.0 m from 290739136 to 12012651826): climbs linearly in
        #               terrain 466.20 -> 468.60 m (-0.63 -> 0, 10.0 %, step-free).
        #             - Sihltalstrasse underpass (way 38376431): rises westward from 466.2 m (-0.63 at 290739136)
        #               through -0.58 at east portal 453455742 to its open west mouth 298540194 (-46.8, 59.7;
        #               467.40 m = -0.32), confirmed to 0.15 m by 25-step stairs way 26526216 (467.40 -> 471.80 m =
        #               4.40 m vs 25 * 0.17 = 4.25 m; +0.84 at top) and open 62.2 m switchback ramp way 27205723
        #               (467.4 -> 473.3 m = +1.24, 9.5 %, step-free).
        'levels': {
            -1: (-3.8, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 3.8,
        'osm_edits': [
            # platform 1 (bare line way 110980711) and bus platform (bare line way 157114276): add level 0 footways
            ['way', [1265471974, 1693490003, 11374086791, 12012651828, 1265472045],
             {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            ['way', [1693489997, 1693490002, 1693490012, 1693490015, 1693490016],
             {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            # level 0 forecourt walkways and covered platform-to-bus links
            ['tags', 'way', 157114280, {'level': '0'}],
            ['tags', 'way', 1226577016, {'level': '0'}],
            ['tags', 'way', 157114282, {'level': '0'}],
            ['tags', 'way', 157114283, {'level': '0'}],
            ['tags', 'way', 110980718, {'level': '0'}],
            ['tags', 'way', 111425526, {'level': '0'}],
            ['tags', 'way', 688238887, {'level': '0'}],
            ['tags', 'way', 110980710, {'level': '0'}],
            ['tags', 'way', 1296395649, {'level': '0'}],
            ['tags', 'way', 1296395650, {'level': '0'}],
            # make the flat station forecourt / bus-bay lane walkable (clearing oneway=yes)
            ['tags', 'way', 703433061, {'highway': 'footway', 'oneway': None, 'level': '0', 'name': 'Stationsstrasse'}],
            ['tags', 'way', 688238888, {'highway': 'footway', 'oneway': None, 'level': '0', 'name': 'Bahnhofplatz'}],
            ['tags', 'way', 27313160, {'highway': 'footway', 'oneway': None, 'level': '0', 'name': 'Bahnhofplatz'}],
            ['tags', 'way', 603435043, {'highway': 'footway', 'oneway': None, 'level': '0', 'name': 'Bahnhofplatz'}],
            # south underpass flat at -1 (464.8-464.9 m)
            ['tags', 'way', 111425558, {'level': '0;-1', 'incline': 'down'}],
            ['tags', 'way', 111425577, {'level': '-1'}],
            ['tags', 'way', 38376426, {'level': '-1'}],
            ['tags', 'way', 38376427, {'level': '-1'}],
            ['tags', 'way', 703921409, {'level': '-1'}],
            ['tags', 'way', 111425529, {'level': '-1;0', 'incline': 'up'}],
            ['tags', 'way', 1156533981, {'level': '-1;-0.26', 'incline': 'up'}],
            ['tags', 'way', 1156533983, {'level': '-1;-0.26', 'incline': 'up'}],
            # clip south-east path way 217490728 to flat 467.6-467.8 m (-0.26) segment up to node 2267585072
            ['drop', 217490728],
            ['way', [6609815197, 2267585067, 2267585069, 2267585072],
             {'highway': 'footway', 'level': '-0.26'}],
            # north underpass east mouth (-1, 464.9 m), split way 1382772078 at open mouth 290739135
            ['drop', 1382772078],
            ['way', [290739134, 290739135],
             {'highway': 'footway', 'level': '-0.32;-1', 'incline': 'down', 'surface': 'asphalt'}],
            ['way', [290739135, 453455739],
             {'highway': 'footway', 'level': '-1', 'surface': 'asphalt'}],
            ['tags', 'way', 26526218, {'level': '-0.32;-1', 'incline': 'down'}],
            ['tags', 'way', 26526217, {'level': '-0.32'}],
            # split north underpass way 38376430 at island ramp foot 1265471966 (-1 east -> -0.91 mid -> -0.83 west)
            ['drop', 38376430],
            ['way', [453455739, 1265471966],
             {'highway': 'footway', 'layer': '-1', 'tunnel': 'yes', 'level': '-1;-0.91', 'incline': 'up',
              'surface': 'asphalt'}],
            ['way', [1265471966, 453455737],
             {'highway': 'footway', 'layer': '-1', 'tunnel': 'yes', 'level': '-0.91;-0.83', 'incline': 'up',
              'surface': 'asphalt'}],
            # extend OSM's truncated 14.5 m island ramp way 110980719 along AV Mauer retaining walls to (+0.65, +39.20)
            # (26.2 m, 3.45 m climb = 13.2 %, step-free); replace solid platform rectangle way 110980715 with the
            # AV-surveyed Bahnsteig U-outline notched cleanly around the Mauer ramp slot (y=39.6..53.9) and drop the
            # misplaced mid-trough cross-walk way 110980716
            ['drop', 110980715],
            ['way', [1265471994, 1265471952, 1269511724, [2.11, 52.90], [0.89, 52.81], [1.88, 39.71],
                     [-0.61, 39.52], [-1.71, 53.93], [-2.85, 53.85], 1269511742, 1265471994],
             {'railway': 'platform', 'public_transport': 'platform', 'area': 'yes', 'ref': '2;3',
              'bench': 'yes', 'bin': 'yes', 'lit': 'yes', 'shelter': 'yes', 'tactile_paving': 'yes'}],
            ['drop', 110980716],
            ['drop', 110980719],
            ['node', 'island_ramp_top', 0.65, 39.20],
            ['way', [1265471966, 'island_ramp_top'],
             {'highway': 'footway', 'level': '-0.91;0', 'incline': 'up', 'surface': 'asphalt'}],
            # north underpass west open approach (-0.83 -> -0.63 = 466.2 m at 290739136)
            ['tags', 'way', 38376429, {'level': '-0.83;-0.63', 'incline': 'up'}],
            # split way 38376432 at junction 290739136: short east mouth of Sihltalstrasse tunnel (-0.58 -> -0.63) and
            # 24.0 m open north ramp up to platform 1 (-0.63 -> 0, 10.0 %, step-free)
            ['drop', 38376432],
            ['way', [453455742, 290739136],
             {'highway': 'footway', 'level': '-0.58;-0.63', 'incline': 'down', 'surface': 'asphalt'}],
            ['way', [290739136, 11374366504, 290739138, 12012651826],
             {'highway': 'footway', 'level': '-0.63;0', 'incline': 'up', 'lit': 'yes', 'surface': 'asphalt'}],
            # stairs from north underpass junction (-0.63) up to Sihltalstrasse east sidewalk (+0.45 = 470.3 m)
            ['tags', 'way', 1226607397, {'level': '-0.63;0.45', 'incline': 'up'}],
            # Sihltalstrasse underpass (-0.32 west mouth -> -0.58 east portal), west 25-step stairs (-0.32 -> +0.84)
            # and open 62.2 m switchback ramp (-0.32 -> +1.24 = 473.3 m, 9.5 %, step-free)
            ['tags', 'way', 587372853, {'level': '-0.32'}],
            ['tags', 'way', 38376431, {'level': '-0.32;-0.58', 'incline': 'down'}],
            ['tags', 'way', 26526216, {'level': '-0.32;0.84', 'incline': 'up'}],
            ['tags', 'way', 27205723, {'level': '-0.32;1.24', 'incline': 'up'}],
            # drop unrelated surrounding roads and distant sidewalks
            ['drop', 27313161],
            ['drop', 998913180],
            ['drop', 1000244262],
            ['drop', 1000244264],
            ['drop', 1156533987],
            ['drop', 1226577011],
            ['drop', 1226577013],
            ['drop', 1226607400],
            ['drop', 1226607401],
            ['drop', 1278328048],
            ['drop', 1278328049],
            ['drop', 1339397868],
        ],
        'entrances': [
            ['Bahnhofplatz / Bus stop', -20.5, -15.5, 0],
            ['Stationsstrasse (south-west)', -20.3, -68.1, 0],
            ['South-east ramp (east side)', 18.3, -86.6, -0.26],
            ['North-east ramp (east side)', 3.6, 87.0, -0.32],
            ['Sihltalstrasse (north stairs)', -29.0, 71.3, 0.45],
            ['Langnau village (west stairs)', -58.1, 60.2, 0.84],
            ['Langnau village (west ramp)', -79.2, 71.3, 1.24],
        ],
        'area_names': [[6, -65, -1, 'South underpass'], [-4, 65, -1, 'North underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'sood-oberleimbach': {
        'name': 'Sood-Oberleimbach',
        'origin': (8.521520, 47.319620),
        'bbox': (47.3151, 8.5150, 47.3241, 8.5280),
        'extent': (-95, -56, 26, 118),
        'extent_cut': [(-95, -56, -25, 35)],        # industrial lots west of Sihltalstrasse south of the footbridge
        # SZU Sihltal line halt (S4): single 115 m side platform 1 (bare line way 110929789) on the east side of the
        # single track beside Soodstrasse, linked at grade to Soodstrasse via a building passage (way 860839682),
        # the footbridge forecourt (way 136134945), the north approach (way 858123608) and the barrier-controlled
        # Soodstrasse level crossing (node 8004095802) north to rail-replacement bus stop Adliswil, Sood (8511412).
        # A tall pedestrian footbridge (way 1159736952 over the railway + way 1217525665 over primary road
        # Sihltalstrasse) links platform 1 to the west forecourt (lift node 10784750701 and four-flight concrete stair
        # tower) and directly onto hillside path Bürgliweg (way 10589817) in the west, with a lift (node 7904829542)
        # and two-turn spiral staircase (ways 1159705254 and 1159705250, 20 + 20 steps) on the platform side.
        'uics': ['8503095', '8511412'],
        # Level 0 is the surface of side platform 1, 443.7 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads a dead-flat 443.6-443.8 m along the 115 m platform,
        # 443.0-443.6 m along Soodstrasse east, 443.3-443.5 m at the west tower base and bus stop 8511412, and
        # 442.9 m at the north level crossing.
        #    1  +6.7  the pedestrian footbridge over the SZU railway (450.4 m): measured by OSM's counted east spiral
        #             staircase (ways 1159705254 and 1159705250, 20 + 20 = 40 steps at 17 cm/step = 6.8 m above its
        #             443.6 m foot -> 450.4 m, +6.7 m above platform 1), corroborated by the four 5.0 m concrete stair
        #             flights in the west tower (20 m horizontal run) and 15 kV catenary clearance.
        #             - Disagreement (>0.5 m): at the west abutment onto Bürgliweg (node 10785165259, (-87.2, +70.9)),
        #               open swisstopo terrain reads 448.40 m (+4.7 m = +0.70, 2.0 m lower than the 450.4 m east deck).
        #               West span way 1217525665 (46.4 m) over Sihltalstrasse (443.6 m) is modelled sloping gently down
        #               at 4.3 % (1 -> 0.70, keeping 5.8 m clearance over Sihltalstrasse at midspan); flagged to check
        #               on site whether the west span slopes ~4.3 % or the east spiral risers are shallower.
        'levels': {
            0: (0.0, 'Street level'),
            1: (6.7, 'Footbridge'),
        },
        'level_height': 6.7,
        'osm_edits': [
            # platform 1 (bare line way 110929789): add level 0 footway along its nodes
            ['way', [1265011518, 1265011531, 12012410581, 12012410579, 12012410582, 1265011502, 12012410583,
                     12012410578, 12012410584, 1265011540, 12012410585, 8023279901, 1998270277, 1493772779,
                     1265011506],
             {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            # east and west footbridge lifts serve level 0 and level 1
            ['tags', 'node', 7904829542, {'level': '0;1'}],
            ['tags', 'node', 10784750701, {'level': '0;1'}],
            # level 0 ground approaches, building passage, Soodstrasse east sidewalk and north level crossing
            ['tags', 'way', 860839682, {'level': '0'}],
            ['tags', 'way', 860839681, {'level': '0'}],
            ['tags', 'way', 136134945, {'level': '0'}],
            ['tags', 'way', 136134944, {'level': '0'}],
            ['tags', 'way', 1159705239, {'level': '0'}],
            ['tags', 'way', 1159705236, {'level': '0'}],
            ['tags', 'way', 858123608, {'level': '0'}],
            ['tags', 'way', 858616465, {'level': '0'}],
            ['tags', 'way', 1159705252, {'level': '0'}],
            ['tags', 'way', 1159705243, {'level': '0'}],
            ['tags', 'way', 1159705246, {'level': '0'}],
            # clip Soodstrasse east sidewalk way 858616459 to [8004095795, 1493772783] and south approach 963431195
            ['drop', 858616459],
            ['way', [8004095795, 1493772783],
             {'highway': 'footway', 'footway': 'sidewalk', 'name': 'Soodstrasse', 'level': '0', 'surface': 'asphalt'}],
            ['drop', 963431195],
            ['way', [12012410580, 1265011518],
             {'highway': 'footway', 'level': '0', 'lit': 'yes', 'surface': 'asphalt'}],
            # clip north level-crossing sidewalk way 1159705256 at west forecourt junction 8004095808 (carries bus 8511412)
            ['drop', 1159705256],
            ['way', [8004095800, 8004095801, 8004095802, 8004095803, 8004095804, 8004095805, 8004095806, 8004095807,
                     8004095808],
             {'highway': 'footway', 'footway': 'sidewalk', 'name': 'Soodstrasse', 'level': '0', 'lit': 'yes',
              'surface': 'asphalt'}],
            # make flat west forecourt lane way 1064288720 walkable between west tower 5957115986 and sidewalk 8004095808
            ['drop', 1064288720],
            ['way', [8004095808, 3599348689, 3599348686, 3599348682, 5957115986],
             {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            # east two-turn spiral staircase (20 + 20 = 40 steps, 0 -> 0.5 -> 1)
            ['tags', 'way', 1159705254, {'level': '0;0.5', 'incline': 'up'}],
            ['tags', 'way', 1159705250, {'level': '0.5;1', 'incline': 'up'}],
            # west four-flight concrete stair tower (0 -> 0.25 -> 0.5 -> 0.75 -> 1)
            ['tags', 'way', 1159705253, {'level': '0;0.25', 'incline': 'up'}],
            ['tags', 'way', 1159705257, {'level': '0.25'}],
            ['tags', 'way', 1159705233, {'level': '0.25;0.5', 'incline': 'up'}],
            ['tags', 'way', 1159705249, {'level': '0.5'}],
            ['tags', 'way', 630935804, {'level': '0.5;0.75', 'incline': 'up'}],
            ['tags', 'way', 1159705240, {'level': '0.75'}],
            ['tags', 'way', 1159705242, {'level': '0.75;1', 'incline': 'up'}],
            # footbridge deck over the railway (level 1 = +6.7 m = 450.4 m) and lift links
            ['tags', 'way', 1159736952, {'level': '1'}],
            ['tags', 'way', 1159705234, {'level': '1'}],
            ['tags', 'way', 1159705245, {'level': '1'}],
            # west bridge span over Sihltalstrasse slopes gently (4.3 %) from 450.4 m (1) to Bürgliweg 448.4 m (0.70);
            # OSM draws way 1217525665 west-to-east (10785165259 -> 11281289704), so incline=up
            ['tags', 'way', 1217525665, {'level': '0.70;1', 'incline': 'up'}],
            ['tags', 'way', 10589817, {'level': '0.70', 'name': 'Bürgliweg'}],
            # drop dead-end upper office building stairs/footbridge (layer=3 into building 36005114)
            ['drop', 1159705235],
            ['drop', 1159705258],
            ['drop', 1159705247],
            ['drop', 1159705244],
            # drop unrelated surrounding roads, crossings and distant sidewalks
            ['drop', 26233435],
            ['drop', 35962434],
            ['drop', 35962438],
            ['drop', 36392329],
            ['drop', 110929787],
            ['drop', 136134422],
            ['drop', 136134423],
            ['drop', 354174494],
            ['drop', 504628722],
            ['drop', 604628407],
            ['drop', 604628408],
            ['drop', 604628409],
            ['drop', 604628850],
            ['drop', 858616463],
            ['drop', 858616464],
            ['drop', 859673992],
            ['drop', 930557156],
            ['drop', 1159705255],
            ['drop', 1159705260],
            ['drop', 1161108645],
            ['drop', 1191834542],
            ['drop', 1191834546],
            ['drop', 1191834547],
            ['drop', 1191834548],
            ['drop', 1191834549],
            ['drop', 1191834550],
            ['drop', 1191834552],
            ['drop', 1191834553],
            ['drop', 1226247448],
            ['drop', 1370389607],
            ['drop', 1370389608],
        ],
        'entrances': [
            ['Soodstrasse (east forecourt)', 11.8, 49.9, 0],
            ['Soodstrasse (south building passage)', 19.2, 40.6, 0],
            ['Soodstrasse (south platform end)', 7.4, -50.7, 0],
            ['West forecourt (footbridge tower)', -16.4, 47.1, 0],
            ['Bürgliweg (west footbridge)', -91.1, 72.7, 0.70],
        ],
        'area_names': [[-10, 47, 1, 'Footbridge']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'wildpark-hoefli': {
        'name': 'Wildpark-Höfli',
        'origin': (8.535660, 47.296540),
        'bbox': (47.2920, 8.5292, 47.3010, 8.5422),
        'extent': (-76, -48, 40, 64),
        # SZU Sihltal line halt (S4): single 112 m side platform 1 (bare line way 110954716) on the NE side of the
        # single track, whose sole access is a foot/cycle underpass (way 35781842, tagged highway=service, motorcar=no,
        # lcn=yes, tunnel=yes) passing beneath both primary road Sihltalstrasse and the SZU railway. On the east side,
        # an open ramp (ways 35781843 + 110954722, 44.2 m) climbs step-free onto platform 1, while a side path (way
        # 688563190) and 5-step stairs (way 826292405) climb towards Sihluferweg and Stirnemannsteg. On the west side,
        # Zelgweg (way 1194690819, 27.9 m) climbs step-free out of the cutting and stairs (ways 1218243854 + 1218243857)
        # climb directly up to the Sihltalstrasse west sidewalk (way 1218243862). Rail-replacement bus stop 8511414
        # (Langnau am Albis, Zelg) lies 135 m SW along residential Zelgweg and is left out. OSM maps no lift.
        'uics': ['8503089'],
        # Level 0 is the surface of side platform 1 at its ramp access (node 1265111147), 461.1 m above sea level:
        # swisstopo terrain (swissALTI3D, height service of api3.geo.admin.ch, 10.12.2026) reads 460.9-461.6 m along
        # the 112 m platform (461.1 m at the ramp top and access), 460.2 m on Zelgweg above the west cutting (-0.23)
        # and 460.3 m on the Sihltalstrasse west sidewalk (-0.20).
        #   -1  -4.0  the pedestrian/cycle underpass (way 35781842, 457.1 m): measured identically to 0.00 m at BOTH
        #             open mouths clear of cover:
        #             - West open mouth (33980282, -49.1, +23.0): 457.10 m.
        #             - East open mouth (418374174, -33.7, +34.8): 457.10 m.
        #             - East ramp up to platform 1 (ways 35781843 + 110954722, 44.2 m): dead linear in terrain
        #               457.10 -> 457.80 -> 458.70 -> 461.10 m (9.0 %, step-free).
        #             - West Zelgweg ramp (way 1194690819, 27.9 m): dead linear in terrain 460.20 -> 457.10 m
        #               (11.1 %, step-free).
        #             - West stairs to Sihltalstrasse (ways 1218243854 + 1218243857, 10.6 m, AV wichtige_Treppe):
        #               open in terrain 457.10 -> 460.30 m (-1 -> -0.20).
        #             - NE 5-step stairs to Sihluferweg (way 826292405): terrain 459.80 -> 460.60 m = 0.80 m vs
        #               5 * 0.17 = 0.85 m (0.05 m agreement).
        'levels': {
            -1: (-4.0, 'Underpass'),
            0: (0.0, 'Platform'),
        },
        'level_height': 4.0,
        'osm_edits': [
            # platform 1 (bare line way 110954716): add level 0 footway along its nodes
            ['way', [1265111198, 1265111165, 1265111147, 1265111183],
             {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            # underpass tunnel (highway=service, motorcar=no -> footway) flat at level -1 (457.1 m)
            ['tags', 'way', 35781842, {'highway': 'footway', 'level': '-1'}],
            # east ramp up to platform 1: way 35781843 (-1 -> -0.83 = 457.8 m, 9.6 %) + way 110954722 split at
            # shortcut junction 6457268950 (-0.60 = 458.7 m) and ramp top 1265111185 (0 = 461.1 m)
            ['tags', 'way', 35781843, {'highway': 'footway', 'level': '-1;-0.83', 'incline': 'up'}],
            ['drop', 110954722],
            ['way', [1265111213, 6457268950],
             {'highway': 'footway', 'level': '-0.83;-0.60', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [6457268950, 1265111185],
             {'highway': 'footway', 'level': '-0.60;0', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [1265111185, 1265111147],
             {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            # NE path way 688563190 (motorcar=no -> footway) split at 314722200 (-0.48 = 459.2 m), shortcut 688565020
            # (-0.48 -> -0.60) and 5-step stairs way 826292405 (-0.13 -> -0.33 = 460.6 -> 459.8 m)
            ['drop', 688563190],
            ['way', [1265111213, 314722200],
             {'highway': 'footway', 'level': '-0.83;-0.48', 'incline': 'up', 'surface': 'asphalt'}],
            ['way', [314722200, 290739100],
             {'highway': 'footway', 'level': '-0.48;-0.33', 'incline': 'up', 'surface': 'asphalt'}],
            ['tags', 'way', 688565020, {'level': '-0.48;-0.60', 'incline': 'down'}],
            ['tags', 'way', 826292405, {'level': '-0.13;-0.33', 'incline': 'down'}],
            # west Zelgweg ramp (way 1194690819, motorcar=no -> footway) split at stair branch 11288500343 (-1)
            ['drop', 1194690819],
            ['way', [11088780644, 11088780645, 11288500343],
             {'highway': 'footway', 'name': 'Zelgweg', 'level': '-0.23;-1', 'incline': 'down',
              'lit': 'yes', 'surface': 'asphalt'}],
            ['way', [11288500343, 33980282],
             {'highway': 'footway', 'name': 'Zelgweg', 'level': '-1', 'lit': 'yes', 'surface': 'asphalt'}],
            # west stairs (ways 1218243854 + 1218243857 merged into one flight -1 -> -0.20) to Sihltalstrasse sidewalk
            ['tags', 'way', 1218243852, {'level': '-1'}],
            ['drop', 1218243854],
            ['drop', 1218243857],
            ['way', [11288500367, 11288500313, 11288500352],
             {'highway': 'steps', 'incline': 'up', 'level': '-1;-0.20', 'surface': 'concrete'}],
            ['tags', 'way', 1218243862, {'level': '-0.20', 'name': 'Sihltalstrasse'}],
            # drop unrelated surrounding paths, driveways and distant trails
            ['drop', 5053165],
            ['drop', 5053166],
            ['drop', 26526208],
            ['drop', 28289619],
            ['drop', 28729535],
            ['drop', 37211330],
            ['drop', 217544145],
            ['drop', 826292406],
            ['drop', 1104401252],
            ['drop', 1194690820],
            ['drop', 1218059828],
            ['drop', 1218202975],
            ['drop', 1235478270],
        ],
        'entrances': [
            ['Zelgweg (west ramp)', -72.0, 7.1, -0.23],
            ['Sihltalstrasse (west stairs)', -52.6, 38.0, -0.20],
            ['Sihluferweg / Stirnemannsteg (north-east)', -5.2, 57.6, -0.13],
        ],
        'area_names': [[-41, 29, -1, 'Underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'sihlau': {
        'name': 'Sihlau',
        'origin': (8.525160, 47.303280),
        'bbox': (47.2988, 8.5187, 47.3078, 8.5317),
        'extent': (-60, -68, 66, 78),
        # SZU Sihltal line halt (S4): single 134 m side platform 1 (bare line way 110954721) on the SW side of the
        # single track beside Sihlaustrasse, reached step-free at grade from Sihlaustrasse via flat NW and SE paths
        # (ways 110954709 and 110954715) and via 3-step central stairs (way 1217130445). A cross-track pedestrian
        # underpass (way 33523689, 21.0 m) is the sole crossing to Sihlstrasse on the NE side (carrying rail-replacement
        # bus stop Adliswil, Sihlau, 8511413) and the Sihl riverbank path (way 1217130447): four-flight open stairs
        # (ways 1433095321, 1433095319, 1433095317, 878964184) and an open 33.6 m ramp (ways 878964185 + 28729546) on
        # the NE side, and three-flight open stairs with stroller runnels only (ways 38504236, 1433095314, 1433095312)
        # on the SW side. OSM maps no lift.
        'uics': ['8503099', '8511413'],
        # Level 0 is the surface of side platform 1, 457.0 m above sea level: swisstopo terrain (swissALTI3D, height
        # service of api3.geo.admin.ch, 10.12.2026) reads 456.8-457.3 m along the 134 m platform (457.0 m along centre
        # and access). Sihlaustrasse SW sits flat 0.5 m lower at 456.3-456.8 m (-0.14 = 456.5 m; confirmed to 0.01 m by
        # 3-step central stairs way 1217130445: 0.50 m terrain vs 3 * 0.17 = 0.51 m), and Sihlstrasse NE sidewalk
        # carrying bus stop 8511413 sits at 456.1-456.5 m (-0.19 = 456.3 m).
        #   -1  -3.6  NE mouth of the cross-track pedestrian underpass (453.4 m): measured directly in open swisstopo
        #             terrain at BOTH open mouths clear of cover:
        #             - NE open mouth (-12.9, 40.9 to -11.8, 42.0): dead-flat 453.40 m (-1).
        #             - SW open mouth (-27.7, 24.0 to -26.6, 22.9): dead-flat 454.10 m (-0.81; tunnel rises gently SW
        #               at 3.3 % over 21.0 m).
        #             - NE four-flight open stairs (four AV wichtige_Treppe): climb linearly in terrain 453.4 -> 453.9 ->
        #               454.7 -> 455.4 -> 456.1 m (-1 -> -0.86 -> -0.64 -> -0.44 -> -0.19).
        #             - NE open ramp (ways 878964185 + 28729546, 33.6 m): climbs linearly in terrain 453.4 -> 453.9 ->
        #               456.3 m (8.0 % on way 28729546, step-free).
        #             - SW three-flight open stairs (three AV wichtige_Treppe, ramp:stroller=yes): climb linearly in
        #               terrain 454.1 -> 454.9 -> 455.6 -> 456.4 m (-0.81 -> -0.58 -> -0.39 -> -0.14).
        'levels': {
            -1: (-3.6, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 3.6,
        'osm_edits': [
            # platform 1 (bare line way 110954721): add level 0 footway along its nodes
            ['way', [1265111163, 11277721096, 1265111149, 1265111177, 1265111196],
             {'highway': 'footway', 'level': '0', 'surface': 'asphalt'}],
            # Sihlaustrasse SW (-0.14 = 456.5 m), flat NW/SE platform approaches (-0.14 -> 0) and 3-step stairs
            ['drop', 33523690],
            ['way', [1265111205, 11083729854, 382373227],
             {'highway': 'residential', 'name': 'Sihlaustrasse', 'level': '-0.14', 'surface': 'asphalt'}],
            ['tags', 'way', 1217130448, {'level': '-0.14'}],
            ['tags', 'way', 1217130438, {'level': '-0.14'}],
            ['tags', 'way', 1217130445, {'level': '-0.14;0', 'incline': 'up'}],
            ['tags', 'way', 1217130443, {'level': '0'}],
            ['tags', 'way', 110954709, {'level': '-0.14;0', 'incline': 'up'}],
            ['tags', 'way', 110954715, {'level': '-0.14;0', 'incline': 'up'}],
            ['tags', 'way', 531932888, {'level': '-0.14'}],
            ['tags', 'way', 1433095311, {'level': '-0.14'}],
            # Sihlstrasse NE sidewalk (level 0, terrain 456.1-456.5 m, carrying bus stop 8511413 at (+15.1, +2.2)):
            # insert node 'bus_sihlau' at (18.1, 5.0) directly beside 8511413 (4.1 m) so it ties to Sihlstrasse
            # rather than platform 1 across the track
            ['drop', 1433095310],
            ['node', 'bus_sihlau', 18.1, 5.0],
            ['way', [13171674874, 13171674879, 13171674866, 'bus_sihlau', 13171674875],
             {'highway': 'footway', 'footway': 'sidewalk', 'name': 'Sihlstrasse', 'level': '0',
              'surface': 'asphalt'}],
            ['drop', 1217130451],
            ['way', [11277601162, 8176940652, 13171674874],
             {'highway': 'footway', 'name': 'Sihlstrasse', 'level': '0', 'surface': 'asphalt'}],
            # underpass tunnel rises gently SW (-1 NE = 453.4 m -> -0.81 SW = 454.1 m, 3.3 %)
            ['tags', 'way', 33523689, {'level': '-1;-0.81', 'incline': 'up'}],
            # SW open mouth (-0.81) and three-flight stairs up to Sihlaustrasse (-0.14)
            ['tags', 'way', 1217130449, {'level': '-0.81'}],
            ['tags', 'way', 38504236, {'level': '-0.81;-0.58', 'incline': 'up'}],
            ['tags', 'way', 1433095315, {'level': '-0.58'}],
            ['tags', 'way', 1433095314, {'level': '-0.58;-0.39', 'incline': 'up'}],
            ['tags', 'way', 1433095313, {'level': '-0.39'}],
            ['tags', 'way', 1433095312, {'level': '-0.39;-0.14', 'incline': 'up'}],
            # NE open mouth (-1), split way 878964185 at stair branch 8176940653
            ['drop', 878964185],
            ['way', [315878492, 8176940653],
             {'highway': 'footway', 'level': '-0.86;-1', 'incline': 'down', 'surface': 'asphalt'}],
            ['way', [8176940653, 8176940654],
             {'highway': 'footway', 'level': '-1', 'surface': 'asphalt'}],
            # NE four-flight stairs (-1 -> -0.86 -> -0.64 -> -0.44 -> 0)
            ['tags', 'way', 1433095322, {'level': '-1'}],
            ['tags', 'way', 1433095321, {'level': '-1;-0.86', 'incline': 'up'}],
            ['tags', 'way', 1433095320, {'level': '-0.86'}],
            ['tags', 'way', 1433095319, {'level': '-0.86;-0.64', 'incline': 'up'}],
            ['tags', 'way', 1433095318, {'level': '-0.64'}],
            ['tags', 'way', 1433095317, {'level': '-0.64;-0.44', 'incline': 'up'}],
            ['tags', 'way', 1433095316, {'level': '-0.44'}],
            ['tags', 'way', 878964184, {'level': '-0.44;0', 'incline': 'up'}],
            # NE open ramp (way 28729546, 29.9 m, 0 -> -0.86 = 10.4 % drawn / 8.0 % real, step-free) and riverbank path
            ['tags', 'way', 28729546, {'level': '0;-0.86', 'incline': 'down'}],
            ['tags', 'way', 1217130447, {'level': '-0.86', 'name': 'Sihlausteg'}],
            # drop unrelated surrounding roads and driveways
            ['drop', 5053164],
            ['drop', 516834600],
            ['drop', 28729547],
            ['drop', 36786161],
            ['drop', 109887730],
            ['drop', 448850253],
            ['drop', 963198269],
            ['drop', 1194021728],
            ['drop', 1433095309],
        ],
        'entrances': [
            ['Sihlaustrasse (south-west)', -17.2, 17.8, -0.14],
            ['Sihlaustrasse (north-west)', -53.3, 56.6, -0.14],
            ['Sihlaustrasse (south-east)', 60.8, -59.8, -0.14],
            ['Sihlstrasse / Bus stop (north-east)', 4.7, 19.1, 0],
            ['Sihl riverbank (north-east underpass)', 17.3, 71.5, -0.86],
        ],
        'area_names': [[-20, 33, -1, 'Underpass']],
        'layers': ['sectors.json', 'boards.json', 'furniture.json'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'biel': {
        'name': 'Biel/Bienne',
        'origin': (7.24294, 47.13243),
        'bbox': (47.1280, 7.2355, 47.1370, 7.2505),
        'extent': (-180, -135, 210, 185),
        # Biel/Bienne: elevated SBB platforms 1-10 (relations 10216208-10216212, OSM level 1, BehiG P 55) on an
        # embankment above street level, the covered narrow-gauge ASm terminal platform 11 (way 147167262, tunnel)
        # at street/underpass level beneath tracks 9/10, the main underpass (ways 26943667/27819551/738595169) running
        # at grade from Bahnhofplatz straight through to Place Robert-Walser / Carterminal on the south side with
        # stairs and long SBB ramps up to every platform 1-10, the west underpass (way 733057642, stairs only) from
        # the west Bahnhof-Passage (way 733028556), and the bus station Biel/Bienne, Bahnhof/Gare (A-O on Bahnhofplatz,
        # S at Carterminal) plus Biel/Bienne, Carterminal (8510672). Left out: Badhausstrasse (225 m W) and Place
        # Guisan (301 m N), separate stops, and the P+R parking garage east of Bahnhofplatz 6 (ways 514462544-547,
        # 516209411-416, 755432384).
        'uics': ['8504300', '8576391', '8510672'],
        # Level 0 is street level, the underpasses and ASm platform 11 (~433.0 m above sea level; swisstopo swissALTI3D,
        # 10.12.2026: 433.0 m at platform 11's open east portal, 432.6 m at the main underpass's open south mouth,
        # 433.4-434.0 m on Bahnhofplatz, 432.1-432.2 m at Carterminal). Level 1 is SBB platforms 1-10 (+4.4 m,
        # ~437.4 m in swissALTI3D across all five platforms: 437.2-437.8 m).
        #   0  0.0   street level, station hall, main & west underpasses and ASm platform 11 (~433.0 m)
        #   1  +4.4  SBB platforms 1-10 (~437.4 m): OSM counts 24 steps on platform 1 (4.08 m), 26 steps on 2/3, 4/5
        #            and 6/7 (4.42 m), and 27 steps in the west underpass on 4/5, 6/7 and 9/10 (4.59 m), matching
        #            437.4 - 433.0 = 4.4 m at Track 11's open east portal (south mouth 432.6 m -> 4.8 m; Bahnhofplatz
        #            north side lies 0.5-1.0 m higher at 433.4-434.0 m, whence the west underpass steps down via
        #            way 733057641).
        'levels': {
            0: (0.0, 'Street level'),
            1: (4.4, 'Platforms'),
        },
        'level_height': 4.4,
        'osm_edits': [
            # Combine each of the 5 main-underpass ramps (level=1;0) with its 3-5 m tunnel-entry stub (ways
            # 1002200746/748/749/750/751, level=0, incline=down) into one continuous level=1;0 ramp way, omitting the
            # intermediate node shared with the level-1 platform inner hole so the ramp does not pin to level 1:
            # 1 (35.5 m, 12.4 %), 2/3 (39.0 m, 11.3 %), 4/5 (38.5 m, 11.4 %), 6/7 (38.6 m, 11.4 %), 9/10 (46.8 m, 9.4 %).
            *[op for rway, stub, nodes in (
                (642224358, 1002200751, [6046656255, [-1.37, 44.06], 6046656252]),
                (642224364, 1002200750, [6046656258, [-8.46, 29.77], 6046656240]),
                (642224369, 1002200749, [6046656261, [-15.28, 15.75], 6046656242]),
                (642224374, 1002200748, [6046656264, [-21.76, 2.03], 6046656244]),
                (642224385, 1002200746, [6046656271, [-37.39, -13.45], 6046656268]))
              for op in (['drop', rway], ['drop', stub],
                         ['way', nodes, {'highway': 'footway', 'incline': 'down', 'level': '1;0',
                                         'lit': 'yes', 'surface': 'asphalt', 'wheelchair': 'yes'}])],
            # Detach the three stairways whose foot node is shared with a level-1 platform outline (9249725325 on plat 1,
            # 9249725318 on plat 6/7, 9249712812 on plat 1 west) and clear stale incline tags on flat level-0 stair-foot
            # tunnel stubs (1002200736-753).
            ['node', 'st1-foot', -8.50, 47.79],
            ['drop', 642224353], ['drop', 1002200752],
            ['way', [6046656251, 'st1-foot'], {'highway': 'steps', 'incline': 'down', 'level': '1;0', 'step_count': '24', 'ramp': 'no'}],
            ['way', ['st1-foot', 6046656252], {'highway': 'footway', 'layer': '-1', 'level': '0', 'tunnel': 'yes'}],
            ['node', 'st67-foot', -28.78, 5.01],
            ['drop', 642224341], ['drop', 1002200745],
            ['way', [6046656243, 'st67-foot'], {'highway': 'steps', 'incline': 'down', 'level': '1;0', 'step_count': '26', 'ramp': 'no'}],
            ['way', ['st67-foot', 6046656244], {'highway': 'footway', 'layer': '-1', 'level': '0', 'tunnel': 'yes'}],
            ['node', 'stw1-foot', -99.06, 89.56],
            ['drop', 739844582], ['drop', 1002200743],
            ['way', ['stw1-foot', 6927519277], {'highway': 'steps', 'incline': 'up', 'level': '0;1', 'ramp': 'no'}],
            ['way', [6864514346, 'stw1-foot'], {'highway': 'footway', 'layer': '-1', 'level': '0', 'tunnel': 'yes'}],
            *[['tags', 'way', w, {'incline': None}] for w in (1002200753, 1002200744, 1002200747, 1002200741, 1002200739, 1002200736, 1002200737)],
            # Detach west underpass start node 6864514347 (-102.32, 94.12) from platform 1's outer ring (way 231238506);
            # way 733057641 steps ~1.2 m down from Bahnhof-Passage (434.0 m) into the west underpass (~432.8 m) on level 0.
            ['node', 'west-up-start', -102.32, 94.12],
            ['drop', 733057641], ['drop', 733057642],
            ['way', [6864514348, 'west-up-start'], {'highway': 'steps', 'incline': 'down', 'indoor': 'yes', 'layer': '-1', 'level': '0'}],
            ['way', ['west-up-start', 6864514346, 6864514345, 6927559685, 6864514343, 6864514342],
             {'highway': 'footway', 'layer': '-1', 'level': '0', 'lit': 'yes', 'surface': 'concrete', 'tunnel': 'yes'}],
            # Platform-top stair landing connectors (untagged in OSM, sitting on level 1 platforms).
            *[['tags', 'way', w, {'level': '1'}] for w in range(1422276536, 1422276554)],
            # ASm narrow-gauge platform 11 (way 147167262, line in tunnel at level 0) and its east portal exit (way 26943668):
            # add level=0 and a walkable footway along the platform line.
            ['tags', 'way', 147167262, {'level': '0', 'train': 'yes', 'wheelchair': 'yes'}],
            ['way', [1688389741, 1688389743], {'highway': 'footway', 'layer': '-1', 'level': '0', 'tunnel': 'yes', 'wheelchair': 'yes'}],
            ['tags', 'way', 26943668, {'level': '0'}],
            # Make the 9 m paved alley (way 1152413701) linking Robert-Walser-Platz footway 727646201 to Carterminal
            # footway 1151372485 walkable, and add a footway along Carterminal platform line 1151372484 so both
            # bus bay S (8576391) and Carterminal (8510672) tie right onto the platform.
            ['tags', 'way', 1152413701, {'highway': 'footway'}],
            ['way', [10711267473, 10711267474], {'highway': 'footway', 'level': '0', 'wheelchair': 'yes'}],
            # Mark the station building's ground-floor hall passages (738595169 north exit, 310901553 east-west
            # arcade) indoor=yes so the hall gets a walkable floor and keeps the 4 hall ticket machines and facade clock.
            ['tags', 'way', 738595169, {'indoor': 'yes'}],
            ['tags', 'way', 310901553, {'indoor': 'yes'}],
            # Drop east P+R parking garage internal stairs/aisle footways (not station platform access) and off-station
            # south steps 444567842 leading into the cinema/shopping block south of Place Robert-Walser.
            *[['drop', w] for w in (514462544, 514462546, 514462547, 516209411, 516209412, 516209413, 516209414, 516209416, 755432384, 404646671, 444567842)],
        ],
        'entrances': [
            ['Bahnhofplatz (main hall)', 7, 72, 0],
            ['Place Robert-Walser (south underpass)', -58, -76, 0],
            ['Bahnhof-Passage (west underpass)', -130, 116, 0],
            ['Bahnhof-Passage (east)', -68, 94, 0],
            ['Rue Johann-Verresius (east)', 48, 26, 0],
        ],
        'area_names': [
            [-18, 17, 0, 'Main underpass'],
            [-115, 65, 0, 'West underpass'],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'renens': {
        'name': 'Renens VD',
        'origin': (6.57892, 46.53742),
        'bbox': (46.5330, 6.5715, 46.5420, 6.5865),
        'extent': (-195, -180, 220, 170),
        # Cut off the hillside shopping centre north-east of Rue de Crissier (Migros / Place du Marché, not part of
        # the station; carries uncounted mall stairs and steep hillside alleys).
        'extent_cut': [(65, 50, 220, 170)],
        # Renens VD: SBB platforms 1, 2/3, 4/5 and 7 (BehiG P 55), the m1 light-rail terminus Renens-Gare (8530749,
        # which also carries the bus bays A, B, F, G, K, L and an unnamed east bus stop) and Renens VD, gare/Epenex
        # (8511875, bays C, D), linked by the east underpass (level -1, with stairs, ramps to 2/3, 4/5 and 7 and a
        # south lift to Place de la Gare) and the Passerelle Rayon Vert footbridge (level 1, with stairs, escalators
        # and lifts down to platforms 2/3, 4/5, 7, M1 and south Place de la Gare, plus its north ramp to Rue de
        # Crissier).
        'uics': ['8501118', '8530749', '8511875'],
        # Level 0 is the SBB platforms, M1 platforms and south Place de la Gare (~416.0 m above sea level; swisstopo
        # swissALTI3D, 10.12.2026: 415.5-416.5 m on SBB kerbs, 415.4 m on M1, 416.1-416.6 m on south Place de la Gare).
        #   -1  -5.9  east underpass (way 133730214): OSM counts 34 steps to Place de la Gare (5.78 m), 35 steps to
        #             platform 2/3 (5.95 m), 35 steps to platform 4/5 (5.95 m) and 30 steps to platform 7 (5.10 m);
        #             median 34.5 steps -> -5.9 m. With -5.9 m, the three underpass ramps climb 11.6 % (2/3, 50.8 m),
        #             11.8 % (4/5, 49.8 m) and 12.8 % (7, combined 46.1 m), matching SBB's 11-12 % norm.
        #    1  +6.8  Passerelle Rayon Vert footbridge (way 913886513): four independent staircases up from platforms
        #             2/3 (913890276), 4/5 (913890277), 7 (1267796000) and M1 (915432420) all count 40 steps (6.80 m).
        #             The south mid-landing (way 1083545335) sits 13 steps (+2.2 m, level 0.32) above ground (the upper
        #             flight 913886515 carries step_count=39 in OSM, likely the whole flight count rather than the 27
        #             remaining steps). The north ramp (913886514, 48.3 m) lands on Rue de Crissier at 418.4 m (+2.4 m:
        #             9.1 % real grade; snapped ground level 0.39 -> 8.6 % drawn).
        'levels': {
            -1: (-5.9, 'Underpass'),
            0: (0.0, 'Street level'),
            1: (6.8, 'Rayon Vert'),
        },
        'level_height': 5.9,
        'modes_from_osm': True,
        'skip_edges': [
            # ATLAS 8530749 lists two extra 'A' edges north of track 7 (no OSM bus/tram stop or track there) alongside
            # the real bus bay A on south Place de la Gare (33.7, -91.7; OSM nodes 332083942 / 6799448934).
            ['8530749', 23.7, 31.0, 'duplicate ATLAS edge A north of track 7 with no OSM stop or track'],
            ['8530749', 6.9, 38.7, 'duplicate ATLAS edge A on platform 7 edge with no OSM stop or track'],
        ],
        'stop_names': [
            [-103, 34, 'Renens-Gare (m1)', 'train'],
            [91, -134, 'Renens VD, gare (east)', 'bus'],
        ],
        'stop_areas': [
            ['8530749', 'Renens-Gare (m1)', -55, 8, 'the north M1 platform (rel 12424886) reached by the Rayon Vert stairs'],
            ['8530749', 'Renens-Gare (m1)', -75, 10, 'the south M1 platform (way 913890275)'],
        ],
        'osm_edits': [
            # Four public SBB lifts on Passerelle Rayon Vert carry access=customers alongside fee=no, opening_hours=24/7,
            # operator=SBB; clear access so the builder keeps them, and tag the south underpass lift 8489426345 -1;0.
            *[['tags', 'node', nid, {'access': None}] for nid in (9929807762, 9929807766, 9929807767, 11831001319)],
            ['tags', 'node', 8489426345, {'level': '-1;0'}],
            # Bus stop node 6799506425 on Rue de Crissier (bus=yes) lacks local_ref=K, causing modes_from_osm to leave
            # bus bay K as a train stop; add local_ref=K.
            ['tags', 'node', 6799506425, {'local_ref': 'K'}],
            # Combine platform 7's east underpass ramp (tunnel leg 620240920, 11.4 m + open leg 133730215, 34.7 m =
            # 46.1 m, 12.8 %) into one level=-1;0 ramp, and tag platform 7's 30-step underpass stairs 1267795997 -1;0.
            ['drop', 620240920], ['drop', 133730215],
            ['way', [5860237060, 292182762, 1444557005],
             {'highway': 'footway', 'incline': 'up', 'layer': '-1', 'level': '-1;0', 'lit': 'yes', 'surface': 'concrete', 'wheelchair': 'yes'}],
            ['tags', 'way', 1267795997, {'level': '-1;0'}],
            # M1 stairs up to Rayon Vert (915432420, 40 steps) are mistagged level=0;2 instead of 0;1.
            ['tags', 'way', 915432420, {'level': '0;1'}],
            # Platform 7 stairs (1267796000) and escalator (1267796001) are drawn from Rayon Vert (level 1) down to
            # platform 7 (level 0) but tagged incline=up (escalator conveying=forward -> runs up like 915697524/525).
            ['tags', 'way', 1267796000, {'incline': 'down'}],
            ['tags', 'way', 1267796001, {'incline': 'down', 'conveying': 'backward'}],
            # South Rayon Vert mid-landing (1083545335, 13 steps = +2.2 m = level 0.32) and its lower/upper flights
            # (all tagged level=0;1 in OSM; fix 1083545337 conveying=up to forward).
            ['tags', 'way', 1083545335, {'level': '0.32'}],
            ['tags', 'way', 1016197307, {'level': '0.32;0'}],
            ['tags', 'way', 1083545336, {'level': '0.32;0'}],
            ['tags', 'way', 1083545337, {'level': '0;0.32', 'conveying': 'forward'}],
            ['tags', 'way', 913886515, {'level': '0.32;1'}],
            ['tags', 'way', 1083545334, {'level': '0.32;1'}],
            # Rayon Vert north ramp (913886514, 48.3 m) meets Rue de Crissier (way 913886517) at 418.4 m (+2.4 m,
            # level 0.39 with terrain spots along Rue de Crissier -> 8.6 % ramp grade).
            ['tags', 'way', 913886514, {'level': '0.39;1'}],
            # Cycleway tunnel 1342112812 passes under the Rayon Vert north ramp at 414.6-415.4 m (not under tracks).
            ['tags', 'way', 1342112812, {'level': '0'}],
            # Drop disconnected internal station-building stairwell stubs (1083560372/376/377) and the municipal east
            # underpass / Passerelle du 1er Août beyond the platforms (916895477, 913891291, 1055799654/656/657,
            # 1369034529, 1547824373; uncounted stairs, no platform access).
            *[['drop', w] for w in (1083560372, 1083560376, 1083560377, 916895477, 913891291,
                                    1055799654, 1055799656, 1055799657, 1369034529, 1547824373)],
        ],
        # swisstopo terrain (as above), relative to 416.0 m: Rue de Crissier north of Rayon Vert (+2.4 to +3.6 m),
        # Route de Bussigny (+0.3 to +1.8 m), and east Place de la Gare (-1.7 m).
        'spots': [
            [37.0, 58.5, 2.4, 'ground'],
            [42.1, 66.3, 2.9, 'ground'],
            [45.9, 85.1, 3.6, 'ground'],
            [-85.8, 108.3, 1.8, 'ground'],
            [-150.1, 149.2, 0.3, 'ground'],
            [91.1, -133.8, -1.7, 'ground'],
        ],
        'entrances': [
            ['Place de la Gare (east underpass)', 32, -79, 0],
            ['Place de la Gare (Rayon Vert south)', -43, -34, 0],
            ['Place de la Gare (Rayon Vert lift)', -66, -16, 0],
            ['Rue de Crissier (Rayon Vert north)', 47, 62, 0.39],
            ['Avenue du 14-Avril / Route de Bussigny', -100, 118, 0],
        ],
        'area_names': [
            [58, -48, -1, 'Underpass'],
            [-32, 18, 1, 'Passerelle Rayon Vert'],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],                 # terrain heights
    },
    'st-gallen': {
        'name': 'St. Gallen',
        'origin': (9.36878, 47.42283),
        'bbox': (47.4180, 9.3610, 47.4275, 9.3770),
        'extent': (-135, -165, 225, 195),
        # Cut off the 18-storey OST university tower (level 0-19 rooms/lifts), the Hauptpost/Neumarkt SE shopping mall
        # (level -1/1/2 fixme=imprecise corridors/escalators) and the steep Rosenberg hillside stairs north of the
        # tracks (Greifentreppe, Schlösslitreppe).
        'extent_cut': [
            (-135, -13, -68, 18),
            (-135, 18, -69, 32),
            (-135, 32, -80, 52),
            (60, -165, 225, -15),
            (-135, 76, -15, 195),
            (-15, 155, 40, 195),
        ],
        # St. Gallen: SBB platforms 1, 2/3, 4/5 and 6/7 (BehiG P 55), Appenzeller Bahnen narrow-gauge platforms 11
        # and 12 (Gaiserbahnhof, carried under 8506302 in ATLAS) and Bahnhofplatz / Kornhausstrasse bus station
        # St. Gallen, Bahnhof (8574095, bays A-L and X), linked by the Rathausunterführung (NE underpass, way
        # 378097947, with ramps to 2/3, 4/5, 6/7 and a -0.5 landing to 1, escalators and lifts to Bahnhofplatz and
        # Kornhausstrasse) and the West underpass (SW underpass, way 1225619553, with lifts to 2/3, 4/5, 6/7,
        # Bahnhofplatz and OST Campus, an escalator and stairs to Bahnhofplatz, and an open cycle/foot ramp to
        # Lagerstrasse).
        'uics': ['8506302', '8574095'],
        # Level 0 is the SBB platforms, Bahnhofplatz and Bahnhofstrasse (~669.7 m above sea level; swisstopo
        # swissALTI3D, 10.12.2026: 669.3-670.1 m on SBB platforms 1-7, 669.1-669.7 m on Bahnhofplatz / bus bays A-J
        # and X, 669.0 m on AB platforms 11-12, 669.6 m on Lagerstrasse; Kornhausstrasse sits +1.0 to +1.5 m higher
        # at 670.7-671.2 m, OST Campusplatz +1.7 m at 671.4-671.5 m).
        #   -1  -3.6  Rathausunterführung (way 378097947) and West underpass (way 1225619553):
        #             - Rathausunterführung north stairs (way 621984884) count 30 steps (5.10 m) below Kornhausstrasse
        #               (671.2 m) -> floor 666.1 m (-3.6 m below 669.7 m). The open upper trench of platform 6/7's
        #               ramp (way 161619898) drops from 670.2 m to 667.2 m over 26.5 m (11.3 % grade) in swissALTI3D
        #               before passing under roof, matching -3.6 m at the tunnel portal. All four Rathausunterführung
        #               ramps sit cleanly in SBB's norm at -3.6 m (2/3: 12.8 %, 4/5: 11.2 %, 6/7: 7.8 %, -0.5 landing:
        #               11.2 %).
        #             - West underpass open SW cutting ramp (ways 25749580 / 1122127557, 30.2 m) drops linearly in
        #               swissALTI3D from Lagerstrasse (669.6 m) to 666.6 m at the portal (-3.1 m, 0.5 m shallower than
        #               Rathausunterführung; -3.6 m gives 11.9 % on the 30.3 m ramp and matches the 8.0 m West SE
        #               escalator, identical to Rathausunterführung's 7.8-7.9 m escalators). Note: West NW stairs
        #               (way 350826602) carry step_count=18 (3.06 m) below the 671.5 m OST deck (668.4 m, impossible
        #               beneath tracks at 669.7 m — likely one flight only or miscounted).
        'levels': {
            -1: (-3.6, 'Underpass'),
            0: (0.0, 'Street level'),
        },
        'level_height': 3.6,
        'modes_from_osm': True,
        'osm_edits': [
            # Station hall ground-floor corridors (1070827027/028, 1149747330) carry layer=-1 to draw under the
            # building footprint, without level=0; set level=0 so they stay on the ground floor.
            ['tags', 'way', 1070827027, {'level': '0'}],
            ['tags', 'way', 1070827028, {'level': '0'}],
            ['tags', 'way', 1149747330, {'level': '0'}],
            # Platform 1 Rathausunterführung stairs 378097954 join the -0.5 landing (1225617597) to platform 1 (0),
            # not -1;0.
            ['tags', 'way', 378097954, {'level': '-0.5;0'}],
            # Split the two-flight Rathausunterführung SE stairs (1225613050 + 1225613051) across a -0.5 mid-landing,
            # and join the disconnected top node 11365887710 (99.4, 95.7) to platform 1 / Bahnhofplatz (13460142599).
            ['tags', 'way', 1225613050, {'level': '-1;-0.5'}],
            ['tags', 'way', 1225613051, {'level': '-0.5;0'}],
            ['way', [11365887710, 13460142599], {'highway': 'footway', 'level': '0'}],
            # West underpass tunnel paths carry layer=-1, tunnel=yes without level=-1; tag explicitly.
            *[['tags', 'way', w, {'level': '-1'}] for w in (
                685083633, 1308754468, 1308754469, 1308754470, 1308754471, 1308754472, 1308754473,
            )],
            # West SW open footway ramp 1122127557 climbs -1->0; ground-level plaza 1123077421 shares its bottom node
            # 10263199832 in OSM without level=0, which otherwise pulls Lagerstrasse (1122127558) underground.
            ['tags', 'way', 1122127557, {'incline': 'up', 'ramp': 'yes'}],
            ['tags', 'way', 1122127558, {'level': '0'}],
            ['tags', 'way', 1123077421, {'level': '0'}],
            # Tag platform 4/5 West lift node 3807990395 -1;0, and drop duplicate lift polygon ways that sit on top of
            # the mapped lift nodes (and duplicate polygon 377429479 on top of 377429476).
            ['tags', 'node', 3807990395, {'level': '-1;0'}],
            *[['drop', w] for w in (377429477, 377429478, 378097968, 378097970, 587471788, 587471789, 377429479)],
            # Drop off-station OST university rooms, paid underground bike garage and imprecise Hauptpost interiors
            # that straddle the extent_cut boundary.
            *[['drop', w] for w in (
                443271783, 1523995547, 1524301868, 1559827121,
                1334546647, 1343870774, 1555990039, 1344583961, 1344583962, 1344583963,
            )],
        ],
        'entrances': [
            ['Bahnhofplatz (station hall)', 68, 22, 0],
            ['Bahnhofplatz (Rathausunterführung)', 111, 70, 0],
            ['Bahnhofplatz (West underpass)', 5, -43, 0],
            ['Kornhausstrasse (Rathausunterführung north)', 43, 134, 0],
            ['OST Campus / Rosenbergstrasse (West underpass north)', -65, 25, 0],
            ['Lagerstrasse (West underpass ramp)', -104, -39, 0],
        ],
        'area_names': [
            [75, 92, -1, 'Rathausunterführung'],
            [-35, -10, -1, 'West underpass'],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],
    },
    'lugano': {
        'name': 'Lugano',
        'origin': (8.94654, 46.00542),
        'bbox': (46.0005, 8.9400, 46.0105, 8.9535),
        'extent': (-70, -200, 110, 250),
        # Cut off the steep eastern hillside below Via Clemente Maraini / Via Paolo Regazzoni and the western hillside
        # (Gradinata Mimosa / Via Montarina) outside the station accesses.
        'extent_cut': [
            (60, 20, 110, 250),
            (85, -55, 110, 20),
            (-70, -200, -32, 0),
        ],
        # Lugano: SBB platforms 1 (way 619424793 + north Provisorium way 1455792276), 2/3 (rel 8590259) and 4 (way
        # 368958158; all BehiG P 55), the narrow-gauge Lugano FLP terminus (8505391, platform 11 way 368921309),
        # Piazzale della Stazione buses Lugano, Stazione (8505380, bays A & B) and north bus terminal Lugano, Stazione
        # Nord (8591805, bays C & D). Left out: Lugano Stazione (funicolare) (8530462: ATLAS places the unnumbered
        # stop at (27.3, -28.5), 16.7 m NW of the level -1 funicular boarding platforms 1088258655/1228388961, beyond
        # the builder's 12 m unnumbered-stop cutoff, which would snap it to level 0; the level -1 funicular platforms
        # and hall are still modelled with a dedicated entrance), Lugano, Stazione Via Sorengo (8575273: active Besso
        # terminal construction in OSM with a 60 m mismatch between ATLAS northbound stop and OSM nodes) and Piazza
        # Besso (8575286: 160-180 m west up uncounted stairs).
        'uics': ['8505300', '8505391', '8505380', '8591805'],
        # Level 0 is the SBB platforms, Piazzale della Stazione and Stazione Nord (~334.8 m above sea level; swisstopo
        # swissALTI3D, 10.12.2026: 334.7-335.2 m on SBB platforms 1-4, 334.5-335.1 m on Piazzale della Stazione / bus
        # bays A-B, 334.4-335.8 m at Stazione Nord C-D, 334.7-335.2 m on Via Basilea / west building passage).
        #   -1  -4.8  South underpass (way 28166075), Funicular hall (rel 14487516) and Lugano FLP platform 11
        #             (8505391, way 368921309):
        #             - All three counted south-underpass staircases (619424794 to 2/3, 619424790 to 4, 28166076 to
        #               Piazzale) count 28 steps (4.76 m -> 330.0 m); the two Piazzale escalators (1154995142/5145,
        #               8.4-8.7 m) match a 30 deg flight for 4.8 m, and the combined ramps to 2/3 (38.3 m) and 4 (37.5 m)
        #               grade 12.5-12.8 % (step-free).
        #             - Lugano FLP platform 11 sits at 329.9-330.2 m in swissALTI3D (open south tracks 95,-170/-190:
        #               329.9 m; north walkway 85.1,-84.0 and 86.6,-91.7: 330.2 m; -4.6 to -4.9 m below 334.8 m),
        #               confirmed by the 25-step stairs down from Via Clemente Maraini (334.1 m - 4.25 m = 329.85 m;
        #               ways 368921313+368921310 carry duplicated step_count=25 across a 6.8 m flight). Note >0.5 m
        #               disagreement: north FLP stairs way 368924524 carry step_count=15 (2.55 m) where terrain drops
        #               3.6 m (333.8 -> 330.2 m, 1.05 m disagreement; incline tag also inverted). The step-free bridge
        #               and ramp from Piazzale (122843480 + 368912182 + 1464480891 + 1161041707, 76.1 m) descends at a
        #               steady 6.0-6.2 % through mid-junction (79.0,-57.6, terrain 332.0 m = -2.8 m = level -0.58).
        #   -2  -7.3  North underpass (Tunnel Pedonale di Besso, way 28166069, opened Dec 2025; tagged level=-1 in OSM,
        #             remapped to -2 so both underpasses keep their true depths): all five platform staircases
        #             (619436183/184 on 2/3, 1455792277/278 on 1, 1455792279 on 4; 16.0-16.1 m plan) count 43 steps
        #             (7.31 m -> 327.5 m), served by three Schindler lifts (13351510933/934/935).
        #   -3 -15.0  East lower gallery below Tunnel Pedonale di Besso (tagged level=-2 in OSM, remapped to -3): stairs
        #             1456931526 (45 steps = 7.65 m) and two 14.3 m escalators (1456931527/528) drop from -7.3 m to
        #             319.85 m (-15.0 m).
        #   -4 -20.0  Via Paolo Regazzoni east exit (314.8 m in swissALTI3D): 30-step stairs 369100609 (5.10 m; OSM
        #             incline=up inverted) drop from 319.85 m to 314.75 m, agreeing with swissALTI3D (314.80 m) to
        #             0.05 m across the full 118-step (20.0 m) cascade.
        'levels': {
            -4: (-20.0, 'Via Paolo Regazzoni'),
            -3: (-15.0, 'North lower gallery'),
            -2: (-7.3, 'North underpass'),
            -1: (-4.8, 'South underpass & FLP'),
            0: (0.0, 'Platforms & Piazzale'),
        },
        'level_height': 4.8,
        'modes_from_osm': True,
        'osm_edits': [
            # Combine the two split south-underpass ramps into continuous level=-1;0 ways, omitting mid-nodes shared
            # with level-0 platform polygons (5853654245 on 2/3 hole 619436189; 5853654246 on platform 4 way 368958158).
            ['drop', 619436182], ['drop', 619436179],
            ['way', [5853556336, 5853654252],
             {'highway': 'footway', 'incline': 'up', 'layer': '-1', 'level': '-1;0', 'lit': 'yes', 'surface': 'asphalt', 'wheelchair': 'yes'}],
            ['drop', 619436181], ['drop', 619436180],
            ['way', [5853556331, 5853654251],
             {'highway': 'footway', 'incline': 'up', 'layer': '-1', 'level': '-1;0', 'lit': 'yes', 'surface': 'asphalt', 'wheelchair': 'yes'}],
            # Detach level-0 lift-top footways (1218472930/931/933) from the lift-shaft ring (way 1088514227, inner
            # hole of level -1 hall rel 14487516) so Piazzale-to-platform-1 way 1218472932 stays cleanly on level 0.
            ['drop', 1218472930], ['drop', 1218472931], ['drop', 1218472933],
            ['way', [9972763045, 11290474240], {'highway': 'footway', 'level': '0', 'wheelchair': 'yes'}],
            ['way', [10054616945, 11290474240], {'highway': 'footway', 'level': '0', 'wheelchair': 'yes'}],
            ['tags', 'way', 1218472932, {'level': '0'}],
            # South underpass west lift 10056348244 (-21.4, -55.8): connect to south underpass end 309367283 (level -1)
            # and top of west stairs 309367280 (level 0); drop hillside Gradinata Mimosa stairs 28166072/28166078.
            ['way', [309367283, 10056348244], {'highway': 'footway', 'layer': '-1', 'level': '-1', 'tunnel': 'yes', 'wheelchair': 'yes'}],
            ['way', [10056348244, 309367280], {'highway': 'footway', 'level': '0', 'wheelchair': 'yes'}],
            ['drop', 28166072], ['drop', 28166078],
            # Funicular upper platforms (1088258655, 1228388961) and concourse hall (rel 14487516) sit on level -1;
            # link stop position 310603375 onto both platforms so neither needs an inferred link.
            ['tags', 'way', 1088258655, {'level': '-1', 'wheelchair': 'yes'}],
            ['tags', 'way', 1228388961, {'level': '-1', 'wheelchair': 'yes'}],
            ['tags', 'relation', 14487516, {'area': 'yes', 'level': '-1'}],
            ['way', [310603375, [45.0, -33.2], [55.0, -35.8]], {'highway': 'footway', 'level': '-1', 'tunnel': 'yes', 'wheelchair': 'yes'}],
            ['way', [310603375, [45.0, -35.5], [55.0, -38.3]], {'highway': 'footway', 'level': '-1', 'tunnel': 'yes', 'wheelchair': 'yes'}],
            # Drop the sloped east Salita Carlo Bossoli tunnel (1088258651 -> 325.6 m) and hillside steps to Centro
            # (1442971914/1915, 302432383, 537252076): FLP connects directly from Piazzale via the 6 % ramp/bridge
            # and from Via Clemente Maraini via two staircases.
            *[['drop', w] for w in (1088258651, 1442971915, 1442971914, 302432383, 537252076, 537254008)],
            # Lugano FLP platform 11 (368921309) and its level -1 walkways (~330.0 m).
            ['tags', 'way', 368921309, {'level': '-1', 'ref': '11'}],
            *[['tags', 'way', w, {'level': '-1'}] for w in (1442971912, 1452335360, 1074910256, 1442971913)],
            # Step-free bridge & ramp from Piazzale della Stazione (0) through mid-junction (-0.58 = 332.0 m) to FLP
            # (-1); ways 368912182 and 1161041707 are drawn south-to-north (uphill).
            ['tags', 'way', 122843480, {'layer': None, 'level': '0', 'wheelchair': 'yes'}],
            ['tags', 'way', 368912182, {'layer': None, 'level': '-0.58;0', 'incline': 'up', 'wheelchair': 'yes'}],
            ['tags', 'way', 1464480891, {'level': '-0.58', 'wheelchair': 'yes'}],
            ['tags', 'way', 1161041707, {'level': '-1;-0.58', 'incline': 'up', 'wheelchair': 'yes'}],
            ['tags', 'way', 1442971919, {'level': '-0.58', 'wheelchair': 'yes'}],
            ['tags', 'way', 1464480892, {'level': '-0.58;0', 'incline': 'up', 'wheelchair': 'yes'}],
            ['drop', 426236933],
            # Combine duplicated 25-step FLP stairs (368921313 + 368921310, 6.8 m total) into one 25-step 0;-1 flight,
            # and flip inverted incline on north FLP stairs 368924524 (-1;0).
            ['drop', 368921313], ['drop', 368921310],
            ['way', [3727603100, 3727603096, 3727603097],
             {'highway': 'steps', 'incline': 'down', 'layer': '-1', 'level': '0;-1', 'ramp': 'no', 'step_count': '25', 'tunnel': 'building_passage', 'wheelchair': 'no'}],
            ['tags', 'way', 368924524, {'incline': 'up', 'level': '-1;0'}],
            # North underpass (Tunnel Pedonale di Besso): remap OSM -1 -> -2 and -2 -> -3; drop west tip node
            # 5853654263 shared with platform 4 outline (368958158).
            ['drop', 28166069],
            ['way', [13351510937, 13351510938, 7598038368, 13351510939, 13361842048, 13351510957],
             {'highway': 'footway', 'layer': '-1', 'level': '-2', 'lit': 'yes', 'name': 'Tunnel Pedonale di Besso', 'surface': 'asphalt', 'tunnel': 'yes'}],
            *[['tags', 'way', w, {'level': '-2'}] for w in (1455792282, 1455792283, 1455792284, 1455792285, 1455792286, 1456931529, 1456931530)],
            *[['tags', 'way', w, {'level': '-2;0'}] for w in (619436183, 619436184, 1455792277, 1455792278, 1455792279)],
            *[['tags', 'node', n, {'level': '-2;0'}] for n in (13351510933, 13351510934, 13351510935)],
            # East lower gallery (-2 -> -3) and 30-step Via Paolo Regazzoni stairs (-3 -> -4, detaching accidental
            # mid-node 13351510956 on upper sidewalk 369121973 and flipping inverted incline=up -> down).
            *[['tags', 'way', w, {'level': '-2;-3'}] for w in (1456931526, 1456931527, 1456931528)],
            *[['tags', 'way', w, {'level': '-3'}] for w in (1456931531, 1456931532, 1456931533, 1464474926, 1455792289)],
            ['drop', 369100609],
            ['way', [13351510918, 13351510920],
             {'handrail': 'yes', 'highway': 'steps', 'incline': 'down', 'level': '-3;-4', 'ramp': 'no', 'step_count': '30', 'surface': 'sett'}],
            ['tags', 'way', 1455792293, {'level': '-4'}],
            # Drop unverified/dead-end east hillside stubs and clear lift 13351510936 (OSM tags -1;-2 with no mapped
            # upper passage on either -1 or 0) as well as hillside sidewalks east of Via Clemente Maraini.
            *[['drop', w] for w in (1455792287, 1455792288, 369103181, 369103183, 369100608, 49866840, 369121973, 369121974)],
            ['tags', 'node', 13351510936, {'highway': None}],
            # Stazione Nord bus bays C (1225249296) & D (1225249297): connect bay C to crosswalk 1225249300, add
            # walkable level-0 footways along both bays, connect stair-foot sidewalk 13351510951 straight across 3.1 m
            # to bay D 11362512390 (avoiding a 12 m hairpin via 11362512398), and pin uncounted Provisorium steps
            # 1455792290 (terrain flat 334.9->334.6 m) and approach footways to level 0.
            ['way', [11362512400, 11362512388, 11362512389], {'highway': 'footway', 'level': '0', 'wheelchair': 'yes'}],
            ['way', [11362512390, 11362512391], {'highway': 'footway', 'level': '0', 'wheelchair': 'yes'}],
            ['way', [13351510951, 11362512390], {'highway': 'footway', 'level': '0', 'wheelchair': 'yes'}],
            ['tags', 'way', 1455792290, {'level': '0', 'incline': None}],
            *[['tags', 'way', w, {'level': '0'}] for w in (1225249298, 1225249299, 1225249300, 1455792291, 1455792292, 1464474924, 1464474925)],
            # Bus bays A (1074910259) & B (1074910261) on Piazzale della Stazione: walkable footways along both bays
            # (both carry wheelchair=limited in OSM; clear to keep Piazzale step-free).
            ['tags', 'way', 1074910259, {'wheelchair': 'yes'}],
            ['tags', 'way', 1074910261, {'wheelchair': 'yes'}],
            ['way', [9858899633, 9858899632], {'highway': 'footway', 'level': '0', 'wheelchair': 'yes'}],
            ['way', [9858899637, 11362458946], {'highway': 'footway', 'level': '0', 'wheelchair': 'yes'}],
            # Platform 4 west access: 3-step curb 1455792294 and 8 m ramp 1455792295 onto platform 4 both sit on level 0.
            ['tags', 'way', 1455792294, {'level': '0'}],
            ['tags', 'way', 1455792295, {'level': '0', 'incline': None}],
        ],
        'entrances': [
            ['Piazzale della Stazione (main hall)', 47, -40, 0],
            ['Piazzale della Stazione (north)', 29, 55, 0],
            ['Via Basilea / Besso (west)', -64, 23, 0],
            ['Stazione Nord (Via San Gottardo)', 1, 195, 0],
            ['Via Clemente Maraini (Lugano FLP)', 78, -93, 0],
            ['Funicolare Lugano–Città', 43, -34, -1],
            ['Via Paolo Regazzoni (Besso tunnel east)', 56, 79, -4],
        ],
        'area_names': [
            [12, -47, -1, 'South underpass'],
            [-10, 60, -2, 'Tunnel Pedonale di Besso'],
            [27, 68, -3, 'North lower gallery'],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],
    },
    'thun': {
        'name': 'Thun',
        'origin': (7.62954, 46.75466),
        'bbox': (46.7500, 7.6225, 46.7595, 7.6370),
        'extent': (-165, -245, 220, 190),
        # Thun: SBB/BLS platforms 1/16/18 (rel 7078740; bay tracks 16 and 18 sit on the NW arm of platform 1), 2/3
        # (rel 7078739) and 4/5 (rel 16203972; BehiG P 55 on 1/2/4/5/16/18, P 35 on 3), the STI/PostAuto bus station
        # Thun, Bahnhof (8507180, bays A-M, C, T, X, Z) and boat landing Thun (See) (8507150, quay way 53180406 on the
        # Schiffskanal right east of platform 1), linked by the main underpass (way 36936621, stairs and ramps to every
        # platform and both sides) and the north pedestrian/cycle underpass (way 1215668242, stairs to platform 1/16/18
        # and ramp to platform 2/3).
        'uics': ['8507100', '8507180', '8507150'],
        # Level 0 is the train platforms and Bahnhofplatz (~560.2 m above sea level; swisstopo swissALTI3D, 10.12.2026:
        # 559.7-560.6 m on platforms 1/16/18, 2/3 and 4/5; 559.5-559.9 m on Bahnhofplatz and bus bays A-M; 559.0-559.1 m
        # on Mönchstrasse / Seefeldstrasse / bus X on the SW side and bus C on Seestrasse; 558.2-558.9 m at Thun See
        # boat quay).
        #   -1  -4.5  Main underpass (way 36936621) and north pedestrian underpass (way 1215668242, ~555.9 m ASL):
        #             - Main underpass step counts all agree within +-0.4 m on 555.9 m (-4.5 m below 560.4 m platforms):
        #               28 steps on platform 2/3 (way 566756626: 4.76 m -> 555.7 m), 27 steps on 4/5 (way 566756625:
        #               4.59 m -> 555.9 m), 23 steps on 1 (way 639058753: 3.91 m -> 556.2 m), 21 steps to Bahnhofplatz
        #               (way 36936620: 3.57 m -> 556.3 m) and 18 steps to Mönchstrasse (way 1284513505: 3.06 m below
        #               559.1 m -> 556.0 m). All four ramps grade 12.8-13.7 % (step-free): platform 1 (32.8 m, 13.7 %),
        #               platform 2/3 (35.2 m, 12.8 %), platform 4/5 (33.4 m, 13.5 %) and combined SW exit ramp
        #               (389306940 + 1284513507, 34.8 m, 12.9 %).
        #             - North pedestrian underpass (way 1215668242): 26 steps from platform 1/16/18 (way 286098015:
        #               4.42 m -> 556.2 m), corroborated to 0.02 m by swissALTI3D at its open NE mouth (-57.8, 96.6:
        #               556.2 m) and within 0.3 m at its open SW mouth (-93.8, 60.4: 556.5 m); combined ramp to
        #               platform 2/3 (286098012 + 286098013, 39.2 m) grades 11.5 % (step-free).
        'levels': {
            -1: (-4.5, 'Underpasses'),
            0: (0.0, 'Platforms & Bahnhofplatz'),
        },
        'level_height': 4.5,
        'modes_from_osm': True,
        'skip_edges': [
            # ATLAS 8507180 lists an unnumbered edge at the exact coordinates and bearing (185 deg) of bus bay I.
            ['8507180', 26.6, 48.8, 'duplicate unnumbered ATLAS edge at the exact position of bus bay I'],
        ],
        'osm_edits': [
            # Platform 1 multipolygon (rel 7078740) carries bay tracks 16 and 18 along its NW arm (BehiG kerbs median
            # 0.02 m and 0.19 m from outer way 172026902); add 16;18 to its ref.
            ['tags', 'relation', 7078740, {'ref': '1;16;18', 'local_ref': '1;16;18'}],
            # Tag Thun (See) boat quay (way 53180406) with its UIC so bus bay C (8507180) on Seestrasse ties to the
            # Seestrasse sidewalk rather than the boat quay.
            ['tags', 'way', 53180406, {'uic_ref': '8507150', 'boat': 'yes', 'name': 'Thun (See)'}],
            # Main underpass connectors: tag level=-1 on west stub 1284513506 and level=-1;0 / 0;-1 on stairs and ramps.
            ['tags', 'way', 1284513506, {'level': '-1'}],
            ['tags', 'way', 36936620, {'level': '0;-1'}],
            ['tags', 'way', 639058753, {'level': '-1;0'}],
            ['tags', 'way', 566756626, {'level': '-1;0'}],
            ['tags', 'way', 566756625, {'level': '-1;0'}],
            ['tags', 'way', 1284513505, {'level': '0;-1'}],
            ['tags', 'way', 389306937, {'level': '0;-1', 'wheelchair': 'yes'}],
            ['tags', 'way', 639058754, {'level': '-1;0', 'wheelchair': 'yes'}],
            ['tags', 'way', 639058755, {'level': '-1;0', 'wheelchair': 'yes'}],
            # Combine the two-part main-underpass SW exit ramp (389306940 10.3 m + 1284513507 24.5 m = 34.8 m, 12.9 %)
            # into one continuous level=0;-1 ramp so neither piece takes the whole 4.5 m drop.
            ['drop', 389306940], ['drop', 1284513507],
            ['way', [291354114, 3924609978, 3924609980],
             {'covered': 'yes', 'highway': 'footway', 'incline': 'down', 'level': '0;-1', 'lit': 'yes', 'surface': 'concrete', 'wheelchair': 'yes'}],
            # North pedestrian underpass (1215668242): tag level=-1, combine platform 2/3 ramp (286098012 11.5 m +
            # 286098013 27.7 m = 39.2 m, 11.5 %), tag platform 1/16/18 stair feeder 286098014 (-1) and stairs 286098015
            # (-1;0), and tag NE approach ramp 1215668243 (81.5 m, 5.5 %) 0;-1.
            ['tags', 'way', 1215668242, {'level': '-1'}],
            ['tags', 'way', 286098014, {'level': '-1'}],
            ['tags', 'way', 286098015, {'level': '-1;0'}],
            ['drop', 286098012], ['drop', 286098013],
            ['way', [2897362292, 2897362294],
             {'highway': 'footway', 'incline': 'up', 'layer': '-1', 'level': '-1;0', 'lit': 'yes', 'surface': 'asphalt', 'wheelchair': 'yes'}],
            ['tags', 'way', 1215668243, {'level': '0;-1', 'incline': 'down', 'wheelchair': 'yes'}],
            ['tags', 'way', 1215668244, {'level': '-1'}],
            # Drop parallel Frutigenstrasse road-tunnel sidewalks (1135276242, 1482826326) and uncounted NW bridge
            # steps 106836631 (no platform access).
            *[['drop', w] for w in (1135276242, 1482826326, 1482826328, 1482826329, 106836631, 480880726, 480880727)],
        ],
        # swisstopo terrain (relative to 560.2 m): Mönchstrasse and Frutigenstrasse climb gently out of the SW cutting
        # of the north underpass (555.2 m at -108,45 -> 559.1 m at -21,-49).
        'spots': [
            [-90.0, 15.0, -3.8, 'ground'],
            [-65.0, -10.0, -2.4, 'ground'],
            [-145.0, 35.0, -3.4, 'ground'],
            [-164.0, 36.0, -2.6, 'ground'],
        ],
        'entrances': [
            ['Bahnhofplatz (main hall)', 54, -17, 0],
            ['Aarefeldplatz (bus station)', 40, 64, 0],
            ['Seefeldstrasse / Mönchstrasse (west underpass)', -21, -49, 0],
            ['Seestrasse (Thun See)', 98, -19, 0],
        ],
        'area_names': [
            [28, -40, -1, 'Main underpass'],
            [-75, 80, -1, 'North underpass'],
        ],
        'layers': ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'],
        'credits': ['© swisstopo'],
    },
}

# Paths people walk on. Roads with their own mapped pavements are left out (sidewalk=separate or the big road classes).
WALK_HIGHWAYS = {'footway', 'path', 'pedestrian', 'steps', 'corridor', 'living_street', 'track',
                 'residential', 'unclassified'}
ROAD_HIGHWAYS = {'residential', 'unclassified', 'living_street', 'track'}
NO_ACCESS = {'no', 'private', 'customers', 'delivery', 'permit', 'agricultural', 'forestry', 'military'}
LIFECYCLE = ('construction', 'proposed', 'planned', 'razed', 'disused', 'abandoned', 'demolished', 'removed', 'was',
             'destroyed', 'dismantled')
LIFECYCLE_KEYS = ('highway', 'railway', 'building', 'building:part', 'indoor', 'public_transport', 'shop', 'amenity')
MODES = {'t': 'train', 'm': 'tram', 'b': 'bus', 's': 'boat', 'c': 'cable'}
RAILWAYS = ('rail', 'narrow_gauge', 'tram', 'light_rail')

SNAP_LEVEL = 0.15        # an outdoor node within this many levels of a whole level is put on that level
SPANNER = 1.2            # links across an open area are added until no walk is more than 20 % longer than the bee line
STAIR_SLOPE = 0.55       # rise per metre of plan length for stairs without step_count
RAMP_MAX_MAPPED = 0.16   # a way OSM maps between two levels counts as a step-free ramp up to this slope
RAMP_MAX_INFERRED = 0.12  # a slope whose heights are inferred counts as step-free up to this slope
STEP_RISE = 0.17         # metres per step
STEEPEST_PATH = 0.35     # a path that climbs more than this per metre is steps, whatever it is mapped as
LIFT_LINK = 9.0          # a lift stop without a mapped path is linked to a path on its level within this many metres
ISLAND_LINK = 30.0       # a platform without a mapped way to it is linked to the nearest path within this many metres
STOP_SEARCH = 45.0       # an ATLAS edge looks for its OSM platform within this many metres


def log(*a):
    print(*a, file=sys.stderr, flush=True)


# ------------------------------------------------------------------------------------------------------- downloads --
def fetch_osm(stations, refresh=False, pbf=None):
    """key → OpenStreetMap in the station's bounding box, in Overpass's JSON (`out body geom`), from the cache unless
    told otherwise. What is not cached is read from the extract, all stations at once."""
    out, todo = {}, {}
    for key, cfg in stations.items():
        cache = os.path.join(CACHE_DIR, f'{key}.osm.json')
        if os.path.exists(cache) and not refresh:
            out[key] = json.load(open(cache, encoding='utf-8'))
        else:
            todo[key] = cfg['bbox']
    if todo:
        sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
        import osm_pbf
        # a box near the border reads the regions around it too (only the extracts that reach the box are read)
        got = osm_pbf.box_geom(todo, pbf, around=any(near_border(b) for b in todo.values()))
        os.makedirs(CACHE_DIR, exist_ok=True)
        for key, data in got.items():
            if not data['elements']:
                raise SystemExit(f'{key}: nothing in its box in the extract')
            with open(os.path.join(CACHE_DIR, f'{key}.osm.json'), 'w', encoding='utf-8') as f:
                json.dump(data, f, ensure_ascii=False, separators=(',', ':'))
            out[key] = data
    return out


def near_border(bbox):
    """Whether a box (s, w, n, e) may reach beyond Switzerland: outside the bounds of its extract, shrunk by 5 km."""
    s, w, n, e = bbox
    return not (45.86 < s and n < 47.76 and 6.02 < w and e < 10.43)


def load_platforms():
    """window.PLATFORM_DATA = {...}; the statements after it (.sectors, .tramMarks) are not needed here."""
    text = open(PLATFORMS_JS, encoding='utf-8').read()
    return json.JSONDecoder().raw_decode(text, text.index('{'))[0]


PREFIX = re.compile(r'^(gleis|gl\.|kante|quai|voie|binario|steg|perron)\s+', re.I)


def key_of(ref):
    """Same as platformKey() in index.html and key_of() in build_platforms.py: "7A-D" -> "7", "Kante H" -> "H"."""
    s = PREFIX.sub('', str(ref).strip()).upper()
    m = re.match(r'\d+', s)
    return m.group(0) if m else re.sub(r'[^0-9A-Z]', '', s)


# -------------------------------------------------------------------------------------------------------- geometry --
def dist(a, b):
    return math.hypot(a[0] - b[0], a[1] - b[1])


def line_len(pts):
    return sum(dist(pts[i], pts[i + 1]) for i in range(len(pts) - 1))


def simplify_idx(pts, tol):
    """Douglas-Peucker on points of any dimension; returns the indices to keep."""
    keep = [0, len(pts) - 1]
    stack = [(0, len(pts) - 1)]
    while stack:
        i, j = stack.pop()
        if j - i < 2:
            continue
        a, b = pts[i], pts[j]
        ab = [q - p for p, q in zip(a, b)]
        ab2 = sum(v * v for v in ab)
        worst, wk = -1.0, None
        for k in range(i + 1, j):
            ap = [q - p for p, q in zip(a, pts[k])]
            t = max(0.0, min(1.0, sum(u * v for u, v in zip(ap, ab)) / ab2)) if ab2 else 0.0
            d = math.sqrt(sum((u - t * v) ** 2 for u, v in zip(ap, ab)))
            if d > worst:
                worst, wk = d, k
        if worst > tol:
            keep.append(wk)
            stack += [(i, wk), (wk, j)]
    return sorted(keep)


def parse_levels(tags):
    """level=* as a sorted list of numbers: "-1;0" -> [-1, 0], "3-6" -> [3, 4, 5, 6]."""
    v = tags.get('level')
    if v is None:
        return None
    out = set()
    for part in re.split(r'[;,]', v):
        part = part.strip()
        m = re.match(r'^(-?\d+(?:\.\d+)?)\s*-\s*(-?\d+(?:\.\d+)?)$', part)
        try:
            if m:
                a, b = float(m.group(1)), float(m.group(2))
                while a <= b + 1e-9:
                    out.add(a)
                    a += 1
            else:
                out.add(float(part))
        except ValueError:
            pass
    return sorted(out) or None


def shift_level(v, d):
    """level=* with d added to every number in it: ("0;1", -1) -> "-1;0"."""
    lv = parse_levels({'level': v})
    return ';'.join(f'{l + d:g}' for l in lv) if lv else v


def num(v, default=None):
    try:
        return float(re.match(r'\s*-?\d+(?:[.,]\d+)?', str(v)).group(0).replace(',', '.'))
    except (AttributeError, ValueError):
        return default


def in_future(v):
    """Is this OSM date ("21.12.2026", "2026-12-21", "2031") later than today?"""
    v = str(v).strip()
    m = re.match(r'^(\d{1,2})\.(\d{1,2})\.(\d{4})$', v)
    if m:
        y, mo, d = int(m.group(3)), int(m.group(2)), int(m.group(1))
    else:
        m = re.match(r'^(\d{4})(?:-(\d{1,2}))?(?:-(\d{1,2}))?$', v)
        if not m:
            return False
        y, mo, d = int(m.group(1)), int(m.group(2) or 1), int(m.group(3) or 1)
    try:
        return datetime.date(y, mo, d) > datetime.date.today()
    except ValueError:
        return False


def iso_date(v):
    """An OSM date ("21.12.2026", "2026-12-21") as "2026-12-21"; '' when it is not a full date."""
    v = str(v).strip()
    m = re.match(r'^(\d{1,2})\.(\d{1,2})\.(\d{4})$', v)
    if m:
        return f'{int(m.group(3)):04d}-{int(m.group(2)):02d}-{int(m.group(1)):02d}'
    return v if re.match(r'^\d{4}-\d{2}-\d{2}$', v) else ''


def is_dead(tags):
    """Not there today: under construction, planned, demolished or disused, or opening at a later date."""
    if any(k in tags for k in ('highway', 'railway', 'public_transport', 'indoor')) and (
            in_future(tags.get('opening_date', '')) or in_future(tags.get('start_date', ''))):
        return True
    for k, v in tags.items():
        head, _, tail = k.partition(':')
        if head in LIFECYCLE and (not tail or tail in LIFECYCLE_KEYS):
            return True
        if k in LIFECYCLE_KEYS and v in LIFECYCLE:
            return True
    return False


def no_entry(tags):
    """Closed to the public on foot."""
    foot = tags.get('foot')
    if foot in ('yes', 'designated', 'permissive'):
        return False
    return foot in NO_ACCESS or foot == 'use_sidepath' or tags.get('access') in NO_ACCESS


def clean_polys(geom, min_area=0.5):
    """Valid polygons without slivers out of whatever a shapely operation returned."""
    if geom is None or geom.is_empty:
        return []
    if not geom.is_valid:
        geom = shapely.make_valid(geom)
    out = []
    for g in getattr(geom, 'geoms', [geom]):
        if isinstance(g, (MultiPolygon,)) or g.geom_type == 'GeometryCollection':
            out += clean_polys(g, min_area)
        elif isinstance(g, Polygon) and g.area >= min_area:
            out.append(g)
    return out


def tidy(poly, tol=0.2):
    """Simplified polygon for the output: outer ring counter-clockwise, holes clockwise, no tiny holes."""
    out = []
    for p in clean_polys(poly.simplify(tol, preserve_topology=True)):
        p = Polygon(p.exterior, [h for h in p.interiors if Polygon(h).area >= 0.3])
        out.append(shapely.geometry.polygon.orient(p, 1.0))
    return out


def island_sides(poly, end=1.0):
    """The outline of a platform island without its two ends: the long sides, where the kerb is."""
    r = list(poly.minimum_rotated_rectangle.exterior.coords)[:4]
    short = sorted((LineString([r[i], r[(i + 1) % 4]]) for i in range(4)), key=lambda l: l.length)[:2]
    return poly.exterior.difference(unary_union([l.buffer(end, cap_style=2) for l in short]))


def ring_xy(ring):
    return [[round(x, 2), round(y, 2)] for x, y in list(ring.coords)[:-1]]


# ------------------------------------------------------------------------------------------------------------ build --
class Builder:
    def __init__(self, key, cfg, osm, platforms, data_dir=None):
        self.key, self.cfg = key, cfg
        self.data_dir = os.path.join(data_dir or DATA_DIR, key)
        self.credits = list(cfg.get('credits', []))   # attribution strings of the layers that were used
        self.today = datetime.date.today().isoformat()
        self.lon0, self.lat0 = cfg['origin']
        self.kx = 111320 * math.cos(math.radians(self.lat0))
        self.ky = 110540
        self.osm, self.platforms = osm, platforms
        self.extent = box(*cfg['extent'])
        for cut in cfg.get('extent_cut', []):
            self.extent = self.extent.difference(box(*cut))
        self.notes = defaultdict(list)   # report sections
        table = dict(cfg['levels'])
        self.ztab = sorted((float(l), float(z)) for l, (z, _) in table.items())
        self.h = cfg.get('level_height', 4.0)

    def data(self, name, credit=None):
        """A layer file of this station (tools/station3d_data/<key>/<name>), or None when it is not there."""
        path = os.path.join(self.data_dir, name)
        if not os.path.exists(path):
            if name in self.cfg.get('layers', []):
                self.note('layers', f'{path} is not there: built without it')
            return None
        for c in credit or []:
            if c not in self.credits:
                self.credits.append(c)
        return json.load(open(path, encoding='utf-8'))

    def shut(self, c):
        """closed: { from?, until?, note? } for the model out of a closure in the station table; None when over."""
        if not c or (c.get('until') and c['until'] <= self.today):
            return None
        return {k: c[k] for k in ('from', 'until', 'note') if c.get(k)}

    # -- coordinates and heights
    def xy(self, lon, lat):
        return ((lon - self.lon0) * self.kx, (lat - self.lat0) * self.ky)

    def z_of(self, level):
        t = self.ztab
        if level <= t[0][0]:
            return t[0][1] + (level - t[0][0]) * self.h
        if level >= t[-1][0]:
            return t[-1][1] + (level - t[-1][0]) * self.h
        for (l0, z0), (l1, z1) in zip(t, t[1:]):
            if l0 <= level <= l1:
                return z0 + (z1 - z0) * (level - l0) / (l1 - l0)

    def level_of(self, z):
        t = self.ztab
        if z <= t[0][1]:
            return t[0][0] + (z - t[0][1]) / self.h
        if z >= t[-1][1]:
            return t[-1][0] + (z - t[-1][1]) / self.h
        for (l0, z0), (l1, z1) in zip(t, t[1:]):
            if z0 <= z <= z1:
                return l0 + (l1 - l0) * (z - z0) / (z1 - z0)

    def snap(self, level):
        """Ground within SNAP_LEVEL of a whole level lies on it; in between the slope is a little steeper."""
        r = round(level)
        d = level - r
        if abs(d) <= SNAP_LEVEL:
            return float(r)
        return round(r + math.copysign((abs(d) - SNAP_LEVEL) * 0.5 / (0.5 - SNAP_LEVEL), d), 2)

    def note(self, section, text):
        self.notes[section].append(text)

    # ------------------------------------------------------------------------------------------------ 1. read OSM --
    def read(self):
        self.nodes, self.ways, self.rels = {}, {}, {}
        self.node_xy = {}
        dead = 0
        self.edit_osm()
        self.survey_platforms()
        renames = self.cfg.get('level_map') or {}
        renamed = 0
        if renames:   # (copies: the same download may be built twice in one run)
            self.osm = dict(self.osm, elements=[dict(e) for e in self.osm['elements']])
        for e in self.osm['elements'] if renames else []:
            lv = (e.get('tags') or {}).get('level')
            if lv is None:
                continue
            new = ';'.join(renames.get(p.strip(), p.strip()) for p in lv.split(';'))
            if new != lv:
                e['tags'] = dict(e['tags'], level=new)
                renamed += 1
        if renamed:
            self.note('input', f'level=* of {renamed} things renamed (level_map)')
        shifts = [(box(*b[:4]), b[4]) for b in self.cfg.get('level_shift', [])]
        shifted = 0
        for e in self.osm['elements'] if shifts else []:
            # (written back into the tags, so that everything after this reads one count of floors; the tags are
            # copied first: the same download may be built twice in one run)
            if 'level' not in e.get('tags', {}):
                continue
            pts = [e] if e['type'] == 'node' else [g for g in e.get('geometry') or [] if g] if e['type'] == 'way'                 else [g for m in e.get('members', []) for g in m.get('geometry') or [] if g]
            for zone, d in shifts:
                if pts and all(zone.covers(Point(self.xy(g['lon'], g['lat']))) for g in pts):
                    e['tags'] = dict(e['tags'], level=shift_level(e['tags']['level'], d))
                    shifted += 1
                    break
        if shifted:
            self.note('input', f'level=* of {shifted} things shifted to the count of floors of the station (level_shift)')
        for e in self.osm['elements']:
            e.setdefault('tags', {})
            if e['type'] == 'node':
                e['xy'] = self.xy(e['lon'], e['lat'])
                self.node_xy[e['id']] = e['xy']
                if is_dead(e['tags']):
                    dead += 1
                    continue
                self.nodes[e['id']] = e
            elif e['type'] == 'way':
                if not e.get('geometry') or not e.get('nodes'):
                    continue
                e['pts'] = [self.xy(g['lon'], g['lat']) for g in e['geometry']]
                for n, p in zip(e['nodes'], e['pts']):
                    self.node_xy[n] = p
                e['closed'] = len(e['nodes']) > 3 and e['nodes'][0] == e['nodes'][-1]
                t = e['tags']
                date = iso_date(t.get('opening_date') or t.get('start_date') or '')
                if t.get('highway') == 'construction' and t.get('construction') in WALK_HIGHWAYS and date \
                        and date > self.today:
                    e['opens'] = self.cfg.get('opens', {}).get('date', date)
                    kind = t['construction']
                    e['tags'] = t = {k: v for k, v in t.items()
                                     if k not in ('construction', 'opening_date', 'start_date')}
                    t['highway'] = kind
                    self.note('opening later (in the model, closed until then)',
                              f'way {e["id"]} ({t["highway"]} level={t.get("level")}): OSM start date {date}, '
                              f'closed until {e["opens"]}')
                elif t.get('highway') == 'construction' and t.get('construction') in WALK_HIGHWAYS and date \
                        and e['id'] < 0:
                    # a way the station table adds as closed until a date (osm_edits): open from that date on, so a
                    # rebuild after the reopening keeps it (a real OSM construction way waits for OSM to be updated)
                    kind = t['construction']
                    e['tags'] = t = {k: v for k, v in t.items()
                                     if k not in ('construction', 'opening_date', 'start_date')}
                    t['highway'] = kind
                    self.note('reopened (station table)', f'way {e["id"]} ({kind}): open since {date}')
                e['dead'] = is_dead(e['tags'])
                dead += e['dead']
                self.ways[e['id']] = e
            else:
                if is_dead(e['tags']):
                    dead += 1
                    continue
                self.rels[e['id']] = e
        self.note('input', f'{len(self.nodes)} tagged nodes, {len(self.ways)} ways, {len(self.rels)} relations; '
                           f'{dead} skipped as not open today (construction / proposed / razed / disused)')
        self.osm_date = (self.osm.get('osm3s') or {}).get('timestamp_osm_base', '')[:10]

    def edit_osm(self):
        """The corrections of the station table to the OpenStreetMap download (osm_edits)."""
        edits = self.cfg.get('osm_edits')
        if not edits:
            return
        els = [dict(e) for e in self.osm['elements']]   # (copies: the same download may be built twice in one run)
        at = {}                                         # node id -> where it is
        for e in els:
            if e['type'] == 'node':
                at[e['id']] = {'lon': e['lon'], 'lat': e['lat']}
            elif e['type'] == 'way' and e.get('geometry') and e.get('nodes'):
                for n, g in zip(e['nodes'], e['geometry']):
                    if g:
                        at.setdefault(n, {'lon': g['lon'], 'lat': g['lat']})

        def ll(x, y):
            return {'lon': self.lon0 + x / self.kx, 'lat': self.lat0 + y / self.ky}

        named, fresh, count = {}, [-1], defaultdict(int)

        def new_node(x, y):
            at[fresh[0]] = ll(x, y)
            fresh[0] -= 1
            return fresh[0] + 1

        for op in edits:
            kind = op[0]
            if kind == 'node':
                named[op[1]] = new_node(op[2], op[3])
            elif kind == 'move':
                if op[1] not in at:
                    self.note('config', f'osm_edits move {op[1]}: no such node in the download, not used')
                    continue
                at[op[1]] = ll(op[2], op[3])
                for e in els:
                    if e['type'] == 'node' and e['id'] == op[1]:
                        e.update(at[op[1]])
                    elif e['type'] == 'way' and e.get('geometry') and op[1] in (e.get('nodes') or ()):
                        e['geometry'] = [dict(at[n]) if n == op[1] else g for n, g in zip(e['nodes'], e['geometry'])]
            elif kind == 'tags':
                hit = [e for e in els if e['type'] == op[1] and e['id'] == op[2]]
                if not hit:
                    self.note('config', f'osm_edits tags {op[1]} {op[2]}: no such element in the download, not used')
                    continue
                for e in hit:
                    e['tags'] = {k: v for k, v in {**(e.get('tags') or {}), **op[3]}.items() if v is not None}
            elif kind == 'drop':
                kept = [e for e in els if not (e['type'] == 'way' and e['id'] == op[1])]
                if len(kept) == len(els):
                    self.note('config', f'osm_edits drop {op[1]}: no such way in the download, not used')
                    continue
                els = kept
            elif kind == 'way':
                ids, here = [], {}
                for r in op[1]:
                    if isinstance(r, (list, tuple)):
                        key = (r[0], r[1])
                        if key not in here:
                            here[key] = new_node(r[0], r[1])
                        ids.append(here[key])
                    else:
                        ids.append(named.get(r, r))
                if any(n not in at for n in ids):
                    self.note('config', f'osm_edits way {op[1]}: a node of it is not in the download, not used')
                    continue
                els.append({'type': 'way', 'id': fresh[0], 'nodes': ids, 'geometry': [dict(at[n]) for n in ids],
                            'tags': dict(op[2])})
                fresh[0] -= 1
            else:
                self.note('config', f'osm_edits {op}: not understood, not used')
                continue
            count[kind] += 1
        self.osm = dict(self.osm, elements=els)
        self.note('input', 'OpenStreetMap corrected from the station table (osm_edits): '
                  + ', '.join(f'{n} {k}' for k, n in sorted(count.items())))

    def survey_platforms(self):
        """Platforms OSM has no outline for, from the cadastral survey (platform_outlines.geojson, written by
        tools/station3d_av.py --platforms, each with the tracks of the SBB kerb lines along it): added as platform
        outlines, unless OSM has a platform that carries one of their numbers."""
        file = self.data('platform_outlines.geojson')
        if not file:
            return
        mapped = set()
        for e in self.osm['elements']:
            t = e.get('tags') or {}
            if t.get('railway') == 'platform' or t.get('public_transport') == 'platform' and t.get('train') == 'yes':
                mapped |= {key_of(r) for r in re.split(r'[;/,]', t.get('ref') or '') if r.strip()}
        els, used = list(self.osm['elements']), []
        nid = min([0] + [e['id'] for e in els]) - 1000000
        for f in file['features']:
            ref = f['properties'].get('ref')
            if not ref or {key_of(r) for r in ref.split(';')} & mapped:
                continue
            ring = f['geometry']['coordinates'][0]
            ids = []
            for _ in ring[:-1]:   # (untagged nodes: in the download as in Overpass's answer, only on the way)
                ids.append(nid)
                nid -= 1
            ids.append(ids[0])
            els.append({'type': 'way', 'id': nid, 'nodes': ids,
                        'geometry': [{'lon': lon, 'lat': lat} for lon, lat in ring[:-1] + ring[:1]],
                        'tags': {'railway': 'platform', 'public_transport': 'platform', 'area': 'yes', 'ref': ref,
                                 'source': 'cadastral survey'}})
            nid -= 1
            used.append(f'{ref} ({f["properties"].get("area_m2")} m2)')
        if used:
            for c in file.get('attribution', []):
                if c not in self.credits:
                    self.credits.append(c)
            self.osm = dict(self.osm, elements=els)
            self.note('input', 'platforms from the cadastral survey, where OSM has none: ' + ', '.join(used))

    def rel_polygons(self, rel):
        """Polygons of a multipolygon relation and the ids of the nodes on their rings."""
        rings = {'outer': [], 'inner': []}
        ids = set()
        for role in rings:
            segs = []
            for m in rel['members']:
                if m['type'] != 'way' or not m.get('geometry') or (m.get('role') or 'outer') != role:
                    continue
                pts = [self.xy(g['lon'], g['lat']) for g in m['geometry'] if g]
                if len(pts) >= 2:
                    segs.append(pts)
                w = self.ways.get(m['ref'])
                if w:
                    ids.update(w['nodes'])
            key = lambda p: (round(p[0], 3), round(p[1], 3))
            while segs:  # stitch the member ways into closed rings
                ring = segs.pop()
                while key(ring[0]) != key(ring[-1]):
                    for i, s in enumerate(segs):
                        if key(s[0]) == key(ring[-1]):
                            ring += s[1:]
                        elif key(s[-1]) == key(ring[-1]):
                            ring += s[-2::-1]
                        else:
                            continue
                        segs.pop(i)
                        break
                    else:
                        break
                if len(ring) >= 4 and key(ring[0]) == key(ring[-1]):
                    rings[role].append(ring)
        outers = [p for r in rings['outer'] for p in clean_polys(Polygon(r))]
        holes = [p for r in rings['inner'] for p in clean_polys(Polygon(r), 0.2)]
        polys = []
        for o in outers:
            inside = [h for h in holes if o.contains(h.representative_point())]
            polys += clean_polys(o.difference(unary_union(inside)) if inside else o)
        return polys, ids

    # ---------------------------------------------------------------------------------- 2. areas, paths and lifts --
    def collect(self):
        self.areas = []        # walkable polygons: platform / plaza / floor
        self.rooms = []        # closed-off polygons on a level
        self.walk = {}         # way id -> way (paths, stairs)
        self.lifts = []        # {'ids': node ids, 'xy', 'levels': set, 'poly'}
        self.buildings = []    # (polygon, tags, kind)
        lift_polys = []
        near = prep(self.extent.buffer(40))

        def area_kind(t, closed, is_rel):
            hw = t.get('highway')
            if hw == 'elevator':
                return 'lift'
            if t.get('railway') == 'platform' or t.get('public_transport') == 'platform' or hw == 'platform':
                return 'platform'
            if 'building' in t or 'building:part' in t:
                return 'building'
            if hw in ('pedestrian', 'footway', 'path', 'corridor') and (is_rel or t.get('area') == 'yes'):
                indoor = t.get('indoor') not in (None, 'no') or t.get('tunnel') not in (None, 'no')
                return 'floor' if indoor else 'plaza'
            if t.get('indoor') in ('corridor', 'area') and hw is None:
                return 'floor'
            if 'level' in t and (t.get('indoor') == 'room' or t.get('room') or any(
                    k in t for k in ('shop', 'amenity', 'office', 'craft', 'tourism', 'disused:shop', 'disused:amenity'))):
                if t.get('amenity') in ('parking', 'motorcycle_parking', 'bus_station', 'bicycle_parking', 'taxi'):
                    return 'deck'
                return 'room'
            if t.get('man_made') == 'bridge':
                return 'deck'
            return None

        def add_area(kind, polys, ids, t, src):
            lv = parse_levels(t)
            if kind == 'building':
                if t.get('location') == 'underground':
                    return   # (a car park or a shelter under the ground: nothing stands there)
                for p in polys:
                    self.buildings.append((p, t, src))
                return
            if kind == 'deck':
                for p in polys:
                    self.buildings.append((p, dict(t, _deck='yes'), src))
                return
            if kind == 'lift':
                if no_entry(t):
                    return
                for p in polys:
                    lift_polys.append({'poly': p, 'ids': set(ids), 'levels': set(lv or []), 'src': src})
                return
            if kind == 'room':
                for p in polys:
                    self.rooms.append({'poly': p, 'level': lv[0], 'tags': t, 'src': src})
                return
            if no_entry(t):
                return
            if lv and len(lv) > 1:
                self.note('skipped', f'{src}: walkable area on several levels ({t.get("level")}), a slope; '
                                     f'only the paths drawn on it are used')
                return
            refs = [r.strip() for k in ('ref', 'local_ref', 'loc_ref') for r in re.split(r'[;,/]', t.get(k, ''))
                    if r.strip()]
            covered = t.get('covered') not in (None, 'no') or t.get('shelter') == 'yes'
            for p in polys:
                self.areas.append({'kind': kind, 'level': lv[0] if lv else None, 'poly': p, 'ids': set(ids), 'tags': t,
                                   'refs': sorted(set(refs), key=lambda r: (len(r), r)), 'src': [src],
                                   'name': '' if kind == 'platform' else t.get('name', ''), 'uic': t.get('uic_ref'),
                                   'indoor': t.get('indoor') not in (None, 'no') or bool(lv and lv[0] < 0),
                                   'covered': covered, 'float': self.floats(t)})

        for w in self.ways.values():
            t = w['tags']
            if w['dead'] or not t:
                continue
            src = f'way {w["id"]}'
            kind = area_kind(t, w['closed'], False)
            hw = t.get('highway')
            if kind == 'platform' and not (w['closed'] and (t.get('area') != 'no')):
                # a platform drawn as a line: give it its width
                width = num(t.get('width'), 2.4)
                poly = LineString(w['pts']).buffer(width / 2, cap_style=2, join_style=2)
                add_area('platform', clean_polys(poly), w['nodes'], t, src)
            elif kind and w['closed']:
                add_area(kind, clean_polys(Polygon(w['pts'])), w['nodes'], t, src)
            elif hw in WALK_HIGHWAYS and not no_entry(t) and near.intersects(LineString(w['pts'])):
                if hw in ROAD_HIGHWAYS and (t.get('sidewalk') == 'separate' or t.get('sidewalk:both') == 'separate'
                                            or t.get('tunnel') == 'yes'):
                    continue
                self.walk[w['id']] = w
        for r in self.rels.values():
            t = r['tags']
            kind = area_kind(t, True, True)
            if kind:
                polys, ids = self.rel_polygons(r)
                add_area(kind, polys, ids, t, f'relation {r["id"]}')

        # lifts drawn as polygons, sometimes one polygon per level on top of each other: one lift per pile
        used = [False] * len(lift_polys)
        for i, a in enumerate(lift_polys):
            if used[i]:
                continue
            pile, used[i] = [a], True
            grown = True
            while grown:
                grown = False
                for j, b in enumerate(lift_polys):
                    if not used[j] and any(b['poly'].distance(c['poly']) < 0.3 for c in pile):
                        pile.append(b)
                        used[j] = grown = True
            u = unary_union([c['poly'] for c in pile])
            c = u.centroid
            self.lifts.append({'ids': set().union(*[c_['ids'] for c_ in pile]), 'xy': (c.x, c.y), 'poly': u,
                               'levels': set().union(*[c_['levels'] for c_ in pile]),
                               'src': ', '.join(c_['src'] for c_ in pile), 'wheelchair': True})
        for n in self.nodes.values():
            t = n['tags']
            if t.get('highway') == 'elevator' and not no_entry(t):
                pile = next((l for l in self.lifts if l['poly'] is not None
                             and l['poly'].distance(Point(n['xy'])) < 1.0), None)
                if pile:   # the same lift drawn as a polygon and as a node
                    pile['ids'].add(n['id'])
                    pile['levels'] |= set(parse_levels(t) or [])
                    pile['src'] += f', node {n["id"]}'
                    continue
                self.lifts.append({'ids': {n['id']}, 'xy': n['xy'], 'poly': None, 'levels': set(parse_levels(t) or []),
                                   'src': f'node {n["id"]}', 'wheelchair': t.get('wheelchair') != 'no'})
        self.lift_of = {}
        for i, l in enumerate(self.lifts):
            for n in l['ids']:
                self.lift_of[n] = i

        for x, y in self.cfg.get('squares', []):
            found = [(Polygon(w['pts']), w) for w in self.ways.values()
                     if w['closed'] and not w['dead'] and w['tags'].get('place') == 'square']
            found = [(p, w) for p, w in found if p.is_valid and p.covers(Point(x, y))]
            if not found:
                self.note('config', f'squares [{x}, {y}]: no place=square outline around this point')
                continue
            poly, w = min(found, key=lambda f: f[0].area)
            inside = [a for a in self.areas if a['kind'] == 'plaza' and a['level'] is None
                      and a['poly'].intersection(poly).area > 0.8 * a['poly'].area]
            whole = unary_union([poly] + [a['poly'] for a in inside]).buffer(0.3, join_style=2).buffer(-0.3, join_style=2)
            before = len(self.areas)
            add_area('plaza', [max(clean_polys(whole), key=lambda q: q.area)],
                     set(w['nodes']).union(*[a['ids'] for a in inside]), w['tags'], f'way {w["id"]}')
            if len(self.areas) == before:
                self.note('config', f'squares [{x}, {y}]: way {w["id"]} is closed to the public, left out')
                continue
            self.areas[-1]['square'] = True
            self.areas = [a for a in self.areas if not any(a is b for b in inside)]
            self.note('squares', f'{w["tags"].get("name", "")} (way {w["id"]}, place=square): one square of '
                                 f'{self.areas[-1]["poly"].area:.0f} m2 to walk across, with the pedestrian areas '
                                 f'{", ".join(a["src"][0] for a in inside) or "(none)"} in it')
        self.merge_platforms()
        self.extend_platforms()
        # (the squares of the station table last: the platforms that stand on them are meshed before them)
        self.areas.sort(key=lambda a: bool(a.get('square')))
        for a in self.areas:
            a['osm_level'] = a['level']
        for l in self.lifts:
            l['osm_levels'] = set(l['levels'])
        self.pinned = {}       # way id -> level, for paths that repair_crossings puts on a level
        for x, y, lvl in self.cfg.get('structures', []):
            near = [(LineString(w['pts']).distance(Point(x, y)), wid) for wid, w in self.walk.items()
                    if self.floats(w['tags']) and not parse_levels(w['tags']) and w['tags'].get('highway') != 'steps']
            if near and min(near)[0] <= 15:
                self.pinned[min(near)[1]] = float(lvl)
            else:
                self.note('config', f'structures [{x}, {y}, {lvl}]: no path on a bridge or in a tunnel without '
                                    f'level=* within 15 m')

    @staticmethod
    def floats(t):
        """Tagged as not lying on the ground: bridge, tunnel or a layer."""
        return (t.get('bridge') not in (None, 'no') or t.get('tunnel') not in (None, 'no')
                or t.get('layer') not in (None, '0'))

    def extend_platforms(self):
        """Island platforms listed under extend_platforms get the stretch between their two SBB kerb lines that the
        OSM outline does not cover; for every platform the distance between kerb lines and outline is reported."""
        file = self.data('platform_edges.geojson', ['data.sbb.ch'])
        if not file:
            return
        kerbs = {key_of(f['properties']['ref']): LineString([self.xy(c[0], c[1]) for c in f['geometry']['coordinates']])
                 for f in file['features']}
        want = {key_of(r) for r in self.cfg.get('extend_platforms', [])}
        for a in self.areas:
            keys = sorted({key_of(r) for r in a['refs']} & set(kerbs), key=lambda k: (len(k), k))
            if a['kind'] != 'platform' or not keys:
                continue
            for k in keys:
                off = sorted(a['poly'].exterior.distance(kerbs[k].interpolate(d))
                             for d in np.arange(0, kerbs[k].length, 5.0) if a['poly'].distance(kerbs[k].interpolate(d)) < 3)
                out = kerbs[k].difference(a['poly'].buffer(3)).length
                if off:
                    self.note('SBB kerb lines against the OSM platform outlines',
                              f'track {k}: median {off[len(off) // 2]:.2f} m, largest {off[-1]:.1f} m; '
                              f'{out:.0f} of {kerbs[k].length:.0f} m of the kerb lie beyond the OSM platform')
            if len(keys) != 2 or not (set(keys) & want):
                continue
            near = a['poly'].buffer(0.8)
            parts = [[g for g in getattr(kerbs[k].difference(near), 'geoms', [kerbs[k].difference(near)])
                      if g.geom_type == 'LineString' and g.length > 8] for k in keys]
            added = []
            for g0 in parts[0]:
                for g1 in parts[1]:
                    if g0.distance(g1) > 20:
                        continue   # (not the same end of the island)
                    c0, c1 = list(g0.coords), list(g1.coords)
                    ring = max((Polygon(c0 + c1[::-1]), Polygon(c0 + c1)), key=lambda q: q.area if q.is_valid else -1)
                    if ring.is_valid and ring.area > 20:
                        added.append(ring)
            if added:
                before = a['poly'].area
                joined = unary_union([a['poly']] + added).buffer(1.0, join_style=2).buffer(-1.0, join_style=2)
                a['poly'] = max(clean_polys(joined), key=lambda q: q.area)
                self.note('platforms extended along the SBB kerb', f'{"/".join(a["refs"])}: +{a["poly"].area - before:.0f} m2, '
                          + ', '.join(f'{max(g.length for g in ps):.0f} m of kerb {k}' for k, ps in zip(keys, parts) if ps))

    def merge_platforms(self):
        """A platform mapped in sections (same refs, same level, touching) becomes one area."""
        groups = defaultdict(list)
        rest = []
        for a in self.areas:
            if a['kind'] == 'platform' and a['refs']:
                groups[(tuple(a['refs']), a['level'], a['uic'])].append(a)
            else:
                rest.append(a)
        for (refs, level, uic), items in groups.items():
            if len(items) == 1:
                rest.append(items[0])
                continue
            u = unary_union([a['poly'].buffer(0.35, join_style=2) for a in items]).buffer(-0.35, join_style=2)
            for p in clean_polys(u):
                parts = [a for a in items if a['poly'].representative_point().distance(p) < 0.5]
                if not parts:
                    continue
                m = dict(parts[0])
                m.update(poly=p, ids=set().union(*[a['ids'] for a in parts]), src=[s for a in parts for s in a['src']],
                         covered=any(a['covered'] for a in parts), indoor=any(a['indoor'] for a in parts))
                rest.append(m)
        self.areas = rest

    # -------------------------------------------------------------------------------------------------- 3. levels --
    def rail_levels(self, final):
        """Level of every track: {way id: level}.

        level=* on the track; else the level of the platform it runs along; else the level of the track it continues
        (a bridge or a tunnel carries the grade on, it is not another storey). What is still open after that is level
        0 before the levels are solved (final=False: only platforms with level=* count then); in the finished model
        it is the layer on bridges and in tunnels, else 0.
        """
        rails = {wid: w for wid, w in self.ways.items() if not w['dead'] and w['tags'].get('railway') in RAILWAYS}
        level = {}
        plats = []
        for a in self.areas:
            if a['kind'] != 'platform' or (final and a['level'] is None):
                continue
            modes = {s['mode'] for s in self.stops if s.get('area') is a}
            kinds = (({'rail', 'narrow_gauge', 'light_rail'} if 'train' in modes else set())
                     | ({'tram', 'light_rail'} if 'tram' in modes else set()))
            if kinds:
                plats.append((a, kinds, a['poly'].buffer(6)))
        self.rail_along = defaultdict(list)   # way id -> [(metres along the platform, area)]
        for wid, w in rails.items():
            line = LineString(w['pts'])
            for a, kinds, zone in plats:
                if w['tags']['railway'] in kinds and zone.intersects(line):
                    along = line.intersection(zone).length
                    if along >= min(20.0, 0.6 * line.length) and line.intersection(a['poly']).length < 0.5 * along:
                        self.rail_along[wid].append((along, a))
            lv = parse_levels(w['tags'])
            here = [(along, a['level']) for along, a in self.rail_along[wid] if a['level'] is not None]
            if lv:
                level[wid] = lv[0]
            elif here:
                level[wid] = max(here)[1]
        # carried on along the rails, nearest known piece first
        at = defaultdict(list)
        for wid, w in rails.items():
            at[w['nodes'][0]].append(wid)
            at[w['nodes'][-1]].append(wid)
        heap = [(0.0, wid, lvl) for wid, lvl in sorted(level.items())]
        heapq.heapify(heap)
        done = set()
        while heap:
            d, wid, lvl = heapq.heappop(heap)
            if wid in done:
                continue
            done.add(wid)
            level.setdefault(wid, lvl)
            w = rails[wid]
            for n in (w['nodes'][0], w['nodes'][-1]):
                for other in at[n]:
                    if other not in done and other not in level \
                            and rails[other]['tags']['railway'] == w['tags']['railway']:
                        heapq.heappush(heap, (d + line_len(rails[other]['pts']), other, lvl))
        for wid, w in rails.items():
            if wid not in level:
                t = w['tags']
                on = t.get('tunnel') == 'yes' or t.get('bridge') == 'yes'
                level[wid] = num(t.get('layer'), -1.0 if t.get('tunnel') == 'yes' else 1.0) if final and on else 0.0
        return level

    def crossing_bounds(self):
        """What the tracks say about paths on a bridge or in a tunnel that OSM gives no level=*.

        layer=* only says what is on top where two things cross, so that is all that is read from it: a path that
        crosses over tracks is at least 4.5 m above their level, a path that passes under tracks at least 2.5 m below.
        Returns {way id: (lowest height or None, highest height or None, words)}. Stairs are left out (they are what
        joins the levels), and so is every path that crosses no track.
        """
        rail = self.rail_levels(final=False)
        lines = [(wid, LineString(self.ways[wid]['pts'])) for wid in rail]
        out = {}
        if not lines:
            return out
        tree = STRtree([l for _, l in lines])

        def layer_of(t):
            if t.get('layer') is not None:
                return num(t['layer'], 0.0)
            if t.get('bridge') not in (None, 'no'):
                return 1.0
            return -1.0 if t.get('tunnel') not in (None, 'no', 'building_passage') else 0.0

        for wid, w in self.walk.items():
            t = w['tags']
            if parse_levels(t) or t.get('highway') == 'steps' or not self.floats(t) or len(w['pts']) < 2:
                continue
            mine = layer_of(t)
            line = LineString(w['pts'])
            over, under = [], []
            for k in tree.query(line, predicate='intersects'):
                rid = lines[int(k)][0]
                r = self.ways[rid]
                if set(r['nodes']) & set(w['nodes']):
                    continue   # a level crossing
                theirs = layer_of(r['tags'])
                if mine > theirs:
                    over.append(rail[rid])
                elif mine < theirs:
                    under.append(rail[rid])
            if over or under:
                words = ' and '.join(x for x in (f'over tracks on level {max(over):g}' if over else '',
                                                 f'under tracks on level {min(under):g}' if under else '') if x)
                out[wid] = (self.z_of(max(over)) + 4.5 if over else None,
                            self.z_of(min(under)) - 2.5 if under else None, words)
        return out

    def repair_crossings(self):
        """After the levels are solved: a path that came out at the height of the tracks it crosses on a bridge or
        in a tunnel is put on the nearest level of the table that clears them. True when something was moved (the
        levels are then solved again with these paths fixed)."""
        table = [l for l, _ in self.ztab]
        moved = False
        for wid, (lo, hi, words) in self.crossing_bounds().items():
            if wid in self.pinned:
                continue
            w = self.walk[wid]
            z = sum(self.z_of(l) for l in self.wl[wid]) / len(self.wl[wid])
            if lo is not None and z < lo - 0.5:
                fit = [l for l in table if self.z_of(l) >= lo - 0.01 and (hi is None or self.z_of(l) <= hi + 0.01)]
                lvl = fit[0] if fit else (None if hi is not None else math.floor(self.level_of(lo - 4.5) + 1e-6) + 1.0)
            elif hi is not None and z > hi + 0.5:
                fit = [l for l in table if self.z_of(l) <= hi + 0.01 and (lo is None or self.z_of(l) >= lo - 0.01)]
                lvl = fit[-1] if fit else (None if lo is not None else math.ceil(self.level_of(hi + 2.5) - 1e-6) - 1.0)
            else:
                continue
            if lvl is None:
                continue
            self.pinned[wid] = lvl
            moved = True
            t = w['tags']
            self.note('levels inferred from the tracks a path crosses',
                      f'way {wid} at ({w["pts"][0][0]:.0f}, {w["pts"][0][1]:.0f}), {line_len(w["pts"]):.0f} m, '
                      f'layer={t.get("layer")} bridge={t.get("bridge")} tunnel={t.get("tunnel")}, no level: {words}, '
                      f'but its ends put it at {z:+.1f} m -> level {lvl:g}')
        return moved

    def solve_levels(self):
        """Level of every node of every path.

        self.wl[way id] = [level per node]. Rules, strongest first:
          a. a way with one level=*: all its nodes are on it
          b. a way with two levels (stairs, ramp): one end on each; which end is which from incline=up/down, else from
             what the ends are connected to; nodes in between are interpolated by length
          c. a way without level: its nodes take the level of levelled things they share a node with or lie on
             (platforms, squares, floors); everything else is interpolated in height between those, with stairs
             taking their rise (step_count, or length) and flat paths sharing what is left by length
        """
        claims = defaultdict(lambda: defaultdict(int))   # node id -> {level: votes}
        lift_levels = defaultdict(set)
        # this runs a second time when repair_crossings moved something: start from what OSM says
        for a in self.areas:
            a['level'] = a['osm_level']
        for l in self.lifts:
            l['levels'] = set(l['osm_levels'])
        for section in ('fixed', 'guess', 'platforms on the level of their track', 'lifts without a level in OSM'):
            self.notes.pop(section, None)
        # A train platform that OSM gives no level and that is not on a bridge or in a tunnel is on the level of its
        # track: the level of the tracks it continues (level=* there, or a platform with level=* further along),
        # else level 0, which is the main track level by definition. Everything else is measured from there.
        rail = self.rail_levels(final=False)
        for a in self.areas:
            if a['kind'] == 'platform' and a['level'] is None and not a['float'] \
                    and any(s['mode'] == 'train' for s in self.stops if s.get('area') is a):
                here = [(along, rail[wid]) for wid, items in self.rail_along.items() for along, b in items if b is a]
                a['level'] = max(here)[1] if here else 0.0
                if a['level'] != 0:
                    self.note('platforms on the level of their track',
                              f'platform {",".join(a["refs"])} ({a["src"][0]}): no level in OSM, its track is on '
                              f'level {a["level"]:g}')

        # squares, platforms and floors without a level are flat: all their nodes move together
        parent = {}

        def find(a):
            while parent.get(a, a) != a:
                parent[a] = parent.get(parent[a], parent[a])
                a = parent[a]
            return a

        def union(a, b):
            a, b = find(a), find(b)
            if a != b:
                parent[b] = a

        walk_nodes = defaultdict(list)   # node id -> [(way id, index)]
        for wid, w in self.walk.items():
            for i, n in enumerate(w['nodes']):
                walk_nodes[n].append((wid, i))
        self.walk_nodes = walk_nodes

        # nodes of unlevelled ground paths that lie on a walkable area belong to it
        tree = STRtree([a['poly'] for a in self.areas]) if self.areas else None
        rings = defaultdict(int)         # node id -> number of walkable areas that have it on their outline
        for a in self.areas:
            a['inner'] = set()
            for n in a['ids']:
                rings[n] += 1
        if tree is not None:
            for wid, w in self.walk.items():
                t = w['tags']
                if parse_levels(t) or self.floats(t):
                    continue
                steps = t.get('highway') == 'steps'
                for i, (n, p) in enumerate(zip(w['nodes'], w['pts'])):
                    if n in self.lift_of or (steps and 0 < i < len(w['nodes']) - 1):
                        continue   # (the nodes in the middle of a flight of stairs are on no floor)
                    for k in tree.query(Point(p), predicate='intersects'):
                        a = self.areas[int(k)]
                        if steps and n not in a['ids'] and (rings[n] or any(
                                o != wid and self.floats(self.walk[o]['tags']) for o, _ in walk_nodes[n])):
                            continue   # (the end of stairs on the outline of one area is not on another area
                            #             that is drawn overlapping it, and the end where a tunnel or a bridge
                            #             begins is not on the platform above or below it: stairs lead from one
                            #             to the other)
                        # only ground-level areas: a path drawn across an underground floor is the street above it
                        if n in a['ids'] or (not a['float'] and not a['indoor'] and a['level'] in (None, 0)):
                            a['inner'].add(n)
        # A stairwell drawn as a hole in a platform has both ends of its stairs on the outline of the hole. On a
        # platform without level=* (all of its nodes are taken to be on one height) only the end that leads nowhere
        # else stands on the platform; the other end is where the stairs come out, on the bridge or in the underpass.
        # The same on a platform with level=*, for stairs that carry no level of their own (level=* on the stairs
        # says where their ends are): the end that also belongs to a path or to the outline of another platform or
        # square is where the stairs come out, and is not on the level of the platform.
        off = defaultdict(set)
        off_levelled = defaultdict(set)
        for wid, w in self.walk.items():
            if w['tags'].get('highway') != 'steps':
                continue
            ends = (w['nodes'][0], w['nodes'][-1])
            onward = [n for n in ends if any(other != wid for other, _ in walk_nodes[n])]
            if len(onward) == 1:
                off[onward[0]].add(ends[0] if onward[0] == ends[1] else ends[1])
            if not parse_levels(w['tags']):
                onward = [n for n in ends if rings[n] > 1 or any(other != wid for other, _ in walk_nodes[n])]
                if len(onward) == 1:
                    off_levelled[onward[0]].add(ends[0] if onward[0] == ends[1] else ends[1])
        for a in self.areas:
            members = [n for n in (a['ids'] | a['inner']) if n not in self.lift_of]
            have = set(members)
            if a['osm_level'] is None:
                members = [n for n in members if not (off.get(n, set()) & have)]
            else:
                members = [n for n in members if not (off_levelled.get(n, set()) & have)]
            a['members'] = members
            if a['level'] is not None:
                for n in members:
                    claims[n][a['level']] += 1
            else:
                for n in members[1:]:
                    union(members[0], n)

        for wid, w in self.walk.items():
            lv = [self.pinned[wid]] if wid in self.pinned else parse_levels(w['tags'])
            w['lv'], w['inferred'] = lv, wid in self.pinned
            # stairs with a single level: only one end is on it, the other end is wherever the stairs lead
            w['soft'] = bool(lv and len(lv) == 1 and w['tags'].get('highway') == 'steps')
            w['free'] = not lv or w['soft']
            if lv and len(lv) == 1 and not w['soft']:
                for n in w['nodes']:
                    if n in self.lift_of:
                        lift_levels[self.lift_of[n]].add(lv[0])
                    else:
                        claims[n][lv[0]] += 1
        for i, l in enumerate(self.lifts):
            l['levels'] |= lift_levels[i]
        spots = [(wid, i) for wid, w in self.walk.items() if not w['lv'] and not self.floats(w['tags'])
                 and w['tags'].get('highway') != 'steps' for i in range(len(w['nodes']))]
        measured = self.spot_heights()
        on_bridge = [(wid, i) for wid, w in self.walk.items() if not w['lv'] and self.floats(w['tags'])
                     and w['tags'].get('highway') != 'steps' for i in range(len(w['nodes']))]
        for x, y, z, kind, name in measured:
            where = on_bridge if kind == 'bridge' else spots
            if where:
                wid, i = min(where, key=lambda s: dist(self.walk[s[0]]['pts'][s[1]], (x, y)))
                gap = dist(self.walk[wid]['pts'][i], (x, y))
                if gap <= (20 if kind == 'bridge' else 40) and self.walk[wid]['nodes'][i] not in self.lift_of:
                    claims[self.walk[wid]['nodes'][i]][round(self.level_of(z), 3)] += 1
                    continue
            self.note('layers', f'spot height {name} ({z:+.1f} m at {x:.0f}, {y:.0f}): no {kind} path near it, not used')
        for x, y, lvl in self.cfg.get('ground', []):
            if spots:
                wid, i = min(spots, key=lambda s: dist(self.walk[s[0]]['pts'][s[1]], (x, y)))
                if dist(self.walk[wid]['pts'][i], (x, y)) <= 40 and self.walk[wid]['nodes'][i] not in self.lift_of:
                    claims[self.walk[wid]['nodes'][i]][float(lvl)] += 1

        group_level = {}
        # Stairs of more than 2 m (step_count) lead to another level: a square or platform without a level is not
        # on the level that the other end of such stairs stands on, whatever a node it shares with a levelled
        # outline says (a square drawn up to the foot of the wall of a raised platform).
        tall = [(w['nodes'][0], w['nodes'][-1]) for w in self.walk.values()
                if w['free'] and not w['lv'] and w['tags'].get('highway') == 'steps'
                and (num(w['tags'].get('step_count')) or 0) * STEP_RISE > 2.0]

        def regroup():
            votes = defaultdict(lambda: defaultdict(int))
            for n, c in claims.items():
                if n in parent or find(n) != n:
                    for lvl, k in c.items():
                        votes[find(n)][lvl] += k
            for ends in tall:
                for u, v in (ends, ends[::-1]):
                    c = claims.get(v)
                    if c and len(c) == 1 and find(u) != find(v) and find(u) in votes:
                        votes[find(u)].pop(next(iter(c)), None)
            group_level.clear()
            for g, c in votes.items():
                if c:
                    group_level[g] = max(c.items(), key=lambda kv: (kv[1], -abs(kv[0])))[0]

        def known(n):
            """The level of a node if it is settled."""
            if n in self.lift_of:
                return None
            g = find(n)
            if g in group_level:
                return group_level[g]
            c = claims.get(n)
            if c and len(c) == 1:
                return next(iter(c))
            return None

        # b. which end of a two-level way is up
        self.wl = {}
        todo = [wid for wid, w in self.walk.items() if w['lv'] and len(w['lv']) > 1]
        regroup()
        progress = True
        while todo and progress:
            progress = False
            for wid in list(todo):
                w = self.walk[wid]
                lo, hi = w['lv'][0], w['lv'][-1]
                a, b = known(w['nodes'][0]), known(w['nodes'][-1])
                inc = self.incline_sign(w['tags'])
                vote = 0   # +1: first node is the low end
                for end, val, sign in ((0, a, 1), (1, b, -1)):
                    if val is not None:
                        if abs(val - lo) < 0.01:
                            vote += sign
                        elif abs(val - hi) < 0.01:
                            vote -= sign
                if vote == 0 and not inc:
                    continue
                up = vote > 0 if vote else inc > 0
                if vote and inc and (vote > 0) != (inc > 0):
                    self.note('fixed', f'way {wid} ({w["tags"].get("highway")} level={w["tags"]["level"]}): '
                                       f'incline={w["tags"].get("incline")} contradicts the levels it connects; '
                                       f'connections win')
                self.wl[wid] = self.spread(w, lo if up else hi, hi if up else lo, known)
                for n, lvl in ((w['nodes'][0], self.wl[wid][0]), (w['nodes'][-1], self.wl[wid][-1])):
                    if n in self.lift_of:
                        self.lifts[self.lift_of[n]]['levels'].add(lvl)
                    else:
                        claims[n][lvl] += 1
                todo.remove(wid)
                regroup()
                progress = True
        for wid in todo:
            w = self.walk[wid]
            self.note('guess', f'way {wid} ({w["tags"].get("highway")} level={w["tags"]["level"]}): no incline and '
                               f'nothing levelled at its ends, assumed to rise in drawing direction')
            self.wl[wid] = self.spread(w, w['lv'][0], w['lv'][-1], known)

        # A ground path that shares a node with a way on another level and would have to climb from level 0 to it
        # steeper than any path can, without steps: a street drawn onto the tunnel below it (or the bridge above).
        # The ground paths at that node are not connected to the other level.
        split = set()
        for wid, w in self.walk.items():
            t = w['tags']
            if w['lv'] or t.get('highway') == 'steps' or self.floats(t) or t.get('indoor') not in (None, 'no'):
                continue
            pinned = [(i, known(n)) for i, n in enumerate(w['nodes']) if known(n) is not None]
            for (i, la), (j, lb) in zip(pinned, pinned[1:]):
                rise, run = abs(self.z_of(la) - self.z_of(lb)), line_len(w['pts'][i:j + 1])
                if rise > 2.0 and rise > 0.25 * run and (la == 0) != (lb == 0):
                    k = j if la == 0 else i
                    n, p = w['nodes'][k], w['pts'][k]
                    if n not in split:
                        self.note('fixed', f'node {n} at ({p[0]:.0f}, {p[1]:.0f}): the ground path way {wid} shares it '
                                           f'with level {lb if la == 0 else la:g}, {rise:.1f} m away in height over '
                                           f'{run:.0f} m without steps; taken as an OSM slip, not connected')
                    split.add(n)

        # c. heights of everything without a level: least squares over the path segments
        var = {}     # variable key -> index
        fixed = {}   # variable key -> z

        def key_of_node(n, wid):
            if n in self.lift_of:
                return ('lift', n, wid)   # a lift node is a different place for every way that ends there
            if n in split:
                return ('ground', n)      # the ground paths that meet above or below the other level
            return find(n)

        def register(k, n):
            if k in var or k in fixed:
                return
            lvl = known(n) if not isinstance(k, tuple) else None
            if lvl is not None:
                fixed[k] = self.z_of(lvl)
            else:
                var[k] = len(var)

        eqs = []     # (key u, key v, weight, dz from u to v)
        for wid, w in self.walk.items():
            if not w['free']:
                continue
            t = w['tags']
            steps = t.get('highway') == 'steps'
            inc = self.incline_sign(t)
            pts, ns = w['pts'], w['nodes']
            total = line_len(pts) or 0.1
            rise = None
            if steps and inc:
                count = num(t.get('step_count'))
                rise = inc * (count * STEP_RISE if count else min(total * STAIR_SLOPE, 12.0))
            for i in range(len(ns) - 1):
                ku, kv = key_of_node(ns[i], wid), key_of_node(ns[i + 1], wid)
                register(ku, ns[i])
                register(kv, ns[i + 1])
                if w['soft']:   # without anything else to go by, stairs stay near their level
                    home = ('level', w['lv'][0])
                    fixed[home] = self.z_of(w['lv'][0])
                    eqs.append((ku, home, 0.01, 0.0))
                    if i == len(ns) - 2:
                        eqs.append((kv, home, 0.01, 0.0))
                if ku == kv:
                    continue
                seg = max(dist(pts[i], pts[i + 1]), 0.3)
                if steps and rise is not None:
                    eqs.append((ku, kv, (20.0 if t.get('step_count') else 3.0) / seg, rise * seg / total))
                elif steps:
                    eqs.append((ku, kv, 0.05 / seg, 0.0))
                else:
                    eqs.append((ku, kv, 1.0 / seg, 0.0))
        # a platform or square that no path touches takes the height of the nearest ground path
        ground = [(wid, w) for wid, w in self.walk.items() if not w['lv'] and not self.floats(w['tags'])
                  and w['tags'].get('highway') != 'steps']
        gtree = STRtree([LineString(w['pts']) for _, w in ground]) if ground else None
        for a in self.areas:
            if a['level'] is not None or not a['members']:
                continue
            k = find(a['members'][0])
            if any(n in self.walk_nodes for n in a['members']) or gtree is None:
                continue
            j = gtree.nearest(a['poly'])
            wid, w = ground[int(j)]
            if LineString(w['pts']).distance(a['poly']) > ISLAND_LINK:
                continue
            c = a['poly'].centroid
            i = min(range(len(w['pts'])), key=lambda i: dist(w['pts'][i], (c.x, c.y)))
            kv = key_of_node(w['nodes'][i], wid)
            register(k, a['members'][0])
            register(kv, w['nodes'][i])
            if k != kv:
                eqs.append((k, kv, 50.0, 0.0))

        zs = self.least_squares(var, fixed, eqs)
        # squares and platforms without a level go on the nearest level of the table, then everything is solved again
        table_levels = [l for l, _ in self.ztab]
        refit = False
        # where a stop without a platform stands, the ground is on a whole level (unless the heights of the streets
        # are measured: a stop on a sloping street then keeps the height it has)
        for s in self.stops if not measured else []:
            if s.get('anchor') is not None and s['anchor'] in self.walk_nodes:
                k = find(s['anchor'])
                if k in var and k not in fixed:
                    fixed[k] = self.z_of(min(table_levels, key=lambda l: abs(self.z_of(l) - zs.get(k, 0.0))))
                    refit = True
        for a in self.areas:
            if a['level'] is None and a['members']:
                k = find(a['members'][0])
                z = fixed.get(k, zs.get(k, 0.0))
                a['level'] = min(table_levels, key=lambda l: abs(self.z_of(l) - z))
                if k in var:
                    fixed[k] = self.z_of(a['level'])
                    refit = True
            elif a['level'] is None:
                a['level'] = 0.0
        if refit:
            var = {k: i for i, k in enumerate(k for k in var if k not in fixed)}
            zs = self.least_squares(var, fixed, eqs)
        # A lift that OSM gives no level serves the levels of the platforms, squares and floors it is drawn into
        # (its outline shares nodes with theirs), and those of the paths that end at it (below).
        for l in self.lifts:
            if l['osm_levels']:
                continue
            on = sorted({a['level'] for a in self.areas if a['ids'] & l['ids'] and float(a['level']).is_integer()}
                        - l['levels'])
            if on:
                l['levels'] |= set(on)
                self.note('lifts without a level in OSM',
                          f'{l["src"]} at ({l["xy"][0]:.0f}, {l["xy"][1]:.0f}): stands on the outline of '
                          + ' and '.join(f'{a["kind"]} {",".join(a["refs"]) or a["name"] or a["src"][0]} (level '
                                         f'{a["level"]:g})' for a in self.areas
                                         if a['ids'] & l['ids'] and a['level'] in on) + ': serves those levels')

        # levels of the unlevelled ways; at a lift each way lands on the nearest level the lift serves
        for wid, w in self.walk.items():
            if w['lv'] and len(w['lv']) == 1 and not w['soft']:
                self.wl[wid] = [w['lv'][0]] * len(w['nodes'])
            elif w['free']:
                out = []
                for n in w['nodes']:
                    k = key_of_node(n, wid)
                    z = fixed[k] if k in fixed else zs.get(k, 0.0)
                    lvl = self.level_of(z)
                    if n in self.lift_of:
                        lift = self.lifts[self.lift_of[n]]
                        if lift['levels'] and min(abs(self.z_of(l) - z) for l in lift['levels']) < 2.5:
                            lvl = min(lift['levels'], key=lambda l: abs(self.z_of(l) - z))
                        else:
                            lvl = float(round(lvl))
                            lift['levels'].add(lvl)
                    else:
                        lvl = self.snap(lvl)
                    out.append(lvl)
                self.wl[wid] = out

        # a node where two ways with different single levels meet without a lift: the node keeps one level and the
        # last piece of the other way becomes a slope
        for n, uses in walk_nodes.items():
            if n in self.lift_of or n in split or len(uses) < 2:
                continue
            lv = defaultdict(list)
            for wid, i in uses:
                lv[self.wl[wid][i]].append((wid, i))
            if len(lv) < 2:
                continue
            own = parse_levels(self.nodes.get(n, {}).get('tags', {}))
            if own and len(own) == 1 and own[0] in lv:
                main = own[0]
            else:
                main = max(lv, key=lambda l: (len(lv[l]), -abs(l)))
            for lvl, items in lv.items():
                if lvl == main:
                    continue
                for wid, i in items:
                    w = self.walk[wid]
                    p = self.node_xy[n]
                    far = w['nodes'][0] if i else w['nodes'][-1]
                    if not w['free'] and far in self.lift_of and line_len(w['pts']) <= 12:
                        # the short way from a lift door to a path on another level: the door opens on that level
                        self.wl[wid] = [main] * len(w['nodes'])
                        self.lifts[self.lift_of[far]]['levels'].add(main)
                        self.note('fixed', f'way {wid} at ({p[0]:.0f}, {p[1]:.0f}): tagged level {lvl:g}, but it joins '
                                           f'the lift {self.lifts[self.lift_of[far]]["src"]} to a path on level '
                                           f'{main:g}; taken as level {main:g}')
                        continue
                    self.wl[wid][i] = main
                    self.note('fixed', f'node {n} at ({p[0]:.0f}, {p[1]:.0f}): way {wid} (level {lvl:g}) meets level '
                                       f'{main:g} without stairs or lift; its last piece is treated as a slope')

        # Stairs climb one way. Where an end was put on another level than incline=* or the steps counted say (it
        # meets a levelled path there, above), the nodes in between are left above or below both ends: they are
        # put on the line between the ends instead.
        for wid, w in self.walk.items():
            lv = self.wl[wid]
            if not w['free'] or w['tags'].get('highway') != 'steps' or len(lv) < 3:
                continue
            lo, hi = min(lv[0], lv[-1]), max(lv[0], lv[-1])
            loose = [i for i in range(1, len(lv) - 1) if len(walk_nodes[w['nodes'][i]]) == 1
                     and w['nodes'][i] not in self.lift_of]
            if len(loose) == len(lv) - 2 and any(not (lo - 0.01 <= lv[i] <= hi + 0.01) for i in loose):
                total = line_len(w['pts']) or 1.0
                run = 0.0
                for i in range(1, len(lv) - 1):
                    run += dist(w['pts'][i - 1], w['pts'][i])
                    lv[i] = round(lv[0] + (lv[-1] - lv[0]) * run / total, 2)
                p0 = w['pts'][0]
                self.note('fixed', f'way {wid} (steps) at ({p0[0]:.0f}, {p0[1]:.0f}): incline={w["tags"].get("incline")}'
                                   f' step_count={w["tags"].get("step_count")} contradicts the levels of its ends '
                                   f'({lv[0]:g} and {lv[-1]:g}); the ends win, the nodes between them are put on '
                                   f'the line from one to the other')

    def spot_heights(self):
        """Measured heights of the street from the station's heights.json: [x, y, metres, 'ground' | 'bridge', id]."""
        want = dict(self.cfg.get('spot_heights', []))
        out = [(x, y, z, kind, 'from the station table') for x, y, z, kind in self.cfg.get('spots', [])]
        file = self.data('heights.json', ['© swisstopo', 'Geodaten Stadt Bern']) if want else None
        for h in (file or {}).get('heights', []):
            if h['id'] in want and h.get('rel_m') is not None:
                x, y = self.xy(h['lon'], h['lat'])
                out.append((x, y, h['rel_m'], want[h['id']], h['id']))
        return out

    @staticmethod
    def incline_sign(t):
        v = t.get('incline')
        if not v:
            return 0
        if v == 'up':
            return 1
        if v == 'down':
            return -1
        n = num(v)
        return 0 if not n else (1 if n > 0 else -1)

    def spread(self, w, first, last, known):
        """Levels along a two-level way: interpolated by length, pinned where a node in between is on a known level."""
        pts, ns = w['pts'], w['nodes']
        pins = {0: first, len(ns) - 1: last}
        lo, hi = min(first, last), max(first, last)
        for i in range(1, len(ns) - 1):
            k = known(ns[i])
            if k is not None and lo - 0.01 <= k <= hi + 0.01:
                pins[i] = k
        idx = sorted(pins)
        out = [None] * len(ns)
        for a, b in zip(idx, idx[1:]):
            total = line_len(pts[a:b + 1]) or 1.0
            run = 0.0
            for i in range(a, b + 1):
                if i > a:
                    run += dist(pts[i - 1], pts[i])
                out[i] = round(pins[a] + (pins[b] - pins[a]) * run / total, 2)
        return out

    def least_squares(self, var, fixed, eqs):
        """Heights that fit the segment equations best (conjugate gradients on the normal equations)."""
        n = len(var)
        if not n:
            return {}
        diag = np.full(n, 1e-7)
        rhs = np.zeros(n)
        iu, iv, ww = [], [], []
        for ku, kv, w, d in eqs:
            fu, fv = ku in fixed, kv in fixed
            if fu and fv:
                continue
            if not fu and not fv:
                u, v = var[ku], var[kv]
                diag[u] += w
                diag[v] += w
                rhs[u] -= w * d
                rhs[v] += w * d
                iu.append(u)
                iv.append(v)
                ww.append(w)
            elif fu:
                v = var[kv]
                diag[v] += w
                rhs[v] += w * (fixed[ku] + d)
            else:
                u = var[ku]
                diag[u] += w
                rhs[u] += w * (fixed[kv] - d)
        iu, iv, ww = np.array(iu, dtype=int), np.array(iv, dtype=int), np.array(ww)

        def mul(x):
            y = diag * x
            if len(iu):
                y -= np.bincount(iu, ww * x[iv], n) + np.bincount(iv, ww * x[iu], n)
            return y

        x = np.zeros(n)
        r = rhs - mul(x)
        zv = r / diag
        p = zv.copy()
        rz = float(r @ zv)
        target = 1e-10 * max(float(rhs @ rhs), 1e-12)
        for _ in range(40000):
            if float(r @ r) <= target:
                break
            ap = mul(p)
            alpha = rz / float(p @ ap)
            x += alpha * p
            r -= alpha * ap
            zv = r / diag
            rz2 = float(r @ zv)
            p = zv + (rz2 / rz) * p
            rz = rz2
        return {k: float(x[i]) for k, i in var.items()}

    # --------------------------------------------------------------------------------------------------- 4. graph --
    def node(self, key, x, y, level, **meta):
        i = self.gkey.get(key) if key is not None else None
        if i is None:
            i = len(self.gn)
            self.gn.append([x, y, level])
            self.gmeta.append(meta)
            if key is not None:
                self.gkey[key] = i
        else:
            self.gmeta[i].update(meta)
        if meta.get('float'):
            self.gmeta[i]['off'] = True   # where a tunnel or a bridge begins, whichever of its ways comes last
        return i

    def edge(self, a, b, kind, length=None, **attrs):
        if a == b:
            return None
        e = {'a': a, 'b': b, 'kind': kind,
             'len': dist(self.gn[a], self.gn[b]) if length is None else length}
        e.update({k: v for k, v in attrs.items() if v not in (None, False, '')})
        self.edges.append(e)
        return e

    def build_graph(self):
        self.gn, self.gmeta, self.gkey, self.edges = [], [], {}, []
        self.connectors = []
        btree = STRtree([b[0] for b in self.buildings]) if self.buildings else None

        def under_roof(p):
            """'indoor' inside a building, 'covered' under a roof, else None."""
            if btree is None:
                return None
            best = None
            for k in btree.query(Point(p), predicate='intersects'):
                t = self.buildings[int(k)][1]
                if t.get('_deck'):
                    continue
                if t.get('building') == 'roof' or t.get('building:part') == 'roof':
                    best = best or 'covered'
                else:
                    best = 'indoor'
            return best

        for wid, w in self.walk.items():
            t, lv = w['tags'], self.wl[wid]
            hw = t.get('highway')
            pts, ns = w['pts'], w['nodes']
            inside = [self.extent.covers(Point(p)) for p in pts]
            if not any(inside):
                continue
            conveying = t.get('conveying') if t.get('conveying') not in (None, 'no') else None
            base = 'stairs' if hw == 'steps' else None
            if base and conveying:
                base = 'escalator'
            explicit = t.get('indoor') not in (None, 'no') or t.get('tunnel') == 'yes'
            covered = (t.get('covered') not in (None, 'no') or t.get('tunnel') == 'building_passage')
            mapped = None if w.get('inferred') else w['lv']   # level=* in OSM
            where = None
            if not explicit and not covered:
                mid = LineString(pts).interpolate(0.5, normalized=True)
                where = under_roof((mid.x, mid.y)) if not (mapped and max(mapped) < 0) else 'indoor'
                if where == 'indoor' and not mapped:
                    where = 'covered'   # a ground path through a building footprint: arcade or passage
            outdoor = not explicit and where != 'indoor'
            covered = outdoor and (covered or where == 'covered')
            opens = None
            if w.get('opens', '') > self.today:
                opens = self.opening = getattr(self, 'opening', None) or {
                    k: v for k, v in (('until', w['opens']), ('note', self.cfg.get('opens', {}).get('note'))) if v}
            attrs = {'outdoor': outdoor, 'covered': covered, 'name': t.get('name'), 'closed': opens,
                     'wheelchair': False if t.get('wheelchair') == 'no' else None}
            ids = []
            for i, n in enumerate(ns):
                ids.append(self.node((n, lv[i]), pts[i][0], pts[i][1], lv[i], osm=n,
                                     float=self.floats(t) and not mapped) if inside[i] else None)
            sloped = False
            for i in range(len(ns) - 1):
                a, b = ids[i], ids[i + 1]
                if a is None or b is None:
                    continue
                # A ramp is something built: indoors, or mapped between two floors, or joining two whole levels.
                # A pavement that follows the slope of the street stays a walk, with the slope on it (incline).
                built = not outdoor or (w['lv'] and len(w['lv']) > 1) \
                    or (float(lv[i]).is_integer() and float(lv[i + 1]).is_integer())
                kind = base or ('ramp' if built and abs(lv[i] - lv[i + 1]) >= 0.005 else 'walk')
                seg = dist(pts[i], pts[i + 1])
                extra = dict(attrs)
                if kind == 'escalator' and conveying in ('forward', 'backward'):
                    if conveying == 'backward':
                        a, b = b, a
                    extra['oneway'] = True
                self.edge(a, b, kind, seg, way=wid, **extra)
                sloped = sloped or kind == 'ramp'
            # something to draw: stairs, escalators and built ramps
            if (base or sloped or (w['lv'] and len(w['lv']) > 1)) and all(inside):
                keep = simplify_idx([(p[0], p[1], self.z_of(l)) for p, l in zip(pts, lv)], 0.15)
                line = [[round(pts[i][0], 2), round(pts[i][1], 2), lv[i]] for i in keep]
                c = {'kind': base or 'ramp', 'line': line, 'closed': opens,
                     'width': num(t.get('width')) or {'stairs': 2.0, 'escalator': 1.0}.get(base, 3.0), 'way': wid}
                if base == 'escalator' and conveying in ('forward', 'backward'):
                    rising = lv[-1] > lv[0]
                    c['oneway'] = 'up' if rising == (conveying == 'forward') else 'down'
                self.connectors.append(c)
                if base and abs(lv[0] - lv[-1]) < 0.005:
                    p = pts[0]
                    self.note('same-level stairs', f'way {wid} at ({p[0]:.0f}, {p[1]:.0f}) level {lv[0]:g}'
                              + ('' if w['lv'] else ' (no level in OSM, no height difference found)'))
                rise = abs(self.z_of(lv[0]) - self.z_of(lv[-1]))
                if rise > 9 and base:
                    p = pts[0]
                    self.note('big jumps', f'way {wid} ({base}) at ({p[0]:.0f}, {p[1]:.0f}) from level {lv[0]:g} to '
                                           f'{lv[-1]:g}: {rise:.0f} m in one flight, drawn {line_len(pts):.0f} m long')

        self.add_lifts()

    def add_links(self):
        """The walks of the station table that OSM has no path for (links): from path to path, flagged inferred."""
        for x1, y1, x2, y2, lvl in self.cfg.get('links', []):
            ends = []
            for p in ((x1, y1), (x2, y2)):
                best = None
                for k, e in enumerate(self.edges):
                    a, b = self.gn[e['a']], self.gn[e['b']]
                    if e['kind'] != 'walk' or a[2] != lvl or b[2] != lvl:
                        continue
                    seg = LineString([a[:2], b[:2]])
                    d = seg.distance(Point(p))
                    if d <= 8 and (best is None or d < best[0]):
                        q = seg.interpolate(seg.project(Point(p)))
                        best = (d, k, (q.x, q.y))
                if best:
                    ends.append(self.split(best[1], best[2]))
            if len(ends) == 2 and ends[0] != ends[1]:
                self.edge(ends[0], ends[1], 'walk', outdoor=True, inferred=True)
                self.note('inferred links', f'link of the station table from ({self.gn[ends[0]][0]:.0f}, '
                          f'{self.gn[ends[0]][1]:.0f}) to ({self.gn[ends[1]][0]:.0f}, {self.gn[ends[1]][1]:.0f}) on '
                          f'level {lvl:g}, {dist(self.gn[ends[0]], self.gn[ends[1]]):.1f} m')
            else:
                self.note('config', f'links [{x1}, {y1}, {x2}, {y2}, {lvl}]: no path on level {lvl:g} within 8 m of '
                                    f'one of its ends, left out')

    def add_lifts(self):
        """One node per level a lift serves; the ways that end at the lift hang on them. finish_lifts joins them."""
        for li, lift in enumerate(self.lifts):
            x, y = lift['xy']
            if not self.extent.covers(Point(x, y)):
                continue
            # what arrives at the lift: graph nodes made from its OSM nodes, and path nodes inside a lift polygon
            arrive = defaultdict(list)
            for k, i in list(self.gkey.items()):
                if len(k) == 2 and k[0] in lift['ids']:
                    arrive[k[1]].append(i)
            if lift['poly'] is not None:
                zone = prep(lift['poly'].buffer(0.25))
                for i, (gx, gy, lvl) in enumerate(self.gn):
                    if self.gmeta[i].get('osm') not in lift['ids'] and zone.covers(Point(gx, gy)):
                        arrive[lvl].append(i)
            levels = sorted(set(l for l in lift['levels'] if float(l).is_integer()) | set(arrive))
            lift['hubs'] = {}
            for lvl in levels:
                if lift['poly'] is None and arrive.get(lvl):
                    hub = arrive[lvl][0]      # the lift node itself, on this level
                    self.gmeta[hub]['lift'] = li
                    for i in arrive[lvl][1:]:
                        self.edge(hub, i, 'walk', 0.0)
                else:
                    hub = self.node(('lift', li, lvl), x, y, lvl, lift=li, bare=not arrive.get(lvl))
                    for i in arrive.get(lvl, []):
                        self.edge(hub, i, 'walk', dist((x, y), self.gn[i]))
                lift['hubs'][lvl] = hub

    def finish_lifts(self):
        """Join the levels of each lift that a path reaches (after the areas are meshed: a lift may open on a platform)."""
        deg = defaultdict(int)
        for e in self.edges:
            deg[e['a']] += 1
            deg[e['b']] += 1
        for lift in self.lifts:
            hubs = lift.get('hubs')
            if not hubs:
                continue
            x, y = lift['xy']
            for lvl, h in sorted(hubs.items()):
                if deg[h] > 0 or lvl not in lift['osm_levels'] or not float(lvl).is_integer():
                    continue
                near = [(dist(n, (x, y)), i) for i, n in enumerate(self.gn)
                        if n[2] == lvl and deg[i] > 0 and self.gmeta[i].get('lift') is None]
                if near and min(near)[0] <= LIFT_LINK:
                    d, i = min(near)
                    self.edge(h, i, 'walk', inferred=True)
                    deg[h] += 1
                    deg[i] += 1
                    self.note('inferred links', f'lift {lift["src"]} at ({x:.0f}, {y:.0f}): OSM gives it level '
                                                f'{lvl:g} but draws no path to it there; linked to the nearest path '
                                                f'on that level, {d:.1f} m away')
            live = [(lvl, h) for lvl, h in sorted(hubs.items()) if deg[h] > 0]
            dead = [f'{lvl:g}' for lvl, h in sorted(hubs.items()) if deg[h] == 0]
            if len(live) < 2:
                self.note('lifts reached on fewer than two levels (left out)',
                          f'{lift["src"]} at ({x:.0f}, {y:.0f}): OSM levels {[f"{l:g}" for l in sorted(hubs)]}, '
                          f'a path arrives on {[f"{l:g}" for l, _ in live]}')
                continue
            if dead:
                self.note('lift stops without a path (left out)', f'{lift["src"]} at ({x:.0f}, {y:.0f}): '
                          f'level {", ".join(dead)}; kept: {", ".join(f"{l:g}" for l, _ in live)}')
            for (_, a), (_, b) in zip(live, live[1:]):
                self.edge(a, b, 'elevator', 0.0, wheelchair=None if lift['wheelchair'] else False)
            self.connectors.append({'kind': 'elevator', 'xy': [round(x, 2), round(y, 2)],
                                    'levels': [int(l) for l, _ in live], 'hub': live[0][1]})

    # --------------------------------------------------------------------------------------------------- 5. stops --
    def match_stops(self):
        """Every ATLAS edge of the complex and the OSM platform it belongs to, if there is one (before the levels)."""
        def train_platform(a):
            t = a['tags']
            return t.get('train') == 'yes' and not any(t.get(k) == 'yes' for k in ('bus', 'tram', 'trolleybus'))
        self.stops = []
        plats = [a for a in self.areas if a['kind'] == 'platform']
        shut = [c for c in self.cfg.get('closed', []) if self.shut(c) or c.get('remark')]
        ground = [(wid, i) for wid, w in self.walk.items() if not parse_levels(w['tags']) and not self.floats(w['tags'])
                  and w['tags'].get('highway') != 'steps' for i in range(len(w['nodes']))]
        stations = {n['tags'].get('uic_ref') for n in self.nodes.values()
                    if n['tags'].get('railway') in ('station', 'halt')}
        for uic in self.cfg['uics']:
            st = self.platforms['stops'].get(uic)
            if not st:
                self.note('stops', f'{uic}: not in platforms.js')
                continue
            name, mode, edges = st
            if uic in self.cfg.get('modes', {}):
                mode = {'train': 't', 'tram': 'm', 'bus': 'b'}[self.cfg['modes'][uic]]
            for su, sx, sy, why in self.cfg.get('skip_edges', []):
                # an ATLAS edge the station table shows to be wrong: the one of this stop id nearest the point
                if su != uic or not edges:
                    continue
                d, i = min((math.dist(self.xy(e[0] / 1e5, e[1] / 1e5), (sx, sy)), i) for i, e in enumerate(edges))
                if d <= 10:
                    self.note('config', f'skip_edges: {name} [{uic}] edge {edges[i][2] or "(no letter)"} at '
                                        f'({sx}, {sy}) left out: {why}')
                    edges = edges[:i] + edges[i + 1:]
            road = {}   # edge index -> 'b' | 'm': edges of this stop that OSM has as bus or tram stops
            if mode != 't' and (uic in stations or self.cfg.get('modes_from_osm')):
                # ATLAS has one mode per stop id, OSM one per stop position and platform: an edge whose letter OSM has
                # on a bus or tram stop near it is a bus or a tram stop as OSM says (Lausanne, gare: the m2 station and
                # the buses on the square above it; with modes_from_osm, Genève, gare Cornavin: trams and buses)
                road_tags = [(Point(n['xy']), n['tags']) for n in self.nodes.values()
                             if n['tags'].get('public_transport') in ('stop_position', 'platform')] + \
                            [(a['poly'], a['tags']) for a in plats if not train_platform(a)]
                for i, e in enumerate(edges):
                    ref = e[2] if len(e) > 2 and e[2] else ''
                    p = Point(self.xy(e[0] / 1e5, e[1] / 1e5))
                    on = [t for g, t in road_tags if ref and g.distance(p) <= STOP_SEARCH * 2
                          and key_of(ref) in {key_of(t.get(k, '')) for k in ('ref', 'local_ref')}
                          and any(t.get(k) == 'yes' for k in ('bus', 'trolleybus', 'tram'))]
                    if on:
                        road[i] = 'm' if any(t.get('tram') == 'yes' for t in on) else 'b'
                if any(m != mode for m in road.values()) or (road and uic in stations):
                    self.note('stops', f'{name} [{uic}]: edges {", ".join(edges[i][2] for i in road)} are bus or '
                                       f'tram stops in OSM: mode from OSM')
            if mode != 't' and uic in stations:
                self.note('stops', f'{name} [{uic}]: ATLAS calls it "{MODES.get(mode, mode)}", OSM has a railway '
                                   f'station with this number: taken as a train stop')
                mode = 't'
            for i, e in enumerate(edges):
                p = self.xy(e[0] / 1e5, e[1] / 1e5)
                ref = e[2] if len(e) > 2 and e[2] else ''
                emode = road.get(i, mode)
                atlas_level = e[4] if len(e) > 4 else None
                if atlas_level not in (None, 0) and emode != 't' and not any(
                        a['level'] is not None and abs(a['level'] - atlas_level) <= 0.5
                        and a['poly'].distance(Point(p)) <= 40
                        and (a['uic'] == uic or (a['tags'].get('name') and name.endswith(a['tags']['name']))
                             or any(a['tags'].get(k) == 'yes' for k in ('bus', 'tram', 'trolleybus')))
                        for a in plats):
                    # platforms.js joins levels by position: a tram or bus stop on the street above an underground
                    # station can get the level of a train platform below it (Zürich, Bahnhofplatz/HB: -4). Without
                    # an OSM platform of this stop (or a bus / tram one) on that level near it, it is on the street.
                    self.note('stops', f'{name} {ref} [{uic}]: platforms.js says level {atlas_level:g}, OSM has no '
                                       f'platform on that level within 40 m: taken as on the street')
                    atlas_level = None
                s = {'uic': uic, 'ref': ref, 'mode': MODES.get(emode, 'bus'), 'name': name, 'p': p,
                     'atlas_level': atlas_level, 'node': None, 'how': None, 'area': None, 'anchor': None,
                     'bearing': e[3] if len(e) > 3 else None}
                for c in shut:
                    if c['uic'] == uic and ref and key_of(ref) in {key_of(r) for r in c['refs']}:
                        s['closed'] = c
                self.stops.append(s)
                if not self.extent.covers(Point(p)):
                    s['how'] = 'outside the extent'
                    continue
                best = None
                for a in plats:
                    d = a['poly'].distance(Point(p))
                    if d > STOP_SEARCH:
                        continue
                    keys = {key_of(r) for r in a['refs']}
                    if emode != 't' and train_platform(a):
                        continue   # a tram or bus stop is not on a train platform, whatever its number
                    same_ref = bool(ref) and key_of(ref) in keys
                    if a['uic'] and a['uic'] != uic and not same_ref:
                        continue
                    if a['refs'] and ref and not same_ref:
                        continue   # another platform of the same stop
                    if emode != 't' and not same_ref and a['refs'] and not ref:
                        continue   # a stop without a number is not on a numbered platform (Zürich: the street above 41-44)
                    if atlas_level is not None and a['level'] is not None and abs(a['level'] - atlas_level) > 0.5 \
                            and not same_ref:
                        continue
                    if not same_ref and d > 12:
                        continue
                    rank = (0 if same_ref else 1, d)
                    if best is None or rank < best[0]:
                        best = (rank, a)
                if not best and ref:
                    # ATLAS puts the edge somewhere else than OSM has the platform with that number. A platform
                    # number is unique in a station, a coordinate is easily a few dozen metres off: the number wins
                    far = [(a['poly'].distance(Point(p)), a) for a in plats
                           if key_of(ref) in {key_of(r) for r in a['refs']}
                           and not (emode != 't' and train_platform(a))
                           and (a['uic'] == uic or (not a['uic'] and a['tags'].get('name') == name))
                           and a['poly'].intersects(self.extent)]
                    if far:
                        d, a = min(far, key=lambda f: f[0])
                        best = ((0, d), a)
                        self.note('stops', f'{name} {ref} [{uic}]: ATLAS position ({p[0]:.0f}, {p[1]:.0f}) is {d:.0f} m '
                                           f'from the OSM platform {",".join(a["refs"])} ({a["src"][0]}); '
                                           f'put on that platform, at its point nearest to the ATLAS position')
                if best:
                    s['area'] = best[1]
                elif atlas_level is None and ground:
                    # no platform in OSM: the stop is on the pavement; that spot will be put on a whole level
                    wid, i = min(ground, key=lambda g: dist(self.walk[g[0]]['pts'][g[1]], p))
                    if dist(self.walk[wid]['pts'][i], p) <= 30:
                        s['anchor'] = self.walk[wid]['nodes'][i]

    def place_stops(self):
        """A graph node on the platform of every matched stop, as close to the ATLAS position as the platform allows."""
        for s in self.stops:
            a = s['area']
            if a is None or s['how']:
                continue
            inner = a['poly'].buffer(-0.8)
            if inner.is_empty:
                inner = a['poly'].representative_point()
            q = nearest_points(inner, Point(s['p']))[0]
            s['node'] = self.node(None, q.x, q.y, a['level'], stop=True)
            s['how'] = 'platform ' + ', '.join(a['src'])
            a.setdefault('stops', []).append(s['node'])

    def name_areas(self):
        """Place names for squares and floors: their own, else the named paths on them, else a square mapped there."""
        named = []
        for w in self.ways.values():
            t = w['tags']
            if w['dead'] or not t.get('name'):
                continue
            if t.get('highway') in ('footway', 'pedestrian', 'corridor', 'path', 'steps') and not w['closed']:
                named.append((LineString(w['pts']), parse_levels(t), t['name'], 'path'))
            elif t.get('place') in ('square', 'locality') and w['closed']:
                named.append((Polygon(w['pts']), parse_levels(t), t['name'], 'place'))
        for n in self.nodes.values():
            t = n['tags']
            if t.get('name') and t.get('place') in ('square', 'locality'):
                named.append((Point(n['xy']), parse_levels(t), t['name'], 'place'))
        for a in self.areas:
            if a['kind'] == 'platform' or a['name']:
                continue
            score = defaultdict(float)
            for geom, lv, name, what in named:
                if lv and a['level'] not in lv:
                    continue
                if not lv and a['level'] != 0:
                    continue   # (a square names what lies on the ground, not the floor under it)
                if not geom.intersects(a['poly']):
                    continue
                if what == 'path':
                    inside = geom.intersection(a['poly']).length
                    if inside >= 0.6 * geom.length and inside >= 8:
                        score[name] += inside
                elif geom.geom_type == 'Point' or geom.intersection(a['poly']).area > 0.5 * min(geom.area, a['poly'].area):
                    score[name] += 1000
            if score:
                a['name'] = max(score, key=score.get)
        for x, y, lvl, name in self.cfg.get('area_names', []):
            for a in self.areas:
                if a['kind'] != 'platform' and a['level'] == lvl and a['poly'].covers(Point(x, y)):
                    a['name'] = name

    # ------------------------------------------------------------------------------------- 4b. across open areas --
    def spine(self, poly):
        """Centre line of a long platform: the longest path through the medial axis of its outline."""
        ext = Polygon(poly.exterior)
        if ext.length < 50 or ext.area / (ext.length / 2) > 18:
            return []
        boundary = ext.exterior
        pts = [boundary.interpolate(d) for d in np.arange(0, boundary.length, 1.5)]
        try:
            vor = shapely.voronoi_polygons(MultiPoint(pts), only_edges=True)
        except Exception:
            return []
        inside = prep(ext)
        adj = defaultdict(dict)
        for seg in getattr(vor, 'geoms', [vor]):
            c = list(seg.coords)
            if len(c) != 2 or not inside.contains(seg):
                continue
            if boundary.distance(seg) < 0.8:
                continue   # the twigs running into the corners
            a, b = (round(c[0][0], 2), round(c[0][1], 2)), (round(c[1][0], 2), round(c[1][1], 2))
            adj[a][b] = adj[b][a] = seg.length
        if not adj:
            return []

        def far(src):
            seen = {src: (0.0, None)}
            heap = [(0.0, src)]
            last = src
            while heap:
                d, u = heapq.heappop(heap)
                if d > seen[u][0]:
                    continue
                last = u
                for v, w in adj[u].items():
                    if v not in seen or d + w < seen[v][0]:
                        seen[v] = (d + w, u)
                        heapq.heappush(heap, (d + w, v))
            return last, seen

        # use the biggest connected piece
        best = None
        left = set(adj)
        while left:
            s = left.pop()
            _, seen = far(s)
            left -= set(seen)
            if best is None or len(seen) > best[1]:
                best = (s, len(seen))
        u, _ = far(best[0])
        v, seen = far(u)
        path = [v]
        while seen[path[-1]][1] is not None:
            path.append(seen[path[-1]][1])
        if line_len(path) < 25:
            return []
        path = [path[i] for i in simplify_idx(path, 0.4)]
        out = [path[0]]
        for a, b in zip(path, path[1:]):   # a node at least every 10 m
            n = max(1, math.ceil(dist(a, b) / 10.0))
            for k in range(1, n + 1):
                out.append((a[0] + (b[0] - a[0]) * k / n, a[1] + (b[1] - a[1]) * k / n))
        return out

    def mesh_areas(self):
        """Links across platforms, squares and floors, so that routes cross them instead of following their edge."""
        rooms_by_level = defaultdict(list)
        for r in self.rooms:
            rooms_by_level[r['level']].append(r['poly'])
        by_level = defaultdict(list)
        for i, (x, y, lvl) in enumerate(self.gn):
            by_level[lvl].append(i)
        pair = {}
        for e in self.edges:
            if e['kind'] == 'walk':
                pair[(min(e['a'], e['b']), max(e['a'], e['b']))] = e['len']
        self.area_nodes = []
        for ai, a in enumerate(self.areas):
            poly, lvl = a['poly'], a['level']
            if not poly.intersects(self.extent):
                continue
            free = poly
            if a['kind'] == 'floor' and rooms_by_level.get(lvl):
                cut = [r for r in rooms_by_level[lvl] if r.intersects(poly)]
                if cut:
                    parts = clean_polys(poly.difference(unary_union(cut).buffer(0.1)))
                    if parts:
                        free = max(parts, key=lambda p: p.area) if len(parts) == 1 else MultiPolygon(parts)
            a['free'] = free
            reach = prep(free.buffer(0.25))
            near = prep(free.buffer(0.2))
            local = []
            minx, miny, maxx, maxy = free.bounds
            # a square of the station table also takes the nodes along the platforms that stand on it (made
            # above): one walks straight across it to them, over the tram tracks
            for i in ([i for i in range(len(self.gn)) if self.gn[i][2] == lvl] if a.get('square')
                      else by_level.get(lvl, [])):
                x, y, _ = self.gn[i]
                if not (minx - 1 <= x <= maxx + 1 and miny - 1 <= y <= maxy + 1):
                    continue
                m = self.gmeta[i]
                on_ring = m.get('osm') in a['ids']
                if m.get('float') and not on_ring and not a['float']:
                    continue   # a bridge or tunnel that happens to cross here
                if m.get('stop') and i not in a.get('stops', []):
                    continue
                if on_ring or near.covers(Point(x, y)):
                    local.append(i)
                    m['bare'] = False
                elif m.get('bare') and free.distance(Point(x, y)) <= 3.0:
                    # a lift in a hole of the platform (its shaft): step out of the door onto the platform
                    target = free.buffer(-0.4)
                    q = nearest_points(target if not target.is_empty else free, Point(x, y))[0]
                    door = self.node(None, q.x, q.y, lvl, helper=True)
                    self.edge(i, door, 'walk', outdoor=not a['indoor'], covered=a['covered'] and not a['indoor'])
                    local.append(door)
                    m['bare'] = False
            portals = len(local)
            helpers = []
            spine = self.spine(poly) if a['kind'] == 'platform' else []
            inner = prep(free.buffer(-0.3))
            spine_ids = []
            for p in spine:
                if inner.covers(Point(p)):
                    spine_ids.append(self.node(None, p[0], p[1], lvl, helper=True, keep=True))
                else:
                    spine_ids.append(None)
            helpers += [i for i in spine_ids if i is not None]
            # corners to walk around: reflex corners of the outline and of the holes, moved a little inwards
            for part in getattr(free, 'geoms', [free]):
                simple = part.simplify(0.3, preserve_topology=True)
                if simple.is_empty or not isinstance(simple, Polygon):
                    continue
                simple = shapely.geometry.polygon.orient(simple, 1.0)
                for ring in [simple.exterior] + list(simple.interiors):
                    c = list(ring.coords)[:-1]
                    for k in range(len(c)):
                        p0, p1, p2 = c[k - 1], c[k], c[(k + 1) % len(c)]
                        cross = (p1[0] - p0[0]) * (p2[1] - p1[1]) - (p1[1] - p0[1]) * (p2[0] - p1[0])
                        if cross >= -1e-9:
                            continue   # convex corner of the walkable space
                        d0, d2 = dist(p0, p1) or 1, dist(p2, p1) or 1
                        bx = (p0[0] - p1[0]) / d0 + (p2[0] - p1[0]) / d2
                        by = (p0[1] - p1[1]) / d0 + (p2[1] - p1[1]) / d2
                        bl = math.hypot(bx, by)
                        if bl < 1e-6:
                            continue
                        for off in (0.7, 0.35):
                            q = (p1[0] - bx / bl * off, p1[1] - by / bl * off)
                            if inner.covers(Point(q)):
                                helpers.append(self.node(None, q[0], q[1], lvl, helper=True))
                                break
            if a['kind'] != 'platform' and not helpers and portals < 2 and not a.get('stops'):
                self.area_nodes.append([])
                continue
            if not local and not helpers:   # tiny platform: stand in the middle
                c = free.representative_point()
                helpers.append(self.node(None, c.x, c.y, lvl, helper=True))
            local += helpers
            self.area_nodes.append(local)
            a['nodes'] = local
            attrs = {'outdoor': not a['indoor'], 'covered': a['covered'] and not a['indoor'],
                     'name': a['name'] if a['kind'] != 'platform' else None, 'area': ai}
            adj = {i: {} for i in local}
            for i in local:
                for j in local:
                    if i < j and (i, j) in pair:
                        adj[i][j] = adj[j][i] = pair[(i, j)]

            def link(i, j, d, **more):
                adj[i][j] = adj[j][i] = d
                pair[(i, j) if i < j else (j, i)] = d
                e = self.edge(i, j, 'walk', d, **attrs)
                if e:
                    e.update(more)   # (edge() leaves out what is False)

            # The tram and bus islands that stand on a square of the station table are raised (boarding edges of
            # 16 to 27 cm): one steps onto them over their long sides, and rolls onto them at their ends. A link
            # across a long side is kept for walkers and marked wheelchair: false; the links that stay clear of the
            # long sides are made first, so that the step-free way round does not depend on the others.
            kerbs = None
            if a.get('square'):
                sides = [island_sides(b['poly']) for b in self.areas if b is not a and b['kind'] == 'platform'
                         and b['level'] == lvl and poly.buffer(1.0).covers(b['poly'])]
                sides = [x for x in sides if not x.is_empty]
                kerbs = prep(unary_union(sides)) if sides else None

            def over_kerb(i, j):
                d = dist(self.gn[i], self.gn[j])
                return d > 0.3 and kerbs.intersects(substring(LineString([self.gn[i][:2], self.gn[j][:2]]), 0.1, d - 0.1))

            for i, j in zip(spine_ids, spine_ids[1:]):
                if i is not None and j is not None and j not in adj[i]:
                    link(i, j, dist(self.gn[i], self.gn[j]))
            cands = []
            for u in range(len(local)):
                i = local[u]
                for v in range(u + 1, len(local)):
                    j = local[v]
                    d = dist(self.gn[i], self.gn[j])
                    if d > 250 or j in adj[i]:
                        continue
                    cands.append((d, i, j))
            cands.sort()
            if kerbs is not None:
                stepped = {(i, j) for d, i, j in cands if over_kerb(i, j)}
                for d, i, j in cands:
                    if j in adj[i] or (i, j) in stepped:
                        continue
                    if d > 0.05:
                        if self.within(adj, i, j, SPANNER * d + 0.3):
                            continue
                        if not reach.covers(LineString([self.gn[i][:2], self.gn[j][:2]])):
                            continue
                    link(i, j, d)
                cands = [c for c in cands if (c[1], c[2]) in stepped]
            made = len(self.edges)
            for d, i, j in cands:
                if j in adj[i]:
                    continue
                if d > 0.05:
                    if self.within(adj, i, j, SPANNER * d + 0.3):
                        continue
                    if not reach.covers(LineString([self.gn[i][:2], self.gn[j][:2]])):
                        continue
                link(i, j, d, **({'wheelchair': False} if kerbs is not None else {}))
            if kerbs is not None:
                self.note('squares', f'{a["name"] or a["src"][0]}: {len(stepped)} of the straight lines across it '
                                     f'cross the long side of a tram or bus island (a kerb); {len(self.edges) - made} '
                                     f'of them were needed as links for walkers (wheelchair: false), the others '
                                     f'are no shorter than the way round the ends of the islands')

    def within(self, adj, src, dst, limit):
        """Is there already a walk from src to dst no longer than limit?"""
        tx, ty = self.gn[dst][0], self.gn[dst][1]
        best = {src: 0.0}
        heap = [(math.hypot(self.gn[src][0] - tx, self.gn[src][1] - ty), 0.0, src)]
        while heap:
            f, d, u = heapq.heappop(heap)
            if u == dst:
                return True
            if d > best.get(u, 1e18):
                continue
            for v, w in adj[u].items():
                nd = d + w
                if nd < best.get(v, 1e18):
                    h = math.hypot(self.gn[v][0] - tx, self.gn[v][1] - ty)
                    if nd + h <= limit:
                        best[v] = nd
                        heapq.heappush(heap, (nd + h, nd, v))
        return False

    # ------------------------------------------------------------------------------------- 6. one connected graph --
    def components(self):
        parent = list(range(len(self.gn)))

        def find(a):
            while parent[a] != a:
                parent[a] = parent[parent[a]]
                a = parent[a]
            return a

        for e in self.edges:
            a, b = find(e['a']), find(e['b'])
            if a != b:
                parent[b] = a
        return [find(i) for i in range(len(self.gn))]

    def connect(self):
        """Link platforms nobody mapped a way to, tie the remaining stops to the nearest path, keep the main part."""
        stop_nodes = [s['node'] for s in self.stops if s['node'] is not None]
        for round_ in range(6):
            comp = self.components()
            count = defaultdict(int)
            for i in stop_nodes:
                count[comp[i]] += 1
            size = defaultdict(int)
            for c in comp:
                size[c] += 1
            main = max(size, key=lambda c: (count[c], size[c]))
            # walk edges of the main part, by level, to snap onto
            lines = defaultdict(list)
            for k, e in enumerate(self.edges):
                if e['kind'] == 'walk' and comp[e['a']] == main and e['len'] > 0.01:
                    lines[self.gn[e['a']][2]].append(k)
            trees = {l: STRtree([LineString([self.gn[self.edges[k]['a']][:2], self.gn[self.edges[k]['b']][:2]])
                                 for k in ks]) for l, ks in lines.items()}
            linked = 0
            done = set()
            for a in self.areas:
                nodes = [i for i in a.get('nodes', []) if comp[i] != main]
                if not nodes or a['level'] not in trees or not (a.get('stops') or a['kind'] == 'platform'):
                    continue
                c = comp[nodes[0]]
                if c in done:
                    continue
                tree, ks = trees[a['level']], lines[a['level']]
                j = int(tree.nearest(a['poly']))
                k = ks[j]
                seg = tree.geometries[j]
                gap = seg.distance(a['poly'])
                if gap > ISLAND_LINK:
                    continue
                # from the node of the platform that is nearest to a path (a link from the tip of the platform
                # makes routes run past the stop and back)
                best = None
                for j2 in tree.query(a['poly'].buffer(ISLAND_LINK), predicate='intersects'):
                    for i2 in nodes:
                        d = tree.geometries[int(j2)].distance(Point(self.gn[i2][:2]))
                        if best is None or d < best[0]:
                            best = (d, int(j2), i2)
                _, j, i = best
                k, seg = ks[j], tree.geometries[j]
                on_seg = seg.interpolate(seg.project(Point(self.gn[i][:2])))
                m = self.split(k, (on_seg.x, on_seg.y))
                e = self.edges[k]
                self.edge(i, m, 'walk', outdoor=e.get('outdoor'), covered=e.get('covered'), inferred=True)
                self.note('inferred links', f'{a["kind"]} {",".join(a["refs"]) or a["name"] or ""} ({a["src"][0]}) at '
                          f'({self.gn[i][0]:.0f}, {self.gn[i][1]:.0f}) level {a["level"]:g}: no way mapped to it, '
                          f'linked to the nearest path {dist(self.gn[i], self.gn[m]):.1f} m away')
                done.add(c)
                linked += 1
            if not linked:
                break
        comp = self.components()
        count = defaultdict(int)
        for i in stop_nodes:
            count[comp[i]] += 1
        size = defaultdict(int)
        for c in comp:
            size[c] += 1
        main = max(size, key=lambda c: (count[c], size[c]))
        self.main = main
        self.comp = comp

        # stops without an OSM platform, or whose platform could not be linked: the nearest node of the main part,
        # on the level ATLAS gives, else on the level of the other edges of the stop, and preferably outdoors
        open_air = set()
        for e in self.edges:
            if e.get('outdoor'):
                open_air.update((e['a'], e['b']))
        siblings = defaultdict(list)
        taken = {s['node'] for s in self.stops if s['node'] is not None}
        for s in self.stops:
            if s['node'] is not None and comp[s['node']] == main:
                siblings[s['uic']].append(self.gn[s['node']][2])
        for s in self.stops:
            if s['how'] == 'outside the extent':
                continue
            if s['node'] is not None and comp[s['node']] == main:
                continue
            why = 'no OSM platform' if s['node'] is None else 'its OSM platform is not connected to any path'
            want = s['atlas_level']
            if want is None and siblings[s['uic']]:
                want = max(set(siblings[s['uic']]), key=siblings[s['uic']].count)
            # (the level of the other stops of the same id says nothing about a place on a street that slopes)
            slope_ok = s['atlas_level'] is None
            best = None
            for i, (x, y, lvl) in enumerate(self.gn):
                if comp[i] != main or self.gmeta[i].get('helper') or i in taken                         or not (float(lvl).is_integer() or i in open_air):
                    continue   # (on a whole level, or on a street that slopes)
                d = dist((x, y), s['p'])
                if want is not None and not (slope_ok and not float(lvl).is_integer()):
                    d += 40 * abs(lvl - want)
                if s['atlas_level'] is None and i not in open_air:
                    d += 25
                if best is None or d < best[0]:
                    best = (d, i)
            # a place along a path beats its nearest corner when that is clearly closer
            spot = None
            for k, e in enumerate(self.edges):
                a, b = self.gn[e['a']], self.gn[e['b']]
                if e['kind'] != 'walk' or comp[e['a']] != main or e['len'] < 6                         or not (float(a[2]).is_integer() or e.get('outdoor'))                         or e.get('area') is not None or e.get('inferred'):
                    continue
                seg = LineString([a[:2], b[:2]])
                q = seg.interpolate(seg.project(Point(s['p'])))
                if min(dist((q.x, q.y), a), dist((q.x, q.y), b)) < 3:
                    continue
                d = dist((q.x, q.y), s['p'])
                if want is not None and not (slope_ok and e.get('outdoor') and not (
                        float(a[2]).is_integer() and float(b[2]).is_integer())):
                    d += 40 * abs(a[2] - want)
                if s['atlas_level'] is None and not e.get('outdoor'):
                    d += 25
                if d < best[0] - 3 and (spot is None or d < spot[0]):
                    spot = (d, k, (q.x, q.y))
            if spot:
                best = (spot[0], self.split(spot[1], spot[2]))
                comp.append(main)
                self.gmeta[best[1]]['keep'] = True
            s['node'] = best[1]
            taken.add(best[1])
            s['how'] = f'nearest place on a path ({why}), {dist(self.gn[best[1]], s["p"]):.0f} m from the ATLAS position'
            self.note('stops tied to the nearest path', f'{s["name"]} {s["ref"] or "(no ref)"} [{s["uic"]}]: {s["how"]}')

    def split(self, k, p):
        """Put a node on edge k at point p (or return an end that is close enough)."""
        e = self.edges[k]
        a, b = e['a'], e['b']
        if dist(self.gn[a], p) < 0.3:
            return a
        if dist(self.gn[b], p) < 0.3:
            return b
        la, lb = self.gn[a][2], self.gn[b][2]
        t = dist(self.gn[a], p) / max(dist(self.gn[a], self.gn[b]), 0.01)
        m = self.node(None, p[0], p[1], la if la == lb else round(la + (lb - la) * t, 2))
        rest = dict(e)
        rest.update(a=m, len=dist(self.gn[b], p))
        e.update(b=m, len=dist(self.gn[a], p))
        self.edges.append(rest)
        return m

    def nearest_node(self, p, level, limit=60.0, only=None, tol=0.01):
        best = None
        for i, (x, y, lvl) in enumerate(self.gn):
            if self.comp[i] != self.main or abs(lvl - level) > tol or self.gmeta[i].get('helper'):
                continue
            if only and not only(i):
                continue
            d = dist((x, y), p)
            if d <= limit and (best is None or d < best[0]):
                best = (d, i)
        return best

    def add_entrances(self):
        self.entrances = []
        items = [(n, (x, y), float(lvl), 'config') for n, x, y, lvl in self.cfg.get('entrances', [])]
        for n in self.nodes.values():   # doors of the station that carry a name in OSM
            t = n['tags']
            if t.get('name') and (t.get('railway') in ('train_station_entrance', 'subway_entrance') or t.get('entrance')):
                lv = parse_levels(t)
                if self.extent.covers(Point(n['xy'])) and not any(dist(i[1], n['xy']) < 20 for i in items):
                    items.append((t['name'], n['xy'], lv[0] if lv else 0.0, f'node {n["id"]}'))
        for name, p, lvl, src in items:
            hit = self.nearest_node(p, lvl, 25.0)
            if not hit:
                # the end of a path that climbs or falls away from the level: the street it comes out on
                hit = self.nearest_node(p, lvl, 25.0, tol=0.95)
                if hit:
                    self.note('entrances', f'{name} ({src}): no path node on level {lvl:g} within 25 m; tied to the '
                                           f'end of the sloping path at level {self.gn[hit[1]][2]:g}')
            if not hit:
                self.note('entrances', f'{name} ({src}): no path node on level {lvl:g} within 25 m, left out')
                continue
            i = hit[1]
            self.gmeta[i]['keep'] = True
            self.entrances.append({'name': name, 'level': self.gn[i][2], 'xy': self.gn[i][:2], 'node': i,
                                   'gap': hit[0]})

    def prune(self):
        """Drop everything outside the main part, then thin out nodes that only bend a path by less than 0.2 m."""
        comp, main = self.comp, self.main
        dropped = defaultdict(lambda: [0, 0.0, None])
        for e in self.edges:
            if comp[e['a']] != main:
                d = dropped[comp[e['a']]]
                d[0] += 1
                d[1] += e['len']
                d[2] = e
        for c, (n, length, e) in sorted(dropped.items(), key=lambda kv: -kv[1][1]):
            x, y, lvl = self.gn[e['a']]
            if length >= 15:
                levelled = e.get('way') and self.walk[e['way']]['lv']
                self.note('dropped parts (not connected to the stops)',
                          f'{length:.0f} m around ({x:.0f}, {y:.0f}) level {lvl:g}'
                          + (f', e.g. way {e["way"]}' if e.get('way') else '') + (' [levelled]' if levelled else ''))
        self.edges = [e for e in self.edges if comp[e['a']] == main]

        deg = defaultdict(list)
        for k, e in enumerate(self.edges):
            deg[e['a']].append(k)
            deg[e['b']].append(k)
        keep = set()
        for s in self.stops:
            if s['node'] is not None:
                keep.add(s['node'])
        for i, m in enumerate(self.gmeta):
            if m.get('keep') or m.get('lift') is not None or m.get('stop'):
                keep.add(i)

        def sig(e):
            return (e['kind'], e.get('outdoor'), e.get('covered'), e.get('name'), e.get('wheelchair'), e.get('closed'),
                    e.get('oneway'), e.get('way'), e.get('area'), e.get('inferred'))

        def joint(i):
            if i in keep or len(deg[i]) != 2:
                return True
            e1, e2 = self.edges[deg[i][0]], self.edges[deg[i][1]]
            if sig(e1) != sig(e2):
                return True
            if e1.get('oneway') and not ((e1['b'] == i) != (e2['b'] == i)):
                return True
            return False

        new_edges, seen = [], set()
        for k, e in enumerate(self.edges):
            if k in seen:
                continue
            if not (joint(e['a']) or joint(e['b'])):
                continue
            for start in (e['a'], e['b']):
                if not joint(start) or k in seen:
                    continue
                # walk the chain from a joint to the next joint
                chain, ks, cur, ek = [start], [], start, k
                while True:
                    seen.add(ek)
                    ks.append(ek)
                    ee = self.edges[ek]
                    cur = ee['b'] if ee['a'] == cur else ee['a']
                    chain.append(cur)
                    if joint(cur):
                        break
                    ek = deg[cur][0] if deg[cur][1] == ek else deg[cur][1]
                    if ek in seen:
                        break
                pts = [(self.gn[i][0], self.gn[i][1], self.z_of(self.gn[i][2])) for i in chain]
                idx = simplify_idx(pts, 0.2) if len(chain) > 2 else [0, len(chain) - 1]
                first = self.edges[ks[0]]
                forward = first['a'] == chain[0]
                for u, v in zip(idx, idx[1:]):
                    ne = dict(first)
                    ne['len'] = sum(self.edges[q]['len'] for q in ks[u:v])
                    ne['a'], ne['b'] = (chain[u], chain[v]) if forward else (chain[v], chain[u])
                    new_edges.append(ne)
        # closed loops without any joint keep their edges
        for k, e in enumerate(self.edges):
            if k not in seen:
                new_edges.append(e)
        self.edges = new_edges

        used = sorted({e['a'] for e in self.edges} | {e['b'] for e in self.edges})
        remap = {old: new for new, old in enumerate(used)}
        self.gn = [self.gn[i] for i in used]
        self.gmeta = [self.gmeta[i] for i in used]
        for e in self.edges:
            e['a'], e['b'] = remap[e['a']], remap[e['b']]
        # two edges between the same nodes: keep the shorter of the same kind
        best = {}
        for e in self.edges:
            k = (min(e['a'], e['b']), max(e['a'], e['b']), e['kind'], bool(e.get('oneway')) and e['a'] < e['b'])
            if k not in best or e['len'] < best[k]['len']:
                best[k] = e
        self.edges = list(best.values())
        for s in self.stops:
            s['node'] = remap.get(s['node']) if s['node'] is not None else None
        for en in self.entrances:
            en['node'] = remap[en['node']]
        self.remap = remap
        live_ways = {e.get('way') for e in self.edges}
        self.connectors = [c for c in self.connectors
                           if (c['kind'] == 'elevator' and c['hub'] in remap) or c.get('way') in live_ways]

    # ------------------------------------------------------------------------------- 7. things around the graph --
    def add_pois(self):
        self.pois = []

        def kind_of(t):
            if t.get('amenity') == 'toilets':
                return 'toilets'
            if t.get('amenity') in ('luggage_locker', 'lockers', 'left_luggage', 'locker'):
                return 'lockers'
            if t.get('shop') == 'ticket' or t.get('vending') == 'public_transport_tickets':
                return 'tickets'
            if t.get('tourism') == 'information' and t.get('information') in ('office', 'tactile_map', 'map') \
                    and (t.get('information') == 'office' or 'level' in t):
                return 'info'
            if t.get('amenity') == 'meeting_point':
                return 'meeting-point'
            return None

        seen = set()
        items = []
        for e in list(self.nodes.values()) + [w for w in self.ways.values() if not w['dead']]:
            t = e['tags']
            k = kind_of(t)
            if not k or no_entry(t):
                continue
            if 'xy' in e:
                p = e['xy']
            else:
                c = Polygon(e['pts']).representative_point() if e['closed'] else LineString(e['pts']).centroid
                p = (c.x, c.y)
            lv = parse_levels(t)
            name = t.get('name') or {'tickets': 'Ticket machine' if t.get('vending') else 'Tickets',
                                     'toilets': 'Toilets', 'lockers': 'Lockers', 'info': 'Information',
                                     'meeting-point': 'Meeting point'}[k]
            items.append((k, name, p, lv[0] if lv else None, t.get('layer') not in (None, '0')))
        for k, name, x, y, lvl in self.cfg.get('pois', []):
            items.append((k, name, (x, y), float(lvl), False))
        # (without level=* and without layer=* a thing stands on the ground: not in the underpass that runs below
        # it, not on the bridge above it)
        ground = [i for i in range(len(self.gn)) if not self.gmeta[i].get('float')] or list(range(len(self.gn)))
        for k, name, p, lvl, layered in items:
            if not self.extent.covers(Point(p)):
                continue
            if lvl is None:   # the level of the ground there
                best = min(range(len(self.gn)) if layered else ground, key=lambda i: dist(self.gn[i], p))
                lvl = float(round(self.gn[best][2]))
            key = (k, round(p[0] / 3), round(p[1] / 3), lvl)
            if key in seen:
                continue   # a row of ticket machines is one point
            seen.add(key)
            self.pois.append({'kind': k, 'name': name, 'level': int(lvl) if float(lvl).is_integer() else lvl,
                              'xy': [round(p[0], 2), round(p[1], 2)]})

    def add_tracks(self):
        self.tracks = []
        clip = self.extent
        plats = [a for a in self.areas if a['kind'] == 'platform' and a['refs']]
        for a in plats:
            a['keys'] = {key_of(r) for r in a['refs']}
        levels = self.rail_levels(final=True)
        for w in self.ways.values():
            t = w['tags']
            if w['dead'] or t.get('railway') not in RAILWAYS:
                continue
            level = levels[w['id']]
            line = LineString(w['pts']).intersection(clip)
            for part in getattr(line, 'geoms', [line]):
                if part.geom_type != 'LineString' or part.length < 2:
                    continue
                pts = list(part.simplify(0.25).coords)
                tr = {'level': int(level) if float(level).is_integer() else level,
                      'line': [[round(x, 2), round(y, 2)] for x, y in pts]}
                ref = t.get('railway:track_ref')
                if ref and any(key_of(ref) in a['keys'] and a['poly'].distance(part) < 6 for a in plats):
                    tr['ref'] = ref   # the track along the platform with that number
                if t.get('railway') != 'rail':
                    tr['kind'] = t['railway']
                self.tracks.append(tr)

    def ground_z(self, p):
        """Height of the ground near a point: the nearest outdoor path node that is not on a bridge."""
        best = None
        for i, (x, y, lvl) in enumerate(self.gn):
            m = self.gmeta[i]
            if m.get('float') or m.get('off') or m.get('helper') or 'osm' not in m:
                continue
            d = dist((x, y), p)
            if best is None or d < best[0]:
                best = (d, lvl)
        return self.z_of(best[1]) if best and best[0] < 120 else 0.0

    def add_shell(self):
        self.shell = []
        outlines = [(p, t, s) for p, t, s in self.buildings if 'building' in t and not t.get('_deck')]
        parts = [(p, t, s) for p, t, s in self.buildings if 'building:part' in t and 'building' not in t]
        part_tree = STRtree([p.representative_point() for p, _, _ in parts]) if parts else None
        levelled = [a for a in self.areas if a.get('nodes')]
        todo = []
        for p, t, s in outlines:
            if part_tree is not None and t.get('building') != 'roof' and \
                    len(part_tree.query(p, predicate='contains')) > 0:
                continue   # drawn by its parts
            todo.append((p, t, s))
        for p, t, s in todo + parts + [(p, t, s) for p, t, s in self.buildings if t.get('_deck')]:
            if not p.intersects(self.extent) or p.area < 6:
                continue
            c = p.representative_point()
            lv = parse_levels(t)
            is_roof = t.get('building') == 'roof' or t.get('building:part') == 'roof'
            height = num(t.get('height'))
            floors = num(t.get('building:levels'))
            given = next((d for d in self.cfg.get('decks', []) if p.covers(Point(d[0], d[1]))), None) \
                if t.get('_deck') else None
            if given:   # a bridge nobody walks on, height from the station table
                top, t = given[2], dict(t, name=given[3])
                kind, base = 'deck', top - 2.0
                p = p.intersection(self.extent.buffer(15))
            elif t.get('_deck'):
                if lv:
                    top = self.z_of(lv[0])
                else:   # a bridge: as high as the paths on it
                    on = [self.gn[i][2] for i in range(len(self.gn)) if self.gmeta[i].get('float')
                          and p.covers(Point(self.gn[i][:2]))]
                    if not on:
                        continue
                    top = self.z_of(sorted(on)[len(on) // 2])
                kind, base = 'deck', top - 1.0
            elif is_roof:
                under = [a['level'] for a in levelled if a['poly'].intersects(p) and a['kind'] != 'plaza']
                ground = self.z_of(max(under)) if under else (self.z_of(lv[0]) if lv else self.ground_z((c.x, c.y)))
                if lv and not under:
                    ground = self.z_of(lv[0])
                top = ground + (height if height else 5.0)
                kind, base = 'roof', top - 0.4
            else:
                ground = self.z_of(lv[0]) if lv else self.ground_z((c.x, c.y))
                base = ground + (num(t.get('min_height'), 0.0) or 0.0)
                if num(t.get('building:min_level')):
                    base = ground + num(t.get('building:min_level')) * 3.2
                if height:
                    top = ground + height
                elif floors:
                    top = ground + floors * 3.2 + (num(t.get('roof:levels'), 0.0) or 0.0) * 2.0 + 0.5
                else:
                    top = ground + (4.0 if p.area < 40 else 12.0)
                kind = 'building'
            if top <= base:
                continue
            for q in [r for g in clean_polys(p) for r in tidy(g, 0.5)] if given else tidy(p, 0.5):
                item = {'kind': kind, 'ring': ring_xy(q.exterior), 'base': round(base, 1), 'top': round(top, 1)}
                if q.interiors:
                    item['holes'] = [ring_xy(h) for h in q.interiors]
                if t.get('name'):
                    item['name'] = t['name']
                self.shell.append(item)

    # ------------------------------------------------------------------------------------------- 8. check and emit --
    def model(self):
        # (an area counts only when a path of the final graph reaches it: floors whose paths were dropped as not
        # connected to the stops, like the lecture halls above Zürich HB, do not make a level)
        used_levels = sorted({int(l) for x, y, l in self.gn if float(l).is_integer()}
                             | {int(a['level']) for a in self.areas if a.get('nodes')
                                and any(self.gkey.get((n, a['level'])) is not None for n in a['ids'])})
        names = self.cfg['levels']
        levels = [{'id': l, 'z': round(self.z_of(l), 2), 'name': names[l][1] if l in names else f'Level {l}'}
                  for l in used_levels]
        lo, hi = used_levels[0], used_levels[-1]

        areas = []
        live = self.extent.buffer(1)
        for a in self.areas:
            if not a['poly'].intersects(self.extent) or not (lo <= a['level'] <= hi):
                continue
            if not a.get('nodes') and a['kind'] != 'platform':
                # a square or floor no route can reach is still worth drawing when it is part of the complex
                if not any(self.gkey.get((n, a['level'])) is not None for n in a['ids']):
                    continue
            for q in tidy(a['poly'].intersection(live) if not live.contains(a['poly']) else a['poly']):
                item = {'level': int(a['level']), 'kind': a['kind'], 'ring': ring_xy(q.exterior)}
                if q.interiors:
                    item['holes'] = [ring_xy(h) for h in q.interiors]
                if a['kind'] == 'platform':
                    item['refs'] = a['refs']
                if a['name']:
                    item['name'] = a['name']
                shut = next((self.shut(s['closed']) for s in self.stops if s.get('area') is a and s.get('closed')
                             and s['closed'].get('whole')), None)
                if shut:
                    item['closed'] = shut
                areas.append(item)
        for r in self.rooms:
            if not r['poly'].intersects(self.extent) or not (lo <= r['level'] <= hi) or not float(r['level']).is_integer():
                continue
            t = r['tags']
            for q in tidy(r['poly']):
                item = {'level': int(r['level']), 'kind': 'room', 'ring': ring_xy(q.exterior), 'height': 3}
                if q.interiors:
                    item['holes'] = [ring_xy(h) for h in q.interiors]
                name = t.get('name') or (t.get('shop') or t.get('amenity') or '').replace('_', ' ')
                if name and name != 'yes':
                    item['name'] = name
                areas.append(item)

        def lvl(v):
            return int(v) if float(v).is_integer() else round(v, 2)

        nodes = [[round(x, 2), round(y, 2), lvl(l)] for x, y, l in self.gn]
        edges = []
        steep, short, steps = [], set(), []
        for e in self.edges:
            o = {'a': e['a'], 'b': e['b'], 'kind': e['kind'], 'len': round(e['len'], 2)}
            for k in ('oneway', 'outdoor', 'covered'):
                if e.get(k):
                    o[k] = True
            if e.get('closed'):
                o['closed'] = e['closed']
            if e.get('inferred'):
                o['inferred'] = True
            rise = abs(self.z_of(self.gn[e['a']][2]) - self.z_of(self.gn[e['b']][2]))
            if e['kind'] in ('walk', 'ramp') and rise > 0.5 and rise > STEEPEST_PATH * max(e['len'], 0.3):
                # Nobody walks up a slope like this: OSM lacks the steps here, or two level=* tags that meet here
                # mean the same floor. Either way it is not a step-free way: kept, as steps.
                a, b = self.gn[e['a']], self.gn[e['b']]
                self.note('paths steeper than stairs (taken as steps)',
                          f'{e["kind"]} at ({a[0]:.0f}, {a[1]:.0f}), levels {a[2]:g} to {b[2]:g}: {rise:.1f} m over '
                          f'{e["len"]:.1f} m' + (f', way {e["way"]}' if e.get('way') else ''))
                o['kind'] = e['kind'] = 'stairs'
                steps.append({'kind': 'stairs', 'line': [[round(a[0], 2), round(a[1], 2), lvl(a[2])],
                                                         [round(b[0], 2), round(b[1], 2), lvl(b[2])]],
                              'width': 1.5, '_way': e.get('way')})
            if e['kind'] == 'ramp' or (e['kind'] == 'walk' and rise > 0.005):
                # the real slope; steeper than a ramp can be (16 % when OSM maps it as a way between two levels,
                # 12 % when the heights are inferred) means it is not step-free, whatever it is
                slope = rise / max(e['len'], 0.3)
                o['incline'] = round(slope, 3)
                mapped = e.get('way') and len(self.walk[e['way']]['lv'] or []) > 1
                if slope > (RAMP_MAX_MAPPED if mapped else RAMP_MAX_INFERRED) and rise > 0.3:
                    o['wheelchair'] = False
                    steep.append((o, e))
            elif e['kind'] in ('stairs', 'escalator') and rise > 2 and rise > 1.2 * e['len'] and e.get('way'):
                short.add(e['way'])
            if e.get('wheelchair') is False:
                o['wheelchair'] = False
            if e.get('name'):
                o['name'] = e['name']
            edges.append(o)
        for o, e in steep:
            if o['len'] > 2:
                a = self.gn[e['a']]
                self.note('steep slopes (not step-free)', f'{o["len"]:.0f} m at {o["incline"] * 100:.0f} % at '
                          f'({a[0]:.0f}, {a[1]:.0f}), levels {a[2]:g} to {self.gn[e["b"]][2]:g}'
                          + (f', way {e["way"]}' if e.get('way') else ''))
        for wid in sorted(short):
            w = self.walk[wid]
            self.note('stairs drawn shorter than they are high (steeper than 50 degrees)',
                      f'way {wid} at ({w["pts"][0][0]:.0f}, {w["pts"][0][1]:.0f}): {line_len(w["pts"]):.1f} m long, '
                      f'{abs(self.z_of(self.wl[wid][0]) - self.z_of(self.wl[wid][-1])):.1f} m high'
                      + (' (escalator)' if w['tags'].get('conveying') else ''))
        connectors = []
        for c in self.connectors:
            if c['kind'] == 'elevator':
                connectors.append({'kind': 'elevator', 'xy': c['xy'], 'levels': c['levels'], '_hub': c['hub']})
            else:
                o = {'kind': c['kind'], 'line': [[x, y, lvl(l)] for x, y, l in c['line']], 'width': c['width']}
                if c.get('oneway'):
                    o['oneway'] = c['oneway']
                if c.get('closed'):
                    o['closed'] = c['closed']
                rise = abs(self.z_of(c['line'][0][2]) - self.z_of(c['line'][-1][2]))
                run = line_len(c['line'])
                if c['kind'] == 'escalator' and len(c['line']) == 2 and rise > 1 and run < rise / math.tan(math.radians(35)):
                    (x0, y0, l0), (x1, y1, l1) = c['line']
                    grow = (rise / math.tan(math.radians(30)) - run) / 2 / max(run, 0.1)
                    ends = [[x0 - (x1 - x0) * grow, y0 - (y1 - y0) * grow, l0], [x1 + (x1 - x0) * grow, y1 + (y1 - y0) * grow, l1]]
                    if any(r['level'] == q[2] and r['poly'].covers(Point(q[0], q[1])) for q in ends for r in self.rooms):
                        self.note('escalators drawn steeper than 35 degrees', f'way {c.get("way")} at ({x0:.0f}, {y0:.0f}): '
                                  f'{run:.1f} m for {rise:.1f} m; left, a longer line would run into a room')
                    else:
                        o['line'] = [[round(q[0], 2), round(q[1], 2), lvl(q[2])] for q in ends]
                        self.note('escalators drawn steeper than 35 degrees', f'way {c.get("way")} at ({x0:.0f}, {y0:.0f}): '
                                  f'{run:.1f} m for {rise:.1f} m in OSM; drawn {line_len(ends):.1f} m long (30 degrees)')
                o['_way'] = c.get('way')
                connectors.append(o)
        connectors += steps
        stops = []
        for s in self.stops:
            if s['node'] is None:
                continue
            x, y, l = self.gn[s['node']]
            stops.append({'uic': s['uic'], 'ref': s['ref'], 'mode': s['mode'], 'name': s['name'], 'level': lvl(l),
                          'xy': [round(x, 2), round(y, 2)], 'node': s['node']})
            if s.get('closed') and self.shut(s['closed']):
                stops[-1]['closed'] = self.shut(s['closed'])
            if s.get('closed') and s['closed'].get('remark'):
                stops[-1]['note'] = s['closed']['remark']
        entrances = [{'name': e['name'], 'level': lvl(self.gn[e['node']][2]),
                      'xy': [round(v, 2) for v in self.gn[e['node']][:2]], 'node': e['node']} for e in self.entrances]
        xs = [n[0] for n in nodes] + [p[0] for a in areas for p in a['ring']]
        ys = [n[1] for n in nodes] + [p[1] for a in areas for p in a['ring']]
        return {
            'key': self.key, 'name': self.cfg['name'], 'built': datetime.date.today().isoformat(),
            'attribution': ['© OpenStreetMap contributors', 'opentransportdata.swiss'] + self.credits,
            'origin': [self.lon0, self.lat0],
            'bbox': [round(min(xs), 2), round(min(ys), 2), round(max(xs), 2), round(max(ys), 2)],
            'uics': sorted({s['uic'] for s in stops}),
            'levels': levels, 'areas': areas, 'connectors': connectors,
            # (a deck under the lowest level of the model, an underground car park, is of no use to the viewer)
            'shell': [p for p in self.shell if p['kind'] != 'deck' or p['top'] >= levels[0]['z'] - 0.5],
            # tracks in tunnels below the lowest level of the model (layer=-3, -4) are of no use to the viewer
            'tracks': [t for t in self.tracks if lo <= t['level'] <= hi],
            'stops': stops, 'sectors': [], 'entrances': entrances, 'pois': self.pois,
            'graph': {'nodes': nodes, 'edges': edges},
        }

    # ------------------------------------------------------------------------ 7b. layers and what hangs on them --
    def enrich(self, model):
        """Everything that is added to the finished model: one stop per platform edge with all its nodes, closures,
        floors where OSM only has paths, and the open-data layers of the station (tools/station3d_data/<key>/)."""
        N, E = model['graph']['nodes'], model['graph']['edges']
        lo, hi = model['levels'][0]['id'], model['levels'][-1]['id']

        def live(a):
            return [self.remap[i] for i in a.get('nodes', []) if i in self.remap]

        def lvl(v):
            return int(v) if float(v).is_integer() else round(v, 2)

        # -- stops: ATLAS often has several points for one track; one stop per number, with every node along it
        stops, seen, merged = [], {}, 0
        for st in self.stops:
            if st['node'] is None:
                continue
            x, y, l = self.gn[st['node']]
            a = st.get('area')
            along = live(a) if a is not None and str(st['how']).startswith('platform') else []
            gap = dist((x, y), st['p'])
            item = {'uic': st['uic'], 'ref': st['ref'], 'mode': st['mode'], 'name': st['name'], 'level': lvl(l),
                    'xy': [round(x, 2), round(y, 2)], 'node': st['node'],
                    'nodes': sorted(set(along) | {st['node']})}
            for su, sname, sx, sy, _why in self.cfg.get('stop_areas', []):
                # one ATLAS edge for two platforms (the side platforms of a metro): the other one's nodes too
                if su == st['uic'] and sname in (st['ref'], st['name']):
                    for ar in self.areas:
                        if ar['kind'] == 'platform' and ar['poly'].buffer(0.5).contains(Point(sx, sy)):
                            item['nodes'] = sorted(set(item['nodes']) | set(live(ar)))
            if not st['ref']:
                # (the app can only name a stop without a number by this point: the router takes a position
                # within 3 m of it for the stop, on the level the stop has here)
                item['at'] = [round(st['p'][0], 2), round(st['p'][1], 2)]
            if st.get('closed') and self.shut(st['closed']):
                item['closed'] = self.shut(st['closed'])
            if st.get('closed') and st['closed'].get('remark'):
                item['note'] = st['closed']['remark']
            key = (st['uic'], key_of(st['ref'])) if st['ref'] else None
            if key in seen:
                first, best = seen[key]
                first['nodes'] = sorted(set(first['nodes']) | set(item['nodes']))
                if gap < best - 0.01:     # the point that fits the platform best is where the stop is shown
                    first.update(level=item['level'], xy=item['xy'], node=item['node'])
                    seen[key] = (first, gap)
                merged += 1
                continue
            if key:
                seen[key] = (item, gap)
            item['_p'], item['_bearing'] = st['p'], st.get('bearing')
            stops.append(item)
        # two stops are never shown in one spot: the later one moves to the nearest free node along its platform
        used = set()
        for item in stops:
            if item['node'] in used:
                free = [i for i in item['nodes'] if i not in used]
                if free:
                    i = min(free, key=lambda i: dist(N[i], item['_p']))
                    item.update(node=i, xy=[N[i][0], N[i][1]], level=N[i][2])
                    self.note('stops', f'{item["name"]} {item["ref"]}: its point was taken by another stop, moved '
                                       f'along the platform to ({N[i][0]:.0f}, {N[i][1]:.0f})')
            used.add(item['node'])
        # stops without a letter that share a name: say which is which
        winds = ['north', 'north-east', 'east', 'south-east', 'south', 'south-west', 'west', 'north-west']
        groups = defaultdict(list)
        for item in stops:
            if not item['ref']:
                groups[item['uic']].append(item)
        for items in groups.values():
            if len(items) < 2:
                continue
            cx = sum(i['xy'][0] for i in items) / len(items)
            cy = sum(i['xy'][1] for i in items) / len(items)
            names = []
            for i in items:
                if i['_bearing'] is not None:
                    names.append(f'{i["name"]} (towards {winds[int((i["_bearing"] % 360 + 22.5) // 45) % 8]})')
                else:
                    dx, dy = i['xy'][0] - cx, i['xy'][1] - cy
                    side = ('east' if dx > 0 else 'west') if abs(dx) > abs(dy) else ('north' if dy > 0 else 'south')
                    names.append(f'{i["name"]} ({side} side)')
            if len(set(names)) == len(names):
                for i, n in zip(items, names):
                    i['name'] = n
        for x, y, name, mode in self.cfg.get('stop_names', []):
            near = [i for i in stops if not i['ref'] and dist(i['xy'], (x, y)) <= 10]
            if len(near) == 1:
                near[0].update(name=name, mode=mode)
            else:
                self.note('config', f'stop_names [{x}, {y}, {name}]: {len(near)} stops without a number within 10 m, '
                                    f'not used')
        for item in stops:
            item.pop('_p'), item.pop('_bearing')
        if merged:
            self.note('stops', f'{merged} ATLAS points merged into the stop of the same number '
                               f'({len(self.stops) - merged} stops in the model)')
        model['stops'] = stops

        # -- closures: a closed platform takes its stairs, escalators, ramps and lifts with it
        for a in self.areas:
            c = next((self.shut(st['closed']) for st in self.stops if st.get('area') is a and st.get('closed')
                      and st['closed'].get('whole')), None)
            if not c:
                continue
            on = set(live(a))
            zone = prep(a['poly'].buffer(4))
            for i, m in enumerate(self.gmeta):
                if m.get('lift') is not None and N[i][2] == a['level'] and zone.covers(Point(N[i][:2])):
                    on.add(i)
            ways, lifts = set(), set()
            for e, o in zip(self.edges, E):
                if o['kind'] != 'walk' and (o['a'] in on or o['b'] in on):
                    o.setdefault('closed', c)
                    ways.add(e.get('way'))
                    if o['kind'] == 'elevator':
                        lifts.add((round(N[o['a']][0], 1), round(N[o['a']][1], 1)))
            ways.discard(None)
            n = 0
            for cn in model['connectors']:
                if cn.get('_way') in ways or (cn['kind'] == 'elevator'
                                              and (round(cn['xy'][0], 1), round(cn['xy'][1], 1)) in lifts):
                    cn.setdefault('closed', c)
                    n += 1
            self.note('closures', f'platform {",".join(a["refs"])}: closed {c}; with it {n} connectors '
                                  f'({len(ways)} stairs / escalators / ramps, {len(lifts)} lifts)')
        # -- exits named after where they come out (OSM names the stairs after the street behind them)
        for x, y, name in self.cfg.get('exit_names', []):
            hit = [o for o in E if o['kind'] != 'walk' and min(dist(N[o['a']], (x, y)), dist(N[o['b']], (x, y))) <= 8]
            for o in hit:
                o['name'] = name
            self.note('exits', f'{name}: {len(hit)} stairs / escalator / lift edges within 8 m of ({x}, {y}) named '
                               f'({", ".join(sorted({o["kind"] for o in hit})) or "none found"})')
        notices = [{k: n[k] for k in ('text', 'from', 'until') if n.get(k)} for n in self.cfg.get('notices', [])
                   if not n.get('until') or n['until'] > self.today]
        if notices:
            model['notices'] = notices

        # -- floors where OSM only has paths (derived: true): decks with a level, then a strip along every path
        #    off level 0 that has no drawn area under it
        have = defaultdict(list)
        for a in model['areas']:
            if a['kind'] != 'room':
                have[a['level']] += clean_polys(Polygon(a['ring'], a.get('holes')))
        derived = []
        for poly, t, src in self.buildings:
            lv = parse_levels(t)
            if t.get('_deck') and lv and float(lv[0]).is_integer() and lo <= lv[0] <= hi and lv[0] != 0 \
                    and poly.intersects(self.extent) and t.get('man_made') != 'bridge':
                derived.append((int(lv[0]), poly, 'plaza', ''))
                have[int(lv[0])].append(poly)
        for L in [l['id'] for l in model['levels']]:
            under = unary_union(have[L]) if have[L] else None
            cover = prep(under.buffer(0.6)) if under is not None else None
            lines = []
            for o in E:
                a, b = N[o['a']], N[o['b']]
                if o['kind'] != 'walk' or a[2] != L or b[2] != L or o['len'] < 0.5 or (L == 0 and o.get('outdoor')):
                    continue   # (on level 0 only indoors: the streets have their pavements)
                line = LineString([a[:2], b[:2]])
                if cover is not None and cover.covers(line):
                    continue
                lines.append((line, bool(o.get('outdoor')), o.get('name', '')))
            if not lines:
                continue
            u = unary_union([l.buffer(2.0, cap_style=2, join_style=2) for l, _, _ in lines])
            u = u.buffer(1.5, join_style=2).buffer(-1.5, join_style=2)
            if under is not None:
                u = u.difference(under)
            for q in clean_polys(u, 10):
                inside = [(l.length, out, name) for l, out, name in lines if q.buffer(0.5).covers(l)]
                total = sum(i[0] for i in inside) or 1.0
                names = defaultdict(float)
                for length, _, name in inside:
                    names[name] += length
                name = max(names, key=names.get) if names else ''
                derived.append((L, q, 'plaza' if sum(i[0] for i in inside if i[1]) > 0.5 * total else 'floor',
                                name if names.get(name, 0) > 0.5 * total else ''))
        count = defaultdict(int)
        for L, poly, kind, name in derived:
            for x, y, lv_, given in self.cfg.get('area_names', []):
                if lv_ == L and poly.distance(Point(x, y)) <= 6:
                    name = given
            for q in tidy(poly.intersection(self.extent.buffer(1)), 0.4):
                item = {'level': L, 'kind': kind, 'ring': ring_xy(q.exterior), 'derived': True}
                if q.interiors:
                    item['holes'] = [ring_xy(h) for h in q.interiors]
                if name:
                    item['name'] = name
                model['areas'].append(item)
                count[L] += 1
        if count:
            self.note('floors derived from paths', ', '.join(f'level {l}: {n}' for l, n in sorted(count.items())))

        # -- sectors, sector spans and station furniture (SBB open data)
        plats = [a for a in self.areas if a['kind'] == 'platform' and a.get('keys')]
        sbb = ['data.sbb.ch']
        sectors = self.data('sectors.json', sbb)
        if sectors:
            out, moved, lost = [], 0, []
            for sc in sectors:
                pt = Point(sc['xy'])
                near = [(a['poly'].distance(pt), a) for a in plats if key_of(sc['ref']) in a['keys']]
                item = {'ref': sc['ref'], 'name': sc['name'], 'xy': [round(v, 2) for v in sc['xy']]}
                if not near:
                    lost.append(f'{sc["ref"]}{sc["name"]}')
                    continue
                d, a = min(near, key=lambda n: n[0])
                if d > 0.5:      # off its platform in the model: onto the nearest point of it
                    inner = a['poly'].buffer(-0.8)
                    q = nearest_points(inner if not inner.is_empty else a['poly'], pt)[0]
                    item['xy'] = [round(q.x, 2), round(q.y, 2)]
                    moved += 1
                    if d > 15:
                        lost.append(f'{sc["ref"]}{sc["name"]} ({d:.0f} m off the platform polygon, snapped to its end)')
                nodes = live(a)
                if nodes:
                    i = min(nodes, key=lambda i: dist(N[i], item['xy']))
                    if dist(N[i], item['xy']) <= 20:
                        item['node'] = i
                out.append(item)
            model['sectors'] = out
            order = defaultdict(list)
            for item in out:
                order[item['ref']].append(item)
            wrong = [ref for ref, items in order.items()
                     if [i['name'] for i in sorted(items, key=lambda i: -i['xy'][0])]
                     != sorted(i['name'] for i in items)]
            self.note('layers', f'sectors: {len(out)} of {len(sectors)}, {moved} moved onto their platform; letters run '
                                f'from A in the east westwards on {len(order) - len(wrong)} of {len(order)} tracks'
                      + (f' (not on {", ".join(wrong)})' if wrong else '')
                      + (f'; problems: {"; ".join(lost)}' if lost else ''))
        spans = self.data('spans.json', sbb)
        if spans:
            model['sectorSpans'] = [{'ref': ref, 'name': sp['name'], 'a': [round(v, 2) for v in sp['a']],
                                     'b': [round(v, 2) for v in sp['b']]}
                                    for ref, track in spans.items() for sp in track['sectors']]
            # on a curved platform the straight line from a to b leaves the edge: the kerb between them, when known
            kerbs = self.data('platform_edges.geojson', sbb)
            lines = {key_of(f['properties']['ref']): LineString([self.xy(c[0], c[1]) for c in f['geometry']['coordinates']])
                     for f in (kerbs or {}).get('features', [])}
            bent = 0
            for sp in model['sectorSpans']:
                kerb = lines.get(key_of(sp['ref']))
                if kerb is None or max(kerb.distance(Point(sp['a'])), kerb.distance(Point(sp['b']))) > 3:
                    continue
                d0, d1 = sorted((kerb.project(Point(sp['a'])), kerb.project(Point(sp['b']))))
                part = shapely.ops.substring(kerb, d0, d1).simplify(0.3)
                if part.geom_type == 'LineString' and len(part.coords) > 2:
                    pts = [[round(x, 2), round(y, 2)] for x, y in part.coords]
                    sp['line'] = pts if dist(pts[0], sp['a']) <= dist(pts[-1], sp['a']) else pts[::-1]
                    bent += 1
            self.note('layers', f'sector spans: {len(model["sectorSpans"])}, {bent} of them with the kerb line between '
                                f'their ends (curved platform)')
        props = []
        # the level of the train platforms (0 at most stations; Genève: 2), per track and the most common one
        track_level = {key_of(s['ref']): s['level'] for s in model['stops'] if s['mode'] == 'train' and s.get('ref')}
        levels_seen = list(track_level.values())
        # the level most train platforms are on (a tie: the one nearest 0, then the lower; not set order)
        main = max(set(levels_seen), key=lambda l: (levels_seen.count(l), -abs(l), -l)) if levels_seen else 0
        boards = self.data('boards.json', sbb)
        for b in boards or []:
            front, back = (b.get('front') or '').strip('- '), (b.get('back') or '').strip('- ')
            name = '|'.join(dict.fromkeys(x for x in (front, back) if x))
            item = {'kind': 'sector-sign', 'xy': [round(v, 1) for v in b['xy']],
                    'level': track_level.get(key_of(b.get('ref') or ''), main),
                    'mount': 'hang' if b.get('hanging') else 'stand'}
            if b.get('ref'):
                item['ref'] = b['ref']
            if name:
                item['name'] = name
            track = (spans or {}).get(b.get('ref') or '', {}).get('sectors', [])
            if track:      # facing along the platform: bearing of the platform edge there (0 = north, clockwise)
                sp = min(track, key=lambda sp: LineString([sp['a'], sp['b']]).distance(Point(b['xy'])))
                item['heading'] = round(math.degrees(math.atan2(sp['b'][0] - sp['a'][0], sp['b'][1] - sp['a'][1])) % 360)
            props.append(item)
        furniture = self.data('furniture.json', sbb)
        walk = [(Polygon(a['ring'], a.get('holes')), a['level'], a['kind']) for a in model['areas'] if a['kind'] != 'room']
        dropped = 0
        levels_here = {l['id'] for l in model['levels']}
        unmodelled = doubted = 0
        for f in furniture or []:
            pt = Point(f['xy'])
            on = [l for poly, l, k in walk if k == 'platform' and l == main and poly.covers(pt)]
            near = sorted((poly.distance(pt), abs(l), l) for poly, l, k in walk)
            given = f.get('level')
            section = f.get('level_from') == 'sbb_section'
            # hung from a roof or a catenary mast: out in the open, whatever SBB's section says
            hung = section and (f.get('mounting') or '').startswith(('BA-Dach', 'FS-'))
            if given is not None and not section:
                if given not in levels_here:   # set by hand for a floor this model does not have: not put on 0
                    unmodelled += 1
                    continue
                level = given   # set by hand in the file: trusted
            elif given is not None and not hung and given in levels_here \
                    and min((poly.distance(pt) for poly, l, k in walk if l == given), default=1e9) <= 15:
                level = given   # SBB's section, and the model has somewhere to stand on that floor there
            elif hung and any(d <= 15 for d, _, _ in near):
                level = max(l for d, _, l in near if d <= 15)   # the highest floor walkable there
            elif on:
                level = main
            elif near and near[0][0] <= 15:
                level = near[0][2]
            else:
                dropped += 1
                continue
            if section and given is not None and level != given:
                doubted += 1
            props.append({'kind': f['kind'].replace('_', '-'), 'xy': [round(v, 1) for v in f['xy']], 'level': level})
        for poi in model['pois']:
            if poi['kind'] == 'meeting-point':
                props.append({'kind': 'meeting-point', 'xy': [round(v, 1) for v in poi['xy']], 'level': poi['level'],
                              'name': poi['name']})
        if props:
            model['props'] = props
            kinds = defaultdict(int)
            for item in props:
                kinds[item['kind']] += 1
            self.note('layers', 'props: ' + ', '.join(f'{n} {k}' for k, n in sorted(kinds.items()))
                      + (f'; {dropped} pieces of furniture not near any walkable area, left out' if dropped else '')
                      + (f'; {doubted} not on the floor of their SBB section (placed by the model)' if doubted else '')
                      + (f'; {unmodelled} on a floor the model does not have, left out' if unmodelled else ''))

        # -- real roofs and walls of the key structures (swissBUILDINGS3D) instead of the OSM prisms under them
        mesh = self.data('shell_mesh.json', ['© swisstopo'])
        if mesh:
            floor = self.cfg.get('mesh_floor', -1.0)
            out, cover = [], []
            for st in mesh['structures']:
                v, tri = st['verts'], st['tris']
                keep = [k for k in range(0, len(tri), 3)
                        if max(v[3 * tri[k] + 2], v[3 * tri[k + 1] + 2], v[3 * tri[k + 2] + 2]) > floor]
                index, pos, idx = {}, [], []
                for k in keep:
                    for j in tri[k:k + 3]:
                        if j not in index:
                            index[j] = len(index)
                            pos += [round(v[3 * j], 2), round(v[3 * j + 1], 2), round(max(v[3 * j + 2], floor), 2)]
                        idx.append(index[j])
                    cover.append(Polygon([(v[3 * j], v[3 * j + 1]) for j in tri[k:k + 3]]))
                out.append({'name': st['name'], 'kind': st['kind'], 'positions': pos, 'indices': idx})
            model['shellMesh'] = out
            under = unary_union([c for c in cover if c.is_valid and c.area > 0.01]).buffer(0.5)
            before = len(model['shell'])
            model['shell'] = [sh for sh in model['shell'] if sh['kind'] == 'deck'
                              or Polygon(sh['ring']).buffer(0).intersection(under).area
                              < 0.5 * max(Polygon(sh['ring']).buffer(0).area, 0.1)]
            self.note('layers', f'shellMesh: {len(out)} structures, {sum(len(o["indices"]) for o in out) // 3} '
                                f'triangles (clipped at {floor:g} m); {before - len(model["shell"])} OSM prisms under '
                                f'them left out, {len(model["shell"])} kept')

        # -- heights of the buildings around from swissBUILDINGS3D, where the same building is in both
        prisms = self.data('shell.geojson', ['© swisstopo'])
        if prisms:
            n = 0
            for f in prisms['features']:
                geo = f['geometry']
                rings = [geo['coordinates']] if geo['type'] == 'Polygon' else geo['coordinates']
                theirs = unary_union([q for r in rings for q in clean_polys(Polygon([self.xy(c[0], c[1]) for c in r[0]]))])
                top, base = f['properties'].get('top'), f['properties'].get('base')
                if theirs.is_empty or top is None or base is None or top <= base:
                    continue
                for sh in model['shell']:
                    if sh['kind'] != 'building':
                        continue
                    ours = Polygon(sh['ring']).buffer(0)
                    if ours.intersection(theirs).area >= 0.6 * max(ours.area, 0.1) or \
                            ours.intersection(theirs).area >= 0.6 * theirs.area:
                        sh['base'], sh['top'] = round(max(base, -1.0), 1), round(top, 1)
                        n += 1
            self.note('layers', f'heights of {n} shell buildings taken from swissBUILDINGS3D (shell.geojson)')

        # -- checks: every stair / escalator / ramp / lift edge is drawn and the other way round; built ramps
        drawn = {c.get('_way') for c in model['connectors']} - {None}
        lifts = {(round(c['xy'][0], 1), round(c['xy'][1], 1)) for c in model['connectors'] if c['kind'] == 'elevator'}
        ways = defaultdict(list)
        for e, o in zip(self.edges, E):
            if o['kind'] == 'elevator':
                if (round(N[o['a']][0], 1), round(N[o['a']][1], 1)) not in lifts:
                    self.note('edges without a drawn connector', f'lift at {N[o["a"]][:2]}')
            elif o['kind'] != 'walk':
                ways[e.get('way')].append(o)
        for wid, es in ways.items():
            if wid not in drawn:
                a = N[es[0]['a']]
                self.note('edges without a drawn connector',
                          f'{es[0]["kind"]} way {wid} at ({a[0]:.0f}, {a[1]:.0f}), levels '
                          f'{min(min(N[o["a"]][2], N[o["b"]][2]) for o in es):g} to '
                          f'{max(max(N[o["a"]][2], N[o["b"]][2]) for o in es):g}, {sum(o["len"] for o in es):.0f} m'
                          + (' (leaves the model)' if wid in self.walk and not all(
                              self.extent.covers(Point(q)) for q in self.walk[wid]['pts']) else ''))
        for c in model['connectors']:
            if c['kind'] != 'elevator' and c.get('_way') not in ways:
                self.note('drawn connectors without an edge', f'{c["kind"]} way {c.get("_way")}')
            if c['kind'] == 'ramp':
                length = line_len(c['line'])
                rise = abs(self.z_of(c['line'][0][2]) - self.z_of(c['line'][-1][2]))
                self.note('built ramps (length along the path, rise, slope)',
                          f'way {c.get("_way")} at ({c["line"][0][0]:.0f}, {c["line"][0][1]:.0f}), levels '
                          f'{c["line"][0][2]:g} to {c["line"][-1][2]:g}: {length:.0f} m, {rise:.1f} m, '
                          f'{100 * rise / max(length, 0.3):.1f} %')
        for c in model['connectors']:
            c.pop('_way', None), c.pop('_hub', None)
        model['attribution'] = ['© OpenStreetMap contributors', 'opentransportdata.swiss'] + self.credits

    def validate(self, model):
        g = model['graph']
        n = len(g['nodes'])
        adj = [[] for _ in range(n)]      # (to, kind) following oneway
        und = [[] for _ in range(n)]
        for e in g['edges']:
            adj[e['a']].append((e['b'], e))
            und[e['a']].append(e['b'])
            und[e['b']].append(e['a'])
            if not e.get('oneway'):
                adj[e['b']].append((e['a'], e))

        def reach(src, ok=lambda e: True, graph=None):
            seen = {src}
            stack = [src]
            while stack:
                u = stack.pop()
                for v, e in (graph or adj)[u]:
                    if v not in seen and ok(e):
                        seen.add(v)
                        stack.append(v)
            return seen

        rev = [[] for _ in range(n)]
        for e in g['edges']:
            rev[e['b']].append((e['a'], e))
            if not e.get('oneway'):
                rev[e['a']].append((e['b'], e))
        ends = [s['node'] for s in model['stops']] + [e['node'] for e in model['entrances']]
        src = model['entrances'][0]['node'] if model['entrances'] else (ends[0] if ends else 0)
        fwd, back = reach(src), reach(src, graph=rev)
        bad = [i for i in ends if i not in fwd or i not in back]
        out = []
        out.append(f'connected: {len(ends) - len(bad)} of {len(ends)} stops and entrances reach each other '
                   f'(both ways, respecting one-way escalators)' + (f'; NOT connected: nodes {bad}' if bad else ''))
        step_free = reach(src, lambda e: e['kind'] not in ('stairs', 'escalator') and e.get('wheelchair') is not False)
        no_stairs = reach(src, lambda e: e['kind'] != 'stairs')
        missing = [s for s in model['stops'] if s['node'] not in step_free]
        out.append(f'step-free from "{model["entrances"][0]["name"] if model["entrances"] else "first stop"}" '
                   f'(no stairs, no escalators, no wheelchair=no): {len(model["stops"]) - len(missing)} of '
                   f'{len(model["stops"])} stops')
        for s in missing:
            out.append(f'    not step-free: {s["name"]} {s["ref"] or "(no ref)"} [{s["uic"]}] level {s["level"]}'
                       + ('' if s['node'] in no_stairs else ' (stairs only, not even an escalator)'))
        per = defaultdict(lambda: defaultdict(int))
        for x, y, l in g['nodes']:
            per[math.floor(l + 0.5) if float(l).is_integer() else 'between']['nodes'] += 1
        for a in model['areas']:
            per[a['level']][a['kind']] += 1
        for s in model['stops']:
            per[s['level'] if float(s['level']).is_integer() else 'between']['stops'] += 1
        for c in model['connectors']:
            if c['kind'] == 'elevator':
                for l in c['levels']:
                    per[l]['lifts'] += 1
        out.append('per level:')
        for l in [lv['id'] for lv in model['levels']] + ['between']:
            if l in per:
                name = next((lv['name'] for lv in model['levels'] if lv['id'] == l), 'on stairs, ramps and slopes')
                out.append(f'    {str(l):>7}  {name}: ' + ', '.join(f'{v} {k}' for k, v in sorted(per[l].items())))
        kinds = defaultdict(int)
        for e in g['edges']:
            kinds[e['kind']] += 1
            la, lb = g['nodes'][e['a']][2], g['nodes'][e['b']][2]
            if e['kind'] == 'walk' and la != lb and (not e.get('outdoor') or (float(la).is_integer()
                                                                               and float(lb).is_integer())):
                out.append(f'    BUG: walk edge between levels {e}')
        out.append('edges: ' + ', '.join(f'{v} {k}' for k, v in sorted(kinds.items())))
        # what leads off each numbered platform (walking on the platform only)
        out.append('ways off the train platforms:')
        # sorted by the first number among the refs: a bus platform can carry a letter and the stop's number
        # (Stettbach: local_ref=D, ref=2575)
        for a in sorted((a for a in self.areas if a['kind'] == 'platform' and a.get('nodes')
                         and any(r.isdigit() for r in a['refs'])),
                        key=lambda a: min(int(r) for r in a['refs'] if r.isdigit())):
            zone = prep(a['poly'].buffer(4))
            start = [self.remap[i] for i in a['nodes'] if i in self.remap]
            seen, stack, off = set(start), list(start), defaultdict(int)
            while stack:
                u = stack.pop()
                for v, e in adj[u]:
                    if e['kind'] == 'walk':
                        if v not in seen and zone.covers(Point(g['nodes'][v][:2])):
                            seen.add(v)
                            stack.append(v)
                    elif e['a'] == u or not e.get('oneway'):
                        lu, lv_ = g['nodes'][u][2], g['nodes'][v][2]
                        if e['kind'] == 'elevator':
                            off['lift'] += 1
                        else:
                            off[f'{e["kind"]} {"up" if lv_ > lu else "down"}'] += 1
            out.append(f'    {"/".join(a["refs"]):>6} (level {a["level"]:g}): '
                       + (', '.join(f'{v} {k}' for k, v in sorted(off.items()))
                          or 'only a walk link (the stairs and ramps are further than 4 m from the platform)'))
        ck = defaultdict(int)
        for c in model['connectors']:
            ck[c['kind']] += 1
        out.append('connectors: ' + ', '.join(f'{v} {k}' for k, v in sorted(ck.items())))
        # dead ends of indoor paths that are not a door, a stop or a lift
        special = set(ends)
        dead = 0
        for i in range(n):
            if len(set(und[i])) == 1 and i not in special and self.gmeta[i].get('lift') is None:
                m = self.gmeta[i]
                node = self.nodes.get(m.get('osm'), {}).get('tags', {})
                if g['nodes'][i][2] != 0 and not ('entrance' in node or 'door' in node or 'amenity' in node):
                    dead += 1
                    if dead <= 25:
                        self.note('dead ends off level 0', f'({g["nodes"][i][0]:.0f}, {g["nodes"][i][1]:.0f}) level '
                                                           f'{g["nodes"][i][2]}' + (f' node {m["osm"]}' if m.get('osm') else ''))
        for a in self.areas:
            if a['kind'] == 'platform' and a['poly'].intersects(self.extent) and a.get('nodes'):
                if not any(i in self.remap for i in a['nodes']):
                    self.note('platforms without access', f'{",".join(a["refs"]) or a["name"]} ({a["src"][0]}) level '
                                                          f'{a["level"]:g}')
        return out

    def run(self):
        t0 = time.time()
        self.read()
        self.collect()
        self.match_stops()
        self.solve_levels()
        if self.repair_crossings():
            self.solve_levels()
        self.name_areas()
        self.build_graph()
        self.add_links()
        self.place_stops()
        self.mesh_areas()
        self.finish_lifts()
        self.connect()
        self.add_entrances()
        self.prune()
        self.add_pois()
        self.add_tracks()
        self.add_shell()
        model = self.model()
        self.enrich(model)
        report = self.validate(model)
        self.seconds = time.time() - t0
        return model, report

def write_js(path, head, obj):
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        f.write(head)
        json.dump(obj, f, ensure_ascii=False, separators=(',', ':'))
        f.write(';\n')


def main():
    ap = argparse.ArgumentParser(description='Build the 3D station models in stations3d/.')
    ap.add_argument('keys', nargs='*', help='stations to build (default: all): ' + ', '.join(STATIONS))
    ap.add_argument('--refresh', action='store_true', help='read OpenStreetMap from the extract again')
    ap.add_argument('--pbf', help='the extract of Switzerland (default: as tools/osm_pbf.py finds it)')
    ap.add_argument('--osm', help='use this Overpass-format JSON file (only with one station)')
    ap.add_argument('--verbose', action='store_true', help='print every finding instead of the first 12 per kind')
    ap.add_argument('--data', default=DATA_DIR, help='folder with the open-data layers per station (default: '
                                                     'tools/station3d_data); a station without layers is built from '
                                                     'OpenStreetMap and ATLAS alone')
    args = ap.parse_args()
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding='utf-8', errors='replace')
        except Exception:
            pass
    keys = args.keys or list(STATIONS)
    for k in keys:
        if k not in STATIONS:
            raise SystemExit(f'unknown station {k!r}; known: {", ".join(STATIONS)}')
    platforms = load_platforms()
    os.makedirs(OUT_DIR, exist_ok=True)
    if args.osm and len(keys) != 1:
        raise SystemExit('--osm needs exactly one station')
    osm_of = {keys[0]: json.load(open(args.osm, encoding='utf-8'))} if args.osm else         fetch_osm({k: STATIONS[k] for k in keys}, args.refresh, args.pbf)
    for key in keys:
        cfg = STATIONS[key]
        osm = osm_of[key]
        b = Builder(key, cfg, osm, platforms, args.data)
        model, report = b.run()
        out = os.path.join(OUT_DIR, f'{key}.js')
        write_js(out, f'// Generated by tools/build_station3d.py. Sources: OpenStreetMap ({b.osm_date}), '
                      f'opentransportdata.swiss ATLAS ({platforms.get("date", "")}). Format: stations3d/SCHEMA.md\n'
                      f'(window.STATION3D = window.STATION3D || {{}})[{json.dumps(key)}] = ', model)
        size = os.path.getsize(out)
        log(f'\n== {key}: {cfg["name"]} ==')
        log(f'{len(model["levels"])} levels, {len(model["areas"])} areas, {len(model["tracks"])} tracks, '
            f'{len(model["connectors"])} connectors, {len(model["shell"])} shell pieces, {len(model["stops"])} stops, '
            f'{len(model["entrances"])} entrances, {len(model["pois"])} pois, {len(model["graph"]["nodes"])} nodes, '
            f'{len(model["graph"]["edges"])} edges')
        for line in report:
            log(line)
        for section, items in b.notes.items():
            log(f'-- {section} ({len(items)})')
            for item in items if args.verbose else items[:12]:
                log('    ' + item)
            if not args.verbose and len(items) > 12:
                log(f'    ... {len(items) - 12} more (--verbose)')
        log(f'{out}: {size / 1024:.0f} KB' + ('  ** over the 1.5 MB budget **' if size > 1.5e6 else '')
            + f', {b.seconds:.1f} s')

    # index.js: every stop id of every station that has a model file
    index = {}
    for key, cfg in STATIONS.items():
        path = os.path.join(OUT_DIR, f'{key}.js')
        if not os.path.exists(path):
            continue
        text = open(path, encoding='utf-8').read()
        m = re.search(r'"uics":(\[[^\]]*\])', text)
        for uic in json.loads(m.group(1)) if m else cfg['uics']:
            index[uic] = key
    write_js(os.path.join(OUT_DIR, 'index.js'),
             '// Generated by tools/build_station3d.py: stop id -> station model (stations3d/<key>.js).\n'
             'window.STATION3D_INDEX = ', index)
    log(f'{os.path.join(OUT_DIR, "index.js")}: {len(index)} stop ids')


if __name__ == '__main__':
    main()
